import Foundation
import UniformTypeIdentifiers

enum AttachmentPolicy {
    private static let dangerousExtensions: Set<String> = [
        "app", "applescript", "appx", "apk", "bash", "bat", "bundle", "cgi",
        "cmd", "com", "command", "csh", "dmg", "deb", "dylib", "exe", "fish",
        "framework", "hta", "img", "ipa", "iso", "jar", "jse", "kext", "ksh",
        "lnk", "mpkg", "msi", "msix", "msp", "osa", "pkg", "pl", "plugin",
        "ps1", "psm1", "py", "rb", "reg", "rpm", "run", "scr", "scpt", "sh",
        "so", "sparsebundle", "sparseimage", "terminal", "tool", "url", "vbe",
        "vbs", "workflow", "wsf", "wsh", "xip", "xpc", "zsh"
    ]

    private static let dangerousTypeIdentifiers: Set<String> = [
        "com.apple.application-bundle",
        "com.apple.application-file",
        "com.apple.automator.workflow",
        "com.apple.disk-image-udif",
        "com.apple.installer-package-archive",
        "com.apple.terminal.settings",
        "com.sun.java-archive",
        "public.executable",
        "public.iso-image",
        "public.script",
        "public.shell-script"
    ]

    private static let dangerousMIMETypes: Set<String> = [
        "application/java-archive",
        "application/x-apple-application",
        "application/x-apple-installer-package",
        "application/vnd.microsoft.portable-executable",
        "application/x-apple-diskimage",
        "application/x-automator-workflow",
        "application/x-csh",
        "application/x-dosexec",
        "application/x-elf",
        "application/x-executable",
        "application/x-iso9660-image",
        "application/x-java-archive",
        "application/x-mach-binary",
        "application/x-msdownload",
        "application/x-msi",
        "application/x-msix",
        "application/x-pie-executable",
        "application/x-sh",
        "application/x-sharedlib",
        "application/x-shellscript",
        "application/x-terminal-settings",
        "application/x-msdos-program",
        "application/javascript",
        "text/javascript",
        "text/x-shellscript"
    ]

    static func sanitizedFilename(_ raw: String, fallback: String) -> String {
        let basename = raw
            .replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/", omittingEmptySubsequences: false)
            .last
            .map(String.init) ?? ""

        let cleaned = basename
            .unicodeScalars
            .filter { scalar in
                !CharacterSet.controlCharacters.contains(scalar)
                    && scalar.properties.generalCategory != .format
            }
            .map(String.init)
            .joined()
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var filename = cleaned
        while filename.hasPrefix(".") {
            filename.removeFirst()
        }
        if filename.isEmpty || filename == "." || filename == ".." {
            filename = cleanedFallback(fallback)
        }
        return utf8Prefix(filename, limit: 255, preserveExtension: true)
    }

    static func isDangerous(filename: String, contentType: String) -> Bool {
        let safeFilename = sanitizedFilename(filename, fallback: "attachment")
        let fileExtension = (safeFilename as NSString).pathExtension.lowercased()
        let mimeType = contentType
            .split(separator: ";", maxSplits: 1, omittingEmptySubsequences: true)
            .first
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            ?? ""

        if dangerousExtensions.contains(fileExtension) {
            return true
        }
        if let type = UTType(filenameExtension: fileExtension),
           isDangerous(type) {
            return true
        }
        if dangerousMIMETypes.contains(mimeType) {
            return true
        }
        if let type = UTType(mimeType: mimeType),
           isDangerous(type) {
            return true
        }
        return false
    }

    private static func isDangerous(_ type: UTType) -> Bool {
        if dangerousTypeIdentifiers.contains(type.identifier) {
            return true
        }
        return type.conforms(to: .executable)
            || type.conforms(to: .script)
            || type.conforms(to: .applicationBundle)
            || type.conforms(to: .diskImage)
    }

    private static func cleanedFallback(_ fallback: String) -> String {
        let cleaned = fallback
            .replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/", omittingEmptySubsequences: false)
            .last
            .map(String.init) ?? ""
        let stripped = cleaned
            .unicodeScalars
            .filter { scalar in
                !CharacterSet.controlCharacters.contains(scalar)
                    && scalar.properties.generalCategory != .format
            }
            .map(String.init)
            .joined()
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .drop(while: { $0 == "." })
        let fallback = String(stripped)
        return fallback.isEmpty ? "attachment" : fallback
    }

    private static func utf8Prefix(
        _ value: String,
        limit: Int,
        preserveExtension: Bool
    ) -> String {
        guard value.utf8.count > limit else { return value }

        if preserveExtension,
           let dot = value.lastIndex(of: "."),
           dot > value.startIndex {
            let extensionPart = String(value[dot...])
            let extensionBytes = extensionPart.utf8.count
            if extensionBytes < limit {
                let stem = prefix(value[..<dot], byUTF8: limit - extensionBytes)
                let boundedStem = stem.isEmpty || stem.hasPrefix(".")
                    ? "attachment"
                    : stem
                let bounded = boundedStem + extensionPart
                if bounded.utf8.count <= limit {
                    return bounded
                }
            }
        }
        let truncated = prefix(value, byUTF8: limit)
        return truncated.isEmpty
            ? prefix("attachment", byUTF8: limit)
            : truncated
    }

    private static func prefix(
        _ value: Substring,
        byUTF8 limit: Int
    ) -> String {
        var result = ""
        for character in value {
            let candidate = String(character)
            guard result.utf8.count + candidate.utf8.count <= limit else { break }
            result.append(character)
        }
        return result
    }

    private static func prefix(_ value: String, byUTF8 limit: Int) -> String {
        prefix(Substring(value), byUTF8: limit)
    }
}
