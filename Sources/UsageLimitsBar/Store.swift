import Foundation
import SwiftUI

@MainActor
final class UsageStore: ObservableObject {
    @Published private(set) var snapshot: Snapshot?
    @Published private(set) var lastError: FetchError?
    @Published private(set) var isRefreshing = false

    private let client = T3Client()
    private var timer: Timer?
    nonisolated private static let snapshotFile = T3Client.supportDir.appendingPathComponent("snapshot.json")

    /// Static store for `--render`: shows a snapshot, never fetches.
    init(snapshot: Snapshot?, lastError: FetchError?) {
        self.snapshot = snapshot
        self.lastError = lastError
    }

    init() {
        snapshot = Self.loadPersisted()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
        Task { await refresh() }
    }

    /// The data is shown dimmed while the last fetch failed.
    var isStale: Bool { lastError != nil }

    var menuBarText: String {
        guard let snapshot, !snapshot.accounts.isEmpty else { return "–" }
        if let tightest = snapshot.tightestLeft { return "\(tightest)%" }
        return snapshot.everythingOut ? "out" : "–"
    }

    func refresh() async {
        if isRefreshing { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let accounts = try await client.fetch()
            let snap = Snapshot(fetchedAt: Date(), accounts: accounts)
            snapshot = snap
            lastError = nil
            Self.persist(snap)
        } catch let error as FetchError {
            lastError = error
        } catch {
            lastError = .failed(error.localizedDescription)
        }
    }

    nonisolated static func loadPersisted() -> Snapshot? {
        guard let data = try? Data(contentsOf: snapshotFile) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Snapshot.self, from: data)
    }

    nonisolated private static func persist(_ snapshot: Snapshot) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(snapshot) else { return }
        try? FileManager.default.createDirectory(at: T3Client.supportDir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        try? data.write(to: snapshotFile, options: .atomic)
    }
}
