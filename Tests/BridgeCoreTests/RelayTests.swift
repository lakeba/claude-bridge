import Foundation
import CryptoKit
import Testing
@testable import BridgeCore

@Suite struct RelayCryptoTests {
    @Test func bothSidesAgreeOnKeyAndCode() throws {
        let a = Curve25519.KeyAgreement.PrivateKey(), b = Curve25519.KeyAgreement.PrivateKey()
        let secret = RelayCrypto.newSecret()
        let ka = try RelayCrypto.pairKey(mine: a, theirs: RelayCrypto.publicKeyString(b), secret: secret)
        let kb = try RelayCrypto.pairKey(mine: b, theirs: RelayCrypto.publicKeyString(a), secret: secret)
        #expect(RelayCrypto.keyString(ka) == RelayCrypto.keyString(kb))
        let code = RelayCrypto.pairingCode(ka)
        #expect(code.count == 6 && code == RelayCrypto.pairingCode(kb))

        // A relay that swaps in its own key, or doesn't know the secret, ends up with another code.
        let m = Curve25519.KeyAgreement.PrivateKey()
        let km = try RelayCrypto.pairKey(mine: a, theirs: RelayCrypto.publicKeyString(m), secret: secret)
        #expect(RelayCrypto.pairingCode(km) != code)
        let kx = try RelayCrypto.pairKey(mine: a, theirs: RelayCrypto.publicKeyString(b), secret: RelayCrypto.newSecret())
        #expect(RelayCrypto.keyString(kx) != RelayCrypto.keyString(ka))
    }

    @Test func proofAndSealing() throws {
        let secret = RelayCrypto.newSecret()
        let p = RelayCrypto.proof(secret: secret, claimerKey: "KEY")
        #expect(RelayCrypto.checkProof(p, secret: secret, claimerKey: "KEY"))
        #expect(!RelayCrypto.checkProof(p, secret: secret, claimerKey: "OTHER"))
        let key = SymmetricKey(size: .bits256)
        let box = try RelayCrypto.seal(Data("hello".utf8), key: key, context: "t1/0")
        #expect(try RelayCrypto.open(box, key: key, context: "t1/0") == Data("hello".utf8))
        #expect(throws: (any Error).self) { try RelayCrypto.open(box, key: key, context: "t1/1") }
    }
}

@Suite struct SessionPackageTests {
    let fm = FileManager.default

    func run(_ args: [String], in dir: String) { _ = SessionPackage.sh("/usr/bin/git", args, in: dir) }

    @Test func roundTripsAGitProject() throws {
        let root = fm.temporaryDirectory.appendingPathComponent("pkg-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let src = root.appendingPathComponent("office/Projects/shop").path
        try fm.createDirectory(atPath: src, withIntermediateDirectories: true)
        run(["init", "-q", "-b", "main"], in: src)
        run(["config", "user.email", "t@example.com"], in: src); run(["config", "user.name", "T"], in: src)
        try "one\n".write(toFile: src + "/a.txt", atomically: true, encoding: .utf8)
        try "node\n".write(toFile: src + "/.gitignore", atomically: true, encoding: .utf8)
        run(["add", "."], in: src); run(["commit", "-qm", "first"], in: src)
        try "one\ntwo\n".write(toFile: src + "/a.txt", atomically: true, encoding: .utf8)      // uncommitted
        try "new\n".write(toFile: src + "/b.txt", atomically: true, encoding: .utf8)            // untracked
        try "SECRET=1\n".write(toFile: src + "/.env", atomically: true, encoding: .utf8)        // secret

        let history = root.appendingPathComponent("hist.jsonl")
        try "{\"cwd\":\"\(src)\",\"x\":\"\(src.replacingOccurrences(of: "/", with: "\\/"))/a.txt\"}\n".write(to: history, atomically: true, encoding: .utf8)
        let info = SessionPackage.projectInfo(src)
        #expect(info.isGit && info.branch == "main" && info.secretFiles == [".env"])

        let pkg = try SessionPackage.pack(cliSessionId: "abc", title: "Shop", history: history.path, cwd: src, sourceName: "Office",
                                          includeProject: true, includeSecrets: false, into: root)
        let (m, work) = try SessionPackage.readManifest(pkg, scratch: root)
        #expect(m.isGit && m.hasProject && !m.hasSecrets && m.title == "Shop")

        let dest = root.appendingPathComponent("home/Projects/shop").path
        let code = root.appendingPathComponent("home/.claude").path
        let r = try SessionPackage.unpack(work, manifest: m, projectPath: dest, codeFolder: code, peerName: "Office MacBook")
        #expect(try String(contentsOfFile: dest + "/a.txt", encoding: .utf8) == "one\ntwo\n")
        #expect(fm.fileExists(atPath: dest + "/b.txt"))
        #expect(!fm.fileExists(atPath: dest + "/.env"))
        let hist = try String(contentsOfFile: r.historyPath, encoding: .utf8)
        #expect(hist.contains(dest) && !hist.contains(src))
        #expect(r.historyPath.contains("/projects/\(SessionPackage.encodeProjectFolder(dest))/abc.jsonl"))

        // Bringing it again into the same, now changed, repo makes a worktree on a new branch.
        let pkg2 = try SessionPackage.pack(cliSessionId: "def", title: "Shop", history: history.path, cwd: src, sourceName: "Office",
                                           includeProject: true, includeSecrets: true, into: root)
        let (m2, work2) = try SessionPackage.readManifest(pkg2, scratch: root)
        let r2 = try SessionPackage.unpack(work2, manifest: m2, projectPath: dest, codeFolder: code, peerName: "Office MacBook")
        #expect(r2.projectPath != dest && r2.projectPath.contains("from-office-macbook"))
        #expect(fm.fileExists(atPath: r2.projectPath + "/.env"))
    }

    /// Secrets under other names, in subfolders or in another project inside this one are never
    /// sent unasked, and what can't come along is named on both sides.
    @Test func namesWhatStaysBehindAndAsksForEverySecret() throws {
        let root = fm.temporaryDirectory.appendingPathComponent("pkg-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let src = root.appendingPathComponent("office/app").path
        func write(_ path: String, _ text: String = "x\n") throws {
            try fm.createDirectory(atPath: ((src + "/" + path) as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try text.write(toFile: src + "/" + path, atomically: true, encoding: .utf8)
        }
        try write(".gitignore", "platform/\nlegacy/\nnode_modules/\n")
        run(["init", "-q", "-b", "main"], in: src)
        for r in ["platform", "candidate"] {
            try write("\(r)/code.txt"); try write("\(r)/.env")
            run(["init", "-q"], in: src + "/" + r)
        }
        for f in ["legacy/old.txt", "node_modules/a/index.js", "caffè.txt", "password-form.tsx", "xero-app.local.env",
                  "staging-accounts.local.md.bak-2026", "server/keys/play.p8", "server/.env.local"] { try write(f) }
        SessionPackage.sh("/usr/bin/xattr", ["-w", "test", "1", src + "/password-form.tsx"])
        for c in [["config", "user.email", "t@example.com"], ["config", "user.name", "T"], ["add", ".gitignore"], ["commit", "-qm", "first"]] { run(c, in: src) }
        let history = root.appendingPathComponent("h.jsonl")
        try "{}\n".write(to: history, atomically: true, encoding: .utf8)

        let secrets = ["server/.env.local", "server/keys/play.p8", "staging-accounts.local.md.bak-2026", "xero-app.local.env"]
        let info = SessionPackage.projectInfo(src)
        #expect(info.secretFiles == secrets)
        #expect(info.leftOut == ["candidate/", "legacy/", "platform/"])

        func bring(_ id: String, secrets: Bool) throws -> SessionPackage.Result {
            let pkg = try SessionPackage.pack(cliSessionId: id, title: "App", history: history.path, cwd: src, sourceName: "Office",
                                              includeProject: true, includeSecrets: secrets, into: root)
            let (m, work) = try SessionPackage.readManifest(pkg, scratch: root)
            let listed = SessionPackage.sh("/usr/bin/tar", ["-tf", work.path + "/project/untracked.tar"], in: root.path).out
            #expect(listed.contains("password-form.tsx") && !listed.contains("._"))   // no Mac-only extra files
            return try SessionPackage.unpack(work, manifest: m, projectPath: root.path + "/home-\(id)/app", codeFolder: root.path + "/code", peerName: "Office")
        }
        func there(_ r: SessionPackage.Result) -> Set<String> {
            Set((fm.enumerator(atPath: r.projectPath)?.compactMap { $0 as? String } ?? []).filter { !$0.hasPrefix(".git/") })
        }
        let without = try bring("aaa", secrets: false), files = there(without)
        #expect(files.contains("caffè.txt") && files.contains("password-form.tsx"))
        #expect(files.filter { $0.contains(".env") || $0.contains("accounts") || $0.hasSuffix(".p8") || $0.hasPrefix("candidate") } == [])
        #expect(without.note.contains("platform/") && without.note.contains("Office"))
        #expect(there(try bring("bbb", secrets: true)).isSuperset(of: secrets))
    }

    @Test func encodesLikeClaudeCode() {
        #expect(SessionPackage.encodeProjectFolder("/Users/gp/TestProjects/claude-bridge") == "-Users-gp-TestProjects-claude-bridge")
        #expect(SessionPackage.destination(for: .init(cliSessionId: "x", title: "", cwd: "/Users/a/P/x", sourceHome: "/Users/a", sourceName: "",
                                                       isGit: false, hasProject: false, hasSecrets: false), home: "/Users/b") == "/Users/b/P/x")
    }
}
