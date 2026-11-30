import Testing
@testable import QingMail

struct SyncPlannerTests {
    @Test(arguments: ["", "uidl:"])
    func takesLatestPageForEmptyCache(_ prefix: String) {
        let server = entries([("\(prefix)2", 2), ("\(prefix)4", 4), ("\(prefix)1", 1), ("\(prefix)3", 3)])
        let plan = SyncPlanner.plan(serverEntries: server, localEntries: [], pageSize: 2, mode: .refresh)

        #expect(plan.fetchServerIDs.sorted() == ["\(prefix)3", "\(prefix)4"])
        #expect(plan.removedServerIDs.isEmpty)
        #expect(plan.hasMore)
    }

    @Test
    func refreshesOnlyNewUIDsAndReportsRemovedMessages() {
        let server = entries([("10", 10), ("20", 20), ("40", 40), ("50", 50), ("60", 60), ("70", 70)])
        let local = entries([("30", 30), ("50", 50)])
        let plan = SyncPlanner.plan(serverEntries: server, localEntries: local, pageSize: 5, mode: .refresh)

        #expect(plan.fetchServerIDs.sorted() == ["60", "70"])
        #expect(plan.removedServerIDs == ["30"])
        #expect(plan.hasMore)
    }

    @Test
    func refreshesNewUIDLAfterReconnectRenumbersRetainedMessage() {
        let local = entries([("expired", 1), ("retained", 2)])
        let server = entries([("retained", 1), ("arrived", 2)])
        let plan = SyncPlanner.plan(
            serverEntries: server,
            localEntries: local,
            knownServerIDs: ["expired", "retained"],
            pageSize: 120,
            mode: .refresh
        )

        #expect(plan.fetchServerIDs == ["arrived"])
        #expect(plan.removedServerIDs == ["expired"])
        #expect(!plan.hasMore)
    }

    @Test
    func refreshesLatestMissingPageWithoutKnownServerIDs() {
        let local = entries([("expired", 3)])
        let server = entries([("arrived", 3), ("older", 1), ("retained", 2)])
        let plan = SyncPlanner.plan(
            serverEntries: server,
            localEntries: local,
            knownServerIDs: [],
            pageSize: 2,
            mode: .refresh
        )

        #expect(plan.fetchServerIDs.sorted() == ["arrived", "retained"])
        #expect(plan.removedServerIDs == ["expired"])
        #expect(plan.hasMore)
    }

    @Test
    func loadsLatestMissingUIDLsIncludingGaps() {
        let server = entries([("last", 6), ("older-b", 2), ("gap", 5), ("older-c", 3), ("older-a", 1), ("cached", 4)])
        let local = entries([("cached", 4), ("last", 6)])
        let first = SyncPlanner.plan(serverEntries: server, localEntries: local, pageSize: 2, mode: .loadMore)

        #expect(first.fetchServerIDs.sorted() == ["gap", "older-c"])
        #expect(first.removedServerIDs.isEmpty)
        #expect(first.hasMore)

        let expandedLocal = local + entries([("older-c", 3), ("gap", 5)])
        let second = SyncPlanner.plan(
            serverEntries: server, localEntries: expandedLocal, pageSize: 2, mode: .loadMore
        )
        #expect(second.fetchServerIDs.sorted() == ["older-a", "older-b"])
        #expect(second.removedServerIDs.isEmpty)
        #expect(!second.hasMore)
    }

    @Test
    func removesAllLocalIDsWhenServerIsEmpty() {
        let local = entries([("10", 10), ("20", 20)])
        let plan = SyncPlanner.plan(serverEntries: [], localEntries: local, pageSize: 120, mode: .refresh)

        #expect(plan.fetchServerIDs.isEmpty)
        #expect(plan.removedServerIDs.sorted() == ["10", "20"])
        #expect(!plan.hasMore)
    }

    @Test
    func coalescesDuplicateUIDLsBeforeApplyingPageSize() {
        let server = entries([("same-uidl", 1), ("older", 2), ("middle", 4), ("same-uidl", 5)])
        let local = entries([("removed", 6), ("removed", 7)])
        let plan = SyncPlanner.plan(serverEntries: server, localEntries: local, pageSize: 2, mode: .loadMore)

        #expect(plan.fetchServerIDs.sorted() == ["middle", "same-uidl"])
        #expect(plan.removedServerIDs == ["removed"])
        #expect(plan.hasMore)
    }

    @Test
    func handlesZeroAndOversizedPages() {
        let server = entries([("10", 10), ("20", 20), ("30", 30)])
        let emptyPage = SyncPlanner.plan(serverEntries: server, localEntries: [], pageSize: 0, mode: .refresh)
        let oversized = SyncPlanner.plan(serverEntries: server, localEntries: [], pageSize: 120, mode: .refresh)

        #expect(emptyPage.fetchServerIDs.isEmpty)
        #expect(emptyPage.hasMore)
        #expect(oversized.fetchServerIDs.sorted() == ["10", "20", "30"])
        #expect(!oversized.hasMore)
    }

    private func entries(_ values: [(String, Int)]) -> [MailInventoryEntry] {
        values.map { MailInventoryEntry(serverID: $0.0, ordinal: $0.1) }
    }
}
