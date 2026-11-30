import Foundation

enum HTMLDocument {
    static func render(_ html: String, allowRemoteResources: Bool) -> String {
        let imageSources = allowRemoteResources ? "data: http: https:" : "data:"
        let csp = "default-src 'none'; img-src \(imageSources); style-src 'unsafe-inline'; font-src data:; media-src data:; script-src 'none'; form-action 'none';"

        let sanitized = removeScriptsAndRefresh(from: html)
        let head = """
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="color-scheme" content="light">
        <meta http-equiv="Content-Security-Policy" content="\(csp)">
        <style>
        :root { color-scheme: light; }
        html, body { background: #fff !important; margin: 0; padding: 0; }
        body {
          color: #1d1d1f;
          font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", sans-serif;
          font-size: 14px;
          line-height: 1.55;
          overflow-wrap: anywhere;
          padding: 24px 28px 40px;
        }
        img { max-width: 100% !important; height: auto !important; }
        table { max-width: 100% !important; }
        pre { white-space: pre-wrap; }
        a { color: #0066cc; }
        \(blockquoteLayoutCSS())
        </style>
        """

        return "<!doctype html><html><head>\(head)</head><body>\(sanitized)</body></html>"
    }

    static func blockquoteLayoutCSS() -> String {
        """
        blockquote {
          margin: 0 !important;
          padding-left: 14px;
          border-left: 2px solid rgba(0, 0, 0, .16);
          color: #6e6e73;
        }
        blockquote blockquote {
          margin: 0 !important;
          padding: 0 !important;
          border: 0 !important;
        }
        """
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
