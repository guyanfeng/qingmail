import Foundation
import Testing
@testable import QingMail

struct HTMLDocumentTests {
    @Test
    func keepsMessagePaperLightInDarkAppearance() {
        let rendered = HTMLDocument.render("<p>Message</p>", allowRemoteResources: false)

        #expect(rendered.contains(#"<meta name="color-scheme" content="light">"#))
        #expect(rendered.contains("background: #fff !important"))
    }

    @Test
    func placesPolicyBeforeMessageMarkup() throws {
        let messageStyle = #"<style id="mail-style">p { color: navy; }</style>"#
        let html = "<html><head>\(messageStyle)</head><body><p>Message</p></body></html>"
        let rendered = HTMLDocument.render(html, allowRemoteResources: false)

        let policy = try #require(rendered.range(of: #"http-equiv="Content-Security-Policy""#))
        let mailStyle = try #require(rendered.range(of: messageStyle))
        #expect(policy.lowerBound < mailStyle.lowerBound)
    }

    @Test
    func remoteImageSettingChangesOnlyImageSources() throws {
        let html = "<p>Message</p>"
        var blocked = try directives(in: HTMLDocument.render(html, allowRemoteResources: false))
        var displayed = try directives(in: HTMLDocument.render(html, allowRemoteResources: true))

        let blockedImages = blocked.removeValue(forKey: "img-src")
        let displayedImages = displayed.removeValue(forKey: "img-src")
        #expect(blockedImages == ["data:"])
        #expect(displayedImages == ["data:", "http:", "https:"])
        #expect(blocked["default-src"] == ["'none'"])
        #expect(blocked == displayed)
    }

    @Test
    func keepsQuoteStylingWithoutCumulativeIndentation() throws {
        let quote = "<blockquote><blockquote><blockquote>Quoted text</blockquote></blockquote></blockquote>"
        let rendered = HTMLDocument.render(quote, allowRemoteResources: false)
        #expect(rendered.contains(quote))

        let outerRule = try #require(rendered.range(
            of: #"(?:<style>|\})\s*blockquote\s*\{[^}]*\}"#,
            options: .regularExpression
        ))
        let innerRule = try #require(rendered.range(
            of: #"(?:<style>|\})\s*blockquote\s+blockquote\s*\{[^}]*\}"#,
            options: .regularExpression
        ))
        let outerStyle = rendered[outerRule]
        #expect(outerStyle.range(of: #"padding-left:\s*[1-9]\d*px"#, options: .regularExpression) != nil)
        #expect(outerStyle.range(of: #"border-left:\s*[1-9]\d*px\s+solid\b"#, options: .regularExpression) != nil)

        let innerStyle = rendered[innerRule].filter { !$0.isWhitespace }
        #expect(innerStyle.contains("margin:0!important;"))
        #expect(innerStyle.contains("padding:0!important;"))
        #expect(innerStyle.contains("border:0!important;"))
    }

    private func directives(in html: String) throws -> [Substring: Set<Substring>] {
        let start = try #require(html.range(of: #"http-equiv="Content-Security-Policy" content=""#))
        let policy = html[start.upperBound...].prefix { $0 != "\"" }
        return policy.split(separator: ";").reduce(into: [:]) { directives, directive in
            let tokens = directive.split(whereSeparator: \.isWhitespace)
            guard let name = tokens.first else { return }
            directives[name] = Set(tokens.dropFirst())
        }
    }
}
