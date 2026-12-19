// Verifies a Sparkle EdDSA signature with the PUBLIC key only, so release-blob.sh never has to open
// the Keychain to check what it just signed (each `sign_update --verify` reads the private key and
// macOS asks for the password every time).
//
//   swift tools/ed_verify.swift <public key base64> <file> <signature base64>   an archive (DMG)
//   swift tools/ed_verify.swift <public key base64> <file.xml>                   a signed appcast
//
// The appcast form follows Sparkle 2.9+ (SPUExtractSignedFeed.m): the signed content is everything
// before the last "<!-- sparkle-signatures:\n" block, which holds "edSignature:" and "length:" lines.
// Exit 0 when the signature verifies, 1 otherwise (with the reason on stderr).
import CryptoKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let args = CommandLine.arguments
guard args.count == 3 || args.count == 4 else {
    fail("usage: ed_verify.swift <public key base64> <file> [<signature base64>]")
}
guard let keyData = Data(base64Encoded: args[1]), keyData.count == 32,
      let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData) else {
    fail("not an Ed25519 public key: \(args[1])")
}
guard let file = FileManager.default.contents(atPath: args[2]) else { fail("cannot read \(args[2])") }

let content: Data
let signatureB64: String
if args.count == 4 {
    content = file
    signatureB64 = args[3]
} else {
    let prefix = Data("<!-- sparkle-signatures:\n".utf8)
    guard let p = file.range(of: prefix, options: .backwards) else { fail("\(args[2]) has no sparkle-signatures block") }
    guard let s = file.range(of: Data("-->".utf8), in: p.upperBound..<file.endIndex) else { fail("unterminated signature block") }
    content = file.subdata(in: file.startIndex..<p.lowerBound)
    let block = String(decoding: file.subdata(in: p.upperBound..<s.lowerBound), as: UTF8.self)
    var sig: String?
    var length: Int?
    for line in block.split(separator: "\n") {
        if line.hasPrefix("edSignature:") { sig = line.dropFirst("edSignature:".count).trimmingCharacters(in: .whitespaces) }
        if line.hasPrefix("length:") { length = Int(line.dropFirst("length:".count).trimmingCharacters(in: .whitespaces)) }
    }
    guard let sig else { fail("no edSignature in the signature block") }
    if let length, length != content.count { fail("signed length \(length), content is \(content.count) bytes") }
    signatureB64 = sig
}
guard let signature = Data(base64Encoded: signatureB64, options: .ignoreUnknownCharacters), signature.count == 64 else {
    fail("not an Ed25519 signature: \(signatureB64)")
}
guard key.isValidSignature(signature, for: content) else { fail("signature does not verify with \(args[1])") }
print("verified")
