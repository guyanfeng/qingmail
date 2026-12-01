import Foundation

enum HeaderDecoder {
    static func fields(from data: Data) -> [String: String] {
        let text = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1)
            ?? ""
        let rawLines = text.replacingOccurrences(of: "\r\n", with: "\n").split(
            separator: "\n",
            omittingEmptySubsequences: false
        )

        var unfolded: [String] = []
        for rawLine in rawLines {
            let line = String(rawLine)
            if line.hasPrefix(" ") || line.hasPrefix("\t") {
                guard !unfolded.isEmpty else { continue }
                unfolded[unfolded.count - 1] += " " + line.trimmingCharacters(in: .whitespaces)
            } else {
                unfolded.append(line)
            }
        }

        var result: [String: String] = [:]
        for line in unfolded {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !name.isEmpty {
                result[name] = value
            }
        }
        return result
    }

    static func decode(_ value: String) -> String {
        guard value.contains("=?") else { return value }
        let pattern = #"=\?([^?]+)\?([BbQq])\?([^?]*)\?="#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return value }
        let nsValue = value as NSString
        let matches = regex.matches(in: value, range: NSRange(location: 0, length: nsValue.length))
        guard !matches.isEmpty else { return value }

        var output = ""
        var cursor = 0
        var previousWasEncoded = false

        for match in matches {
            if match.range.location > cursor {
                let gap = nsValue.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                if !(previousWasEncoded && gap.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                    output += gap
                }
            }

            let charset = nsValue.substring(with: match.range(at: 1))
            let encoding = nsValue.substring(with: match.range(at: 2)).lowercased()
            let encodedText = nsValue.substring(with: match.range(at: 3))
            let data: Data?
            if encoding == "b" {
                data = decodeBase64(Data(encodedText.utf8))
            } else {
                let qBytes = Data(encodedText.utf8).map { $0 == 95 ? 32 : $0 }
                data = decodeQuotedPrintable(
                    Data(qBytes),
                    trimLineEndWhitespace: false
                )
            }
            if let data {
                output += string(from: data, charset: charset)
            }
            cursor = match.range.location + match.range.length
            previousWasEncoded = true
        }

        if cursor < nsValue.length {
            output += nsValue.substring(from: cursor)
        }
        return output
    }

    static func parseAddressList(_ value: String) -> [MailAddress] {
        splitAddressTokens(value).flatMap { token in
            let decoded = decode(token)
            if decoded != token,
               !token.contains("<"),
               decoded.contains("@"),
               decoded.contains(",") {
                return parseAddressList(decoded)
            }
            return parseAddress(token).map { [$0] } ?? []
        }
    }

    static func parseSingleAddress(_ value: String) -> MailAddress? {
        parseAddressList(value).first
    }

    static func normalizingStoredAddresses(_ addresses: [MailAddress]) -> [MailAddress] {
        addresses.flatMap { stored in
            let decodedAddress = decode(stored.address)
            let decodedName = stored.name.map(decode)
            if decodedAddress.contains("@") {
                var parsed = parseAddressList(decodedAddress)
                if parsed.count == 1,
                   let decodedName,
                   !decodedName.isEmpty,
                   decodedName != decodedAddress {
                    parsed[0].name = decodedName
                }
                return parsed
            }
            guard let name = decodedName ?? (
                decodedAddress.isEmpty ? nil : decodedAddress
            ) else {
                return []
            }
            return [MailAddress(name: name, address: decodedAddress)]
        }
    }

    static func parseDate(_ value: String) -> Date? {
        let formats = [
            "EEE, d MMM yyyy HH:mm:ss Z",
            "d MMM yyyy HH:mm:ss Z",
            "EEE, d MMM yyyy HH:mm Z",
            "d MMM yyyy HH:mm Z",
            "EEE, d MMM yyyy HH:mm:ss zzz",
            "d MMM yyyy HH:mm:ss zzz"
        ]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in formats {
            formatter.dateFormat = format
            if let date = formatter.date(from: value) {
                return date
            }
        }
        return nil
    }

    static func parseIMAPInternalDate(_ value: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "dd-MMM-yyyy HH:mm:ss Z"
        return formatter.date(from: value)
    }

    static func string(from data: Data, charset: String?) -> String {
        let normalized = charset?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            .lowercased()
        if let normalized, !normalized.isEmpty, normalized != "utf-8", normalized != "utf8" {
            let cfEncoding = CFStringConvertIANACharSetNameToEncoding(normalized as CFString)
            if cfEncoding != kCFStringEncodingInvalidId {
                let nsEncoding = CFStringConvertEncodingToNSStringEncoding(cfEncoding)
                if let text = String(data: data, encoding: String.Encoding(rawValue: nsEncoding)) {
                    return text
                }
            }
        }
        if let text = String(data: data, encoding: .utf8) {
            return text
        }
        if let text = String(data: data, encoding: .isoLatin1) {
            return text
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func decodeBase64(_ data: Data) -> Data? {
        let compact = data.filter { byte in
            switch byte {
            case 9, 10, 13, 32:
                return false
            default:
                return true
            }
        }
        return Data(base64Encoded: compact)
    }

    static func decodeQuotedPrintable(
        _ data: Data,
        trimLineEndWhitespace: Bool = true
    ) -> Data {
        let bytes = Array(data)
        var output = [UInt8]()
        output.reserveCapacity(bytes.count)
        var lineStart = 0

        while lineStart <= bytes.count {
            var lineEnd = lineStart
            while lineEnd < bytes.count,
                  bytes[lineEnd] != 10,
                  bytes[lineEnd] != 13 {
                lineEnd += 1
            }

            let lineBreak: [UInt8]
            let nextLineStart: Int
            if lineEnd >= bytes.count {
                lineBreak = []
                nextLineStart = bytes.count + 1
            } else if bytes[lineEnd] == 13,
                      lineEnd + 1 < bytes.count,
                      bytes[lineEnd + 1] == 10 {
                lineBreak = [13, 10]
                nextLineStart = lineEnd + 2
            } else {
                lineBreak = [bytes[lineEnd]]
                nextLineStart = lineEnd + 1
            }

            var content = Array(bytes[lineStart..<lineEnd])
            var lastNonWhitespace = content.count - 1
            while lastNonWhitespace >= 0,
                  content[lastNonWhitespace] == 32 || content[lastNonWhitespace] == 9 {
                lastNonWhitespace -= 1
            }
            let isSoftBreak = lastNonWhitespace >= 0
                && content[lastNonWhitespace] == 61
            if isSoftBreak {
                content.removeSubrange(lastNonWhitespace..<content.count)
            } else if trimLineEndWhitespace {
                while content.last == 32 || content.last == 9 {
                    content.removeLast()
                }
            }
            output.append(contentsOf: decodeQuotedPrintableLine(content))
            if !isSoftBreak {
                output.append(contentsOf: lineBreak)
            }
            lineStart = nextLineStart
        }
        return Data(output)
    }

    private static func decodeQuotedPrintableLine(_ bytes: [UInt8]) -> [UInt8] {
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var index = 0
        while index < bytes.count {
            if bytes[index] == 61,
               index + 2 < bytes.count,
               let high = hexValue(bytes[index + 1]),
               let low = hexValue(bytes[index + 2]) {
                output.append(high << 4 | low)
                index += 3
            } else {
                output.append(bytes[index])
                index += 1
            }
        }
        return output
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

    private static func splitAddressTokens(_ value: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inQuotes = false
        var angleDepth = 0
        var parenDepth = 0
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
            if !inQuotes {
                if character == "<" { angleDepth += 1 }
                if character == ">" { angleDepth = max(0, angleDepth - 1) }
                if character == "(" { parenDepth += 1 }
                if character == ")" { parenDepth = max(0, parenDepth - 1) }
                if character == "," && angleDepth == 0 && parenDepth == 0 {
                    if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        tokens.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                    current = ""
                    continue
                }
            }
            current.append(character)
        }
        if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            tokens.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return tokens
    }

    private static func parseAddress(_ token: String) -> MailAddress? {
        var cleaned = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }

        var parentheticalName: String?
        if let open = cleaned.lastIndex(of: "("), cleaned.hasSuffix(")") {
            let nameRange = cleaned.index(after: open)..<cleaned.index(before: cleaned.endIndex)
            parentheticalName = String(cleaned[nameRange])
            cleaned = String(cleaned[..<open]).trimmingCharacters(in: .whitespaces)
        }

        guard let left = cleaned.firstIndex(of: "<"), let right = cleaned.lastIndex(of: ">"), left < right else {
            let address = decode(
                cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t"))
            )
            if address.contains("@") {
                return MailAddress(name: parentheticalName.map(decode), address: address)
            }
            if let name = parentheticalName {
                return MailAddress(name: decode(name), address: "")
            }
            return MailAddress(name: cleaned, address: cleaned)
        }

        var name = String(cleaned[..<left]).trimmingCharacters(in: .whitespacesAndNewlines)
        if name.hasPrefix("\""), name.hasSuffix("\""), name.count >= 2 {
            name.removeFirst()
            name.removeLast()
        }
        name = name.replacingOccurrences(of: "\\\"", with: "\"")
        let address = decode(
            String(cleaned[cleaned.index(after: left)..<right])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        )
        let finalName = decode(name).isEmpty
            ? parentheticalName.map(decode)
            : decode(name)
        return MailAddress(name: finalName, address: address)
    }
}
