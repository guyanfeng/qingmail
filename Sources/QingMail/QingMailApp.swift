import SwiftUI

@main
struct QingMailApp: App {
    @StateObject private var state = AppState()

    init() {
        #if DEBUG
        DebugSnapshot.scheduleIfRequested()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView(state: state)
                .frame(minWidth: 980, minHeight: 620)
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("添加邮箱账户…") {
                    state.showingAddAccount = true
                }
                .keyboardShortcut("n", modifiers: .command)
            }
            CommandMenu("邮件") {
                Button("刷新收件箱") {
                    Task { await state.refresh() }
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(state.accounts.isEmpty)

                Divider()

                Button("标为已读") {
                    Task { await state.markSelectedMessages(unread: false) }
                }
                .keyboardShortcut("u", modifiers: [.command, .shift])
                .disabled(!state.canMarkSelectedMessages || state.isMutatingMessages)

                Button("标为未读") {
                    Task { await state.markSelectedMessages(unread: true) }
                }
                .keyboardShortcut("u", modifiers: [.command, .shift, .option])
                .disabled(!state.canMarkSelectedMessages || state.isMutatingMessages)

                Button("删除…") {
                    state.requestDeleteSelectedMessages()
                }
                .disabled(!state.canDeleteSelectedMessages || state.isMutatingMessages)
            }
        }

        Settings {
            SettingsView(state: state)
        }
    }
}
