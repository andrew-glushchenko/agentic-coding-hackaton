import Foundation

enum NormalizedIdentity {
  static func email(_ raw: String) -> String {
    raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }

  static func username(_ raw: String) -> String {
    raw.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  static func usernameKey(_ raw: String) -> String {
    username(raw).lowercased()
  }

  static func roomName(_ raw: String) -> String {
    raw.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  static func roomNameKey(_ raw: String) -> String {
    roomName(raw).lowercased()
  }

  static func isValidUsername(_ raw: String) -> Bool {
    let normalized = username(raw)
    guard (3...32).contains(normalized.count) else { return false }
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-")
    return normalized.unicodeScalars.allSatisfy(allowed.contains)
  }

  static func isValidEmail(_ raw: String) -> Bool {
    let e = email(raw)
    guard e.count >= 3, e.count <= 320 else { return false }
    let parts = e.split(separator: "@")
    guard parts.count == 2, !parts[0].isEmpty, parts[1].contains(".") else { return false }
    return true
  }

  static func isValidPassword(_ raw: String) -> Bool {
    (8...256).contains(raw.count)
  }
}
