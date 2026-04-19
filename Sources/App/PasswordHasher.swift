import Crypto
import Foundation
import Vapor

enum PasswordHasher {
  static func hash(_ plaintext: String) throws -> String {
    try Bcrypt.hash(plaintext, cost: 12)
  }

  static func verify(_ plaintext: String, against digest: String) -> Bool {
    (try? Bcrypt.verify(plaintext, created: digest)) ?? false
  }
}

enum DigestHasher {
  static func sha256Hex(_ input: String) -> String {
    let digest = SHA256.hash(data: Data(input.utf8))
    return digest.map { String(format: "%02x", $0) }.joined()
  }

  static func randomOpaqueToken(byteCount: Int = 32) -> String {
    var bytes = [UInt8](repeating: 0, count: byteCount)
    for i in 0..<byteCount { bytes[i] = UInt8.random(in: 0...255) }
    return Data(bytes).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }
}
