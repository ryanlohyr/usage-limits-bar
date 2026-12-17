import Foundation

struct UsageLimit: Codable, Hashable {
    var label: String
    var percentLeft: Int
    var resetsAt: Date?
}

struct Account: Codable, Hashable, Identifiable {
    var id: String          // T3 provider instanceId
    var provider: String    // driver: claudeAgent, codex, ...
    var name: String        // T3 display name
    var plan: String?
    var limits: [UsageLimit]
}

struct Snapshot: Codable {
    var fetchedAt: Date
    var accounts: [Account]

    /// Lowest percent left that is still above zero, across every limit of every account.
    var tightestLeft: Int? {
        accounts.flatMap(\.limits).map(\.percentLeft).filter { $0 > 0 }.min()
    }

    var everythingOut: Bool {
        let all = accounts.flatMap(\.limits)
        return !all.isEmpty && all.allSatisfy { $0.percentLeft <= 0 }
    }
}

// MARK: - Parsing T3's server config (tolerant: unknown or malformed fields are skipped)

enum T3ConfigParser {
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoNoFraction = ISO8601DateFormatter()

    static func date(_ any: Any?) -> Date? {
        guard let s = any as? String else { return nil }
        return iso.date(from: s) ?? isoNoFraction.date(from: s)
    }

    /// `config` is the value of `server.getConfig`.
    static func accounts(fromConfig config: [String: Any]) -> [Account] {
        guard let providers = config["providers"] as? [Any] else { return [] }
        var parsed: [(index: Int, account: Account)] = []
        for (index, item) in providers.enumerated() {
            guard let p = item as? [String: Any],
                  (p["enabled"] as? Bool) == true,
                  let instanceId = p["instanceId"] as? String,
                  let usage = p["usageLimits"] as? [String: Any],
                  let windows = usage["windows"] as? [Any]
            else { continue }

            let limits: [UsageLimit] = windows.compactMap { w in
                guard let w = w as? [String: Any],
                      let label = w["label"] as? String,
                      let used = (w["usedPercent"] as? NSNumber)?.doubleValue
                else { return nil }
                let left = Int((100 - used).rounded())
                return UsageLimit(label: label, percentLeft: min(100, max(0, left)), resetsAt: date(w["resetsAt"]))
            }
            guard !limits.isEmpty else { continue }

            let driver = p["driver"] as? String ?? "unknown"
            let account = Account(
                id: instanceId,
                provider: driver,
                name: (p["displayName"] as? String) ?? instanceId,
                plan: plan(from: p["auth"] as? [String: Any]),
                limits: limits
            )
            parsed.append((index, account))
        }
        // T3's order within each provider; Claude accounts first, then everything else (Codex).
        return parsed.sorted { a, b in
            let ra = a.account.provider == "claudeAgent" ? 0 : 1
            let rb = b.account.provider == "claudeAgent" ? 0 : 1
            return ra != rb ? ra < rb : a.index < b.index
        }.map(\.account)
    }

    /// "Claude Ultra" -> "Ultra", "ChatGPT Pro Max Subscription" -> "ChatGPT Pro Max".
    static func plan(from auth: [String: Any]?) -> String? {
        guard let auth else { return nil }
        let type = auth["type"] as? String
        let label = auth["label"] as? String
        var raw: String?
        if let type, type.contains(" ") { raw = type } else { raw = label ?? type }
        guard var s = raw?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        if s.hasSuffix(" Subscription") { s = String(s.dropLast(" Subscription".count)) }
        if s.hasPrefix("Claude ") { s = String(s.dropFirst("Claude ".count)) }
        return s
    }
}
