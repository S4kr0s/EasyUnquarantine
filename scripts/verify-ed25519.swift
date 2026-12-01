// Checks an EdDSA (Ed25519) signature the way Sparkle does, against SUPublicEDKey.
//   swift scripts/verify-ed25519.swift <public key, base64> <file> <signature, base64>
// Exit 0 when the signature is valid, 1 when it is not, 2 on bad input.
import CryptoKit
import Foundation

let args = CommandLine.arguments
guard args.count == 4,
      let keyData = Data(base64Encoded: args[1]),
      let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData),
      let signature = Data(base64Encoded: args[3]),
      let file = FileManager.default.contents(atPath: args[2]) else {
    FileHandle.standardError.write(Data("verify-ed25519: bad public key, signature or file\n".utf8))
    exit(2)
}
exit(key.isValidSignature(signature, for: file) ? 0 : 1)
