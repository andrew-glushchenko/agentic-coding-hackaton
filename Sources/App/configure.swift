import Fluent
import FluentPostgresDriver
import Foundation
import JWT
import Redis
import Vapor

public func configure(_ app: Application) async throws {
  let hostname = Environment.get("DATABASE_HOST") ?? "localhost"
  let port =
    Environment.get("DATABASE_PORT").flatMap(Int.init)
    ?? SQLPostgresConfiguration.ianaPortNumber
  let username = Environment.get("DATABASE_USERNAME") ?? "vapor"
  let password = Environment.get("DATABASE_PASSWORD") ?? "vapor_password"
  let database = Environment.get("DATABASE_NAME") ?? "vapor_db"

  let pgConfig = SQLPostgresConfiguration(
    hostname: hostname,
    port: port,
    username: username,
    password: password,
    database: database,
    tls: .disable
  )
  app.databases.use(.postgres(configuration: pgConfig), as: .psql)

  let jwtSecret = Environment.get("JWT_SECRET") ?? "dev-jwt-secret-change-in-production"
  await app.jwt.keys.add(hmac: HMACKey(from: jwtSecret), digestAlgorithm: .sha256)

  if let redisURLString = Environment.get("REDIS_URL"),
    let redisURL = URL(string: redisURLString)
  {
    app.redis.configuration = try RedisConfiguration(url: redisURL)
  } else {
    app.redis.configuration = try RedisConfiguration(
      hostname: Environment.get("REDIS_HOST") ?? "localhost",
      port: 6379
    )
  }

  app.routes.defaultMaxBodySize = "25mb"

  app.middleware = .init()
  app.middleware.use(apiErrorMiddleware())

  app.migrations.add(User.CreateUser())
  app.migrations.add(Session.CreateSession())
  app.migrations.add(PasswordResetCredential.CreatePasswordResetCredential())
  app.migrations.add(FriendshipEdge.CreateFriendshipEdge())
  app.migrations.add(UserBan.CreateUserBan())
  app.migrations.add(PersonalDialog.CreatePersonalDialog())
  app.migrations.add(Room.CreateRoom())
  app.migrations.add(RoomMembership.CreateRoomMembership())
  app.migrations.add(RoomBan.CreateRoomBan())
  app.migrations.add(RoomInvitation.CreateRoomInvitation())
  app.migrations.add(Message.CreateMessage())
  app.migrations.add(Attachment.CreateAttachment())
  app.migrations.add(ConversationReadMarker.CreateConversationReadMarker())
  app.migrations.add(PresenceTab.CreatePresenceTab())

  let allowedOrigins = parseAllowedOrigins(Environment.get("CORS_ALLOWED_ORIGINS"))
  if !allowedOrigins.isEmpty {
    let corsConfig = CORSMiddleware.Configuration(
      allowedOrigin: .any(allowedOrigins),
      allowedMethods: [.GET, .POST, .PUT, .PATCH, .DELETE, .OPTIONS],
      allowedHeaders: [
        .accept, .authorization, .contentType, .origin, .xRequestedWith, .userAgent,
        .accessControlAllowOrigin,
      ]
    )
    app.middleware.use(CORSMiddleware(configuration: corsConfig))
  }

  app.middleware.use(
    FileMiddleware(
      publicDirectory: app.directory.publicDirectory,
      defaultFile: "index.html"
    )
  )

  try routes(app)

  // Force broker instantiation so publish-time calls don't race with bootstrap.
  _ = app.realtimeBroker
  if Environment.get("REALTIME_BROKER_SUBSCRIBE") == "1" {
    app.lifecycle.use(RealtimeBrokerSubscriber())
  }
}

struct RealtimeBrokerSubscriber: LifecycleHandler {
  func didBoot(_ app: Application) throws {
    Task { await app.realtimeBroker.subscribeIfNeeded() }
  }
}

func parseAllowedOrigins(_ raw: String?) -> [String] {
  guard let raw else { return [] }
  return raw.split(separator: ",")
    .map { $0.trimmingCharacters(in: .whitespaces) }
    .filter { !$0.isEmpty }
}

