import Fluent
import FluentPostgresDriver
import JWT
import Vapor

func configure(_ app: Application) async throws {
    // Database
    let dbConfig = SQLPostgresConfiguration(
        hostname: Environment.get("DATABASE_HOST") ?? "localhost",
        port: Environment.get("DATABASE_PORT").flatMap(Int.init) ?? SQLPostgresConfiguration.ianaPortNumber,
        username: Environment.get("DATABASE_USERNAME") ?? "vapor",
        password: Environment.get("DATABASE_PASSWORD") ?? "vapor_password",
        database: Environment.get("DATABASE_NAME") ?? "vapor_db",
        tls: .disable
    )
    app.databases.use(.postgres(configuration: dbConfig), as: .psql)

    // Static files
    app.middleware.use(FileMiddleware(publicDirectory: app.directory.publicDirectory))

    // JWT
    let jwtSecret = Environment.get("JWT_SECRET") ?? "dev-secret-key"
    await app.jwt.keys.add(hmac: .init(from: Data(jwtSecret.utf8)), digestAlgorithm: .sha256)

    // Migrations
    app.migrations.add(CreateUser())

    // Routes
    try routes(app)
}
