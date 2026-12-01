import SwiftUI

struct AccountForm: View {
    enum Mode {
        case create
        case edit
    }

    @Binding var draft: AccountDraft
    let mode: Mode
    let isBusy: Bool
    var onReauthorize: (() -> Void)? = nil
    var isAwaitingMicrosoftLogin = false
    var microsoftOAuthConfigured = true

    @StateObject private var local = AccountFormLocalState()

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            field("显示名称") {
                textInput(
                    "例如：工作邮箱",
                    text: $draft.displayName,
                    contentType: .name
                )
            }

            field("邮箱地址") {
                if mode == .create {
                    textInput(
                        "name@example.com",
                        text: $draft.email,
                        contentType: .emailAddress
                    )
                    .onChange(of: draft.email) { _, newValue in
                        guard mode == .create else { return }
                        if AccountFormHints.isMicrosoftDomain(newValue) {
                            draft.authentication = .microsoftOAuth2
                            draft.password = ""
                            draft.applyFixedOAuthEndpoint()
                        } else {
                            draft.authentication = .password
                            updateSuggestedHost(for: newValue)
                        }
                    }
                } else {
                    readOnlyValue(draft.email)
                }
            }

            HStack(alignment: .top, spacing: 12) {
                if mode == .create {
                    field("协议") {
                        Menu {
                            ForEach(MailProtocol.allCases) { mailProtocol in
                                Button {
                                    draft.mailProtocol = mailProtocol
                                } label: {
                                    if draft.mailProtocol == mailProtocol {
                                        Label(mailProtocol.displayName, systemImage: "checkmark")
                                    } else {
                                        Text(mailProtocol.displayName)
                                    }
                                }
                            }
                        } label: {
                            HStack {
                                Text(draft.mailProtocol.displayName)
                                    .font(.system(size: 13))
                                    .foregroundStyle(Theme.ink)
                                Spacer()
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(Theme.muted)
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 34)
                            .background(inputBackground)
                            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .frame(height: 34)
                    }
                    .frame(width: 142)
                    .onChange(of: draft.mailProtocol) { oldValue, newValue in
                        updateSuggestedConnection(from: oldValue, to: newValue)
                    }
                } else {
                    field("协议") {
                        readOnlyValue("\(draft.mailProtocol.displayName) · 创建后不可修改")
                    }
                    .frame(width: 170)
                }

                if draft.authentication == .microsoftOAuth2 {
                    field("\(draft.mailProtocol.displayName) 服务器（TLS）") {
                        readOnlyValue(MailAccount.microsoftOAuthHost)
                    }

                    field("TLS 端口") {
                        readOnlyValue(String(draft.mailProtocol.defaultPort))
                    }
                    .frame(width: 76)
                } else {
                    field("\(draft.mailProtocol.displayName) 服务器（TLS）") {
                        textInput(
                            draft.mailProtocol == .imap ? "imap.example.com" : "pop.example.com",
                            text: $draft.host,
                            contentType: .URL
                        )
                    }

                    field("TLS 端口") {
                        textInput(
                            String(draft.mailProtocol.defaultPort),
                            text: $draft.port,
                            contentType: nil
                        )
                        .frame(width: 76)
                    }
                    .frame(width: 76)
                }
            }

            if draft.authentication == .microsoftOAuth2 {
                oauthAuthenticationStatus
            } else {
                field(mode == .create ? "密码或授权码" : "新密码") {
                    SecureField(
                        mode == .create ? "邮箱客户端授权码" : "留空则保留原密码",
                        text: $draft.password
                    )
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .background(inputBackground)
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "key")
                        .font(.system(size: 11))
                        .padding(.top, 1)
                    Text(AccountFormHints.providerHint(
                        for: draft.email,
                        mailProtocol: draft.mailProtocol
                    ))
                    .font(.system(size: 11))
                    .lineSpacing(1.5)
                }

                if draft.mailProtocol == .pop3 {
                    Text("POP3 只显示收件箱，不支持未读、旗标和已回复；轻邮不会删除服务器邮件。部分服务商或其他 POP 客户端可能按自己的设置处理已收取邮件，可在服务商网页设置中确认。")
                        .font(.system(size: 11))
                        .lineSpacing(1.5)
                        .padding(.leading, 17)
                }
            }
            .foregroundStyle(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 11))
                Text(securityNote)
                    .font(.system(size: 11))
                    .lineSpacing(1)
            }
            .foregroundStyle(Theme.muted)
        }
        .disabled(isBusy)
        .onAppear {
            guard mode == .create else { return }
            draft.applyFixedOAuthEndpoint()
            local.lastSuggestedHost = AccountFormHints.suggestedHost(
                for: draft.email,
                mailProtocol: draft.mailProtocol
            )
        }
    }

    @ViewBuilder
    private var oauthAuthenticationStatus: some View {
        field("Microsoft 登录") {
            HStack(spacing: 10) {
                Image(systemName: "person.badge.key")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.muted)
                Text(oauthStatusText)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.ink)
                Spacer()
                if mode == .edit, let onReauthorize {
                    Button("重新授权…", action: onReauthorize)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .frame(minHeight: 24)
                        .disabled(!microsoftOAuthConfigured)
                        .help(microsoftOAuthConfigured ? "" : "此版本未配置 Microsoft 登录")
                }
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 34)
        }
    }

    private var oauthStatusText: String {
        if isAwaitingMicrosoftLogin {
            return "正在等待 Microsoft 登录…"
        }
        if !microsoftOAuthConfigured {
            return "此版本未配置 Microsoft 登录"
        }
        return mode == .create
            ? "使用 Microsoft 登录连接此邮箱。"
            : "此账户通过 Microsoft 登录连接。"
    }

    private var securityNote: String {
        if draft.authentication == .microsoftOAuth2 {
            return "仅使用 TLS 连接。登录由 Microsoft 完成，轻邮只在钥匙串中保存刷新令牌。"
        }
        return "仅使用 TLS 连接。密码只保存在本机钥匙串，不会写入配置文件。"
    }

    private func updateSuggestedHost(for email: String) {
        guard mode == .create else { return }
        guard draft.authentication == .password else { return }
        let suggestion = AccountFormHints.suggestedHost(
            for: email,
            mailProtocol: draft.mailProtocol
        )
        if draft.host.isEmpty || draft.host == local.lastSuggestedHost {
            draft.host = suggestion
        }
        local.lastSuggestedHost = suggestion
    }

    private func updateSuggestedConnection(from oldValue: MailProtocol, to newValue: MailProtocol) {
        guard mode == .create else { return }
        if draft.authentication == .microsoftOAuth2 {
            draft.applyFixedOAuthEndpoint()
            return
        }
        let previousSuggestion = AccountFormHints.suggestedHost(
            for: draft.email,
            mailProtocol: oldValue
        )
        let nextSuggestion = AccountFormHints.suggestedHost(
            for: draft.email,
            mailProtocol: newValue
        )
        if draft.host.isEmpty
            || draft.host == previousSuggestion
            || draft.host == local.lastSuggestedHost {
            draft.host = nextSuggestion
        }
        local.lastSuggestedHost = nextSuggestion
        if draft.port.isEmpty || Int(draft.port) == oldValue.defaultPort {
            draft.port = String(newValue.defaultPort)
        }
    }

    private func field<Content: View>(
        _ label: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.muted)
            content()
        }
    }

    private func textInput(
        _ placeholder: String,
        text: Binding<String>,
        contentType: NSTextContentType?
    ) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .textContentType(contentType)
            .autocorrectionDisabled()
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(inputBackground)
    }

    private func readOnlyValue(_ value: String) -> some View {
        Text(value)
            .font(.system(size: 13))
            .foregroundStyle(Theme.muted)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Theme.readOnlyFill)
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(Theme.hairline.opacity(0.6), lineWidth: 1)
                    }
            )
    }

    private var inputBackground: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Theme.card)
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(Theme.hairline, lineWidth: 1)
            }
    }
}

@MainActor
private final class AccountFormLocalState: ObservableObject {
    @Published var lastSuggestedHost = ""
}

private enum AccountFormHints {
    static func isMicrosoftDomain(_ email: String) -> Bool {
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let domain = trimmed.split(separator: "@").last.map(String.init)?.lowercased() else {
            return false
        }
        return ["msn.com", "outlook.com", "hotmail.com", "live.com"].contains(domain)
    }

    static func suggestedHost(for email: String, mailProtocol: MailProtocol) -> String {
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let domain = trimmed.split(separator: "@").last.map(String.init)?.lowercased() else {
            return ""
        }

        switch (mailProtocol, domain) {
        case (.imap, "gmail.com"), (.imap, "googlemail.com"):
            return "imap.gmail.com"
        case (.imap, "qq.com"):
            return "imap.qq.com"
        case (.imap, "163.com"):
            return "imap.163.com"
        case (.imap, "126.com"):
            return "imap.126.com"
        case (.imap, "icloud.com"), (.imap, "me.com"), (.imap, "mac.com"):
            return "imap.mail.me.com"
        case (.imap, "yahoo.com"):
            return "imap.mail.yahoo.com"
        case (.imap, "fastmail.com"):
            return "imap.fastmail.com"
        case (.imap, "msn.com"), (.imap, "outlook.com"), (.imap, "hotmail.com"), (.imap, "live.com"):
            return "outlook.office365.com"
        case (.pop3, "gmail.com"), (.pop3, "googlemail.com"):
            return "pop.gmail.com"
        case (.pop3, "qq.com"):
            return "pop.qq.com"
        case (.pop3, "163.com"):
            return "pop.163.com"
        case (.pop3, "126.com"):
            return "pop.126.com"
        case (.pop3, "icloud.com"), (.pop3, "me.com"), (.pop3, "mac.com"):
            return "pop.mail.me.com"
        case (.pop3, "yahoo.com"):
            return "pop.mail.yahoo.com"
        case (.pop3, "fastmail.com"):
            return "pop.fastmail.com"
        case (.pop3, "msn.com"), (.pop3, "outlook.com"), (.pop3, "hotmail.com"), (.pop3, "live.com"):
            return "outlook.office365.com"
        case (.imap, _):
            return "imap.\(domain)"
        case (.pop3, _):
            return "pop.\(domain)"
        }
    }

    static func providerHint(for email: String, mailProtocol: MailProtocol) -> String {
        let domain = email.split(separator: "@").last.map(String.init)?.lowercased() ?? ""
        switch domain {
        case "gmail.com", "googlemail.com":
            return "Gmail 需要先开启两步验证，再生成「应用专用密码」，不要填 Google 登录密码。"
        case "qq.com":
            return "QQ 邮箱需在网页版设置中开启 \(mailProtocol.displayName) 服务，并使用生成的授权码。"
        case "163.com", "126.com":
            return "网易邮箱需开启 \(mailProtocol.displayName) 服务，并使用客户端授权码。"
        case "icloud.com", "me.com", "mac.com":
            return "iCloud 需使用 Apple ID 的「App 专用密码」。"
        case "msn.com", "outlook.com", "hotmail.com", "live.com":
            return "Microsoft 个人邮箱将使用 Microsoft 登录；请先在 Outlook 网页版启用 \(mailProtocol.displayName)。"
        default:
            return "请使用邮箱提供的 \(mailProtocol.displayName) 密码或授权码；多数服务商不允许直接使用网页登录密码。"
        }
    }
}
