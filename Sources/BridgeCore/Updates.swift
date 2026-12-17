import Foundation
import CryptoKit

/// Updates come from this repository's GitHub Releases. The repository is private, so the
/// GitHub CLI (`gh`), already signed in on the Mac, does the downloading. Every release zip
/// carries an Ed25519 signature (`<zip>.sig`, base64) made with the release key; the app only
/// installs a zip whose signature matches the public key built into it.
public enum Updates {
    public static let repository = "lakeba/claude-bridge"

    public struct Release: Sendable, Equatable {
        public var version: String
        public var tag: String
        public var notes: String
        public var zipName: String
    }

    public enum Failure: Error, CustomStringConvertible {
        case noGH, gh(String), noAsset, badSignature, badBundle(String)
        public var description: String {
            switch self {
            case .noGH: return "The GitHub CLI (gh) is needed for updates: install it and run gh auth login."
            case .gh(let s): return "gh: \(s.trimmingCharacters(in: .whitespacesAndNewlines))"
            case .noAsset: return "The release has no signed app zip."
            case .badSignature: return "The download's signature does not match. Not installed."
            case .badBundle(let s): return s
            }
        }
    }

    /// `gh` as the login shell finds it (apps started from the Dock lack the shell's PATH).
    public static func ghPath() -> String? {
        for p in ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"] where FileManager.default.isExecutableFile(atPath: p) { return p }
        let r = ProfileManager.run("/bin/zsh", ["-lc", "command -v gh"])
        let path = r.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return r.status == 0 && path.hasPrefix("/") ? path : nil
    }

    public static func latest() throws -> Release {
        guard let gh = ghPath() else { throw Failure.noGH }
        let r = ProfileManager.run(gh, ["release", "view", "--repo", repository, "--json", "tagName,body,assets"])
        guard r.status == 0, let data = r.output.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = obj["tagName"] as? String else { throw Failure.gh(r.output) }
        let assets = (obj["assets"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        guard let zip = assets.first(where: { $0.hasSuffix(".zip") }), assets.contains(zip + ".sig") else { throw Failure.noAsset }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        return Release(version: version, tag: tag, notes: obj["body"] as? String ?? "", zipName: zip)
    }

    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        ProfileManager.compareVersions(candidate, current) > 0
    }

    /// Downloads and checks the release; returns the path of the verified app, ready to install.
    public static func download(_ release: Release, publicKey: String) throws -> URL {
        guard let gh = ghPath() else { throw Failure.noGH }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ClaudeBridgeUpdate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let r = ProfileManager.run(gh, ["release", "download", release.tag, "--repo", repository, "--dir", dir.path,
                                        "--pattern", release.zipName, "--pattern", release.zipName + ".sig"])
        guard r.status == 0 else { throw Failure.gh(r.output) }
        let zip = dir.appendingPathComponent(release.zipName)
        let sig = try String(contentsOf: dir.appendingPathComponent(release.zipName + ".sig"), encoding: .utf8)
        guard verify(file: zip, signatureBase64: sig, publicKeyBase64: publicKey) else { throw Failure.badSignature }

        let unzip = ProfileManager.run("/usr/bin/ditto", ["-x", "-k", zip.path, dir.path])
        guard unzip.status == 0 else { throw Failure.badBundle("Could not unzip the update: \(unzip.output)") }
        let app = dir.appendingPathComponent("Claude Bridge.app")
        guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier ?? "io.github.lakeba.ClaudeBridge",
              (info["CFBundleShortVersionString"] as? String) == release.version else {
            throw Failure.badBundle("The update is not a Claude Bridge \(release.version) app.")
        }
        _ = ProfileManager.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app.path])
        return app
    }

    public static func verify(file: URL, signatureBase64: String, publicKeyBase64: String) -> Bool {
        guard let data = try? Data(contentsOf: file),
              let sig = Data(base64Encoded: signatureBase64.trimmingCharacters(in: .whitespacesAndNewlines)),
              let keyData = Data(base64Encoded: publicKeyBase64),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData) else { return false }
        return key.isValidSignature(sig, for: data)
    }

    /// Replaces the running app with `newApp` and relaunches it, after this process exits.
    public static func installAndRelaunch(_ newApp: URL, replacing current: URL, waitingFor pid: Int32) throws {
        let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        let log = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/ClaudeBridge/update.log").path
        let app = current.path
        let script = """
        #!/bin/bash
        mkdir -p "$(dirname "\(log)")"; exec >>"\(log)" 2>&1
        echo "$(date '+%F %T') installing \(newApp.path) over \(app)"
        for i in $(seq 1 100); do kill -0 \(pid) 2>/dev/null || break; sleep 0.2; done
        rm -rf "\(app).old"
        if mv "\(app)" "\(app).old" && mv "\(newApp.path)" "\(app)"; then rm -rf "\(app).old"; else
          echo "swap failed, restoring"; [ -d "\(app)" ] || mv "\(app).old" "\(app)"; fi
        "\(lsregister)" -f "\(app)" || true
        # Relaunch, and make sure it is really running: a launch right after the swap can be lost.
        for i in 1 2 3 4 5 6; do
          pgrep -xq ClaudeBridge && break
          open "\(app)" || true
          sleep 3
        done
        echo "$(date '+%F %T') done, running: $(pgrep -x ClaudeBridge || echo no)"
        """
        let label = "io.github.lakeba.ClaudeBridge.install.\(UUID().uuidString.prefix(8))"
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(label).sh")
        try (script + "\nlaunchctl remove \(label)\n").write(to: file, atomically: true, encoding: .utf8)
        // Run it as its own launchd job: macOS ends the processes an app started shortly after
        // the app quits, which would cut the swap short.
        let r = ProfileManager.run("/bin/launchctl", ["submit", "-l", label, "--", "/bin/bash", file.path])
        guard r.status == 0 else { throw Failure.badBundle("Could not start the installer: \(r.output)") }
    }
}
