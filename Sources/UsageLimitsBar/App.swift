import SwiftUI
import AppKit

struct UsageLimitsBarApp: App {
    @StateObject private var store = UsageStore()

    var body: some Scene {
        MenuBarExtra {
            UsageMenu(store: store)
        } label: {
            MenuBarLabel(store: store)
        }
        .menuBarExtraStyle(.window)
    }
}

@main
enum Main {
    static func main() {
        let args = CommandLine.arguments
        if args.contains("--dump") {
            dump()
        } else if let i = args.firstIndex(of: "--render"), i + 1 < args.count {
            MainActor.assumeIsolated { render(to: args[i + 1], stale: args.contains("--stale")) }
        } else {
            UsageLimitsBarApp.main()
        }
    }

    /// `UsageLimitsBar --render out.png [--stale]`: draws the dropdown from the persisted snapshot to a PNG.
    @MainActor private static func render(to path: String, stale: Bool) {
        let store = UsageStore(snapshot: UsageStore.loadPersisted(), lastError: stale ? .notRunning : nil)
        let view = VStack(alignment: .trailing, spacing: 8) {
            MenuBarLabel(store: store).padding(.horizontal, 8).padding(.vertical, 3)
                .background(Color.white.opacity(0.15), in: RoundedRectangle(cornerRadius: 5))
            UsageMenu(store: store).clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .padding(12)
        .background(Color(red: 0.2, green: 0.25, blue: 0.35))
        .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.cgImage else { print("render failed"); return }
        let rep = NSBitmapImageRep(cgImage: image)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        print("wrote \(path)")
    }

    /// `UsageLimitsBar --dump`: prints the persisted snapshot, then a live fetch, as JSON. No UI.
    private static func dump() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        func show(_ title: String, _ value: some Encodable) {
            print("== \(title)")
            print(String(data: (try? encoder.encode(value)) ?? Data("null".utf8), encoding: .utf8)!)
        }
        show("persisted snapshot", UsageStore.loadPersisted())

        let done = DispatchSemaphore(value: 0)
        Task.detached {
            do {
                let accounts = try await T3Client().fetch()
                show("live fetch", Snapshot(fetchedAt: Date(), accounts: accounts))
            } catch {
                print("== live fetch failed: \((error as? FetchError)?.footerText ?? "\(error)")")
            }
            done.signal()
        }
        done.wait()
    }
}
