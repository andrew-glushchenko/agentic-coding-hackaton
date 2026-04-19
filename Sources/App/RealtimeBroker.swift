import Foundation
import NIOCore
import Redis
import Vapor

/// JSON envelope carried over Redis pub/sub. `payload` is the raw JSON
/// bytes of the client-facing event body.
struct RealtimeEnvelope: Codable, Sendable {
  let origin: String
  let channel: String
  let recipients: [String]
  let payload: String  // already-encoded JSON
}

/// Publishes events via Redis pub/sub and forwards received messages to
/// the local WebSocketHub. Local delivery is immediate; Redis fan-out is
/// best-effort and deduplicated by origin instance ID.
actor RealtimeBroker {
  static let channelName = "realtime:events"

  private let hub: WebSocketHub
  private let redis: (any RedisClient)?
  private let instanceID: String
  private var subscribed = false

  init(hub: WebSocketHub, redis: (any RedisClient)?) {
    self.hub = hub
    self.redis = redis
    self.instanceID = UUID().uuidString
  }

  func subscribeIfNeeded() async {
    guard !subscribed, let redis else { return }
    subscribed = true
    let hub = self.hub
    let myID = self.instanceID
    do {
      try await redis.subscribe(
        to: [RedisChannelName(Self.channelName)],
        messageReceiver: { _, message in
          guard let raw = message.string,
            let data = raw.data(using: .utf8),
            let env = try? JSONDecoder().decode(RealtimeEnvelope.self, from: data),
            env.origin != myID
          else { return }
          let recipients = Set(env.recipients.compactMap { UUID(uuidString: $0) })
          let frame = Self.wire(channel: env.channel, payloadJSON: env.payload)
          Task { await hub.deliverText(frame, toUsers: recipients) }
        },
        onSubscribe: nil,
        onUnsubscribe: nil
      ).get()
    } catch {
      subscribed = false
    }
  }

  /// Publish a pre-encoded JSON payload to the given recipients on a named channel.
  func publishRaw(
    channel: String, recipients: Set<UUID>, payloadJSON: String
  ) async {
    if recipients.isEmpty { return }
    let frame = Self.wire(channel: channel, payloadJSON: payloadJSON)
    Self.brokerLog("publishRaw before-deliver channel=\(channel) n=\(recipients.count)")
    await hub.deliverText(frame, toUsers: recipients)
    Self.brokerLog("publishRaw after-deliver channel=\(channel)")

    guard let redis else {
      Self.brokerLog("publishRaw no-redis channel=\(channel)")
      return
    }
    let envelope = RealtimeEnvelope(
      origin: instanceID,
      channel: channel,
      recipients: recipients.map { $0.uuidString },
      payload: payloadJSON
    )
    guard let data = try? JSONEncoder().encode(envelope),
      let text = String(data: data, encoding: .utf8)
    else { return }
    _ = try? await redis.publish(text, to: RedisChannelName(Self.channelName)).get()
    Self.brokerLog("publishRaw redis-published channel=\(channel)")
  }

  private static func brokerLog(_ message: String) {
    FileHandle.standardError.write(Data("[broker] \(message)\n".utf8))
  }

  private static func wire(channel: String, payloadJSON: String) -> String {
    #"{"channel":"\#(channel)","payload":"# + payloadJSON + "}"
  }
}

extension RealtimeBroker {
  /// Convenience overload: encode `payload` to JSON and forward to `publishRaw`.
  func publish<T: Encodable & Sendable>(
    channel: String, recipients: Set<UUID>, payload: T
  ) async {
    guard let data = try? JSONEncoder().encode(payload),
      let json = String(data: data, encoding: .utf8)
    else { return }
    await publishRaw(channel: channel, recipients: recipients, payloadJSON: json)
  }
}

private struct RealtimeBrokerKey: StorageKey {
  typealias Value = RealtimeBroker
}

extension Application {
  var realtimeBroker: RealtimeBroker {
    if let existing = storage[RealtimeBrokerKey.self] { return existing }
    // Redis fan-out is opt-in; single-instance and test runs use
    // local-only delivery to avoid requiring a booted pool.
    let useRedis = Environment.get("REALTIME_BROKER_SUBSCRIBE") == "1"
    let broker = RealtimeBroker(
      hub: webSocketHub, redis: useRedis ? redis : nil)
    storage[RealtimeBrokerKey.self] = broker
    return broker
  }
}
