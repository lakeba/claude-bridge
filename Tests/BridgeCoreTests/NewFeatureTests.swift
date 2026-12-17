import Foundation
import CryptoKit
import Testing
@testable import BridgeCore

@Suite struct DesktopInstanceTests {
    let def = ClaudeProfile.defaultProfile
    var personal: ClaudeProfile {
        ClaudeProfile(name: "personal", desktop: .init(dataDir: "/Users/me/Library/Application Support/Claude-Personal",
                                                        appPath: "/Users/me/Applications/Claude Personal.app",
                                                        claudeAppPath: "/Applications/Claude.app", color: "blue"))
    }

    @Test func matchesMainProcessesToProfiles() {
        let clone = ProfileManager.clonePath(for: "personal")
        let ps = """
          100 /Applications/Claude.app/Contents/MacOS/Claude
          101 /Applications/Claude.app/Contents/Frameworks/Claude Helper.app/Contents/MacOS/Claude Helper --type=renderer
          200 \(clone)/Contents/MacOS/Claude --user-data-dir=/Users/me/Library/Application Support/Claude-Personal
          300 \(clone)/Contents/MacOS/Claude
          400 /Applications/Claude Duet.app/Contents/MacOS/Aibo
        """
        let found = DesktopInstances.find(in: ps, profiles: [def, personal])
        #expect(found.map(\.pid) == [100, 200, 300])
        #expect(found[0].profileID == def.id)
        #expect(found[1].profileID == "personal")
        #expect(found[2].profileID == nil && found[2].wrongAccountCopyOf == "personal")
    }
}

@Suite struct UserMessageTests {
    @Test func replyToUserSkipsAllowList() {
        let r = Router()
        var c = BridgeConfig()
        c.accounts = [AccountConfig(sessionsDir: "/a", label: "a"), AccountConfig(sessionsDir: "/b", label: "b")]
        let s = SessionRecord(accountID: "/a", pid: 5, name: "Worker", socketPath: "/tmp/cc-socks/5.sock")
        r.noteUserMessage(to: "/tmp/cc-socks/5.sock", config: c)
        let out = r.route(InboundMessage(fromSocket: "/tmp/cc-socks/5.sock", text: "done", hopChain: nil),
                          sessions: [s], config: c, bridgeSocket: "/tmp/cc-socks/1.sock")
        #expect(out == .toUser(sender: s, text: "done"))
    }
}

@Suite struct UpdateTests {
    @Test func versionOrdering() {
        #expect(Updates.isNewer("0.2.0", than: "0.1.9"))
        #expect(Updates.isNewer("0.10.0", than: "0.9.1"))
        #expect(!Updates.isNewer("0.2.0", than: "0.2.0"))
    }

    @Test func signatureCheck() throws {
        let key = Curve25519.Signing.PrivateKey()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("u-\(UUID().uuidString).zip")
        try Data("payload".utf8).write(to: file)
        let sig = try key.signature(for: Data("payload".utf8)).base64EncodedString()
        let pub = key.publicKey.rawRepresentation.base64EncodedString()
        #expect(Updates.verify(file: file, signatureBase64: sig, publicKeyBase64: pub))
        try Data("tampered".utf8).write(to: file)
        #expect(!Updates.verify(file: file, signatureBase64: sig, publicKeyBase64: pub))
    }

    @Test func embeddedKeyIsValid() {
        #expect(Data(base64Encoded: ReleaseKey.publicKey)?.count == 32)
    }
}

@Suite struct EnvironmentTests {
    @Test func dropsClaudeSettings() {
        let env = ["CLAUDE_CONFIG_DIR": "/x", "CLAUDECODE": "1", "ANTHROPIC_API_KEY": "k", "GH_CONFIG_DIR": "/g", "HOME": "/h", "PATH": "/bin"]
        #expect(ProfileManager.cleanEnvironment(env) == ["HOME": "/h", "PATH": "/bin"])
    }
}
