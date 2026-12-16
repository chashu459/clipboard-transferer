import Foundation

/// Fetches shared clipboard history. Explicit only: the app calls this
/// from a user action (refresh, open history, load more) — never on a
/// timer and never as a side effect of monitoring.
///
/// Fetching history never touches the local pasteboard.
///
/// Entries carry only a `deviceId`, so device names are resolved from
/// `GET /v1/devices` and attached to each row.
public final class HistoryService: Sendable {
    private let api: APIClient

    public init(api: APIClient) {
        self.api = api
    }

    /// Fetches one page of history (pinned first, then newest) with
    /// device names resolved. `limit` is 1...100, `offset` counts
    /// from the top of that ordering.
    public func fetchPage(limit: Int = 50, offset: Int = 0) async throws -> [HistoryEntry] {
        async let entriesTask = api.listEntries(limit: limit, offset: offset)
        async let devicesTask = api.listDevices()
        let (entries, devices) = try await (entriesTask, devicesTask)
        let namesByID = Dictionary(uniqueKeysWithValues: devices.map { ($0.id, $0.name) })
        return entries.map { HistoryEntry(entry: $0, deviceName: namesByID[$0.deviceId]) }
    }

    /// Clears all shared history, pinned included (explicit action).
    public func clearHistory() async throws {
        try await api.clearEntries()
    }

    /// Deletes one entry from shared history (explicit user action).
    public func deleteEntry(id: UUID) async throws {
        try await api.deleteEntry(id: id)
    }

    /// Pins or unpins one entry; returns the updated entry.
    public func setPinned(id: UUID, pinned: Bool) async throws -> Entry {
        try await api.setPinned(id: id, pinned: pinned)
    }

    /// Display ordering matching the backend: pinned first, then
    /// newest first (server receive time, id as tiebreak). Clients
    /// use this after a local pin toggle or push so the list matches
    /// what the next refresh would return.
    public static func sortedForDisplay(_ entries: [HistoryEntry]) -> [HistoryEntry] {
        entries.sorted { a, b in
            if a.entry.pinned != b.entry.pinned { return a.entry.pinned }
            if a.entry.serverReceivedAt != b.entry.serverReceivedAt {
                return a.entry.serverReceivedAt > b.entry.serverReceivedAt
            }
            return a.entry.id.uuidString > b.entry.id.uuidString
        }
    }

    /// Fetches history page by page until `count` entries have been
    /// collected or the server runs out. Each page is `pageSize` entries.
    /// Returns fewer than `count` when the server has fewer entries.
    public func fetchUpTo(_ count: Int, pageSize: Int = 50) async throws -> [HistoryEntry] {
        precondition(count > 0, "fetchUpTo requires count > 0")
        precondition(pageSize >= 1 && pageSize <= 100, "pageSize must be 1...100")
        var collected: [HistoryEntry] = []
        var offset = 0
        while collected.count < count {
            let want = min(pageSize, count - collected.count)
            let page = try await fetchPage(limit: want, offset: offset)
            collected.append(contentsOf: page)
            offset += page.count
            // A short page means the server has no more entries.
            if page.count < want { break }
        }
        return collected
    }
}
