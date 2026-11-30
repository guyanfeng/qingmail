import SwiftUI

struct RootView: View {
    @ObservedObject var state: AppState

    var body: some View {
        HStack(spacing: 0) {
            SidebarView(state: state)
                .frame(width: 184)

            Rectangle()
                .fill(Theme.hairline)
                .frame(width: 1)

            MessageListView(state: state)
                .frame(minWidth: 320, idealWidth: 384, maxWidth: 384)

            Rectangle()
                .fill(Theme.hairline)
                .frame(width: 1)

            MessageDetailView(state: state)
                .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.pane)
        .background(WindowConfigurator())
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
