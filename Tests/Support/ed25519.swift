// Throwaway Ed25519 keys and signatures for the script tests, through CryptoKit (CI's OpenSSL 1.1.1
// can't sign Ed25519 with pkeyutl). Keys are Sparkle's raw 32-byte form, base64.
//   ed25519 new                 prints a new private key
//   ed25519 public <private>    prints its public key
//   ed25519 sign <private> <file>  prints the signature over the file
import CryptoKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("ed25519: \(message)\n".utf8))
    exit(2)
}
func key(_ base64: String) -> Curve25519.Signing.PrivateKey {
    guard let raw = Data(base64Encoded: base64), let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw)
    else { fail("not a 32-byte private key") }
    return key
}
let args = CommandLine.arguments.dropFirst()
switch (args.first, args.count) {
case ("new", 1):
    print(Curve25519.Signing.PrivateKey().rawRepresentation.base64EncodedString())
case ("public", 2):
    print(key(args[args.startIndex + 1]).publicKey.rawRepresentation.base64EncodedString())
case ("sign", 3):
    guard let file = FileManager.default.contents(atPath: args[args.startIndex + 2]) else { fail("cannot read the file") }
    guard let signature = try? key(args[args.startIndex + 1]).signature(for: file) else { fail("signing failed") }
    print(signature.base64EncodedString())
default:
    fail("usage: ed25519 new | public <private> | sign <private> <file>")
}
