import Foundation

struct IMAPEvent {
    var line: String
    var literal: Data?
}

struct IMAPResponse {
    var events: [IMAPEvent]
    var taggedLine: String

    var allText: String {
        events.map(\.line).joined(separator: "\n")
    }

    var status: String {
        let parts = taggedLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return "UNKNOWN" }
        return String(parts[1]).uppercased()
    }

    var displayMessage: String {
        let parts = taggedLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        if parts.count >= 3 {
            return String(parts[2]).trimmingCharacters(in: .whitespaces)
        }
        return taggedLine
    }
}

struct IMAPFetchedHeader {
    let serverID: String
    let flags: Set<String>
    let internalDate: Date?
    let size: Int
    let headerData: Data

    var uid: UInt32 {
        UInt32(serverID) ?? 0
    }
}

enum IMAPResponseParser {
    static func uidValidity(in response: IMAPResponse) -> UInt32? {
        let lines = response.events.map(\.line) + [response.taggedLine]
        for line in lines {
            guard let value = firstCapture(#"\bUIDVALIDITY\s+(\d+)"#, in: line),
                  let uidValidity = UInt32(value) else {
                continue
            }
            return uidValidity
        }
        return nil
    }

    static func searchUIDs(in response: IMAPResponse) -> [UInt32] {
        var uids: [UInt32] = []
        for event in response.events {
            guard event.line.uppercased().hasPrefix("* SEARCH") else { continue }
            let values = event.line.split(separator: " ", omittingEmptySubsequences: true)
            for value in values.dropFirst(2) {
                if let uid = UInt32(value) {
                    uids.append(uid)
                }
            }
        }
        return uids
    }

    static func capabilities(in response: IMAPResponse) -> Set<String> {
        var capabilities = Set<String>()
        for event in response.events {
            let parts = event.line.split(whereSeparator: \.isWhitespace)
            guard parts.count >= 2,
                  parts[0] == "*",
                  parts[1].uppercased() == "CAPABILITY" else {
                continue
            }
            capabilities.formUnion(parts.dropFirst(2).map { $0.uppercased() })
        }
        return capabilities
    }

    static func trashMailbox(in response: IMAPResponse) -> String? {
        let pattern = #"(?i)^\*\s+LIST\s+\(([^)]*)\)\s+(?:"(?:[^"\\]|\\.)*"|NIL)\s+(?:"((?:[^"\\]|\\.)*)"|(\{[0-9]+\+?\})|([^\s]+))"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return nil
        }
        for event in response.events {
            let range = NSRange(event.line.startIndex..<event.line.endIndex, in: event.line)
            guard let match = regex.firstMatch(in: event.line, range: range),
                  let attributesRange = Range(match.range(at: 1), in: event.line) else {
                continue
            }
            let attributes = String(event.line[attributesRange])
                .split(whereSeparator: \.isWhitespace)
                .map { $0.uppercased() }
            guard attributes.contains(#"\TRASH"#) else { continue }

            if match.range(at: 2).location != NSNotFound {
                guard let range = Range(match.range(at: 2), in: event.line) else {
                    continue
                }
                return String(event.line[range])
                    .replacingOccurrences(of: #"\\(.)"#, with: "$1", options: .regularExpression)
            }

            if match.range(at: 3).location != NSNotFound {
                guard let literal = event.literal else { continue }
                return String(decoding: literal, as: UTF8.self)
            }

            guard let range = Range(match.range(at: 4), in: event.line) else {
                continue
            }
            return String(event.line[range])
        }
        return nil
    }

    static func fetchedFlags(in response: IMAPResponse) -> [String: MailFlags] {
        var result: [String: MailFlags] = [:]
        for event in response.events {
            let upper = event.line.uppercased()
            guard upper.hasPrefix("* "), upper.contains(" FETCH "),
                  let uid = firstCapture(#"\bUID\s+(\d+)"#, in: event.line) else {
                continue
            }
            let flagsText = firstCapture(
                #"\bFLAGS\s*\(([^)]*)\)"#,
                in: event.line
            ) ?? ""
            let flags = Set(
                flagsText.split(whereSeparator: \.isWhitespace).map(String.init)
            )
            result[uid] = MailFlags(imapFlags: flags)
        }
        return result
    }

    static func fetchedHeaders(in response: IMAPResponse) -> [IMAPFetchedHeader] {
        var results: [IMAPFetchedHeader] = []
        var blockLines: [String] = []
        var blockLiteral: Data?

        func flushBlock() {
            guard !blockLines.isEmpty else { return }
            let text = blockLines.joined(separator: " ")
            guard let uid = firstCapture(#"\bUID\s+(\d+)"#, in: text) else {
                blockLines = []
                blockLiteral = nil
                return
            }

            let flags: Set<String>
            if let flagText = firstCapture(#"\bFLAGS\s+\(([^)]*)\)"#, in: text) {
                flags = Set(flagText.split(separator: " ").map(String.init))
            } else {
                flags = []
            }

            let date = firstCapture(#"\bINTERNALDATE\s+"([^"]+)""#, in: text)
                .flatMap(HeaderDecoder.parseIMAPInternalDate)
            let size = firstCapture(#"\bRFC822\.SIZE\s+(\d+)"#, in: text).flatMap(Int.init) ?? 0
            if let headerData = blockLiteral {
                results.append(
                    IMAPFetchedHeader(
                        serverID: uid,
                        flags: flags,
                        internalDate: date,
                        size: size,
                        headerData: headerData
                    )
                )
            }
            blockLines = []
            blockLiteral = nil
        }

        for event in response.events {
            let isNewFetch = event.line.hasPrefix("* ") && event.line.uppercased().contains(" FETCH ")
            if isNewFetch {
                flushBlock()
            }
            if isNewFetch || !blockLines.isEmpty || event.literal != nil {
                blockLines.append(event.line)
                if let literal = event.literal, blockLiteral == nil {
                    blockLiteral = literal
                }
            }
        }
        flushBlock()
        return results
    }

    static func fetchedRawMessage(in response: IMAPResponse) -> Data? {
        for event in response.events where event.literal != nil {
            let uppercase = event.line.uppercased()
            if uppercase.contains("BODY[]") || uppercase.contains("BODY.PEEK[]") || uppercase.contains("BODY[TEXT]") {
                return event.literal
            }
        }
        return response.events.compactMap(\.literal).first
    }

    private static func firstCapture(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(
            pattern: pattern,
            options: [.caseInsensitive]
        ) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range), match.numberOfRanges > 1,
              let captureRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[captureRange])
    }
}
