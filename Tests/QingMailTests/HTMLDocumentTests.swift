import Foundation
import Testing
@testable import QingMail

struct HTMLDocumentTests {
    @Test
    func rendersMatchingPaperColorsAndColorSchemeWithoutInversion() {
        let html = "<p>Message</p>"
        let light = HTMLDocument.render(html, allowRemoteResources: false)
        let dark = HTMLDocument.render(html, allowRemoteResources: false, appearance: .dark)
        let automatic = HTMLDocument.render(html, allowRemoteResources: false, appearance: .automatic)

        #expect(light.contains(#"<meta name="color-scheme" content="light">"#))
        #expect(light.contains(":root { color-scheme: light; }"))
        #expect(light.contains("background: #FBFBF8 !important"))
        #expect(light.contains("color: #1D1D1F;"))
        #expect(light.contains("a { color: #3B5F7A; }"))

        #expect(dark.contains(#"<meta name="color-scheme" content="dark">"#))
        #expect(dark.contains(":root { color-scheme: dark; }"))
        #expect(dark.contains("background: #1C1D1E !important"))
        #expect(dark.contains("color: #E7E4DD;"))
        #expect(dark.contains("a { color: #8FB6D1; }"))

        for rendered in [light, dark, automatic] {
            #expect(rendered.range(
                of: #"(?:\bfilter\s*:|\binvert\s*\()"#,
                options: [.regularExpression, .caseInsensitive]
            ) == nil)
        }
    }

    @Test
    func automaticPaperProvidesLightDefaultsAndDarkMediaOverrides() throws {
        let rendered = HTMLDocument.render(
            "<p>Message</p>", allowRemoteResources: false, appearance: .automatic
        )
        let darkMedia = try #require(rendered.range(of: "@media (prefers-color-scheme: dark)"))
        let lightRules = rendered[..<darkMedia.lowerBound]
        let darkRules = rendered[darkMedia.upperBound...]

        #expect(lightRules.contains(#"<meta name="color-scheme" content="light dark">"#))
        #expect(lightRules.contains("color-scheme: light dark;"))
        #expect(lightRules.contains("--qingmail-background: #FBFBF8;"))
        #expect(lightRules.contains("--qingmail-text: #1D1D1F;"))
        #expect(lightRules.contains("--qingmail-link: #3B5F7A;"))
        #expect(darkRules.contains("color-scheme: dark;"))
        #expect(darkRules.contains("--qingmail-background: #1C1D1E;"))
        #expect(darkRules.contains("--qingmail-text: #E7E4DD;"))
        #expect(darkRules.contains("--qingmail-link: #8FB6D1;"))
        #expect(rendered.contains("background: var(--qingmail-background) !important"))
        #expect(rendered.contains("color: var(--qingmail-text);"))
        #expect(rendered.contains("a { color: var(--qingmail-link); }"))
    }

    @Test
    func rendersExplicitlyColoredMailOnFixedLightPaper() {
        let html = #"<p style="color: navy; background-color: wheat">Message</p>"#
        #expect(!HTMLDocument.supportsDarkPaper(html))

        let rendered = HTMLDocument.render(html, allowRemoteResources: false, appearance: .light)
        #expect(rendered.contains(#"<meta name="color-scheme" content="light">"#))
        #expect(rendered.contains("background: #FBFBF8 !important"))
        #expect(!rendered.contains("prefers-color-scheme"))
        #expect(rendered.contains(html))
    }

    @Test(arguments: [
        ("<p>Message</p>", true),
        ("<p>Example: color=blue</p>", true),
        (#"<p data-color="blue">Message</p>"#, true),
        (#"<style>p { font-weight: bold; }</style><p style="padding: 4px">Message</p>"#, true),
        (##"<!-- <p bgcolor="#fff">Comment</p> --><p>Message</p>"##, true),
        (#"<p style="color: #2d2b26">Message</p>"#, false),
        ("<p style='padding: 4px; background: #eef0e8'>Message</p>", false),
        (#"<p style="background-color: #eef0e8">Message</p>"#, false),
        ("<style>p { COLOR: navy; }</style><p>Message</p>", false),
        (##"<table BGCOLOR="#fbfbf8"><tr><td>Message</td></tr></table>"##, false),
        (#"<font color="navy">Message</font>"#, false)
    ])
    func detectsExplicitColorThatRequiresLightPaper(_ html: String, supportsDark: Bool) {
        #expect(HTMLDocument.supportsDarkPaper(html) == supportsDark)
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

    @Test(arguments: [HTMLDocument.Appearance.light, .dark, .automatic])
    func remoteImageSettingChangesOnlyImageSources(_ appearance: HTMLDocument.Appearance) throws {
        let html = "<p>Message</p>"
        var blocked = try directives(in: HTMLDocument.render(
            html, allowRemoteResources: false, appearance: appearance
        ))
        var displayed = try directives(in: HTMLDocument.render(
            html, allowRemoteResources: true, appearance: appearance
        ))

        let blockedImages = blocked.removeValue(forKey: "img-src")
        let displayedImages = displayed.removeValue(forKey: "img-src")
        #expect(blockedImages == ["data:"])
        #expect(displayedImages == ["data:", "http:", "https:"])
        #expect(blocked == [
            "default-src": ["'none'"],
            "style-src": ["'unsafe-inline'"],
            "font-src": ["data:"],
            "media-src": ["data:"],
            "script-src": ["'none'"],
            "form-action": ["'none'"]
        ])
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
