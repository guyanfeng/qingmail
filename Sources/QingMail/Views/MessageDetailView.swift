import AppKit
import SwiftUI

struct MessageDetailView: View {
    @ObservedObject var state: AppState
    @Environment(\.colorScheme) private var systemColorScheme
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
        .background(showsReadingPaper ? paperColor : Theme.pane)
        .environment(\.colorScheme, effectiveColorScheme)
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

    private var showsReadingPaper: Bool {
        state.selectedMessages.count <= 1 && state.selectedMessage != nil
    }

    private var chromeIsLight: Bool {
        switch state.readingTheme {
        case .alwaysLight:
            return true
        case .followSystem:
            return systemColorScheme != .dark
        }
    }

    private var htmlPaperIsLight: Bool {
        if chromeIsLight {
            return true
        }
        guard let message = state.selectedMessage,
              case .loaded(let body) = state.bodyStates[message.id],
              let html = body.html,
              !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        return !HTMLDocument.supportsDarkPaper(html)
    }

    private var usesEmbeddedLightPaperCard: Bool {
        !chromeIsLight && htmlPaperIsLight
    }

    private var effectiveColorScheme: ColorScheme {
        showsReadingPaper
            ? (chromeIsLight ? .light : .dark)
            : systemColorScheme
    }

    private var paperColor: Color {
        Theme.paper(isLight: chromeIsLight)
    }

    private var paperInkColor: Color {
        Theme.paperInk(isLight: chromeIsLight)
    }

    private var paperMutedColor: Color {
        Theme.paperMuted(isLight: chromeIsLight)
    }

    private var paperTertiaryColor: Color {
        Theme.paperTertiary(isLight: chromeIsLight)
    }

    private var paperHairlineColor: Color {
        Theme.paperHairline(isLight: chromeIsLight)
    }

    private func detail(_ message: MailMessage) -> some View {
        VStack(spacing: 0) {
            messageHeader(message)
                .padding(.horizontal, Theme.paneInset)
                .padding(.top, 20)
                .padding(.bottom, 16)

            Rectangle()
                .fill(paperHairlineColor)
                .frame(height: 1)

            messageBody(message)
        }
        .task(id: message.id) {
            state.openMessage(message)
        }
    }

    private func messageHeader(_ message: MailMessage) -> some View {
        let markDisabled = message.isLocalCopy
            || accountCapability(message) != nil
            || state.isMutatingMessages
        let deleteDisabled = accountCapability(message) != nil
            || state.isMutatingMessages

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                Text(message.subject)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(paperInkColor)
                    .lineSpacing(2)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 8)

                HStack(spacing: 4) {
                    HoverIconButton(
                        systemImage: message.isUnread ? "envelope.open" : "envelope.badge",
                        size: 28,
                        iconSize: 12.5,
                        isDisabled: markDisabled,
                        foreground: paperMutedColor,
                        hoverForeground: paperInkColor,
                        helpText: message.isLocalCopy
                            ? "本地副本没有可同步的已读状态"
                            : accountCapability(message) != nil
                                ? "POP3 没有可同步的已读状态"
                                : message.isUnread ? "标为已读" : "标为未读",
                        accessibilityLabel: message.isUnread ? "标为已读" : "标为未读"
                    ) {
                        Task {
                            await state.markMessage(message, unread: !message.isUnread)
                        }
                    }

                    HoverIconButton(
                        systemImage: "trash",
                        size: 28,
                        iconSize: 12.5,
                        isDestructive: true,
                        isDisabled: deleteDisabled,
                        foreground: paperMutedColor,
                        hoverForeground: paperInkColor,
                        helpText: accountCapability(message) != nil
                            ? "POP3 邮件不支持同步删除"
                            : message.isLocalCopy ? "从本机删除本地副本" : "移到服务器废纸篓",
                        accessibilityLabel: "删除邮件"
                    ) {
                        state.requestDelete(message)
                    }
                }
            }

            HStack(alignment: .center, spacing: 10) {
                ZStack {
                    Circle()
                        .fill(Theme.avatar(message.sender.address, isLight: chromeIsLight))
                    Text(String(message.sender.shortName.prefix(1)).uppercased())
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.avatarInk(isLight: chromeIsLight))
                }
                .frame(width: 34, height: 34)

                VStack(alignment: .leading, spacing: 3) {
                    Text(message.sender.displayName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(paperInkColor)
                        .textSelection(.enabled)
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        Text(message.sender.address)
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(message.sender.address)
                            .layoutPriority(1)
                        if !message.recipients.isEmpty {
                            Text("· 发给 \(recipientSummary(message))")
                                .lineLimit(1)
                        }
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(paperMutedColor)
                }

                Spacer(minLength: 12)

                VStack(alignment: .trailing, spacing: 3) {
                    HStack(spacing: 5) {
                        if message.isFlagged {
                            Image(systemName: "flag.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.warning)
                                .help("已标记")
                        }
                        Text(MailFormatting.detailDate(message.date))
                            .font(.system(size: 12, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(paperMutedColor)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Text(message.accountEmail)
                        .font(.system(size: 11.5))
                        .foregroundStyle(paperMutedColor)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    if let capability = accountCapability(message) {
                        Text(capability)
                            .font(.system(size: 11.5))
                            .foregroundStyle(paperMutedColor)
                            .lineLimit(1)
                    }
                }
            }

            if message.isLocalCopy {
                HStack(spacing: 6) {
                    Image(systemName: "archivebox")
                        .accessibilityHidden(true)
                    Text("仅本地副本 · 服务器已不再提供此邮件；清除缓存或删除账户后无法恢复。")
                }
                .font(.system(size: 11.5))
                .foregroundStyle(paperMutedColor)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("仅本地副本")
                .accessibilityValue("服务器已不再提供此邮件；清除缓存或删除账户后无法恢复。")
            }
        }
    }

    private func messageBody(_ message: MailMessage) -> some View {
        VStack(spacing: 0) {
            if case .loaded(let body) = state.bodyStates[message.id], !body.attachments.isEmpty {
                attachmentSection(
                    body.attachments,
                    accountID: message.accountID,
                    messageID: message.id
                )
                .padding(.horizontal, Theme.paneInset)
                .padding(.top, 14)
                .padding(.bottom, 10)

                Rectangle()
                    .fill(paperHairlineColor)
                    .frame(height: 1)
            }

            bodyContent(message)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func bodyContent(_ message: MailMessage) -> some View {
        VStack(spacing: 0) {
            if case .loaded(let body) = state.bodyStates[message.id], body.hasRemoteImages {
                remoteStatus(message)
                Rectangle()
                    .fill(paperHairlineColor)
                    .frame(height: 1)
            }

            bodyStateContent(message)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func bodyStateContent(_ message: MailMessage) -> some View {
        switch state.bodyStates[message.id] {
        case .loading:
            statusMessage {
                ProgressView()
                    .controlSize(.small)
                Text("正在读取正文…")
                    .font(.system(size: 12))
                    .foregroundStyle(paperMutedColor)
            }

        case .failed(let error):
            statusMessage {
                Image(systemName: "envelope.open")
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(paperTertiaryColor)
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(paperMutedColor)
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
                let remoteAllowed = state.remoteContentMessageIDs.contains(message.id)
                let appearance: HTMLDocument.Appearance =
                    HTMLDocument.supportsDarkPaper(html) ? .automatic : .light
                let webView = MailWebView(
                    html: HTMLDocument.render(
                        html,
                        allowRemoteResources: remoteAllowed,
                        appearance: appearance
                    ),
                    messageID: message.id,
                    remoteResourcesAllowed: remoteAllowed,
                    isDarkPaper: !htmlPaperIsLight
                )
                if usesEmbeddedLightPaperCard {
                    webView
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(Theme.paperBorder, lineWidth: 1)
                        )
                        .padding(.horizontal, Theme.paneInset)
                        .padding(.top, 14)
                        .padding(.bottom, 16)
                } else {
                    webView
                }
            } else if let plain = body.plain {
                ScrollView {
                    Text(plain)
                        .font(.system(size: 14))
                        .foregroundStyle(paperInkColor)
                        .lineSpacing(6)
                        .textSelection(.enabled)
                        .frame(maxWidth: 680, alignment: .leading)
                        .padding(.horizontal, Theme.paneInset)
                        .padding(.top, 20)
                        .padding(.bottom, 32)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        } else {
            statusMessage {
                Image(systemName: "doc.text")
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(paperTertiaryColor)
                Text("这封邮件没有可显示的正文")
                    .font(.system(size: 12))
                    .foregroundStyle(paperMutedColor)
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
                .font(.system(size: 11.5))
            Text(state.remoteContentMessageIDs.contains(message.id)
                 ? "远程图片已加载"
                 : "远程图片已阻止")
                .font(.system(size: 11.5))
            Button(state.remoteContentMessageIDs.contains(message.id) ? "隐藏" : "显示") {
                state.toggleRemoteContent(for: message)
            }
            .buttonStyle(.plain)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(Theme.accent)

            Spacer()
        }
        .foregroundStyle(paperMutedColor)
        .padding(.horizontal, Theme.paneInset)
        .frame(height: 34)
        .background(paperHairlineColor)
    }

    private func attachmentSection(
        _ attachments: [MailAttachment],
        accountID: UUID,
        messageID: String
    ) -> some View {
        let isExpanded = local.expandedAttachmentMessageIDs.contains(messageID)
        let hasMore = attachments.count > 2
        let visibleAttachments = (hasMore && !isExpanded)
            ? Array(attachments.prefix(2))
            : attachments

        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("附件 · \(attachments.count)")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(paperMutedColor)

                Spacer()

                if hasMore {
                    Button(isExpanded ? "收起" : "展开全部 \(attachments.count) 个") {
                        if isExpanded {
                            local.expandedAttachmentMessageIDs.remove(messageID)
                        } else {
                            local.expandedAttachmentMessageIDs.insert(messageID)
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.accent)
                }
            }

            ForEach(Array(visibleAttachments.enumerated()), id: \.element.id) { index, attachment in
                if index > 0 {
                    Rectangle()
                        .fill(paperHairlineColor)
                        .frame(height: 1)
                }

                let isDangerous = AttachmentPolicy.isDangerous(
                    filename: attachment.filename,
                    contentType: attachment.contentType
                )
                let isUnavailable = !attachment.isAvailable
                let unavailableReason = attachment.unavailableReason ?? "附件内容不可用"
                let canOpen = !isDangerous && !isUnavailable
                let canSave = !isUnavailable
                let isHovered = local.hoveredAttachmentID == attachment.id
                HStack(spacing: 10) {
                    HStack(spacing: 10) {
                        Image(systemName: attachmentIcon(attachment.contentType))
                            .font(.system(size: 14, weight: .regular))
                            .foregroundStyle(paperMutedColor)
                            .frame(width: 22)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(attachment.filename)
                                .font(.system(size: 12.5))
                                .foregroundStyle(paperInkColor)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(canOpen ? "双击打开：\(attachment.filename)" : attachment.filename)
                            HStack(spacing: 4) {
                                if isUnavailable {
                                    Image(systemName: "exclamationmark.triangle")
                                    Text("内容不可用 · \(unavailableReason)")
                                } else {
                                    Text(attachmentSize(attachment))
                                }
                                if isDangerous && !isUnavailable {
                                    Image(systemName: "exclamationmark.shield")
                                    Text("仅可保存")
                                }
                            }
                            .font(.system(size: 12))
                            .foregroundStyle(paperMutedColor)
                            .help(isUnavailable ? unavailableReason : "")
                        }

                        Spacer(minLength: 8)
                    }
                    .contentShape(Rectangle())
                    .help(canOpen ? "双击打开：\(attachment.filename)" : "")
                    .onTapGesture(count: 2) {
                        guard canOpen else { return }
                        openAttachment(attachment, accountID: accountID)
                    }

                    HStack(spacing: 6) {
                        Button("打开") {
                            openAttachment(attachment, accountID: accountID)
                        }
                        .frame(minHeight: 24)
                        .disabled(!canOpen)
                        .help(
                            isUnavailable
                                ? unavailableReason
                                : isDangerous
                                    ? "此类文件可能运行程序，只能保存"
                                    : "打开附件"
                        )
                        .accessibilityHint(
                            isUnavailable
                                ? unavailableReason
                                : isDangerous
                                    ? "此类文件可能运行程序，只能保存"
                                    : ""
                        )
                        .accessibilityValue(!canOpen ? "不可用" : "")

                        Button("保存…") {
                            saveAttachment(attachment)
                        }
                        .frame(minHeight: 24)
                        .disabled(!canSave)
                        .help(isUnavailable ? unavailableReason : "保存附件")
                        .accessibilityHint(isUnavailable ? unavailableReason : "")
                        .accessibilityValue(isUnavailable ? "不可用" : "")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovered ? Theme.rowHover : Color.clear)
                )
                .onHover { hovering in
                    if hovering {
                        local.hoveredAttachmentID = attachment.id
                    } else if local.hoveredAttachmentID == attachment.id {
                        local.hoveredAttachmentID = nil
                    }
                }
            }
        }
    }

    private func openAttachment(_ attachment: MailAttachment, accountID: UUID) {
        guard attachment.isAvailable else {
            local.attachmentAlert = AttachmentAlert(
                title: "无法打开附件",
                message: "“\(attachment.filename)”内容不可用：\(attachment.unavailableReason ?? "附件内容不可用")",
                attachmentToSave: nil
            )
            return
        }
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
                case .unavailableAttachment:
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
        guard attachment.isAvailable else {
            local.attachmentAlert = AttachmentAlert(
                title: "无法保存附件",
                message: "“\(attachment.filename)”内容不可用：\(attachment.unavailableReason ?? "附件内容不可用")",
                attachmentToSave: nil
            )
            return
        }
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
                .tint(Theme.accentFill)
                .foregroundStyle(Theme.onAccent)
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

                Button(role: .destructive) {
                    state.requestDeleteSelectedMessages()
                } label: {
                    Text("删除…")
                        .foregroundStyle(deletableCount > 0 ? Theme.destructive : Theme.muted)
                }
                .tint(Theme.destructive)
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
    @Published var expandedAttachmentMessageIDs: Set<String> = []
    @Published var hoveredAttachmentID: String?

    init() {
        #if DEBUG
        if ProcessInfo.processInfo.environment["QINGMAIL_SNAPSHOT_EXPAND_ATTACHMENTS"] == "1" {
            expandedAttachmentMessageIDs.insert(
                "5B0E3ED8-C68D-4EE8-B56A-19C906E3C22A:INBOX:9031"
            )
        }
        #endif
    }
}

private struct AttachmentAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let attachmentToSave: MailAttachment?
}
