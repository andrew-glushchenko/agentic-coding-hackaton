import Foundation

enum CursorCodec {
  struct Cursor: Equatable, Sendable {
    let createdAt: Date
    let id: UUID
  }

  static func encode(_ cursor: Cursor) -> String {
    let ts = cursor.createdAt.timeIntervalSince1970
    let raw = "\(ts)|\(cursor.id.uuidString)"
    return Data(raw.utf8).base64EncodedString()
  }

  static func decode(_ raw: String) -> Cursor? {
    guard let data = Data(base64Encoded: raw),
      let text = String(data: data, encoding: .utf8)
    else { return nil }
    let parts = text.split(separator: "|", maxSplits: 1)
    guard parts.count == 2,
      let ts = TimeInterval(parts[0]),
      let id = UUID(uuidString: String(parts[1]))
    else { return nil }
    return Cursor(createdAt: Date(timeIntervalSince1970: ts), id: id)
  }
}
