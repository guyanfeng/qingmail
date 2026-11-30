import AppKit
import SwiftUI

struct MessageDetailView: View {
    @ObservedObject var state: AppState
    @StateObject private var local = MessageDetailLocalState()

    var body: some View {
        Group {
            if state.selectedMessages.count > 1 {
                multipleSelectionState
            } else if let message = state.selectedMessage {
                detail(message)
            } else {
                emptyState
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.pane)
        .alert(
            local.attachmentAlert?.title ?? "附件",
            isPresented: Binding(
                get: { local.attachmentAlert != nil },
                set: { if !$0 { local.attachmentAlert = nil } }
            ),
            presenting: local.attachmentAlert
        ) { alert in
            if let attachment = alert.attachmentToSave {
                Button("保存…") {
                    saveAttachment(attachment)
                }
            }
            Button("好", role: .cancel) {
                local.attachmentAlert = nil
            }
        } message: { alert in
            Text(alert.message)
        }
    }

    private func detail(_ message: MailMessage) -> some View {
        VStack(spacing: 0) {
            messageHeader(message)
                .padding(.horizontal, Theme.paneInset)
                .padding(.top, 24)
                .padding(.bottom, 18)

            Divider()
                .overlay(Theme.hairline)

            messageBody(message)
        }
        .task(id: message.id) {
            state.openMessage(message)
        }
    }

    private func messageHeader(_ message: MailMessage) -> some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(alignment: .top, spacing: 10) {
                Text(message.subject)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineSpacing(2)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 8)

                if message.isFlagged {
                    Image(systemName: "flag.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Color(nsColor: .systemOrange))
                        .padding(.top, 4)
                        .help("发件人已标记")
                }

                HStack(spacing: 3) {
                    Button {
                        Task {
                            await state.markMessage(message, unread: !message.isUnread)
                        }
                    } label: {
                        Image(systemName: message.isUnread ? "envelope.open" : "envelope.badge")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 25, height: 25)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.muted)
                    .disabled(
                        message.isLocalCopy
                            || accountCapability(message) != nil
                            || state.isMutatingMessages
                    )
                    .help(
                        message.isLocalCopy
                            ? "本地副本没有可同步的已读状态"
                            : accountCapability(message) != nil
                                ? "POP3 没有可同步的已读状态"
                                : message.isUnread ? "标为已读" : "标为未读"
                    )

                    Button {
                        state.requestDelete(message)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 25, height: 25)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.muted)
                    .disabled(
                        accountCapability(message) != nil
                            || state.isMutatingMessages
                    )
                    .help(
                        accountCapability(message) != nil
                            ? "POP3 邮件不支持同步删除"
                            : message.isLocalCopy ? "从本机删除本地副本" : "移到服务器废纸篓"
                    )
                }
            }

            HStack(alignment: .center, spacing: 10) {
                ZStack {
                    Circle()
                        .fill(Theme.avatar(message.sender.address))
                    Text(String(message.sender.shortName.prefix(1)).uppercased())
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(width: 34, height: 34)

                VStack(alignment: .leading, spacing: 2) {
                    Text(message.sender.displayName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        Text(message.sender.address)
                            .lineLimit(1)
                        if !message.recipients.isEmpty {
                            Text("· 发给 \(recipientSummary(message))")
                                .lineLimit(1)
                        }
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.muted)
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 3) {
                    Text(MailFormatting.detailDate(message.date))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.muted)
                    Text(message.accountEmail)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.muted)
                    if let capability = accountCapability(message) {
                        Text(capability)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.muted)
                    }
                }
            }

            if message.isLocalCopy {
                HStack(spacing: 6) {
                    Image(systemName: "archivebox")
                        .accessibilityHidden(true)
                    Text("仅本地副本 · 服务器已不再提供此邮件；清除缓存或删除账户后无法恢复。")
                }
                .font(.system(size: 11))
                .foregroundStyle(Theme.muted)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("仅本地副本")
                .accessibilityValue("服务器已不再提供此邮件；清除缓存或删除账户后无法恢复。")
            }
        }
    }

    private func messageBody(_ message: MailMessage) -> some View {
        VStack(spacing: 0) {
            if case .loaded(let body) = state.bodyStates[message.id], !body.attachments.isEmpty {
                attachmentSection(body.attachments, accountID: message.accountID)
                    .padding(.horizontal, Theme.paneInset)
                    .padding(.top, 16)
                    .padding(.bottom, 10)
            }

            bodyCard(message)
                .padding(.horizontal, Theme.paneInset)
                .padding(.top, hasAttachments(message) ? 10 : 16)
                .padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func bodyCard(_ message: MailMessage) -> some View {
        VStack(spacing: 0) {
            if case .loaded(let body) = state.bodyStates[message.id], body.hasRemoteImages {
                remoteStatus(message)
                Divider()
                    .overlay(Theme.paperHairline)
            }

            bodyContent(message)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Theme.paper)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Theme.paperBorder, lineWidth: 1)
        }
    }

    @ViewBuilder
    private func bodyContent(_ message: MailMessage) -> some View {
        switch state.bodyStates[message.id] {
        case .loading:
            statusMessage {
                ProgressView()
                    .controlSize(.small)
                Text("正在读取正文…")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.paperMuted)
            }

        case .failed(let error):
            statusMessage {
                Image(systemName: "envelope.open")
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(Theme.paperTertiary)
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.paperMuted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
                Button("重试") {
                    state.retryBody(for: message)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(Theme.accent)
            }

        case .loaded(let body):
            loadedBody(body, message: message)

        case nil:
            Color.clear
                .onAppear {
                    state.loadBodyIfNeeded(for: message)
                }
        }
    }

    @ViewBuilder
    private func loadedBody(_ body: ParsedMessageBody, message: MailMessage) -> some View {
        if body.hasVisibleContent {
            if let html = body.html, !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                MailWebView(
                    html: HTMLDocument.render(
                        html,
                        allowRemoteResources: state.remoteContentMessageIDs.contains(message.id)
                    ),
                    messageID: "\(message.id)-\(state.remoteContentMessageIDs.contains(message.id))"
                )
            } else if let plain = body.plain {
                ScrollView {
                    Text(plain)
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.paperInk)
                        .lineSpacing(5)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 28)
                        .padding(.top, 24)
                        .padding(.bottom, 32)
                }
            }
        } else {
            statusMessage {
                Image(systemName: "doc.text")
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(Theme.paperTertiary)
                Text("这封邮件没有可显示的正文")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.paperMuted)
            }
        }
    }

    private func statusMessage<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 11, content: content)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
    }

    private func remoteStatus(_ message: MailMessage) -> some View {
        HStack(spacing: 6) {
            Image(systemName: state.remoteContentMessageIDs.contains(message.id)
                  ? "photo.badge.checkmark"
                  : "photo.badge.arrow.down")
                .font(.system(size: 11))
            Text(state.remoteContentMessageIDs.contains(message.id)
                 ? "远程图片已加载"
                 : "远程图片已阻止")
                .font(.system(size: 11))
            Button(state.remoteContentMessageIDs.contains(message.id) ? "隐藏" : "显示") {
                state.toggleRemoteContent(for: message)
            }
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Theme.accent)

            Spacer()
        }
        .foregroundStyle(Theme.paperMuted)
        .padding(.horizontal, 16)
        .frame(height: 34)
        .background(Theme.paperHairline)
    }

    private func attachmentSection(
        _ attachments: [MailAttachment],
        accountID: UUID
    ) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("附件")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.muted)

            ForEach(attachments) { attachment in
                let isDangerous = AttachmentPolicy.isDangerous(
                    filename: attachment.filename,
                    contentType: attachment.contentType
                )
                HStack(spacing: 10) {
                    HStack(spacing: 10) {
                        Image(systemName: attachmentIcon(attachment.contentType))
                            .font(.system(size: 14, weight: .regular))
                            .foregroundStyle(Theme.muted)
                            .frame(width: 22)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(attachment.filename)
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(attachment.filename)
                            HStack(spacing: 4) {
                                Text(attachmentSize(attachment))
                                if isDangerous {
                                    Image(systemName: "exclamationmark.shield")
                                    Text("仅可保存")
                                }
                            }
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.muted)
                        }

                        Spacer(minLength: 8)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        guard !isDangerous else { return }
                        openAttachment(attachment, accountID: accountID)
                    }

                    HStack(spacing: 6) {
                        Button("打开") {
                            openAttachment(attachment, accountID: accountID)
                        }
                        .frame(minHeight: 24)
                        .disabled(isDangerous)
                        .help(isDangerous ? "此类文件可能运行程序，只能保存" : "打开附件")
                        .accessibilityHint(
                            isDangerous ? "此类文件可能运行程序，只能保存" : ""
                        )
                        .accessibilityValue(isDangerous ? "不可用" : "")

                        Button("保存…") {
                            saveAttachment(attachment)
                        }
                        .frame(minHeight: 24)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Theme.card)
                )
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Theme.hairline, lineWidth: 1)
                }
            }
        }
    }

    private func openAttachment(_ attachment: MailAttachment, accountID: UUID) {
        guard !AttachmentPolicy.isDangerous(
            filename: attachment.filename,
            contentType: attachment.contentType
        ) else {
            return
        }

        Task { @MainActor in
            do {
                try await AttachmentOpener.shared.open(
                    attachment,
                    accountID: accountID
                )
            } catch let error as AttachmentOpenError {
                switch error {
                case .noDefaultApplication:
                    local.attachmentAlert = AttachmentAlert(
                        title: "无法打开附件",
                        message: error.localizedDescription,
                        attachmentToSave: attachment
                    )
                case .unsafeAttachment:
                    local.attachmentAlert = AttachmentAlert(
                        title: "无法打开附件",
                        message: error.localizedDescription,
                        attachmentToSave: nil
                    )
                case .failed(let reason):
                    local.attachmentAlert = AttachmentAlert(
                        title: "无法打开附件",
                        message: "“\(attachment.filename)”无法打开：\(reason)",
                        attachmentToSave: nil
                    )
                }
            } catch {
                local.attachmentAlert = AttachmentAlert(
                    title: "无法打开附件",
                    message: "“\(attachment.filename)”无法打开：\(error.localizedDescription)",
                    attachmentToSave: nil
                )
            }
        }
    }

    private func saveAttachment(_ attachment: MailAttachment) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = AttachmentPolicy.sanitizedFilename(
            attachment.filename,
            fallback: "attachment"
        )
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                do {
                    try await AttachmentOpener.shared.save(attachment, to: url)
                } catch {
                    local.attachmentAlert = AttachmentAlert(
                        title: "无法保存附件",
                        message: "“\(attachment.filename)”保存失败：\(error.localizedDescription)",
                        attachmentToSave: nil
                    )
                }
            }
        }
    }

    private func attachmentIcon(_ contentType: String) -> String {
        let type = contentType.lowercased()
        if type.hasPrefix("image/") {
            return "photo"
        }
        if type.contains("pdf") {
            return "doc.richtext"
        }
        if type.contains("sheet") || type.contains("excel") || type.contains("spreadsheet") {
            return "tablecells"
        }
        return "doc"
    }

    private func attachmentSize(_ attachment: MailAttachment) -> String {
        if attachment.data.count < 1024 {
            return "\(attachment.data.count) B"
        }
        let formatted = MailFormatting.fileSize(attachment.data.count)
        return formatted.isEmpty ? "\(attachment.data.count) B" : formatted
    }

    private func hasAttachments(_ message: MailMessage) -> Bool {
        if case .loaded(let body) = state.bodyStates[message.id] {
            return !body.attachments.isEmpty
        }
        return false
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Theme.accentSoft)
                    .frame(width: 58, height: 58)
                Image(systemName: "envelope.open")
                    .font(.system(size: 23, weight: .light))
                    .foregroundStyle(Theme.accent)
            }

            VStack(spacing: 5) {
                Text(state.accounts.isEmpty ? "安静地读信" : "选一封邮件")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Theme.muted)
                Text(state.accounts.isEmpty
                     ? "轻邮只保留查看收件箱这一件事。"
                     : "选择一封邮件阅读。IMAP 邮件会同步已读状态，POP3 邮件保持只读。")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center)
            }

            if state.accounts.isEmpty {
                Button("添加邮箱") {
                    state.showingAddAccount = true
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .tint(Theme.accent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var multipleSelectionState: some View {
        let messages = state.selectedMessages
        let readableCount = messages.filter { message in
            !message.isLocalCopy
                && state.accounts.first(where: {
                    $0.id == message.accountID && $0.mailProtocol == .imap
                }) != nil
        }.count
        let deletableCount = messages.filter { message in
            message.isLocalCopy
                || state.accounts.first(where: { $0.id == message.accountID })?.mailProtocol == .imap
        }.count
        return VStack(spacing: 18) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Theme.accentSoft)
                    .frame(width: 58, height: 58)
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 23, weight: .light))
                    .foregroundStyle(Theme.accent)
            }

            VStack(spacing: 5) {
                Text("已选择 \(messages.count) 封邮件")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Theme.ink)
                Text(
                    readableCount > 0
                        ? "批量修改会同步到 IMAP 服务器。"
                        : "选中的邮件不支持同步修改已读状态。"
                )
                .font(.system(size: 11))
                .foregroundStyle(Theme.muted)
            }

            HStack(spacing: 8) {
                Button("标为已读") {
                    Task { await state.markSelectedMessages(unread: false) }
                }
                .disabled(readableCount == 0 || state.isMutatingMessages)

                Button("标为未读") {
                    Task { await state.markSelectedMessages(unread: true) }
                }
                .disabled(readableCount == 0 || state.isMutatingMessages)

                Button("删除…") {
                    state.requestDeleteSelectedMessages()
                }
                .disabled(deletableCount == 0 || state.isMutatingMessages)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            if state.isMutatingMessages {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("正在更新服务器…")
                }
                .font(.system(size: 11))
                .foregroundStyle(Theme.muted)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func recipientSummary(_ message: MailMessage) -> String {
        let names = message.recipients.prefix(2).map(\.shortName)
        let joined = names.joined(separator: "、")
        if message.recipients.count > 2 {
            return joined + " 等 \(message.recipients.count) 人"
        }
        return joined
    }

    private func accountCapability(_ message: MailMessage) -> String? {
        guard state.accounts.first(where: { $0.id == message.accountID })?.mailProtocol == .pop3 else {
            return nil
        }
        return "POP3 · 未读/旗标/已回复不可用"
    }
}

@MainActor
private final class MessageDetailLocalState: ObservableObject {
    @Published var attachmentAlert: AttachmentAlert?
}

private struct AttachmentAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let attachmentToSave: MailAttachment?
}
