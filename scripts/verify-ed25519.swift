import CryptoKit
import Foundation

let args = CommandLine.arguments
guard args.count == 4, let keyData = Data(base64Encoded: args[1]),
      let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData),
      let sig = Data(base64Encoded: args[3]), let file = FileManager.default.contents(atPath: args[2]) else {
    FileHandle.standardError.write(Data("verify-ed25519: bad public key, signature or file\n".utf8)); exit(2)
}
exit(key.isValidSignature(sig, for: file) ? 0 : 1)
