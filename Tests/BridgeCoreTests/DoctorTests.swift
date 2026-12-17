import Foundation
import Testing
@testable import BridgeCore

@Suite struct DoctorTests {
    func profile(_ name: String, color: String? = nil, code: Bool = false) -> ClaudeProfile {
        var p = ClaudeProfile(name: name)
        p.desktop = .init(dataDir: NSTemporaryDirectory(), appPath: "/nonexistent/\(name).app", claudeAppPath: "/Applications/Claude.app", color: color)
        if code { p.code = .init(configDir: "/nonexistent/.claude-\(name)", aliasName: "claude-\(name)", shell: "zsh", rcPath: "/rc", ghConfigDir: nil) }
        return p
    }

    func healthy() -> Doctor.Facts {
        var f = Doctor.Facts()
        f.claudeAppPath = "/Applications/Claude.app"
        f.claudeCLIPath = "/usr/local/bin/claude"
        f.ghPath = "/opt/homebrew/bin/gh"
        f.ghSignedIn = true
        return f
    }

    @Test func healthySetupHasNoWarnings() {
        var f = healthy()
        let p = profile("work")
        f.profiles = [p]
        var s = ProfileStatus(); s.launcherExists = true; s.desktopSignedIn = true; s.copy = .current
        f.statuses = [p.id: s]
        let checks = Doctor.run(f)
        #expect(Doctor.worst(checks) < .warning)
        #expect(checks.contains { $0.id == "work-ok" })
    }

    @Test func findsFixableProblems() {
        var f = healthy()
        let p = profile("work", color: "blue", code: true)
        f.profiles = [p]
        var s = ProfileStatus(); s.launcherExists = true; s.desktopSignedIn = true; s.copy = .behind
        f.statuses = [p.id: s]
        f.hasCustomIcon = [p.id: false]
        f.aliasesInRC = ["/rc": []]
        f.bridgeStatus = .paused("Claude Code 9.9.9 isn't checked")
        f.untrustedVersions = ["9.9.9"]
        let checks = Doctor.run(f)
        #expect(checks.first { $0.id == "work-copy" }?.fix == .updateCopy(profile: "work"))
        #expect(checks.first { $0.id == "work-color" }?.fix == .reapplyColor(profile: "work"))
        #expect(checks.contains { $0.id == "work-alias" && $0.level == .warning })
        #expect(checks.first { $0.id == "bridge" }?.fix == .trustVersions)
        #expect(!checks.contains { $0.id == "work-ok" })
    }

    @Test func runningCopyIsNotOfferedAnUpdate() {
        var f = healthy()
        let p = profile("work")
        f.profiles = [p]
        var s = ProfileStatus(); s.launcherExists = true; s.copy = .behind; s.desktopRunning = true
        f.statuses = [p.id: s]
        #expect(Doctor.run(f).first { $0.id == "work-copy" }?.fix == nil)
    }

    @Test func missingClaudeAndGH() {
        var f = Doctor.Facts()
        f.bridgeEnabled = false
        let checks = Doctor.run(f)
        #expect(checks.first { $0.id == "claude" }?.level == .problem)
        #expect(checks.first { $0.id == "gh" }?.fix == .installGH)
        #expect(checks.first { $0.id == "bridge" }?.fix == .turnBridgeOn)
        #expect(Doctor.worst(checks) == .problem)
        #expect(Doctor.report(checks, appVersion: "1.0").contains("✗ Claude isn't installed"))
    }

    @Test func flagsSessionNamedLikeTheBridge() {
        var f = healthy()
        f.sessionsNamedLikeBridge = ["personal"]
        #expect(Doctor.run(f).first { $0.id == "name-clash" }?.level == .warning)
        #expect(!Registry.isBridgeProcess(getpid()))
    }

    @Test func flagsClaudeOnTheWrongFolder() {
        var f = healthy()
        let p = profile("work", code: true)
        f.profiles = [ClaudeProfile.defaultProfile, p]
        var s = ProfileStatus(); s.launcherExists = true; s.desktopSignedIn = true; s.copy = .current
        f.statuses = [p.id: s]
        f.runningConfigDirs = [ClaudeProfile.defaultProfile.id: "/Users/me/.claude-work", p.id: "/nonexistent/.claude-work"]
        let checks = Doctor.run(f)
        #expect(checks.first { $0.id == "default-env" }?.fix == .restartDesktop(profile: "(default)"))
        #expect(!checks.contains { $0.id == "work-env" })
        let none: String? = nil
        f.runningConfigDirs = [ClaudeProfile.defaultProfile.id: none, p.id: none]
        let again = Doctor.run(f)
        #expect(!again.contains { $0.id == "default-env" })
        #expect(again.contains { $0.id == "work-env" && $0.level == .problem })
    }
}
