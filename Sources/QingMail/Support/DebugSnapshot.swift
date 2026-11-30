#if DEBUG
import AppKit

@MainActor
enum DebugSnapshot {
    static func scheduleIfRequested() {
        guard let directory = ProcessInfo.processInfo.environment["QINGMAIL_SNAPSHOT_DIR"],
              !directory.isEmpty else {
            return
        }
        let output = URL(fileURLWithPath: directory, isDirectory: true)
        try? FileManager.default.createDirectory(
            at: output,
            withIntermediateDirectories: true
        )

        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            captureWindows(to: output, prefix: "initial")

            NSApp.appearance = NSAppearance(named: .aqua)
            try? await Task.sleep(for: .seconds(1))
            captureWindows(to: output, prefix: "main-light")

            NSApp.appearance = NSAppearance(named: .darkAqua)
            try? await Task.sleep(for: .seconds(1))
            captureWindows(to: output, prefix: "main-dark")

            NSApp.appearance = NSAppearance(named: .aqua)
            openSettings()
            try? await Task.sleep(for: .seconds(1))
            captureWindows(to: output, prefix: "settings-light")

            NSApp.appearance = NSAppearance(named: .darkAqua)
            try? await Task.sleep(for: .seconds(1))
            captureWindows(to: output, prefix: "settings-dark")

            NSApp.terminate(nil)
        }
    }

    private static func openSettings() {
        if let item = NSApp.mainMenu?.items.first?.submenu?.items.first(where: {
            $0.title == "设置…" || $0.title == "Settings…"
        }), let action = item.action {
            _ = NSApp.sendAction(action, to: item.target, from: item)
            return
        }
        _ = NSApp.sendAction(
            Selector(("showSettingsWindow:")),
            to: nil,
            from: nil
        )
    }

    private static func captureWindows(to directory: URL, prefix: String) {
        for (index, window) in NSApp.windows.enumerated() where window.isVisible {
            guard let view = window.contentView else { continue }
            view.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let bounds = view.bounds
            guard bounds.width > 0, bounds.height > 0,
                  let representation = view.bitmapImageRepForCachingDisplay(in: bounds) else {
                continue
            }
            view.cacheDisplay(in: bounds, to: representation)
            guard let data = representation.representation(using: .png, properties: [:]) else {
                continue
            }
            let name = String(
                format: "%@-%02d-%.0fx%.0f.png",
                prefix,
                index,
                bounds.width,
                bounds.height
            )
            try? data.write(to: directory.appendingPathComponent(name))
        }
    }
}
#endif
