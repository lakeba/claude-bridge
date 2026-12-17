import Foundation
import Testing
@testable import BridgeCore

@Suite struct SessionWatcherTests {
    func rec(_ status: String) -> SessionRecord { SessionRecord(accountID: "a", pid: 1, name: "S", socketPath: nil, status: status) }

    @Test func finishedOnlyAfterRealWork() {
        var w = SessionWatcher()
        let t0 = Date()
        #expect(w.update([rec("busy")], now: t0).isEmpty)                         // first sighting never fires
        #expect(w.update([rec("busy")], now: t0.addingTimeInterval(20)).isEmpty)
        let e = w.update([rec("idle")], now: t0.addingTimeInterval(45))
        #expect(e.map(\.kind) == [.finished] && Int(e[0].workedFor) == 45)
        #expect(w.update([rec("busy")], now: t0.addingTimeInterval(50)).isEmpty)
        #expect(w.update([rec("idle")], now: t0.addingTimeInterval(55)).isEmpty)  // 5 s: too quick
    }

    @Test func waitingForAnAnswer() {
        var w = SessionWatcher()
        _ = w.update([rec("busy")])
        #expect(w.update([rec("blocked")]).map(\.kind) == [.needsAnswer])
        #expect(w.update([rec("blocked")]).isEmpty)                               // once, not every scan
    }
}
