import Foundation

enum SyncMode: Sendable {
    case refresh
    case loadMore
}

struct SyncPlan: Equatable, Sendable {
    let fetchServerIDs: [String]
    let removedServerIDs: [String]
    let hasMore: Bool
}

enum SyncPlanner {
    static func plan(
        serverEntries: [MailInventoryEntry],
        localEntries: [MailInventoryEntry],
        pageSize: Int,
        mode: SyncMode
    ) -> SyncPlan {
        plan(
            serverEntries: serverEntries,
            localEntries: localEntries,
            knownServerIDs: nil,
            pageSize: pageSize,
            mode: mode
        )
    }

    static func plan(
        serverEntries: [MailInventoryEntry],
        localEntries: [MailInventoryEntry],
        knownServerIDs: Set<String>,
        pageSize: Int,
        mode: SyncMode
    ) -> SyncPlan {
        plan(
            serverEntries: serverEntries,
            localEntries: localEntries,
            knownServerIDs: Optional(knownServerIDs),
            pageSize: pageSize,
            mode: mode
        )
    }

    private static func plan(
        serverEntries: [MailInventoryEntry],
        localEntries: [MailInventoryEntry],
        knownServerIDs: Set<String>?,
        pageSize: Int,
        mode: SyncMode
    ) -> SyncPlan {
        let server = uniqueEntries(serverEntries)
            .sorted(by: entryOrder)
        let local = uniqueEntries(localEntries)
        let localIDs = Set(local.map(\.serverID))

        let missing = server.filter { !localIDs.contains($0.serverID) }
        let candidates: [MailInventoryEntry]
        if local.isEmpty {
            candidates = server
        } else {
            switch mode {
            case .refresh:
                if let knownServerIDs {
                    if knownServerIDs.isEmpty {
                        candidates = missing
                    } else {
                        candidates = missing.filter {
                            !knownServerIDs.contains($0.serverID)
                        }
                    }
                } else {
                    let localMaxOrdinal = local.map(\.ordinal).max() ?? 0
                    candidates = missing.filter {
                        $0.ordinal > localMaxOrdinal
                    }
                }
            case .loadMore:
                candidates = missing
            }
        }

        let count = min(max(0, pageSize), candidates.count)
        let selected = count > 0 ? Array(candidates.suffix(count)) : []
        let selectedIDs = Set(selected.map(\.serverID))
        let hasMore = missing.contains { !selectedIDs.contains($0.serverID) }
        let serverIDs = Set(server.map(\.serverID))
        let removed = local
            .filter { !serverIDs.contains($0.serverID) }
            .sorted(by: entryOrder)
            .map(\.serverID)

        return SyncPlan(
            fetchServerIDs: selected.map(\.serverID),
            removedServerIDs: removed,
            hasMore: hasMore
        )
    }

    private static func uniqueEntries(_ entries: [MailInventoryEntry]) -> [MailInventoryEntry] {
        var byID: [String: MailInventoryEntry] = [:]
        for entry in entries {
            if let existing = byID[entry.serverID], existing.ordinal >= entry.ordinal {
                continue
            }
            byID[entry.serverID] = entry
        }
        return Array(byID.values)
    }

    private static func entryOrder(
        _ lhs: MailInventoryEntry,
        _ rhs: MailInventoryEntry
    ) -> Bool {
        if lhs.ordinal == rhs.ordinal {
            return lhs.serverID < rhs.serverID
        }
        return lhs.ordinal < rhs.ordinal
    }
}
