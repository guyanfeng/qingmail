#if DEBUG
import AppKit

@MainActor
enum DebugSnapshot {
    private static weak var attachedState: AppState?

    static func attach(_ state: AppState) {
        attachedState = state
    }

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

        let verifyFlows = ProcessInfo.processInfo.environment["QINGMAIL_VERIFY_FLOWS"] == "1"

        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))

            if verifyFlows {
                await runFlowVerification(output: output)
                NSApp.terminate(nil)
                return
            }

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

    private static func runFlowVerification(output: URL) async {
        var report: [String] = []
        guard let state = attachedState else {
            report.append("ERROR: attachedState is nil")
            writeReport(report, to: output)
            return
        }

        // 1. Activate window and inspect main menu items
        NSApp.activate(ignoringOtherApps: true)
        mainWindow()?.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .seconds(0.3))
        let menuDump = dumpMainMenu()
        report.append("=== MENU ===")
        report.append(contentsOf: menuDump)

        // 2. Multi-attachment collapse & expand
        NSApp.appearance = NSAppearance(named: .aqua)
        try? await Task.sleep(for: .seconds(0.8))
        captureWindows(to: output, prefix: "01-attachments-collapsed")

        let clickedExpand = pressAccessibilityButton(titledContaining: "展开全部")
        report.append("ATTACH_EXPAND_CLICK=\(clickedExpand)")
        try? await Task.sleep(for: .seconds(0.6))
        let hasAllFour = hasAccessibilityText(containing: "装帧工艺说明.txt")
        report.append("ATTACH_ALL_FOUR_VISIBLE=\(hasAllFour)")
        captureWindows(to: output, prefix: "02-attachments-expanded")

        let clickedCollapse = pressAccessibilityButton(titledExact: "收起")
        report.append("ATTACH_COLLAPSE_CLICK=\(clickedCollapse)")
        try? await Task.sleep(for: .seconds(0.5))
        let collapsedAgain = !hasAccessibilityText(containing: "装帧工艺说明.txt")
        report.append("ATTACH_COLLAPSED_AGAIN=\(collapsedAgain)")

        // 3. Search focus (Cmd+F flow) + Esc clear + Esc unfocus via real NSEvent Escape keyDown
        state.requestSearchFocus()
        try? await Task.sleep(for: .seconds(0.4))
        let focusedBeforeType = (mainWindow()?.firstResponder as? NSTextView)?.superview?.superview is NSTextField
            || mainWindow()?.firstResponder is NSTextField
        report.append("SEARCH_FOCUSED_ON_CMDF=\(focusedBeforeType)")
        state.searchText = "陈默"
        try? await Task.sleep(for: .seconds(0.3))
        let countFiltered = state.filteredMessages.count
        report.append("SEARCH_FILTERED_COUNT=\(countFiltered)")

        sendEscapeKey(to: mainWindow())
        try? await Task.sleep(for: .seconds(0.3))
        let textAfterEsc1 = state.searchText
        let countAfterEsc1 = state.filteredMessages.count
        report.append("SEARCH_AFTER_ESC1_TEXT=\(textAfterEsc1.debugDescription) COUNT=\(countAfterEsc1)")

        sendEscapeKey(to: mainWindow())
        try? await Task.sleep(for: .seconds(0.3))
        let stillSearchField = (mainWindow()?.firstResponder as? NSTextView)?.superview?.superview is NSTextField
            || mainWindow()?.firstResponder is NSTextField
        report.append("SEARCH_STILL_FOCUSED_AFTER_ESC2=\(stillSearchField)")
        state.clearSearch()

        // 4. HSplitView drag resize & Sidebar toggle (Ctrl+Cmd+S flow)
        if let splitView = findSplitView() {
            let widthsBefore = splitView.arrangedSubviews.map { Int($0.frame.width) }
            splitView.setPosition(230, ofDividerAt: 0)
            splitView.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .seconds(0.3))
            let widthsAfterDrag = splitView.arrangedSubviews.map { Int($0.frame.width) }
            report.append("SPLIT_WIDTHS_BEFORE=\(widthsBefore) AFTER_DRAG=\(widthsAfterDrag)")
        } else {
            report.append("SPLIT_VIEW_FOUND=false")
        }

        state.toggleSidebar()
        try? await Task.sleep(for: .seconds(0.5))
        report.append("SIDEBAR_VISIBLE_AFTER_TOGGLE=\(state.isSidebarVisible)")
        captureWindows(to: output, prefix: "03-sidebar-hidden")
        state.toggleSidebar()
        try? await Task.sleep(for: .seconds(0.4))

        // 5. Multi-selection Light & Dark
        let multiIDs = Set(state.filteredMessages.prefix(3).map(\.id))
        state.updateSelection(multiIDs)
        NSApp.appearance = NSAppearance(named: .aqua)
        try? await Task.sleep(for: .seconds(0.6))
        captureWindows(to: output, prefix: "04-multiselect-light")

        NSApp.appearance = NSAppearance(named: .darkAqua)
        try? await Task.sleep(for: .seconds(0.6))
        captureWindows(to: output, prefix: "05-multiselect-dark")

        // 6. Settings -> Accounts tab Light & Dark (selecting failing account)
        if let workAccount = state.accounts.last {
            state.requestAccountSettings(for: workAccount.id)
        }
        NSApp.appearance = NSAppearance(named: .aqua)
        openSettings()
        try? await Task.sleep(for: .seconds(0.8))
        captureWindows(to: output, prefix: "06-settings-accounts-light")

        NSApp.appearance = NSAppearance(named: .darkAqua)
        try? await Task.sleep(for: .seconds(0.6))
        captureWindows(to: output, prefix: "07-settings-accounts-dark")

        writeReport(report, to: output)
    }

    private static func writeReport(_ lines: [String], to output: URL) {
        let text = lines.joined(separator: "\n") + "\n"
        try? text.write(
            to: output.appendingPathComponent("verify_report.txt"),
            atomically: true,
            encoding: .utf8
        )
    }

    private static func dumpMainMenu() -> [String] {
        guard let mainMenu = NSApp.mainMenu else { return ["NO_MAIN_MENU"] }
        return mainMenu.items.map { top in
            let sub = top.submenu?.items.map { item in
                let key = item.keyEquivalent.isEmpty ? "" : "[\(item.keyEquivalentModifierMask.rawValue):\(item.keyEquivalent)]"
                return "\(item.title)\(key)(enabled=\(item.isEnabled))"
            }.joined(separator: ", ") ?? ""
            return "\(top.title): \(sub)"
        }
    }

    private static func mainWindow() -> NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.frame.width >= 900 }
    }

    private static func findSplitView() -> NSSplitView? {
        guard let root = mainWindow()?.contentView else { return nil }
        return findView(in: root, as: NSSplitView.self)
    }

    private static func sendEscapeKey(to window: NSWindow?) {
        guard let window else { return }
        guard let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "\u{1B}",
            charactersIgnoringModifiers: "\u{1B}",
            isARepeat: false,
            keyCode: 53
        ) else {
            return
        }
        window.sendEvent(event)
    }

    private static func pressAccessibilityButton(titledContaining substring: String) -> Bool {
        guard let root = mainWindow()?.contentView else { return false }
        return traverseAccessibility(root) { element in
            let role = element.accessibilityRole()
            let title = element.accessibilityTitle() ?? ""
            let label = element.accessibilityLabel() ?? ""
            if role == .button && (title.contains(substring) || label.contains(substring)) {
                return element.accessibilityPerformPress()
            }
            return false
        }
    }

    private static func pressAccessibilityButton(titledExact title: String) -> Bool {
        guard let root = mainWindow()?.contentView else { return false }
        return traverseAccessibility(root) { element in
            let role = element.accessibilityRole()
            let elementTitle = element.accessibilityTitle() ?? ""
            let label = element.accessibilityLabel() ?? ""
            if role == .button && (elementTitle == title || label == title) {
                return element.accessibilityPerformPress()
            }
            return false
        }
    }

    private static func hasAccessibilityText(containing substring: String) -> Bool {
        guard let root = mainWindow()?.contentView else { return false }
        return traverseAccessibility(root) { element in
            let title = element.accessibilityTitle() ?? ""
            let label = element.accessibilityLabel() ?? ""
            let value = (element.accessibilityValue() as? String) ?? ""
            return title.contains(substring) || label.contains(substring) || value.contains(substring)
        }
    }

    private static func traverseAccessibility(
        _ root: AnyObject,
        match: (NSAccessibilityProtocol) -> Bool
    ) -> Bool {
        var stack: [AnyObject] = [root]
        var visited = Set<ObjectIdentifier>()
        while let current = stack.popLast() {
            let id = ObjectIdentifier(current)
            guard visited.insert(id).inserted else { continue }
            if let element = current as? NSAccessibilityProtocol {
                if match(element) {
                    return true
                }
                if let children = element.accessibilityChildren() {
                    stack.append(contentsOf: children as [AnyObject])
                }
            }
        }
        return false
    }

    private static func findView<T: NSView>(in root: NSView, as type: T.Type) -> T? {
        var stack = [root]
        while let view = stack.popLast() {
            if let match = view as? T { return match }
            stack.append(contentsOf: view.subviews)
        }
        return nil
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
