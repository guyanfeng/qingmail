import AppKit
import Network
import SwiftUI

struct MessageListView: View {
    @ObservedObject var state: AppState
    @Environment(\.openSettings) private var openSettings
    @StateObject private var connectivity = MailConnectivityMonitor()
    @StateObject private var local = MessageListLocalState()

    var body: some View {
        VStack(spacing: 0) {
            header

            Rectangle()
                .fill(Theme.hairline)
                .frame(height: 1)

            if let error = visibleErrorContext, !state.filteredMessages.isEmpty {
                errorBanner(error.message, account: error.account)
                    .padding(.horizontal, Theme.listInset)
                    .padding(.top, 10)
                    .padding(.bottom, 4)
            }

            content
        }
        .background(Theme.list)
        .onChange(of: state.isLoadingMore) { wasLoading, isLoading in
            guard wasLoading, !isLoading, let baseline = local.loadMoreBaseline else {
                return
            }
            let added = max(0, state.filteredMessages.count - baseline)
            local.loadMoreBaseline = nil
            if added > 0 {
                AccessibilityNotification.Announcement("已加载 \(added) 封邮件").post()
            }
        }
        .onChange(of: state.searchText) { _, _ in
            state.reconcileSelectionAfterFilterChange()
        }
    }

    private var header: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                if !state.isSidebarVisible {
                    HoverIconButton(
                        systemImage: "sidebar.left",
                        size: 28,
                        iconSize: 13,
                        helpText: "显示边栏（⌃⌘S）",
                        accessibilityLabel: "显示边栏"
                    ) {
                        state.toggleSidebar()
                    }
                }

                Text(state.selectedAccount?.title ?? "所有收件箱")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)

                Text(subtitle)
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)

                Spacer(minLength: 8)

                refreshButton
            }
            .frame(height: 28)
            .padding(.top, 20)

            searchField
                .frame(height: 28)
                .padding(.bottom, 10)
        }
        .padding(.horizontal, Theme.listInset)
    }

    private var refreshButton: some View {
        let isDisabled = state.accounts.isEmpty
        return Button {
            Task { await state.refresh() }
        } label: {
            ZStack {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12.5, weight: .medium))
                    .opacity(state.isRefreshing ? 0 : 1)
                if state.isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.68)
                }
            }
            .frame(width: 28, height: 28)
            .foregroundStyle(!isDisabled && local.isHoveringRefresh ? Theme.ink : Theme.muted)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(!isDisabled && local.isHoveringRefresh ? Theme.controlHover : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.38 : 1)
        .onHover { local.isHoveringRefresh = $0 }
        .animation(.easeOut(duration: 0.12), value: local.isHoveringRefresh)
        .help(refreshHelp)
        .accessibilityLabel("刷新收件箱")
    }

    private var refreshHelp: String {
        guard let lastRefresh = state.lastRefresh else {
            return "刷新收件箱（⌘R）"
        }
        return "刷新收件箱（⌘R）\n\(MailFormatting.refreshTime(lastRefresh))"
    }

    private var subtitle: String {
        let count = state.filteredMessages.count
        let unread = state.filteredMessages.filter {
            $0.isUnread && !$0.isLocalCopy
        }.count
        if count == 0 {
            return state.isRefreshing ? "正在收取邮件…" : "没有邮件"
        }
        if unread > 0 {
            return "\(count) 封 · \(unread) 封未读"
        }
        return "\(count) 封邮件"
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(local.isSearchFocused ? Theme.accent : Theme.muted)

            SearchTextField(
                placeholder: "搜索发件人或主题",
                text: $state.searchText,
                isFocused: $local.isSearchFocused,
                focusRequestToken: state.searchFocusRequestToken,
                onClear: { state.clearSearch() }
            )
            .frame(height: 18)

            if !state.searchText.isEmpty {
                Button {
                    state.clearSearch()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 28)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Theme.inputFill)
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(
                            local.isSearchFocused ? Theme.accent.opacity(0.6) : Color.clear,
                            lineWidth: 1
                        )
                }
        )
    }

    @ViewBuilder
    private var content: some View {
        if state.accounts.isEmpty {
            EmptyListView(
                icon: "envelope.badge",
                title: "还没有邮箱",
                detail: "添加一个邮箱账户后，就能在这里安静地读信。"
            ) {
                state.showingAddAccount = true
            }
        } else if state.isRefreshing, state.messages.isEmpty {
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.small)
                Text("正在收取邮件…")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if state.filteredMessages.isEmpty, let error = visibleErrorContext {
            EmptyListView(
                icon: "exclamationmark.triangle",
                title: "无法读取收件箱",
                detail: error.account.map { "\($0.title)：\(error.message)" } ?? error.message
            )
        } else if state.filteredMessages.isEmpty {
            EmptyListView(
                icon: state.searchText.isEmpty ? "tray" : "magnifyingglass",
                title: state.searchText.isEmpty ? "收件箱是空的" : "没有找到邮件",
                detail: state.searchText.isEmpty
                    ? "这里只会显示收件箱中的邮件。"
                    : "换一个发件人或主题关键词试试。"
            )
        } else {
            messageList
        }
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            List(selection: selectionBinding) {
                ForEach(state.filteredMessages) { message in
                    let isSelected = state.selectedMessageIDs.contains(message.id)
                    let isHovered = local.hoveredMessageID == message.id
                    MessageRow(
                        message: message,
                        isSelected: isSelected,
                        isHovered: isHovered,
                        showsAccount: state.selectedAccountID == nil && state.accounts.count > 1,
                        accountTitle: state.accounts.first(where: { $0.id == message.accountID })?.title ?? message.accountEmail,
                        onHoverChanged: { hovering in
                            if hovering {
                                local.hoveredMessageID = message.id
                            } else if local.hoveredMessageID == message.id {
                                local.hoveredMessageID = nil
                            }
                        }
                    )
                    .tag(message.id)
                    .id(message.id)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(
                        MessageListRowBackground(
                            isSelected: isSelected,
                            isHovered: isHovered
                        )
                    )
                    .contextMenu {
                        Button(message.isUnread ? "标为已读" : "标为未读") {
                            state.selectMessageForContextMenu(message.id)
                            Task {
                                await state.markMessage(message, unread: !message.isUnread)
                            }
                        }
                        .disabled(
                            message.isLocalCopy
                                || state.accounts.first(where: {
                                    $0.id == message.accountID
                                })?.mailProtocol != .imap
                        )

                        Button("删除…", role: .destructive) {
                            state.selectMessageForContextMenu(message.id)
                            state.requestDeleteSelectedMessages()
                        }
                        .disabled(
                            !message.isLocalCopy
                                && state.accounts.first(where: {
                                    $0.id == message.accountID
                                })?.mailProtocol != .imap
                        )
                    }
                }

                loadMoreFooter
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(MessageListSelectionDisabler())
            .onDeleteCommand {
                state.requestDeleteSelectedMessages()
            }
            .onChange(of: state.selectedMessageID) { _, newValue in
                guard let newValue else { return }
                withAnimation(.easeOut(duration: 0.16)) {
                    proxy.scrollTo(newValue, anchor: .center)
                }
            }
            .onChange(of: state.selectedAccountID) { _, _ in
                if let id = state.selectedMessageID {
                    proxy.scrollTo(id, anchor: .top)
                }
            }
        }
    }

    private var selectionBinding: Binding<Set<String>> {
        Binding(
            get: { state.selectedMessageIDs },
            set: { state.updateSelection($0) }
        )
    }

    private var visibleErrorContext: (account: MailAccount?, message: String)? {
        if let selectedAccountID = state.selectedAccountID {
            guard let message = state.accountErrors[selectedAccountID] else { return nil }
            return (state.selectedAccount, message)
        }
        if let account = state.accounts.first(where: { state.accountErrors[$0.id] != nil }),
           let message = state.accountErrors[account.id] {
            return (account, message)
        }
        if let first = state.accountErrors.first {
            return (nil, first.value)
        }
        return nil
    }

    private func errorBanner(_ message: String, account: MailAccount?) -> some View {
        let displayMessage = state.selectedAccountID == nil
            ? (account.map { "\($0.title)：\(message)" } ?? message)
            : message

        return HStack(alignment: .center, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.warning)
            Text(displayMessage)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.ink.opacity(0.85))
                .lineLimit(2)
            Spacer(minLength: 6)
            HStack(spacing: 8) {
                Button("重试") {
                    Task {
                        if let account {
                            await state.refresh(accountID: account.id)
                        } else {
                            await state.refresh()
                        }
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Theme.accent)

                if let account {
                    Button("设置") {
                        state.requestAccountSettings(for: account.id)
                        openSettings()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.muted)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Theme.warningSoft)
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(Theme.warningBorder, lineWidth: 1)
                }
        )
    }

    @ViewBuilder
    private var loadMoreFooter: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(Theme.hairline.opacity(0.55))
                .frame(height: 1)

            switch loadMoreFooterState {
            case .idle:
                Button {
                    local.loadMoreBaseline = state.filteredMessages.count
                    Task { await state.loadMore() }
                } label: {
                    loadMoreLabel(icon: "arrow.down.circle", text: "加载更早的邮件")
                        .foregroundStyle(local.isHoveringLoadMore ? Theme.ink : Theme.muted)
                        .background {
                            if local.isHoveringLoadMore {
                                Theme.rowHover
                            }
                        }
                }
                .buttonStyle(.plain)
                .onHover { local.isHoveringLoadMore = $0 }
                .accessibilityLabel("加载更早的邮件")

            case .loading:
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityHidden(true)
                    Text("正在加载…")
                }
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(.horizontal, Theme.listInset)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("正在加载更早的邮件")

            case .refreshing:
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityHidden(true)
                    Text("正在刷新…")
                }
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(.horizontal, Theme.listInset)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("正在刷新收件箱")

            case .failed(let accountName, let error, let accountIDs):
                Button {
                    local.loadMoreBaseline = state.filteredMessages.count
                    Task {
                        for accountID in accountIDs {
                            await state.loadMore(accountID: accountID)
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.circle")
                        Text(accountName.map { "\($0) 加载失败" } ?? "加载失败")
                        Text("· 重试")
                            .foregroundStyle(Theme.accent)
                    }
                    .font(.system(size: 11.5))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.muted)
                .padding(.horizontal, Theme.listInset)
                .help(error)
                .accessibilityLabel(
                    accountName.map { "\($0) 加载失败，重试" } ?? "加载失败，重试"
                )
                .accessibilityHint(error)

            case .ended(let count):
                Text("已显示全部 \(count) 封")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .padding(.horizontal, Theme.listInset)
                    .accessibilityLabel("已显示全部 \(count) 封邮件")

            case .offline:
                loadMoreLabel(
                    icon: "wifi.slash",
                    text: "离线 · 联网后可加载更多"
                )
                .foregroundStyle(Theme.muted)
                .accessibilityLabel("离线，联网后可加载更多")
            }
        }
    }

    private func loadMoreLabel(icon: String, text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
            Text(text)
        }
        .font(.system(size: 11.5))
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
        .padding(.horizontal, Theme.listInset)
    }

    private var loadMoreFooterState: LoadMoreFooterState {
        if state.isLoadingMore {
            return .loading
        }
        if isRefreshingInScope {
            return .refreshing
        }
        if let failure = scopedLoadMoreFailures.first {
            let accountName = state.selectedAccountID == nil && state.accounts.count > 1
                ? failure.account.title
                : nil
            return .failed(
                accountName,
                failure.message,
                scopedLoadMoreFailures.map(\.account.id)
            )
        }
        if !hasMoreInScope {
            return .ended(state.filteredMessages.count)
        }
        if !connectivity.isOnline {
            return .offline
        }
        return .idle
    }

    private var isRefreshingInScope: Bool {
        if let selectedAccountID = state.selectedAccountID {
            return state.refreshingAccountIDs.contains(selectedAccountID)
        }
        return !state.refreshingAccountIDs.isEmpty
    }

    private var hasMoreInScope: Bool {
        let accountIDs: [UUID]
        if let selectedAccountID = state.selectedAccountID {
            accountIDs = [selectedAccountID]
        } else {
            accountIDs = state.accounts.map(\.id)
        }
        return accountIDs.contains {
            state.hasMoreByAccount[$0] ?? true
        }
    }

    private var scopedLoadMoreFailures: [(account: MailAccount, message: String)] {
        let accountIDs: Set<UUID>
        if let selectedAccountID = state.selectedAccountID {
            accountIDs = [selectedAccountID]
        } else {
            accountIDs = Set(state.accounts.map(\.id))
        }
        return state.accounts.compactMap { account in
            guard accountIDs.contains(account.id),
                  let message = state.loadMoreFailures[account.id] else {
                return nil
            }
            return (account, message)
        }
    }
}

private struct MessageRow: View {
    let message: MailMessage
    let isSelected: Bool
    let isHovered: Bool
    let showsAccount: Bool
    let accountTitle: String
    let onHoverChanged: (Bool) -> Void

    var body: some View {
        let showsUnread = message.isUnread && !message.isLocalCopy
        HStack(alignment: .top, spacing: 0) {
            Group {
                if showsUnread {
                    Circle()
                        .fill(Theme.accent)
                        .frame(width: 7, height: 7)
                } else {
                    Color.clear
                }
            }
            .frame(width: 8, height: 8)
            .padding(.top, 5)

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(message.sender.shortName)
                        .font(.system(size: 13, weight: showsUnread ? .semibold : .regular))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)

                    Spacer(minLength: 8)

                    Text(MailFormatting.listDate(message.date))
                        .font(.system(size: 11.5))
                        .monospacedDigit()
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                }

                HStack(alignment: .center, spacing: 6) {
                    Text(message.subject)
                        .font(.system(size: 12, weight: showsUnread ? .medium : .regular))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                        .multilineTextAlignment(.leading)

                    Spacer(minLength: 6)

                    if showsAccount || message.isFlagged || message.isLocalCopy {
                        HStack(spacing: 5) {
                            if showsAccount {
                                HStack(spacing: 4) {
                                    Circle()
                                        .fill(Theme.accountColor(for: message.accountID))
                                        .frame(width: 5, height: 5)
                                    Text(accountTitle)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(Theme.tertiary)
                                        .lineLimit(1)
                                }
                                .accessibilityLabel("账户：\(accountTitle)")
                            }
                            if message.isFlagged {
                                Image(systemName: "flag.fill")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(Theme.warning)
                            }
                            if message.isLocalCopy {
                                Image(systemName: "archivebox")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(Theme.muted)
                                    .help("服务器已不再提供，仅保存在本机")
                                    .accessibilityLabel("仅本地副本")
                            }
                        }
                    }
                }
            }
            .padding(.leading, 6)
        }
        .padding(.horizontal, Theme.listInset)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        .contentShape(Rectangle())
        .onHover(perform: onHoverChanged)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "\(showsUnread ? "未读，" : "")\(message.sender.shortName)，\(message.subject)，\(MailFormatting.listDate(message.date))\(showsAccount ? "，账户 \(accountTitle)" : "")"
        )
    }
}

private struct MessageListRowBackground: View {
    let isSelected: Bool
    let isHovered: Bool

    var body: some View {
        ZStack(alignment: .leading) {
            (isSelected
                ? Theme.selectionFill
                : (isHovered ? Theme.rowHover : Theme.list))

            if isSelected {
                Rectangle()
                    .fill(Theme.selectionIndicator)
                    .frame(width: 2)
                    .frame(maxHeight: .infinity)
            } else if !isHovered {
                VStack {
                    Spacer()
                    Rectangle()
                        .fill(Theme.hairline.opacity(0.45))
                        .frame(height: 1)
                        .padding(.leading, Theme.listInset + 14)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private enum LoadMoreFooterState {
    case idle
    case loading
    case refreshing
    case failed(String?, String, [UUID])
    case ended(Int)
    case offline
}

@MainActor
private final class MessageListLocalState: ObservableObject {
    @Published var isHoveringLoadMore = false
    @Published var isHoveringRefresh = false
    @Published var isSearchFocused = false
    @Published var loadMoreBaseline: Int?
    @Published var hoveredMessageID: String?
}

private struct SearchTextField: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String
    @Binding var isFocused: Bool
    let focusRequestToken: Int
    let onClear: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> EscapeAwareTextField {
        let field = EscapeAwareTextField()
        field.placeholderString = placeholder
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 12)
        field.textColor = .labelColor
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.delegate = context.coordinator
        field.onEscape = { [weak field] in
            context.coordinator.handleEscape(on: field)
        }
        field.stringValue = text
        context.coordinator.lastFocusToken = focusRequestToken
        return field
    }

    func updateNSView(_ field: EscapeAwareTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text {
            field.stringValue = text
        }
        if context.coordinator.lastFocusToken != focusRequestToken {
            context.coordinator.lastFocusToken = focusRequestToken
            DispatchQueue.main.async {
                field.window?.makeFirstResponder(field)
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SearchTextField
        var lastFocusToken = 0

        init(_ parent: SearchTextField) {
            self.parent = parent
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            parent.isFocused = true
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            parent.isFocused = false
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            if parent.text != field.stringValue {
                parent.text = field.stringValue
            }
        }

        func control(
            _ control: NSControl,
            textView: NSTextView,
            doCommandBy commandSelector: Selector
        ) -> Bool {
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                handleEscape(on: control as? NSTextField)
                return true
            }
            return false
        }

        func handleEscape(on field: NSTextField?) {
            if !parent.text.isEmpty {
                parent.onClear()
                field?.stringValue = ""
            } else {
                field?.window?.makeFirstResponder(nil)
                parent.isFocused = false
            }
        }
    }
}

private final class EscapeAwareTextField: NSTextField {
    var onEscape: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            // Notify focus immediately even before the first character is typed.
            delegate?.controlTextDidBeginEditing?(Notification(name: NSControl.textDidBeginEditingNotification, object: self))
        }
        return accepted
    }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
}

private struct MessageListSelectionDisabler: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = SelectionDisablingView()
        view.disableTableSelection()
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        (view as? SelectionDisablingView)?.disableTableSelection()
    }
}

private final class SelectionDisablingView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        disableTableSelection()
    }

    func disableTableSelection() {
        DispatchQueue.main.async { [weak self] in
            guard let root = self?.window?.contentView else { return }
            var pending = [root]
            while let view = pending.popLast() {
                if let tableView = view as? NSTableView {
                    tableView.selectionHighlightStyle = .none
                }
                pending.append(contentsOf: view.subviews)
            }
        }
    }
}

@MainActor
private final class MailConnectivityMonitor: ObservableObject {
    @Published private(set) var isOnline = true

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.michael.qingmail.connectivity")

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                self?.isOnline = path.status == .satisfied
            }
        }
        monitor.start(queue: queue)
    }

    deinit {
        monitor.cancel()
    }
}

private struct EmptyListView: View {
    let icon: String
    let title: String
    let detail: String
    var action: (() -> Void)?

    init(icon: String, title: String, detail: String, action: (() -> Void)? = nil) {
        self.icon = icon
        self.title = title
        self.detail = detail
        self.action = action
    }

    var body: some View {
        VStack(spacing: 11) {
            Image(systemName: icon)
                .font(.system(size: 25, weight: .light))
                .foregroundStyle(Theme.tertiary)
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.muted)
            Text(detail)
                .font(.system(size: 11))
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
                .lineSpacing(2)
                .frame(maxWidth: 210)
            if let action {
                Button("添加邮箱", action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(Theme.accent)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}
