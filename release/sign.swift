import CryptoKit
import Foundation

let args = Array(CommandLine.arguments.dropFirst())

if args == ["keygen"] {
    let key = Curve25519.Signing.PrivateKey()
    print("private:", key.rawRepresentation.base64EncodedString())
    print("public:", key.publicKey.rawRepresentation.base64EncodedString())
    exit(0)
}

guard !args.isEmpty,
      let secret = ProcessInfo.processInfo.environment["RELEASE_SIGNING_KEY"],
      let raw = Data(base64Encoded: secret.trimmingCharacters(in: .whitespacesAndNewlines)),
      let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else {
    FileHandle.standardError.write(Data("usage: swift sign.swift keygen\n       RELEASE_SIGNING_KEY=<private key> swift sign.swift <file>...\n".utf8))
    exit(1)
}

for path in args {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    let signature = try key.signature(for: data).base64EncodedString()
    try Data((signature + "\n").utf8).write(to: URL(fileURLWithPath: path + ".sig"))
    print("Signed \(path)")
}
