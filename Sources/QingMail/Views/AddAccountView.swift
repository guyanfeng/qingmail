import SwiftUI

struct AddAccountView: View {
    @ObservedObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    @StateObject private var local = AddAccountFormState()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.bottom, 22)

            AccountForm(
                draft: $local.draft,
                mode: .create,
                isBusy: local.isConnecting,
                isAwaitingMicrosoftLogin: local.isAwaitingMicrosoftLogin,
                microsoftOAuthConfigured: state.isMicrosoftOAuthConfigured
            )

            if let errorMessage = local.errorMessage {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.warning)
                        .padding(.top, 1)
                    Text(errorMessage)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Theme.warningSoft)
                        .overlay {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(Theme.warningBorder, lineWidth: 1)
                        }
                )
                .padding(.top, 14)
            }

            HStack {
                Button(
                    local.isAwaitingMicrosoftLogin
                        ? "取消登录"
                        : (local.isConnecting ? "取消验证" : "取消")
                ) {
                    if local.isConnecting {
                        local.cancelVerification()
                        state.cancelMicrosoftAuthorization()
                        return
                    }
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.plain)
                .foregroundStyle(Theme.muted)
                .padding(.horizontal, 8)
                .frame(height: 32)
                .contentShape(Rectangle())

                Spacer()

                Button(action: connect) {
                    HStack(spacing: 7) {
                        if local.isConnecting {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.72)
                        }
                        Text(
                            local.isConnecting
                                ? (local.draft.authentication == .microsoftOAuth2
                                    ? "正在登录…"
                                    : "正在验证…")
                                : connectButtonTitle
                        )
                        .font(.system(size: 12.5, weight: .medium))
                    }
                    .foregroundStyle(Theme.onAccent.opacity(canSubmit && !local.isConnecting ? 1 : 0.78))
                    .padding(.horizontal, 16)
                    .frame(minWidth: 120, minHeight: 32)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(
                                canSubmit && !local.isConnecting
                                    ? Theme.accentFill
                                    : Theme.accentFill.opacity(0.38)
                            )
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!canSubmit || local.isConnecting)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 20)
        }
        .padding(24)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.pane)
        .onDisappear {
            local.cancelVerification()
            state.cancelMicrosoftAuthorization()
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 13) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Theme.accentFill)
                Image(systemName: "envelope.open.fill")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(Theme.onAccent)
            }
            .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 3) {
                Text("连接邮箱")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text("通过 TLS 读取收件箱，支持 IMAP 与 POP3。")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.muted)
            }

            Spacer()
        }
    }

    private var canSubmit: Bool {
        local.draft.email.contains("@")
            && (local.draft.authentication == .password
                ? !local.draft.password.isEmpty
                : state.isMicrosoftOAuthConfigured)
            && !local.draft.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && Int(local.draft.port) != nil
    }

    private var connectButtonTitle: String {
        local.draft.authentication == .microsoftOAuth2
            ? "使用 Microsoft 登录"
            : "连接并添加"
    }

    private func connect() {
        guard let account = local.draft.makeAccount() else {
            local.errorMessage = "请检查邮箱地址、服务器和端口。"
            return
        }
        if account.authentication == .password, local.draft.password.isEmpty {
            local.errorMessage = "请输入密码或邮箱授权码。"
            return
        }
        if account.authentication == .microsoftOAuth2,
           !state.isMicrosoftOAuthConfigured {
            local.errorMessage = "此版本未配置 Microsoft 登录"
            return
        }

        let token = local.beginVerification()
        let password = local.draft.password

        local.verificationTask = Task { @MainActor in
            do {
                let credential: MailCredential
                let authorization: MicrosoftOAuthAuthorization?
                if account.authentication == .microsoftOAuth2 {
                    local.isAwaitingMicrosoftLogin = true
                    let result = try await state.authorizeMicrosoftAccount(account)
                    local.isAwaitingMicrosoftLogin = false
                    guard !Task.isCancelled, local.isCurrent(token) else { return }
                    authorization = result
                    credential = .oauthAccessToken(result.accessToken)
                } else {
                    authorization = nil
                    credential = .password(password)
                }

                try await state.verifyAccount(account, credential: credential)
                guard !Task.isCancelled, local.isCurrent(token) else {
                    return
                }
                try await state.addAccount(
                    account,
                    password: account.authentication == .password ? password : nil,
                    microsoftAuthorization: authorization
                )
                guard local.isCurrent(token) else { return }
                local.finishVerification(token)
                dismiss()
            } catch {
                local.isAwaitingMicrosoftLogin = false
                guard !Task.isCancelled, local.isCurrent(token) else { return }
                local.failVerification(token, error: error)
            }
        }
    }
}

@MainActor
private final class AddAccountFormState: ObservableObject {
    @Published var draft = AccountDraft()
    @Published var isConnecting = false
    @Published var isAwaitingMicrosoftLogin = false
    @Published var errorMessage: String?

    var verificationTask: Task<Void, Never>?
    private var verificationToken: UUID?

    init() {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        guard environment["QINGMAIL_SNAPSHOT_NEW_ACCOUNT"] == "1",
              let email = environment["QINGMAIL_SNAPSHOT_EMAIL"],
              !email.isEmpty else {
            return
        }
        draft.email = email
        draft.displayName = environment["QINGMAIL_SNAPSHOT_DISPLAY_NAME"] ?? "个人邮箱"
        if environment["QINGMAIL_SNAPSHOT_PROTOCOL"] == MailProtocol.pop3.rawValue {
            draft.mailProtocol = .pop3
        }
        if environment["QINGMAIL_SNAPSHOT_AUTHENTICATION"] == "oauth",
           let oauthAuthentication = MailAuthentication.allCases.first(where: {
               $0 != MailAuthentication.password
           }) {
            draft.authentication = oauthAuthentication
            draft.applyFixedOAuthEndpoint()
        }
        if let message = environment["QINGMAIL_SNAPSHOT_ERROR"], !message.isEmpty {
            errorMessage = message
        }
        if environment["QINGMAIL_SNAPSHOT_WAITING"] == "1" {
            isConnecting = true
            isAwaitingMicrosoftLogin = true
            verificationToken = UUID()
        }
        #endif
    }

    func beginVerification() -> UUID {
        verificationTask?.cancel()
        let token = UUID()
        verificationToken = token
        isConnecting = true
        errorMessage = nil
        return token
    }

    func isCurrent(_ token: UUID) -> Bool {
        verificationToken == token
    }

    func finishVerification(_ token: UUID) {
        guard verificationToken == token else { return }
        verificationToken = nil
        verificationTask = nil
        isConnecting = false
        isAwaitingMicrosoftLogin = false
    }

    func failVerification(_ token: UUID, error: Error) {
        guard verificationToken == token else { return }
        verificationToken = nil
        verificationTask = nil
        isConnecting = false
        isAwaitingMicrosoftLogin = false
        errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    func cancelVerification() {
        verificationTask?.cancel()
        verificationTask = nil
        verificationToken = nil
        isConnecting = false
        isAwaitingMicrosoftLogin = false
    }
}
