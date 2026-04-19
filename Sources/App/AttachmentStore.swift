import Foundation
import Vapor

struct AttachmentStore: Sendable {
  static let maxBytes = 20 * 1024 * 1024
  static let maxImageBytes = 3 * 1024 * 1024

  let rootURL: URL

  init(rootPath: String) throws {
    let root = URL(fileURLWithPath: rootPath, isDirectory: true)
    try FileManager.default.createDirectory(
      at: root, withIntermediateDirectories: true)
    guard FileManager.default.isWritableFile(atPath: root.path) else {
      throw Abort(.internalServerError, reason: "attachment_dir_not_writable")
    }
    self.rootURL = root
  }

  static func makeFromEnv() throws -> AttachmentStore {
    let path = Environment.get("ATTACHMENT_DIR") ?? "var/attachments"
    return try AttachmentStore(rootPath: path)
  }

  func put(_ bytes: Data, storageKey: String) throws {
    let url = fileURL(for: storageKey)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try bytes.write(to: url, options: .atomic)
  }

  func get(storageKey: String) throws -> Data {
    try Data(contentsOf: fileURL(for: storageKey))
  }

  func delete(storageKey: String) throws {
    let url = fileURL(for: storageKey)
    if FileManager.default.fileExists(atPath: url.path) {
      try FileManager.default.removeItem(at: url)
    }
  }

  private func fileURL(for storageKey: String) -> URL {
    let prefix = String(storageKey.prefix(2))
    return
      rootURL
      .appendingPathComponent(prefix, isDirectory: true)
      .appendingPathComponent(storageKey)
  }

  static func isImageContent(contentType: String, firstBytes: Data) -> Bool {
    if contentType.lowercased().hasPrefix("image/") { return true }
    return sniffImage(firstBytes)
  }

  private static func sniffImage(_ data: Data) -> Bool {
    if data.count >= 8,
      data[0] == 0x89, data[1] == 0x50, data[2] == 0x4E, data[3] == 0x47
    {
      return true  // PNG
    }
    if data.count >= 3, data[0] == 0xFF, data[1] == 0xD8, data[2] == 0xFF {
      return true  // JPEG
    }
    if data.count >= 6,
      data[0] == 0x47, data[1] == 0x49, data[2] == 0x46, data[3] == 0x38
    {
      return true  // GIF
    }
    if data.count >= 12,
      data[0] == 0x52, data[1] == 0x49, data[2] == 0x46, data[3] == 0x46,
      data[8] == 0x57, data[9] == 0x45, data[10] == 0x42, data[11] == 0x50
    {
      return true  // WEBP (RIFF....WEBP)
    }
    return false
  }

  static func sanitizeFilename(_ raw: String) -> String {
    let trimmed = raw.replacingOccurrences(of: "\"", with: "_")
      .replacingOccurrences(of: "\\", with: "_")
      .replacingOccurrences(of: "\n", with: "_")
      .replacingOccurrences(of: "\r", with: "_")
    return trimmed.isEmpty ? "file" : trimmed
  }
}

private struct AttachmentStoreStorageKey: StorageKey {
  typealias Value = AttachmentStore
}

extension Application {
  var attachmentStore: AttachmentStore {
    get {
      if let existing = self.storage[AttachmentStoreStorageKey.self] {
        return existing
      }
      let store = try! AttachmentStore.makeFromEnv()
      self.storage[AttachmentStoreStorageKey.self] = store
      return store
    }
    set {
      self.storage[AttachmentStoreStorageKey.self] = newValue
    }
  }
}
