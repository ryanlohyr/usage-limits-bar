import SwiftUI
import AppKit

enum Palette {
    static let bar = Color(red: 0.86, green: 0.53, blue: 0.40)      // warm coral, as in the mockup
    static let amber = Color(red: 0.98, green: 0.75, blue: 0.30)
    static let track = Color.white.opacity(0.12)
    static let dim = Color.white.opacity(0.5)
}

enum Format {
    static func resetsIn(_ date: Date, now: Date) -> String {
        let secs = Int(date.timeIntervalSince(now))
        if secs <= 0 { return "resetting now" }
        let d = secs / 86_400, h = (secs % 86_400) / 3_600, m = (secs % 3_600) / 60
        if d > 0 { return "resets in \(d)d \(h)h" }
        if h > 0 { return "resets in \(h)h \(m)m" }
        return "resets in \(max(m, 1))m"
    }

    static func ago(_ date: Date, now: Date) -> String {
        let secs = Int(now.timeIntervalSince(date))
        if secs < 60 { return "just now" }
        if secs < 3_600 { return "\(secs / 60)m ago" }
        if secs < 86_400 { return "\(secs / 3_600)h ago" }
        return "\(secs / 86_400)d ago"
    }

    static func clock(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateStyle = Calendar.current.isDateInToday(date) ? .none : .short
        f.timeStyle = .short
        return f.string(from: date)
    }

    /// "Weekly · Fable" -> "Fable"; "Weekly" stays "Weekly".
    static func limitLabel(_ label: String) -> String {
        label.components(separatedBy: " · ").last?.trimmingCharacters(in: .whitespaces) ?? label
    }
}

struct MenuBarLabel: View {
    @ObservedObject var store: UsageStore
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "gauge.with.dots.needle.33percent")
            Text(store.menuBarText).monospacedDigit()
        }
    }
}

struct UsageMenu: View {
    @ObservedObject var store: UsageStore

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            VStack(spacing: 0) {
                if let snapshot = store.snapshot, !snapshot.accounts.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(snapshot.accounts.enumerated()), id: \.element.id) { index, account in
                            if index > 0 { Divider().overlay(Color.white.opacity(0.08)) }
                            AccountBlock(account: account, now: context.date)
                        }
                    }
                    .opacity(store.isStale ? 0.5 : 1)
                } else {
                    Text(store.lastError == nil ? "Loading…" : "No usage data yet")
                        .foregroundStyle(Palette.dim)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14).padding(.vertical, 16)
                }
                Divider().overlay(Color.white.opacity(0.08))
                Footer(store: store, now: context.date)
            }
        }
        .frame(width: 330)
        .background(Color(white: 0.13))
        .environment(\.colorScheme, .dark)
        .onAppear { Task { await store.refresh() } }
    }
}

struct AccountBlock: View {
    let account: Account
    let now: Date

    private var sharedReset: Date? {
        let resets = account.limits.map(\.resetsAt)
        guard let first = resets.first ?? nil else { return nil }
        let allSame = resets.allSatisfy { r in r.map { abs($0.timeIntervalSince(first)) < 60 } ?? false }
        return allSame ? first : nil
    }

    var body: some View {
        let shared = sharedReset
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(account.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                if let plan = account.plan {
                    Text(plan).font(.system(size: 11)).foregroundStyle(Palette.dim).lineLimit(1)
                }
                Spacer(minLength: 8)
                if let shared {
                    Text(Format.resetsIn(shared, now: now))
                        .font(.system(size: 11)).foregroundStyle(Palette.dim).monospacedDigit()
                }
            }
            ForEach(Array(account.limits.enumerated()), id: \.offset) { _, limit in
                LimitRow(limit: limit, showReset: shared == nil, now: now)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

struct LimitRow: View {
    let limit: UsageLimit
    let showReset: Bool
    let now: Date

    private var low: Bool { limit.percentLeft <= 15 }
    private var tint: Color { low ? Palette.amber : Palette.bar }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 10) {
                Text(Format.limitLabel(limit.label))
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(width: 62, alignment: .leading)
                    .lineLimit(1)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Palette.track)
                        Capsule().fill(tint)
                            .frame(width: geo.size.width * CGFloat(limit.percentLeft) / 100)
                    }
                }
                .frame(height: 4)
                Text(limit.percentLeft <= 0 ? "out" : "\(limit.percentLeft)%")
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(low ? Palette.amber : .white)
                    .frame(width: 38, alignment: .trailing)
            }
            if showReset, let resetsAt = limit.resetsAt {
                Text(Format.resetsIn(resetsAt, now: now))
                    .font(.system(size: 10)).foregroundStyle(Palette.dim).monospacedDigit()
                    .padding(.leading, 72)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(Format.limitLabel(limit.label)): \(limit.percentLeft <= 0 ? "out" : "\(limit.percentLeft) percent left")")
    }
}

struct Footer: View {
    @ObservedObject var store: UsageStore
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let error = store.lastError {
                Text(errorLine(error))
                    .font(.system(size: 11)).foregroundStyle(Palette.amber).lineLimit(2)
            }
            HStack {
                Text(updatedText).font(.system(size: 11)).foregroundStyle(Palette.dim)
                Spacer()
                Button(store.isRefreshing ? "Refreshing…" : "Refresh") { Task { await store.refresh() } }
                    .buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.85)).disabled(store.isRefreshing)
                Button("Quit") { NSApplication.shared.terminate(nil) }
                    .buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.85))
                    .padding(.leading, 6)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
    }

    private var updatedText: String {
        guard let at = store.snapshot?.fetchedAt else { return "Never updated" }
        return "Updated \(Format.ago(at, now: now))"
    }

    private func errorLine(_ error: FetchError) -> String {
        guard let at = store.snapshot?.fetchedAt else { return error.footerText }
        return "\(error.footerText) · last updated \(Format.clock(at))"
    }
}
