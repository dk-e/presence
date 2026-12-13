import Foundation
import Testing
@testable import PresenceCore

@Suite struct ConfigTests {
    @Test func minimalConfig() throws {
        let config = try Config.decode(Data(#"{"endpoint":"https://example.com/api/presence","secret":"s"}"#.utf8)).get()
        #expect(config.endpoint.absoluteString == "https://example.com/api/presence")
        #expect(config.secret == "s")
        #expect(config.activeInterval == 60)
        #expect(!config.reportsCalls && !config.reportsFocus)
    }

    @Test func nonStringValuesNoLongerBreakParsing() throws {
        let json = #"""
        {
          "endpoint": "https://example.com/api/presence",
          "interval": 90,
          "device": "studio",
          "apps": { "mode": "allow", "list": ["Ghostty"], "rename": { "Code": "VS Code" } },
          "report": { "calls": true, "focus": false, "ignoreMicrophone": ["com.example.dictate"] }
        }
        """#
        let config = try Config.decode(Data(json.utf8)).get()
        #expect(config.secret == nil)
        #expect(config.activeInterval == 90)
        #expect(config.apps?.mode == .allow)
        #expect(config.reportsCalls)
        #expect(config.report?.ignoreMicrophone == ["com.example.dictate"])
    }

    @Test func intervalIsClamped() throws {
        let fast = try Config.decode(Data(#"{"endpoint":"https://x.dev","interval":1}"#.utf8)).get()
        let slow = try Config.decode(Data(#"{"endpoint":"https://x.dev","interval":99999}"#.utf8)).get()
        #expect(fast.activeInterval == 15)
        #expect(slow.activeInterval == 600)
    }

    @Test func errorsNameTheProblem() {
        #expect(Config.decode(Data("{".utf8)) == .failure(.malformed("not valid JSON")))
        #expect(Config.decode(Data(#"{"secret":"s"}"#.utf8)) == .failure(.malformed("missing \"endpoint\"")))
        #expect(Config.decode(Data(#"{"endpoint":"https://x.dev","interval":"soon"}"#.utf8))
            == .failure(.malformed("bad value for \"interval\"")))
    }

    @Test func missingFile() {
        let nowhere = URL(fileURLWithPath: "/nonexistent/presence.json")
        #expect(Config.load(from: nowhere) == .failure(.missing))
    }

    @Test func environmentOverridesPath() {
        #expect(Config.path(environment: ["PRESENCE_CONFIG": "/tmp/p.json"]).path == "/tmp/p.json")
        #expect(Config.path(environment: [:]) == Config.defaultPath)
    }
}

@Suite struct AppFilterTests {
    @Test func defaultShowsEverything() {
        #expect(AppFilter().display(name: "Ghostty", bundleID: "com.mitchellh.ghostty") == "Ghostty")
    }

    @Test func denyListMatchesNameOrBundleID() {
        let filter = AppFilter(mode: .deny, list: ["1Password", "com.apple.Notes"])
        #expect(filter.display(name: "1password", bundleID: "com.1password.1password") == nil)
        #expect(filter.display(name: "Notes", bundleID: "com.apple.notes") == nil)
        #expect(filter.display(name: "Xcode", bundleID: "com.apple.dt.Xcode") == "Xcode")
    }

    @Test func allowListWithholdsEverythingElse() {
        let filter = AppFilter(mode: .allow, list: ["Ghostty"])
        #expect(filter.display(name: "Ghostty", bundleID: nil) == "Ghostty")
        #expect(filter.display(name: "Safari", bundleID: "com.apple.Safari") == nil)
    }

    @Test func renameAppliesAfterFiltering() {
        let filter = AppFilter(mode: .allow, list: ["com.microsoft.VSCode"], rename: ["Code": "VS Code"])
        #expect(filter.display(name: "Code", bundleID: "com.microsoft.VSCode") == "VS Code")
    }

    @Test func noNameNoApp() {
        #expect(AppFilter().display(name: nil, bundleID: "x") == nil)
        #expect(AppFilter().display(name: "", bundleID: "x") == nil)
    }
}

@Suite struct SchedulerTests {
    let start = Date(timeIntervalSince1970: 1_000_000)
    let active = Snapshot(afk: false)
    let idle = Snapshot(afk: true)

    @Test func beatsImmediatelyAtFirst() {
        #expect(Scheduler(activeInterval: 60).shouldBeat(now: start, snapshot: active))
    }

    @Test func waitsForTheInterval() {
        var s = Scheduler(activeInterval: 60)
        s.attempted(at: start)
        s.succeeded(active, at: start)
        #expect(!s.shouldBeat(now: start + 59, snapshot: active))
        #expect(s.shouldBeat(now: start + 60, snapshot: active))
    }

    @Test func beatsAtOnceOnAChange() {
        var s = Scheduler(activeInterval: 60)
        s.succeeded(active, at: start)
        #expect(s.shouldBeat(now: start + 5, snapshot: idle))
        #expect(s.shouldBeat(now: start + 5, snapshot: Snapshot(afk: false, call: true)))
        #expect(s.shouldBeat(now: start + 5, snapshot: Snapshot(afk: false, focus: true)))
    }

    @Test func beatsLessOftenWhileIdle() {
        var s = Scheduler(activeInterval: 60)
        s.succeeded(idle, at: start)
        #expect(!s.shouldBeat(now: start + 120, snapshot: idle))
        #expect(s.shouldBeat(now: start + 180, snapshot: idle))
    }

    @Test func ttlCoversSeveralMissedBeats() {
        let s = Scheduler(activeInterval: 60)
        #expect(s.ttl(for: active) == 300)
        #expect(s.ttl(for: idle) == 900)
    }

    @Test func backsOffAfterFailures() {
        var s = Scheduler(activeInterval: 60)
        s.attempted(at: start)
        s.failed()
        #expect(!s.shouldBeat(now: start + 4, snapshot: active))
        #expect(s.shouldBeat(now: start + 5, snapshot: active))

        s.attempted(at: start + 5)
        s.failed()
        #expect(!s.shouldBeat(now: start + 14, snapshot: active))
        #expect(s.shouldBeat(now: start + 15, snapshot: active))

        for _ in 0..<10 { s.failed() }
        #expect(s.backoff(for: active) == 60)
    }

    @Test func networkReturningSkipsTheBackoff() {
        var s = Scheduler(activeInterval: 60)
        s.attempted(at: start)
        s.failed()
        s.failed()
        s.skipBackoff()
        #expect(s.shouldBeat(now: start + 1, snapshot: active))
    }

    @Test func successClearsFailures() {
        var s = Scheduler(activeInterval: 60)
        s.attempted(at: start)
        s.failed()
        s.succeeded(active, at: start + 5)
        #expect(s.failures == 0)
        #expect(!s.shouldBeat(now: start + 30, snapshot: active))
    }
}

@Suite struct BeatTests {
    @Test func omitsUnsetFields() throws {
        let json = String(decoding: Beat(afk: false, app: "Ghostty", ttl: 300).encoded(), as: UTF8.self)
        #expect(json == #"{"afk":false,"app":"Ghostty","ttl":300}"#)
    }

    @Test func offline() {
        let json = String(decoding: Beat.offline(device: "studio").encoded(), as: UTF8.self)
        #expect(json == #"{"device":"studio","offline":true}"#)
    }
}
