import AppKit
import SwiftUI
import Testing
import Core
import AppFeature
@testable import appidge

extension UITests {
    @MainActor @Suite("Stress") struct StressUI {
        /// 40 connections open at a time, each reported ten times.
        private func batch(_ tick: Int) -> [ConnectionLogEntry] {
            (0..<40).map { slot in
                let id = "\(tick / 10)-\(slot)", app = ["claude", "WeChat", "node", "curl"][slot % 4]
                var entry = connection(id, app: app, host: "h\(slot).example.com", up: Int64(tick % 10) * 900)
                entry.phase = tick % 10 == 9 ? .closed : .opened
                return entry
            }
        }

        private static func cpuSeconds() -> Double {
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
        }

        @Test("160 connection events a second: the table keeps up and the main thread stays free") func flood() async {
            let store = setup()
            let screen = Screen(ConnectionsTable(store: store, filter: "", showActiveOnly: false, covered: 0, selection: .constant([])) { _ in },
                                size: NSSize(width: 1100, height: 700))
            // A window that isn't shown never refreshes. Do what a visible one does, at its pace, and really draw.
            var refreshes = 0
            let token = store.traffic.subscribe {
                refreshes += 1
                screen.views(LiveView.self).forEach { $0.refresh() }
                guard let view = screen.window.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                view.layoutSubtreeIfNeeded()
                view.cacheDisplay(in: view.bounds, to: bitmap)
            }
            defer { store.traffic.unsubscribe(token) }
            var tick = 0
            func run(_ seconds: Double) async -> (cpu: Double, stall: Double) {
                let cpu = Self.cpuSeconds(), start = Date()
                var stall = 0.0, next = start
                while Date().timeIntervalSince(start) < seconds {
                    if Date() >= next {
                        store.dispatch(.connectionEventsReceived(batch(tick)))
                        tick += 1
                        next += 0.25
                    }
                    let before = Date()
                    try? await Task.sleep(for: .milliseconds(10), tolerance: .zero)
                    stall = max(stall, Date().timeIntervalSince(before) - 0.010)
                }
                return ((Self.cpuSeconds() - cpu) / Date().timeIntervalSince(start) * 100, stall * 1000)
            }
            for old in 0..<12 { store.dispatch(.connectionEventsReceived(batch(old * 10 + 9 + 100_000))) } // a full log
            _ = await run(3)
            let result = await run(10)
            print(String(format: "STRESS table cpu %.1f%%, main thread blocked at most %.0f ms, %d refreshes", result.cpu, result.stall, refreshes))
            #expect(refreshes >= 5)
            #expect(screen.texts.filter { $0.contains(".example.com:443") }.count > 10, "the table shows rows: \(screen.texts.prefix(5))")
            #expect(store.state.connectionLog.count == AppState.connectionLogCap)
            #expect(result.stall < 250, "blocked for \(result.stall) ms")
        }
    }
}
