import Foundation
import Vapor

struct OutgoingMail: Sendable {
  let to: String
  let subject: String
  let body: String
}

protocol MailDelivery: Sendable {
  func send(_ mail: OutgoingMail) async throws
}

struct FileMailer: MailDelivery {
  let directory: String
  let clock: @Sendable () -> Date

  init(directory: String, clock: @escaping @Sendable () -> Date = Date.init) {
    self.directory = directory
    self.clock = clock
  }

  func send(_ mail: OutgoingMail) async throws {
    let fm = FileManager.default
    if !fm.fileExists(atPath: directory) {
      try fm.createDirectory(atPath: directory, withIntermediateDirectories: true)
    }
    let ts = ISO8601DateFormatter().string(from: clock()).replacingOccurrences(of: ":", with: "-")
    let path = (directory as NSString).appendingPathComponent("\(ts)-\(UUID().uuidString).eml")
    let content = """
    To: \(mail.to)
    Subject: \(mail.subject)

    \(mail.body)
    """
    try content.write(toFile: path, atomically: true, encoding: .utf8)
  }
}

actor CapturingMailerStore {
  private var mails: [OutgoingMail] = []

  func append(_ mail: OutgoingMail) { mails.append(mail) }
  func all() -> [OutgoingMail] { mails }
  func reset() { mails.removeAll() }
}

struct CapturingMailer: MailDelivery {
  let store: CapturingMailerStore

  init(store: CapturingMailerStore = CapturingMailerStore()) {
    self.store = store
  }

  func send(_ mail: OutgoingMail) async throws {
    await store.append(mail)
  }

  func captured() async -> [OutgoingMail] {
    await store.all()
  }

  func clear() async {
    await store.reset()
  }
}

struct SMTPMailer: MailDelivery {
  let host: String
  let port: Int
  let username: String?
  let password: String?

  func send(_ mail: OutgoingMail) async throws {
    throw ApiError(status: .serviceUnavailable, code: "smtp_not_implemented")
  }
}

extension Application {
  private struct MailDeliveryKey: StorageKey {
    typealias Value = any MailDelivery
  }

  var mail: any MailDelivery {
    get {
      if let existing = storage[MailDeliveryKey.self] {
        return existing
      }
      let defaultMailer = FileMailer(
        directory: Environment.get("MAIL_FILE_DIR") ?? "var/mail"
      )
      storage[MailDeliveryKey.self] = defaultMailer
      return defaultMailer
    }
    set { storage[MailDeliveryKey.self] = newValue }
  }
}
