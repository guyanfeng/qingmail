import Foundation

struct MIMEPart {
    var headers: [String: String] = [:]
    var contentType = "text/plain"
    var charset: String?
    var transferEncoding = "7bit"
    var disposition: String?
    var contentID: String?
    var filename: String?
    var filenameIsExtended = false
    var body = Data()
    var children: [MIMEPart] = []
    var relatedStartContentID: String?
    var order = 0
}

private struct ParsedContentType {
    let value: String
    let parameters: [String: String]
    let extendedParameters: Set<String>
}

private struct InlineImageCandidate {
    let order: Int
    let contentID: String
    let contentType: String
    let data: Data
}

private struct BodySelection {
    var html: String?
    var plain: String?
    var inlineImages: [InlineImageCandidate] = []
    var ignoredLeafOrders: Set<Int> = []

    var hasContent: Bool {
        if let html, !MIMEParser.isBlank(html) {
            return true
        }
        if let plain, !MIMEParser.isBlank(plain) {
            return true
        }
        return false
    }
}

private enum DecodedBody {
    case data(Data)
    case unavailable(reason: String, contentType: String?)

    var contentTypeOverride: String? {
        guard case .unavailable(_, let contentType) = self else {
            return nil
        }
        return contentType
    }

    var availability: MailAttachmentAvailability {
        switch self {
        case .data:
            return .available
        case .unavailable(let reason, _):
            return .unavailable(reason)
        }
    }
}

enum MIMEParser {
    static let maxMultipartDepth = 32
    private static let maxExtendedParameterSegments = 1_000

    static func parseMessage(_ data: Data) -> ParsedMessageBody {
        var root = parseEntity(data)
        var nextOrder = 0
        assignDocumentOrder(&root, nextOrder: &nextOrder)

        let selection = selectBody(root)
        var html = selection.html
        var usedInlineImages: Set<Int> = []
        if let htmlValue = html {
            let replacement = replaceCIDImages(
                in: htmlValue,
                candidates: selection.inlineImages
            )
            html = replacement.html
            usedInlineImages = replacement.usedOrders
        }

        let attachments = makeAttachments(
            root: root,
            selection: selection,
            usedInlineImages: usedInlineImages
        )
        let remoteImages = html.map(containsRemoteImages) ?? false
        return ParsedMessageBody(
            html: html,
            plain: selection.plain.map(normalizePlainText),
            attachments: attachments,
            hasRemoteImages: remoteImages
        )
    }

    static func parseEntity(_ data: Data, fallbackType: String = "text/plain") -> MIMEPart {
        parseEntity(data, fallbackType: fallbackType, depth: 0)
    }

    private static func parseEntity(
        _ data: Data,
        fallbackType: String,
        depth: Int
    ) -> MIMEPart {
        let (headerData, bodyData) = splitHeaderBody(data)
        let headers = HeaderDecoder.fields(from: headerData)
        let contentInfo = parseContentType(headers["content-type"] ?? fallbackType)

        var part = MIMEPart()
        part.headers = headers
        part.contentType = normalizeContentType(contentInfo.value.isEmpty ? fallbackType : contentInfo.value)
        part.charset = contentInfo.parameters["charset"]
        part.transferEncoding = (headers["content-transfer-encoding"] ?? "7bit")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        part.contentID = headers["content-id"]?.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t"))

        let dispositionInfo = parseContentType(headers["content-disposition"] ?? "")
        part.disposition = dispositionInfo.value.lowercased()
        let dispositionFilename = dispositionInfo.parameters["filename"]
        let contentTypeName = contentInfo.parameters["name"]
        if let dispositionFilename, !isBlank(dispositionFilename) {
            part.filename = dispositionFilename
            part.filenameIsExtended = dispositionInfo.extendedParameters.contains("filename")
        } else if let contentTypeName, !isBlank(contentTypeName) {
            part.filename = contentTypeName
            part.filenameIsExtended = contentInfo.extendedParameters.contains("name")
        }
        if let start = contentInfo.parameters["start"] {
            part.relatedStartContentID = normalizeContentID(start)
        }

        if part.contentType.hasPrefix("multipart/"),
           part.disposition != "attachment",
           let boundary = contentInfo.parameters["boundary"],
           !boundary.isEmpty,
           depth < maxMultipartDepth {
            part.body = bodyData
            let childFallback = part.contentType == "multipart/digest"
                ? "message/rfc822"
                : "text/plain"
            part.children = splitMultipart(bodyData, boundary: boundary).map {
                parseEntity($0, fallbackType: childFallback, depth: depth + 1)
            }
        } else {
            part.body = bodyData
        }
        return part
    }

    private static func assignDocumentOrder(
        _ part: inout MIMEPart,
        nextOrder: inout Int
    ) {
        part.order = nextOrder
        nextOrder += 1
        for index in part.children.indices {
            assignDocumentOrder(&part.children[index], nextOrder: &nextOrder)
        }
    }

    private static func selectBody(_ part: MIMEPart) -> BodySelection {
        guard !part.children.isEmpty else {
            return selectLeaf(part)
        }

        switch part.contentType {
        case "multipart/alternative":
            return selectAlternative(part)
        case "multipart/related":
            return selectRelated(part)
        default:
            return selectGeneric(part)
        }
    }

    private static func selectLeaf(_ part: MIMEPart) -> BodySelection {
        guard !part.isExplicitAttachment,
              !part.contentType.hasPrefix("multipart/") else {
            return BodySelection()
        }

        if part.contentType == "text/html" {
            if let text = decodedText(part), !isBlank(text) {
                return BodySelection(html: text)
            }
            return BodySelection()
        }
        if part.contentType == "text/plain" {
            if let text = decodedText(part), !isBlank(text) {
                return BodySelection(plain: text)
            }
            return BodySelection()
        }
        if let image = inlineImageCandidate(part) {
            return BodySelection(inlineImages: [image])
        }
        return BodySelection()
    }

    private static func selectAlternative(_ part: MIMEPart) -> BodySelection {
        let selections = part.children.map(selectBody)
        guard let primaryIndex = selections.indices.last(where: {
            selections[$0].hasContent
        }) else {
            return BodySelection()
        }

        var primary = selections[primaryIndex]
        if primary.html != nil,
           let firstPlain = selections.first(where: { $0.plain != nil })?.plain {
            primary.plain = firstPlain
        }

        var ignored = primary.ignoredLeafOrders
        for index in selections.indices where index != primaryIndex {
            ignored.formUnion(selections[index].ignoredLeafOrders)
            ignored.formUnion(leafOrders(in: part.children[index]))
        }
        primary.ignoredLeafOrders = ignored
        return primary
    }

    private static func selectRelated(_ part: MIMEPart) -> BodySelection {
        let selections = part.children.map(selectBody)
        var rootIndex: Int?
        if let start = part.relatedStartContentID {
            rootIndex = part.children.firstIndex {
                $0.contentID.map(normalizeContentID) == start
            }
        }
        if rootIndex == nil {
            rootIndex = part.children.isEmpty ? nil : 0
        }
        guard let rootIndex else {
            return BodySelection()
        }

        var selection = selections[rootIndex]
        var images = selection.inlineImages
        for index in part.children.indices where index != rootIndex {
            images.append(contentsOf: resourceImages(in: part.children[index]))
        }
        selection.inlineImages = deduplicated(images)
        return selection
    }

    private static func selectGeneric(_ part: MIMEPart) -> BodySelection {
        let selections = part.children.map(selectBody)
        let htmlIndex = selections.firstIndex(where: { $0.html != nil })
        let plainIndex = selections.firstIndex(where: { $0.plain != nil })

        var images: [InlineImageCandidate] = []
        var selectedChildren: Set<Int> = []
        if let htmlIndex {
            selectedChildren.insert(htmlIndex)
            images.append(contentsOf: selections[htmlIndex].inlineImages)
        }
        if let plainIndex {
            selectedChildren.insert(plainIndex)
            images.append(contentsOf: selections[plainIndex].inlineImages)
        }
        for index in selections.indices
        where !selectedChildren.contains(index) && !selections[index].hasContent {
            images.append(contentsOf: selections[index].inlineImages)
        }

        let ignored = selections.reduce(into: Set<Int>()) { result, selection in
            result.formUnion(selection.ignoredLeafOrders)
        }

        return BodySelection(
            html: htmlIndex.flatMap { selections[$0].html },
            plain: plainIndex.flatMap { selections[$0].plain },
            inlineImages: deduplicated(images),
            ignoredLeafOrders: ignored
        )
    }

    private static func resourceImages(in part: MIMEPart) -> [InlineImageCandidate] {
        guard !part.children.isEmpty else {
            return inlineImageCandidate(part).map { [$0] } ?? []
        }
        if part.contentType == "multipart/alternative" {
            return selectBody(part).inlineImages
        }
        return part.children.flatMap(resourceImages)
    }

    private static func inlineImageCandidate(_ part: MIMEPart) -> InlineImageCandidate? {
        guard part.contentType.hasPrefix("image/"),
              part.disposition != "attachment",
              let contentID = part.contentID,
              let data = decodedBody(part),
              !data.isEmpty else {
            return nil
        }
        return InlineImageCandidate(
            order: part.order,
            contentID: normalizeContentID(contentID),
            contentType: part.contentType,
            data: data
        )
    }

    private static func deduplicated(
        _ candidates: [InlineImageCandidate]
    ) -> [InlineImageCandidate] {
        var seen: Set<Int> = []
        return candidates.filter { seen.insert($0.order).inserted }
    }

    private static func leafOrders(in part: MIMEPart) -> Set<Int> {
        guard !part.children.isEmpty else { return [part.order] }
        return part.children.reduce(into: Set<Int>()) { result, child in
            result.formUnion(leafOrders(in: child))
        }
    }

    private static func decodedContent(_ part: MIMEPart) -> DecodedBody {
        switch part.transferEncoding {
        case "", "7bit", "8bit", "binary":
            return .data(part.body)
        case "base64":
            guard let decoded = HeaderDecoder.decodeBase64(part.body) else {
                return .unavailable(reason: "Base64 内容无效", contentType: nil)
            }
            return .data(decoded)
        case "quoted-printable":
            return .data(HeaderDecoder.decodeQuotedPrintable(part.body))
        default:
            return .unavailable(
                reason: "不支持的内容传输编码：\(part.transferEncoding)",
                contentType: "application/octet-stream"
            )
        }
    }

    private static func decodedBody(_ part: MIMEPart) -> Data? {
        guard case .data(let data) = decodedContent(part) else {
            return nil
        }
        return data
    }

    private static func decodedText(_ part: MIMEPart) -> String? {
        guard let data = decodedBody(part) else { return nil }
        return HeaderDecoder.string(from: data, charset: part.charset)
    }

    private static func makeAttachments(
        root: MIMEPart,
        selection: BodySelection,
        usedInlineImages: Set<Int>
    ) -> [MailAttachment] {
        var attachments: [MailAttachment] = []
        for part in leaves(in: root) {
            if selection.ignoredLeafOrders.contains(part.order),
               !part.isExplicitAttachment {
                continue
            }

            if part.disposition != "attachment",
               part.contentType.hasPrefix("image/"),
               part.contentID != nil {
                if usedInlineImages.contains(part.order) {
                    continue
                }
                attachments.append(makeAttachment(part, index: attachments.count + 1))
                continue
            }

            if part.isAttachmentCandidate {
                attachments.append(makeAttachment(part, index: attachments.count + 1))
            }
        }
        return attachments
    }

    private static func makeAttachment(_ part: MIMEPart, index: Int) -> MailAttachment {
        let decoded = decodedContent(part)
        let contentType = decoded.contentTypeOverride ?? part.contentType
        let fallback = attachmentFallback(index: index, contentType: contentType)
        let rawName = part.filename?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let decodedName = rawName.isEmpty
            ? ""
            : part.filenameIsExtended ? rawName : HeaderDecoder.decode(rawName)
        return MailAttachment(
            id: "attachment-\(index)",
            filename: AttachmentPolicy.sanitizedFilename(decodedName, fallback: fallback),
            contentType: contentType,
            data: {
                guard case .data(let data) = decoded else { return Data() }
                return data
            }(),
            availability: decoded.availability
        )
    }

    private static func attachmentFallback(index: Int, contentType: String) -> String {
        let fileExtension: String
        switch contentType {
        case "application/pdf":
            fileExtension = "pdf"
        case "message/rfc822":
            fileExtension = "eml"
        case "image/jpeg":
            fileExtension = "jpg"
        case "image/png":
            fileExtension = "png"
        case "image/gif":
            fileExtension = "gif"
        case "text/plain":
            fileExtension = "txt"
        case "text/html":
            fileExtension = "html"
        case "application/zip":
            fileExtension = "zip"
        default:
            fileExtension = ""
        }
        return fileExtension.isEmpty
            ? "附件-\(index)"
            : "附件-\(index).\(fileExtension)"
    }

    private static func leaves(in part: MIMEPart) -> [MIMEPart] {
        guard !part.children.isEmpty else { return [part] }
        return part.children.flatMap(leaves)
    }

    fileprivate static func isBlank(_ value: String) -> Bool {
        value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func normalizePlainText(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizeContentType(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func splitHeaderBody(_ data: Data) -> (Data, Data) {
        if data.starts(with: Data([13, 10])) {
            return (Data(), Data(data.dropFirst(2)))
        }
        if data.starts(with: Data([10])) {
            return (Data(), Data(data.dropFirst()))
        }
        if let range = data.range(of: Data([13, 10, 13, 10])) {
            return (data[..<range.lowerBound], data[range.upperBound...])
        }
        if let range = data.range(of: Data([10, 10])) {
            return (data[..<range.lowerBound], data[range.upperBound...])
        }
        return (data, Data())
    }

    private static func parseContentType(_ raw: String) -> ParsedContentType {
        let segments = splitSemicolons(raw)
        guard let first = segments.first else {
            return ParsedContentType(
                value: "",
                parameters: [:],
                extendedParameters: []
            )
        }
        var parameters: [String: String] = [:]
        var duplicateParameters: Set<String> = []
        for segment in segments.dropFirst() {
            guard let equals = segment.firstIndex(of: "=") else { continue }
            let key = segment[..<equals].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            var value = segment[segment.index(after: equals)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
                value.removeFirst()
                value.removeLast()
                value = value.replacingOccurrences(of: "\\\"", with: "\"")
                    .replacingOccurrences(of: "\\\\", with: "\\")
            }
            if !key.isEmpty {
                if parameters[key] != nil {
                    duplicateParameters.insert(key)
                }
                parameters[key] = value
            }
        }
        let resolved = resolvingExtendedParameters(
            parameters,
            duplicateParameters: duplicateParameters
        )
        return ParsedContentType(
            value: first.trimmingCharacters(in: .whitespacesAndNewlines),
            parameters: resolved.parameters,
            extendedParameters: resolved.extended
        )
    }

    private struct ExtendedParameterSegment {
        let index: Int
        let isEncoded: Bool
        let value: String
    }

    private static func resolvingExtendedParameters(
        _ parameters: [String: String],
        duplicateParameters: Set<String>
    ) -> (parameters: [String: String], extended: Set<String>) {
        var resolved = parameters
        var extended: Set<String> = []
        let extendedBaseNames = Set(parameters.keys.compactMap { key -> String? in
            guard let separator = key.firstIndex(of: "*") else { return nil }
            let base = String(key[..<separator])
            return base.isEmpty ? nil : base
        })

        for base in extendedBaseNames {
            guard !duplicateParameters.contains(where: {
                $0.hasPrefix("\(base)*")
            }) else {
                continue
            }
            guard let value = extendedParameterValue(named: base, in: parameters) else {
                continue
            }
            resolved[base] = value
            extended.insert(base)
        }
        return (resolved, extended)
    }

    private static func extendedParameterValue(
        named name: String,
        in parameters: [String: String]
    ) -> String? {
        let singleKey = "\(name)*"
        if let single = parameters[singleKey] {
            guard !parameters.keys.contains(where: {
                $0 != singleKey && $0.hasPrefix(singleKey)
            }) else {
                return nil
            }
            return decodeExtendedParameterSegments([
                ExtendedParameterSegment(index: 0, isEncoded: true, value: single)
            ])
        }

        let prefix = singleKey
        var segmentsByIndex: [Int: ExtendedParameterSegment] = [:]
        for (key, value) in parameters {
            guard key.hasPrefix(prefix) else { continue }
            var suffix = key.dropFirst(prefix.count)
            var isEncoded = false
            if suffix.hasSuffix("*") {
                isEncoded = true
                suffix = suffix.dropLast()
            }
            guard !suffix.isEmpty,
                  suffix.allSatisfy({ $0 >= "0" && $0 <= "9" }),
                  let index = Int(suffix) else {
                return nil
            }
            guard segmentsByIndex[index] == nil else { return nil }
            segmentsByIndex[index] = ExtendedParameterSegment(
                index: index,
                isEncoded: isEncoded,
                value: value
            )
        }
        guard let maximumIndex = segmentsByIndex.keys.max(),
              maximumIndex >= 0,
              maximumIndex <= maxExtendedParameterSegments,
              segmentsByIndex.count == maximumIndex + 1,
              segmentsByIndex[0] != nil else {
            return nil
        }
        let segments = (0...maximumIndex).compactMap { segmentsByIndex[$0] }
        guard segments.count == maximumIndex + 1 else { return nil }
        return decodeExtendedParameterSegments(segments)
    }

    private static func decodeExtendedParameterSegments(
        _ segments: [ExtendedParameterSegment]
    ) -> String? {
        guard !segments.isEmpty else { return nil }

        var charset: String?
        var bytes = Data()
        for (position, segment) in segments.enumerated() {
            var value = segment.value
            if position == 0, segment.isEncoded {
                let parts = value.split(
                    separator: "'",
                    maxSplits: 2,
                    omittingEmptySubsequences: false
                )
                guard parts.count == 3, !parts[0].isEmpty else { return nil }
                charset = String(parts[0])
                value = String(parts[2])
            }
            if segment.isEncoded {
                guard let decoded = percentDecodedData(value) else {
                    return nil
                }
                bytes.append(decoded)
            } else {
                bytes.append(contentsOf: value.utf8)
            }
        }

        if charset == nil, !segments[0].isEncoded {
            return String(decoding: bytes, as: UTF8.self)
        }
        return decodeExtendedText(bytes, charset: charset)
    }

    private static func percentDecodedData(_ value: String) -> Data? {
        let bytes = Array(value.utf8)
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var index = 0
        while index < bytes.count {
            if bytes[index] != 37 {
                output.append(bytes[index])
                index += 1
                continue
            }
            if index + 2 >= bytes.count {
                return nil
            }
            guard let high = hexValue(bytes[index + 1]),
                  let low = hexValue(bytes[index + 2]) else {
                return nil
            }
            output.append(high << 4 | low)
            index += 3
        }
        return Data(output)
    }

    private static func decodeExtendedText(
        _ data: Data,
        charset: String?
    ) -> String? {
        let normalized = charset?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            .lowercased()
        if normalized == nil || normalized == "utf-8" || normalized == "utf8" {
            return String(data: data, encoding: .utf8)
        }
        guard let normalized, !normalized.isEmpty else {
            return nil
        }
        let cfEncoding = CFStringConvertIANACharSetNameToEncoding(normalized as CFString)
        guard cfEncoding != kCFStringEncodingInvalidId else {
            return nil
        }
        let encoding = String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(cfEncoding)
        )
        return String(data: data, encoding: encoding)
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 48...57:
            return byte - 48
        case 65...70:
            return byte - 55
        case 97...102:
            return byte - 87
        default:
            return nil
        }
    }

    private static func splitSemicolons(_ value: String) -> [String] {
        var segments: [String] = []
        var current = ""
        var inQuotes = false
        var escaped = false
        for character in value {
            if escaped {
                current.append(character)
                escaped = false
                continue
            }
            if character == "\\" {
                current.append(character)
                escaped = true
                continue
            }
            if character == "\"" {
                inQuotes.toggle()
                current.append(character)
                continue
            }
            if character == ";", !inQuotes {
                segments.append(current)
                current = ""
                continue
            }
            current.append(character)
        }
        segments.append(current)
        return segments.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private static func splitMultipart(_ body: Data, boundary: String) -> [Data] {
        let bytes = Array(body)
        let delimiter = Array("--\(boundary)".utf8)
        var positions: [(start: Int, end: Int, finale: Bool)] = []
        var index = 0

        while index + delimiter.count <= bytes.count {
            let atLineStart = index == 0 || bytes[index - 1] == 10
            guard atLineStart, Array(bytes[index..<(index + delimiter.count)]) == delimiter else {
                index += 1
                continue
            }

            var cursor = index + delimiter.count
            var finale = false
            if cursor + 1 < bytes.count, bytes[cursor] == 45, bytes[cursor + 1] == 45 {
                finale = true
                cursor += 2
            }
            while cursor < bytes.count, bytes[cursor] == 32 || bytes[cursor] == 9 {
                cursor += 1
            }
            guard cursor == bytes.count || bytes[cursor] == 13 || bytes[cursor] == 10 else {
                index += 1
                continue
            }
            if cursor < bytes.count, bytes[cursor] == 13 { cursor += 1 }
            if cursor < bytes.count, bytes[cursor] == 10 { cursor += 1 }
            positions.append((index, cursor, finale))
            if finale {
                break
            }
            index = cursor
        }

        guard !positions.isEmpty else { return [] }
        var parts: [Data] = []
        for (positionIndex, position) in positions.enumerated() where !position.finale {
            let hasFollowingBoundary = positionIndex + 1 < positions.count
            let nextStart = hasFollowingBoundary
                ? positions[positionIndex + 1].start
                : bytes.count
            guard position.end <= nextStart else { continue }
            var part = Array(bytes[position.end..<nextStart])
            if hasFollowingBoundary {
                if part.count >= 2, part[part.count - 2] == 13, part[part.count - 1] == 10 {
                    part.removeLast(2)
                } else if part.last == 10 {
                    part.removeLast()
                }
            }
            parts.append(Data(part))
        }
        return parts
    }

    private static func normalizeContentID(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t\r\n"))
        return trimmed.removingPercentEncoding ?? trimmed
    }

    private static func replaceCIDImages(
        in html: String,
        candidates: [InlineImageCandidate]
    ) -> (html: String, usedOrders: Set<Int>) {
        var images: [String: (uri: String, order: Int)] = [:]
        for candidate in candidates {
            guard !candidate.data.isEmpty, images[candidate.contentID] == nil else {
                continue
            }
            let uri = "data:\(candidate.contentType);base64,"
                + candidate.data.base64EncodedString()
            images[candidate.contentID] = (uri, candidate.order)
        }
        guard !images.isEmpty, html.localizedCaseInsensitiveContains("cid:") else {
            return (html, [])
        }

        var output = html
        var usedOrders: Set<Int> = []
        let attributes = resourceAttributeRanges(in: html)
        guard !attributes.isEmpty else { return (html, []) }

        for attribute in attributes.reversed() {
            let value = String(html[attribute.range])
            let replacement: String
            switch attribute.name {
            case "srcset":
                replacement = replaceCIDsInSourceSet(
                    value,
                    images: images,
                    usedOrders: &usedOrders
                )
            default:
                replacement = replaceCIDResourceValue(
                    value,
                    images: images,
                    usedOrders: &usedOrders
                )
            }
            guard replacement != value,
                  attribute.range.upperBound <= output.endIndex else {
                continue
            }
            output.replaceSubrange(attribute.range, with: replacement)
        }
        return (output, usedOrders)
    }

    private struct ResourceAttributeRange {
        let name: String
        let range: Range<String.Index>
    }

    private static func resourceAttributeRanges(
        in html: String
    ) -> [ResourceAttributeRange] {
        let resourceNames: Set<String> = ["src", "srcset", "poster", "background"]
        var ranges: [ResourceAttributeRange] = []
        var index = html.startIndex

        while index < html.endIndex {
            guard let tagStart = html[index...].firstIndex(of: "<") else {
                break
            }
            if html[tagStart...].hasPrefix("<!--") {
                guard let commentEnd = html.range(
                    of: "-->",
                    range: html.index(tagStart, offsetBy: 4)..<html.endIndex
                ) else {
                    break
                }
                index = commentEnd.upperBound
                continue
            }

            var cursor = html.index(after: tagStart)
            guard cursor < html.endIndex, html[cursor] != "!" else {
                index = cursor
                continue
            }
            if html[cursor] == "/" {
                index = html.index(after: cursor)
                continue
            }
            while cursor < html.endIndex, html[cursor].isWhitespace {
                cursor = html.index(after: cursor)
            }
            guard cursor < html.endIndex else {
                index = cursor
                continue
            }

            while cursor < html.endIndex, !html[cursor].isWhitespace,
                  html[cursor] != "/", html[cursor] != ">" {
                cursor = html.index(after: cursor)
            }

            while cursor < html.endIndex {
                while cursor < html.endIndex,
                      html[cursor].isWhitespace || html[cursor] == "/" {
                    cursor = html.index(after: cursor)
                }
                guard cursor < html.endIndex, html[cursor] != ">" else {
                    if cursor < html.endIndex {
                        cursor = html.index(after: cursor)
                    }
                    break
                }

                let nameStart = cursor
                while cursor < html.endIndex,
                      !html[cursor].isWhitespace,
                      html[cursor] != "=",
                      html[cursor] != "/",
                      html[cursor] != ">" {
                    cursor = html.index(after: cursor)
                }
                let name = String(html[nameStart..<cursor]).lowercased()
                while cursor < html.endIndex, html[cursor].isWhitespace {
                    cursor = html.index(after: cursor)
                }
                guard cursor < html.endIndex, html[cursor] == "=" else {
                    continue
                }
                cursor = html.index(after: cursor)
                while cursor < html.endIndex, html[cursor].isWhitespace {
                    cursor = html.index(after: cursor)
                }
                guard cursor < html.endIndex else { break }

                let valueStart: String.Index
                if html[cursor] == "\"" || html[cursor] == "'" {
                    let quote = html[cursor]
                    cursor = html.index(after: cursor)
                    valueStart = cursor
                    while cursor < html.endIndex, html[cursor] != quote {
                        cursor = html.index(after: cursor)
                    }
                    guard cursor < html.endIndex else { break }
                    if resourceNames.contains(name) {
                        ranges.append(ResourceAttributeRange(
                            name: name,
                            range: valueStart..<cursor
                        ))
                    }
                    cursor = html.index(after: cursor)
                } else {
                    valueStart = cursor
                    while cursor < html.endIndex,
                          !html[cursor].isWhitespace,
                          html[cursor] != ">" {
                        cursor = html.index(after: cursor)
                    }
                    if resourceNames.contains(name) {
                        ranges.append(ResourceAttributeRange(
                            name: name,
                            range: valueStart..<cursor
                        ))
                    }
                }
            }
            index = cursor
        }
        return ranges
    }

    private static func replaceCIDResourceValue(
        _ value: String,
        images: [String: (uri: String, order: Int)],
        usedOrders: inout Set<Int>
    ) -> String {
        let leading = String(value.prefix { $0.isWhitespace })
        let trailing = String(value.reversed().prefix { $0.isWhitespace }.reversed())
        let contentStart = value.index(
            value.startIndex,
            offsetBy: leading.count
        )
        let contentEnd = value.index(
            value.endIndex,
            offsetBy: -trailing.count
        )
        guard contentStart <= contentEnd else { return value }
        let token = String(value[contentStart..<contentEnd])
        guard token.lowercased().hasPrefix("cid:") else { return value }
        let id = normalizeContentID(String(token.dropFirst(4)))
        guard let image = images[id] else { return value }
        usedOrders.insert(image.order)
        return leading + image.uri + trailing
    }

    private static func replaceCIDsInSourceSet(
        _ raw: String,
        images: [String: (uri: String, order: Int)],
        usedOrders: inout Set<Int>
    ) -> String {
        var ranges: [(Range<String.Index>, String)] = []
        var index = raw.startIndex
        var expectingURL = true

        while index < raw.endIndex {
            while index < raw.endIndex, raw[index].isWhitespace {
                index = raw.index(after: index)
            }
            guard index < raw.endIndex else { break }
            if raw[index] == "," {
                index = raw.index(after: index)
                expectingURL = true
                continue
            }
            guard expectingURL else {
                while index < raw.endIndex, raw[index] != "," {
                    index = raw.index(after: index)
                }
                if index < raw.endIndex {
                    index = raw.index(after: index)
                }
                expectingURL = true
                continue
            }

            let tokenStart = index
            let remainder = raw[tokenStart...]
            let isDataURL = remainder.lowercased().hasPrefix("data:")
            if isDataURL {
                while index < raw.endIndex, !raw[index].isWhitespace {
                    index = raw.index(after: index)
                }
            } else {
                while index < raw.endIndex,
                      !raw[index].isWhitespace,
                      raw[index] != "," {
                    index = raw.index(after: index)
                }
            }
            var tokenEnd = index
            var hasTrailingComma = false
            if tokenEnd > tokenStart {
                let last = raw.index(before: tokenEnd)
                if raw[last] == "," {
                    tokenEnd = last
                    hasTrailingComma = true
                }
            }
            let token = String(raw[tokenStart..<tokenEnd])
            if token.lowercased().hasPrefix("cid:") {
                let id = normalizeContentID(String(token.dropFirst(4)))
                if let image = images[id] {
                    ranges.append((tokenStart..<tokenEnd, image.uri))
                    usedOrders.insert(image.order)
                }
            }
            if hasTrailingComma {
                index = raw.index(after: tokenEnd)
                expectingURL = true
            } else {
                expectingURL = false
            }
        }

        guard !ranges.isEmpty else { return raw }
        var output = raw
        for (range, replacement) in ranges.reversed() {
            output.replaceSubrange(range, with: replacement)
        }
        return output
    }

    private static func containsRemoteImages(_ html: String) -> Bool {
        let html = html.replacingOccurrences(
            of: #"<!--[\s\S]*?(?:-->|$)"#,
            with: "",
            options: [.regularExpression]
        )
        guard let regex = try? NSRegularExpression(
            pattern: #"<\s*(/?)\s*(img|source|picture)(?=[\s/>])(?:[^>"']|"[^"]*"|'[^']*')*>"#,
            options: [.caseInsensitive]
        ) else { return false }

        let nsHTML = html as NSString
        var pictureDepth = 0
        for match in regex.matches(in: html, range: NSRange(location: 0, length: nsHTML.length)) {
            let tag = nsHTML.substring(with: match.range)
            let name = nsHTML.substring(with: match.range(at: 2)).lowercased()
            switch name {
            case "picture":
                if nsHTML.substring(with: match.range(at: 1)) == "/" {
                    pictureDepth = max(0, pictureDepth - 1)
                } else {
                    pictureDepth += 1
                }
            case "img":
                if tagContainsRemoteImageSource(tag) {
                    return true
                }
            case "source":
                if pictureDepth > 0, tagContainsRemoteImageSource(tag) {
                    return true
                }
            default:
                break
            }
        }
        return false
    }

    private static func tagContainsRemoteImageSource(_ tag: String) -> Bool {
        if let src = attributeValue("src", in: tag), isRemoteResourceURL(src) {
            return true
        }
        if let srcset = attributeValue("srcset", in: tag), sourceSetContainsRemoteURL(srcset) {
            return true
        }
        return false
    }

    private static func attributeValue(_ name: String, in tag: String) -> String? {
        var index = tag.startIndex
        guard index < tag.endIndex, tag[index] == "<" else { return nil }
        index = tag.index(after: index)

        while index < tag.endIndex, tag[index].isWhitespace || tag[index] == "/" {
            index = tag.index(after: index)
        }
        while index < tag.endIndex, !tag[index].isWhitespace, tag[index] != "/", tag[index] != ">" {
            index = tag.index(after: index)
        }

        while index < tag.endIndex {
            while index < tag.endIndex, tag[index].isWhitespace || tag[index] == "/" {
                index = tag.index(after: index)
            }
            guard index < tag.endIndex, tag[index] != ">" else { return nil }

            let nameStart = index
            while index < tag.endIndex,
                  !tag[index].isWhitespace,
                  tag[index] != "=",
                  tag[index] != "/",
                  tag[index] != ">" {
                index = tag.index(after: index)
            }
            let attributeName = tag[nameStart..<index].lowercased()

            while index < tag.endIndex, tag[index].isWhitespace {
                index = tag.index(after: index)
            }
            guard index < tag.endIndex, tag[index] == "=" else { continue }
            index = tag.index(after: index)
            while index < tag.endIndex, tag[index].isWhitespace {
                index = tag.index(after: index)
            }
            guard index < tag.endIndex else { return nil }

            let valueStart: String.Index
            if tag[index] == "\"" || tag[index] == "'" {
                let quote = tag[index]
                index = tag.index(after: index)
                valueStart = index
                while index < tag.endIndex, tag[index] != quote {
                    index = tag.index(after: index)
                }
                guard index < tag.endIndex else { return nil }
                let value = String(tag[valueStart..<index])
                index = tag.index(after: index)
                if attributeName == name {
                    return value
                }
            } else {
                valueStart = index
                while index < tag.endIndex, !tag[index].isWhitespace, tag[index] != ">" {
                    index = tag.index(after: index)
                }
                if attributeName == name {
                    return String(tag[valueStart..<index])
                }
            }
        }
        return nil
    }

    private static func isRemoteResourceURL(_ raw: String) -> Bool {
        let url = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return url.hasPrefix("http://") || url.hasPrefix("https://") || url.hasPrefix("//")
    }

    private static func sourceSetContainsRemoteURL(_ raw: String) -> Bool {
        var index = raw.startIndex
        while index < raw.endIndex {
            while index < raw.endIndex, raw[index] == "," || raw[index].isWhitespace {
                index = raw.index(after: index)
            }
            guard index < raw.endIndex else { return false }

            let start = index
            while index < raw.endIndex, !raw[index].isWhitespace {
                index = raw.index(after: index)
            }
            var url = raw[start..<index]
            let commaSeparated = url.last == ","
            if commaSeparated {
                url = url.dropLast()
            }
            if isRemoteResourceURL(String(url)) {
                return true
            }
            if commaSeparated {
                continue
            }
            while index < raw.endIndex, raw[index] != "," {
                index = raw.index(after: index)
            }
            if index < raw.endIndex {
                index = raw.index(after: index)
            }
        }
        return false
    }
}

private extension MIMEPart {
    var isExplicitAttachment: Bool {
        if disposition == "attachment" { return true }
        if contentType == "message/rfc822" { return true }
        if let disposition, disposition != "inline", filename != nil {
            return true
        }
        return false
    }

    var isAttachmentCandidate: Bool {
        if isExplicitAttachment { return true }
        if contentType == "text/html" || contentType == "text/plain" {
            return false
        }
        return true
    }
}
