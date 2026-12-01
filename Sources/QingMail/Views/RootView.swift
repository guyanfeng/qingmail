import SwiftUI

struct RootView: View {
    @ObservedObject var state: AppState

    var body: some View {
        HSplitView {
            if state.isSidebarVisible {
                SidebarView(state: state)
                    .frame(minWidth: 180, idealWidth: 196, maxWidth: 260)
            }

            MessageListView(state: state)
                .frame(minWidth: 300, idealWidth: 360, maxWidth: 460)

            MessageDetailView(state: state)
                .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.pane)
        .background(WindowConfigurator())
        #if DEBUG
        .onAppear {
            DebugSnapshot.attach(state)
        }
        #endif
        .sheet(isPresented: $state.showingAddAccount) {
            AddAccountView(state: state)
        }
        .alert(
            deletionTitle,
            isPresented: Binding(
                get: { state.messageDeletionRequest != nil },
                set: { if !$0 { state.cancelMessageDeletion() } }
            ),
            presenting: state.messageDeletionRequest
        ) { _ in
            Button("删除", role: .destructive) {
                Task { await state.confirmDeleteSelectedMessages() }
            }
            Button("取消", role: .cancel) {
                state.cancelMessageDeletion()
            }
        } message: { request in
            Text(deletionMessage(request))
        }
    }

    private var deletionTitle: String {
        let count = state.messageDeletionRequest?.actionableCount ?? 0
        return count == 1 ? "删除这封邮件？" : "删除 \(count) 封邮件？"
    }

    private func deletionMessage(_ request: MessageDeletionRequest) -> String {
        var lines: [String] = []
        if request.imapCount > 0 {
            lines.append(
                "\(request.imapCount) 封邮件将移到服务器废纸篓，此操作会同步到其他邮件客户端。"
            )
        }
        if request.localCopyCount > 0 {
            lines.append("\(request.localCopyCount) 封本地副本会从本机删除。")
        }
        if request.unsupportedCount > 0 {
            lines.append(
                "\(request.unsupportedCount) 封 POP3 邮件不支持同步删除，将保持原样。"
            )
        }
        return lines.joined(separator: "\n")
    }
}
