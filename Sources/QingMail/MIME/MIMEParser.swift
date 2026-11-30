import Foundation

struct MIMEPart {
    var headers: [String: String] = [:]
    var contentType = "text/plain"
    var charset: String?
    var transferEncoding = "7bit"
    var disposition: String?
    var contentID: String?
    var filename: String?
    var body = Data()
    var children: [MIMEPart] = []
}

enum MIMEParser {
    static let maxMultipartDepth = 32

    static func parseMessage(_ data: Data) -> ParsedMessageBody {
        let root = parseEntity(data)
        var html: String?
        var plain: String?
        var attachments: [MailAttachment] = []
        var inlineImages: [String: String] = [:]

        walk(root) { part in
            if part.children.isEmpty {
                if part.contentType.hasPrefix("image/"),
                   part.disposition != "attachment",
                   let contentID = part.contentID {
                    let data = decodedBody(part)
                    if !data.isEmpty {
                        let uri = "data:\(part.contentType);base64,\(data.base64EncodedString())"
                        inlineImages[normalizeContentID(contentID)] = uri
                    }
                } else if part.isAttachment {
                    let index = attachments.count + 1
                    attachments.append(
                        MailAttachment(
                            id: "attachment-\(index)",
                            filename: sanitizedFilename(
                                part.filename,
                                fallback: "附件-\(index)"
                            ),
                            contentType: part.contentType,
                            data: decodedBody(part)
                        )
                    )
                } else if part.contentType == "text/html", html == nil {
                    html = decodedText(part)
                } else if part.contentType == "text/plain", plain == nil {
                    plain = decodedText(part)
                }
            }
        }

        let htmlWithInlineImages = html.map { replaceCIDImages(in: $0, images: inlineImages) }
        let remoteImages = htmlWithInlineImages.map(containsRemoteImages) ?? false
        return ParsedMessageBody(
            html: htmlWithInlineImages,
            plain: plain.map(normalizePlainText),
            attachments: attachments,
            hasRemoteImages: remoteImages
        )
    }

    private static func sanitizedFilename(_ raw: String?, fallback: String) -> String {
        let decoded = raw.map(HeaderDecoder.decode) ?? ""
        let lastComponent = decoded
            .split(whereSeparator: { $0 == "/" || $0 == "\\" })
            .last
            .map(String.init) ?? ""
        let cleaned = lastComponent
            .components(separatedBy: .controlCharacters)
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? fallback : cleaned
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
        part.filename = dispositionInfo.parameters["filename"]
            ?? contentInfo.parameters["name"]

        if part.contentType.hasPrefix("multipart/"),
           let boundary = contentInfo.parameters["boundary"],
           !boundary.isEmpty,
           depth < maxMultipartDepth {
            part.body = bodyData
            part.children = splitMultipart(bodyData, boundary: boundary).map {
                parseEntity($0, fallbackType: "text/plain", depth: depth + 1)
            }
        } else {
            part.body = bodyData
        }
        return part
    }

    private static func walk(_ part: MIMEPart, visit: (MIMEPart) -> Void) {
        visit(part)
        for child in part.children {
            walk(child, visit: visit)
        }
    }

    private static func decodedBody(_ part: MIMEPart) -> Data {
        switch part.transferEncoding {
        case "base64":
            return HeaderDecoder.decodeBase64(part.body) ?? part.body
        case "quoted-printable":
            return HeaderDecoder.decodeQuotedPrintable(part.body)
        default:
            return part.body
        }
    }

    private static func decodedText(_ part: MIMEPart) -> String {
        HeaderDecoder.string(from: decodedBody(part), charset: part.charset)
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
        if let range = data.range(of: Data([13, 10, 13, 10])) {
            return (data[..<range.lowerBound], data[range.upperBound...])
        }
        if let range = data.range(of: Data([10, 10])) {
            return (data[..<range.lowerBound], data[range.upperBound...])
        }
        return (data, Data())
    }

    private static func parseContentType(_ raw: String) -> (value: String, parameters: [String: String]) {
        let segments = splitSemicolons(raw)
        guard let first = segments.first else { return ("", [:]) }
        var parameters: [String: String] = [:]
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
                parameters[key] = value
            }
        }
        return (first.trimmingCharacters(in: .whitespacesAndNewlines), parameters)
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
            index = cursor
        }

        guard !positions.isEmpty else { return [] }
        var parts: [Data] = []
        for (positionIndex, position) in positions.enumerated() where !position.finale {
            guard positionIndex + 1 < positions.count else { break }
            let nextStart = positions[positionIndex + 1].start
            guard position.end <= nextStart else { continue }
            var part = Array(bytes[position.end..<nextStart])
            while let last = part.last, last == 10 || last == 13 {
                part.removeLast()
            }
            if !part.isEmpty {
                parts.append(Data(part))
            }
        }
        return parts
    }

    private static func normalizeContentID(_ value: String) -> String {
        value.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t\r\n"))
            .removingPercentEncoding ?? value
    }

    private static func replaceCIDImages(in html: String, images: [String: String]) -> String {
        guard !images.isEmpty, html.localizedCaseInsensitiveContains("cid:") else { return html }
        guard let regex = try? NSRegularExpression(pattern: #"cid:([^"'\s<>)]+)"#, options: [.caseInsensitive]) else {
            return html
        }
        let nsHTML = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: nsHTML.length))
        guard !matches.isEmpty else { return html }

        var output = html
        for match in matches.reversed() {
            guard match.numberOfRanges > 1 else { continue }
            let rawID = nsHTML.substring(with: match.range(at: 1))
            let id = rawID.removingPercentEncoding ?? rawID
            guard let dataURI = images[id] ?? images[normalizeContentID(rawID)],
                  let range = Range(match.range, in: output) else {
                continue
            }
            output.replaceSubrange(range, with: dataURI)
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
    var isAttachment: Bool {
        if disposition == "attachment" { return true }
        if contentType == "text/html" || contentType == "text/plain" {
            return filename != nil
        }
        return !contentType.hasPrefix("multipart/")
    }
}
