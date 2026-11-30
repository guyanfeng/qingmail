import AppKit
import Network
import SwiftUI

struct MessageListView: View {
    @ObservedObject var state: AppState
    @StateObject private var connectivity = MailConnectivityMonitor()
    @StateObject private var local = MessageListLocalState()

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.top, 22)
                .padding(.horizontal, 18)

            searchField
                .padding(.horizontal, 18)
                .padding(.top, 14)

            if let error = visibleError, !state.filteredMessages.isEmpty {
                errorBanner(error)
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
            }

            Divider()
                .overlay(Theme.hairline)
                .padding(.top, 14)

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
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(state.selectedAccount?.title ?? "所有收件箱")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)

                Text(subtitle)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(Theme.muted)

                if let lastRefresh = state.lastRefresh {
                    Text(MailFormatting.refreshTime(lastRefresh))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.muted)
                }
            }

            Spacer()

            Button {
                Task { await state.refresh() }
            } label: {
                ZStack {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .medium))
                        .opacity(state.isRefreshing ? 0 : 1)
                    if state.isRefreshing {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.68)
                    }
                }
                .frame(width: 27, height: 27)
                .foregroundStyle(Theme.muted)
            }
            .buttonStyle(.plain)
            .disabled(state.accounts.isEmpty)
            .help("刷新收件箱（⌘R）")
        }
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
                .foregroundStyle(Theme.muted)

            TextField("搜索发件人或主题", text: $state.searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(Theme.ink)

            if !state.searchText.isEmpty {
                Button {
                    state.clearSearch()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.muted)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 30)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color(nsColor: .quaternaryLabelColor).opacity(0.45))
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
        } else if state.filteredMessages.isEmpty, let error = visibleError {
            EmptyListView(
                icon: "exclamationmark.triangle",
                title: "无法读取收件箱",
                detail: error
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
                    MessageRow(
                        message: message,
                        isSelected: isSelected,
                        showsAccount: state.selectedAccountID == nil && state.accounts.count > 1,
                        accountTitle: state.accounts.first(where: { $0.id == message.accountID })?.title ?? message.accountEmail
                    )
                    .tag(message.id)
                    .id(message.id)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(
                        isSelected
                            ? Color(nsColor: .selectedContentBackgroundColor)
                            : Theme.list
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

    private var visibleError: String? {
        if let selectedAccountID = state.selectedAccountID {
            return state.accountErrors[selectedAccountID]
        }
        return state.accountErrors.values.first
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(Color.orange)
                .padding(.top, 1)
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(Theme.muted)
                .lineLimit(3)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.orange.opacity(0.07))
        )
    }

    @ViewBuilder
    private var loadMoreFooter: some View {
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
                            Color(nsColor: .quaternaryLabelColor).opacity(0.22)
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
            .font(.system(size: 11))
            .foregroundStyle(Theme.muted)
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.horizontal, 13)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("正在加载更早的邮件")

        case .refreshing:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                    .accessibilityHidden(true)
                Text("正在刷新…")
            }
            .font(.system(size: 11))
            .foregroundStyle(Theme.muted)
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.horizontal, 13)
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
                .font(.system(size: 11))
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, 13)
            .help(error)
            .accessibilityLabel(
                accountName.map { "\($0) 加载失败，重试" } ?? "加载失败，重试"
            )
            .accessibilityHint(error)

        case .ended(let count):
            Text("已显示全部 \(count) 封")
                .font(.system(size: 11))
                .foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(.horizontal, 13)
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

    private func loadMoreLabel(icon: String, text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
            Text(text)
        }
        .font(.system(size: 11))
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
        .padding(.horizontal, 13)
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
    let showsAccount: Bool
    let accountTitle: String

    @StateObject private var local = MessageRowLocalState()

    var body: some View {
        let showsUnread = message.isUnread && !message.isLocalCopy
        HStack(alignment: .top, spacing: 0) {
            Group {
                if showsUnread {
                    Circle()
                        .fill(isSelected ? Color.white : Theme.accent)
                } else {
                    Color.clear
                }
            }
            .frame(width: 8, height: 8)
            .padding(.top, 4)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(message.sender.shortName)
                        .font(.system(size: 13, weight: showsUnread ? .semibold : .regular))
                        .foregroundStyle(isSelected ? Color.white : Theme.ink)
                        .lineLimit(1)
                    if showsAccount {
                        Text("· \(accountTitle)")
                            .font(.system(size: 11))
                            .foregroundStyle(isSelected ? Color.white.opacity(0.78) : Theme.muted)
                            .lineLimit(1)
                    }
                }

                Text(message.subject)
                    .font(.system(size: 12, weight: showsUnread ? .medium : .regular))
                    .foregroundStyle(isSelected ? Color.white.opacity(0.92) : Theme.muted)
                    .lineLimit(1)
                    .multilineTextAlignment(.leading)
            }
            .padding(.leading, 5)

            Spacer(minLength: 10)

            VStack(alignment: .trailing, spacing: 5) {
                Text(MailFormatting.listDate(message.date))
                    .font(.system(size: 11))
                    .foregroundStyle(isSelected ? Color.white.opacity(0.82) : Theme.muted)
                    .lineLimit(1)

                if message.isFlagged || message.isLocalCopy {
                    HStack(spacing: 4) {
                        if message.isFlagged {
                            Image(systemName: "flag.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(Color(nsColor: .systemOrange))
                        }
                        if message.isLocalCopy {
                            Image(systemName: "archivebox")
                                .font(.system(size: 11))
                                .foregroundStyle(
                                    isSelected
                                        ? Color.white.opacity(0.82)
                                        : Theme.muted
                                )
                                .help("服务器已不再提供，仅保存在本机")
                                .accessibilityLabel("仅本地副本")
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 13)
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
        .contentShape(Rectangle())
        .background {
            if !isSelected, local.isHovering {
                Color(nsColor: .quaternaryLabelColor).opacity(0.22)
            }
        }
        .onHover { local.isHovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "\(showsUnread ? "未读，" : "")\(message.sender.shortName)，\(message.subject)，\(MailFormatting.listDate(message.date))"
        )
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
    @Published var loadMoreBaseline: Int?
}

@MainActor
private final class MessageRowLocalState: ObservableObject {
    @Published var isHovering = false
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
