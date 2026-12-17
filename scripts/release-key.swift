// The Ed25519 key that signs releases. The private key lives in the login Keychain
// (generic password "Claude Bridge release key"); only the public key is in the repository.
//   swift scripts/release-key.swift ensure        create the key if missing; print the public key
//   swift scripts/release-key.swift sign <file>   print the file's signature (base64)
import Foundation
import CryptoKit

let service = "Claude Bridge release key"

func security(_ args: [String]) -> (Int32, String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    try! p.run()
    let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    p.waitUntilExit()
    return (p.terminationStatus, out.trimmingCharacters(in: .whitespacesAndNewlines))
}

func loadKey() -> Curve25519.Signing.PrivateKey? {
    let (status, out) = security(["find-generic-password", "-s", service, "-a", "release", "-w"])
    guard status == 0, let data = Data(base64Encoded: out) else { return nil }
    return try? Curve25519.Signing.PrivateKey(rawRepresentation: data)
}

let args = CommandLine.arguments.dropFirst()
switch args.first {
case "ensure":
    var key = loadKey()
    if key == nil {
        let k = Curve25519.Signing.PrivateKey()
        let (status, _) = security(["add-generic-password", "-s", service, "-a", "release",
                                    "-w", k.rawRepresentation.base64EncodedString(), "-U"])
        guard status == 0 else { FileHandle.standardError.write("Could not store the key in the Keychain\n".data(using: .utf8)!); exit(1) }
        key = k
    }
    print(key!.publicKey.rawRepresentation.base64EncodedString())
case "sign":
    guard let path = args.dropFirst().first, let data = FileManager.default.contents(atPath: path) else {
        FileHandle.standardError.write("usage: sign <file>\n".data(using: .utf8)!); exit(2)
    }
    guard let key = loadKey() else { FileHandle.standardError.write("No release key; run ensure first\n".data(using: .utf8)!); exit(1) }
    print(try! key.signature(for: data).base64EncodedString())
default:
    FileHandle.standardError.write("usage: release-key.swift ensure | sign <file>\n".data(using: .utf8)!)
    exit(2)
}
