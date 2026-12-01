import Foundation

enum HTMLDocument {
    enum Appearance: Sendable, Equatable {
        case light
        case dark
        case automatic
    }

    static func render(
        _ html: String,
        allowRemoteResources: Bool,
        appearance: Appearance = .light
    ) -> String {
        let imageSources = allowRemoteResources ? "data: http: https:" : "data:"
        let csp = "default-src 'none'; img-src \(imageSources); style-src 'unsafe-inline'; font-src data:; media-src data:; script-src 'none'; form-action 'none';"

        let colors = colors(for: appearance)
        let adaptiveColors = appearance == .automatic ? adaptiveColorsCSS : ""
        let sanitized = removeScriptsAndRefresh(from: html)
        let head = """
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="color-scheme" content="\(colors.colorScheme)">
        <meta http-equiv="Content-Security-Policy" content="\(csp)">
        <style>
        :root { color-scheme: \(colors.colorScheme); }
        \(adaptiveColors)
        html, body { background: \(colors.background) !important; margin: 0; padding: 0; }
        body {
          color: \(colors.text);
          font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", sans-serif;
          font-size: 14px;
          line-height: 1.55;
          overflow-wrap: anywhere;
          padding: 20px 24px 36px;
        }
        img { max-width: 100% !important; height: auto !important; }
        table { max-width: 100% !important; }
        pre { white-space: pre-wrap; }
        a { color: \(colors.link); }
        \(blockquoteLayoutCSS(appearance))
        </style>
        """

        return "<!doctype html><html><head>\(head)</head><body>\(sanitized)</body></html>"
    }

    static func blockquoteLayoutCSS(_ appearance: Appearance = .light) -> String {
        let colors = colors(for: appearance)
        return """
        blockquote {
          margin: 0 !important;
          padding-left: 14px;
          border-left: 2px solid \(colors.border);
          color: \(colors.blockquote);
        }
        blockquote blockquote {
          margin: 0 !important;
          padding: 0 !important;
          border: 0 !important;
        }
        """
    }

    static func supportsDarkPaper(_ html: String) -> Bool {
        let source = removingComments(from: html)
        if hasExplicitColorAttribute(in: source) {
            return false
        }

        if styleAttributeValues(in: source).contains(where: hasExplicitColorDeclaration) {
            return false
        }

        if styleBlockContents(in: source).contains(where: hasExplicitColorDeclaration) {
            return false
        }

        return true
    }

    private static func hasExplicitColorAttribute(in html: String) -> Bool {
        guard let regex = try? NSRegularExpression(
            pattern: #"<\s*[A-Za-z][^\s/>]*(?:[^>"']|"[^"]*"|'[^']*')*>"#,
            options: [.caseInsensitive]
        ) else {
            return false
        }

        let nsHTML = html as NSString
        let matches = regex.matches(
            in: html,
            range: NSRange(location: 0, length: nsHTML.length)
        )
        for match in matches {
            if tagContainsExplicitColorAttribute(nsHTML.substring(with: match.range)) {
                return true
            }
        }
        return false
    }

    private static func tagContainsExplicitColorAttribute(_ tag: String) -> Bool {
        var index = tag.startIndex
        guard index < tag.endIndex, tag[index] == "<" else { return false }
        index = tag.index(after: index)

        while index < tag.endIndex, tag[index].isWhitespace || tag[index] == "/" {
            index = tag.index(after: index)
        }
        while index < tag.endIndex,
              !tag[index].isWhitespace,
              tag[index] != "/",
              tag[index] != ">" {
            index = tag.index(after: index)
        }

        while index < tag.endIndex {
            while index < tag.endIndex, tag[index].isWhitespace || tag[index] == "/" {
                index = tag.index(after: index)
            }
            guard index < tag.endIndex, tag[index] != ">" else { return false }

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

            if attributeName == "color"
                || attributeName == "background"
                || attributeName == "bgcolor" {
                return true
            }

            index = tag.index(after: index)
            while index < tag.endIndex, tag[index].isWhitespace {
                index = tag.index(after: index)
            }
            guard index < tag.endIndex else { return false }
            if tag[index] == "\"" || tag[index] == "'" {
                let quote = tag[index]
                index = tag.index(after: index)
                while index < tag.endIndex, tag[index] != quote {
                    index = tag.index(after: index)
                }
                guard index < tag.endIndex else { return false }
                index = tag.index(after: index)
            } else {
                while index < tag.endIndex, !tag[index].isWhitespace, tag[index] != ">" {
                    index = tag.index(after: index)
                }
            }
        }
        return false
    }

    private struct Colors {
        let colorScheme: String
        let background: String
        let text: String
        let link: String
        let blockquote: String
        let border: String
    }

    private static let adaptiveColorsCSS = """
        :root {
          --qingmail-background: #FBFBF8;
          --qingmail-text: #1D1D1F;
          --qingmail-link: #3B5F7A;
          --qingmail-blockquote: #63625D;
          --qingmail-border: rgba(0, 0, 0, .16);
        }
        @media (prefers-color-scheme: dark) {
          :root {
            color-scheme: dark;
            --qingmail-background: #1C1D1E;
            --qingmail-text: #E7E4DD;
            --qingmail-link: #8FB6D1;
            --qingmail-blockquote: #A7A39A;
            --qingmail-border: rgba(255, 255, 255, .16);
          }
        }
        """

    private static func colors(for appearance: Appearance) -> Colors {
        switch appearance {
        case .light:
            return Colors(
                colorScheme: "light",
                background: "#FBFBF8",
                text: "#1D1D1F",
                link: "#3B5F7A",
                blockquote: "#63625D",
                border: "rgba(0, 0, 0, .16)"
            )
        case .dark:
            return Colors(
                colorScheme: "dark",
                background: "#1C1D1E",
                text: "#E7E4DD",
                link: "#8FB6D1",
                blockquote: "#A7A39A",
                border: "rgba(255, 255, 255, .16)"
            )
        case .automatic:
            return Colors(
                colorScheme: "light dark",
                background: "var(--qingmail-background)",
                text: "var(--qingmail-text)",
                link: "var(--qingmail-link)",
                blockquote: "var(--qingmail-blockquote)",
                border: "var(--qingmail-border)"
            )
        }
    }

    private static func hasExplicitColorDeclaration(_ css: String) -> Bool {
        css.range(
            of: #"(?:^|[;{])\s*(?:color|background(?:-color|-image)?)\s*:"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    private static func styleAttributeValues(in html: String) -> [String] {
        captures(
            in: html,
            pattern: #"style\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#
        )
    }

    private static func styleBlockContents(in html: String) -> [String] {
        captures(
            in: html,
            pattern: #"<style\b[^>]*>([\s\S]*?)</style\s*>"#
        )
    }

    private static func captures(in source: String, pattern: String) -> [String] {
        guard let regex = try? NSRegularExpression(
            pattern: pattern,
            options: [.caseInsensitive]
        ) else {
            return []
        }
        let range = NSRange(source.startIndex..., in: source)
        return regex.matches(in: source, range: range).compactMap { match in
            for index in 1..<match.numberOfRanges {
                let capture = match.range(at: index)
                guard capture.location != NSNotFound,
                      let swiftRange = Range(capture, in: source) else {
                    continue
                }
                return String(source[swiftRange])
            }
            return nil
        }
    }

    private static func removingComments(from html: String) -> String {
        var result = html.replacingOccurrences(
            of: #"<!--[\s\S]*?-->"#,
            with: "",
            options: .regularExpression
        )
        result = result.replacingOccurrences(
            of: #"/\*[\s\S]*?\*/"#,
            with: "",
            options: .regularExpression
        )
        return result
    }

    private static func removeScriptsAndRefresh(from html: String) -> String {
        var output = html
        let patterns = [
            #"<script\b[^>]*>[\s\S]*?</script\s*>"#,
            #"<meta\b[^>]*http-equiv\s*=\s*["']?refresh["']?[^>]*>"#
        ]
        for pattern in patterns {
            output = output.replacingOccurrences(
                of: pattern,
                with: "",
                options: [.regularExpression, .caseInsensitive]
            )
        }
        return output
    }
}
