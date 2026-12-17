import Foundation
import Testing
@testable import BridgeCore

/// Creates and removes a real profile. It only runs with a throwaway home folder:
///   CB_INTEGRATION=1 CFFIXED_USER_HOME=/tmp/cb-home XDG_CONFIG_HOME=/tmp/cb-home/.config SHELL=/bin/zsh swift test --filter ProfileIntegration
@Suite(.enabled(if: ProcessInfo.processInfo.environment["CB_INTEGRATION"] == "1"
                && ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil))
struct ProfileIntegrationTests {
    @Test func createThenRemove() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        #expect((home as NSString).resolvingSymlinksInPath == ((ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] ?? "") as NSString).resolvingSymlinksInPath)

        let notes = try ProfileManager.create(NewProfileRequest(name: "acme", desktop: true, code: true, seedCodeSetup: false))
        print(notes.joined(separator: "\n"))
        let p = try #require(ProfileRegistry.load().first { $0.name == "acme" })
        #expect(p.desktop?.dataDir == "\(home)/Library/Application Support/Claude-ACME")
        #expect(FileManager.default.fileExists(atPath: "\(home)/Applications/Claude ACME.app/Contents/Resources/Scripts/main.scpt"))
        #expect(p.code?.configDir == "\(home)/.claude-acme")
        #expect(ShellAliases.managedLines(rcPath: "\(home)/.zshrc").map(\.name) == ["claude-acme"])
        if ProcessInfo.processInfo.environment["CB_KEEP"] == "1" { return }

        try ProfileManager.remove(p, options: .init(trashDesktopData: false, trashCodeConfig: false))
        #expect(ProfileRegistry.load().isEmpty)
        #expect(ShellAliases.managedLines(rcPath: "\(home)/.zshrc").isEmpty)
    }
}
