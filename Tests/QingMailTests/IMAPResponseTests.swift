import Foundation
import Testing
@testable import QingMail

struct IMAPResponseTests {
    @Test
    func parsesSearchUIDs() {
        let response = IMAPResponse(
            events: [
                IMAPEvent(line: "* SEARCH 12 44 301", literal: nil),
                IMAPEvent(line: "* 3 EXISTS", literal: nil)
            ],
            taggedLine: "A0003 OK SEARCH completed"
        )
        #expect(IMAPResponseParser.searchUIDs(in: response) == [12, 44, 301])
        #expect(response.status == "OK")
    }

    @Test
    func parsesFetchedHeadersAndFlags() {
        let headers = """
        From: Alice <alice@example.com>
        Subject: Hello
        Date: Thu, 26 Nov 2026 08:30:00 +0800

        """
        let response = IMAPResponse(
            events: [
                IMAPEvent(
                    line: "* 8 FETCH (UID 301 FLAGS (\\Seen \\Flagged) INTERNALDATE \"26-Nov-2026 08:31:00 +0800\" RFC822.SIZE 4096 BODY[HEADER.FIELDS (FROM TO CC SUBJECT DATE MESSAGE-ID)] {\(headers.utf8.count)}",
                    literal: Data(headers.utf8)
                ),
                IMAPEvent(line: ")", literal: nil)
            ],
            taggedLine: "A0004 OK FETCH completed"
        )

        let fetched = IMAPResponseParser.fetchedHeaders(in: response)
        #expect(fetched.count == 1)
        #expect(fetched.first?.uid == 301)
        #expect(fetched.first?.size == 4096)
        #expect(fetched.first?.flags.contains(#"\Seen"#) == true)
        #expect(fetched.first?.flags.contains(#"\Flagged"#) == true)
        #expect(fetched.first?.internalDate != nil)
    }

    @Test
    func parsesRawMessageLiteral() {
        let raw = Data("Subject: Test\r\n\r\nBody".utf8)
        let response = IMAPResponse(
            events: [
                IMAPEvent(
                    line: "* 1 FETCH (UID 9 BODY[] {\(raw.count)}",
                    literal: raw
                )
            ],
            taggedLine: "A0005 OK FETCH completed"
        )
        #expect(IMAPResponseParser.fetchedRawMessage(in: response) == raw)
    }

    @Test
    func parsesIMAPDate() throws {
        let date = try #require(HeaderDecoder.parseIMAPInternalDate("26-Nov-2026 08:31:00 +0800"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        #expect(calendar.component(.hour, from: date) == 8)
        #expect(calendar.component(.minute, from: date) == 31)
    }
}
