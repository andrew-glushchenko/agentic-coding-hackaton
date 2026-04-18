import Fluent
import JWT
import Vapor

// MARK: - JWT Payload

struct UserJWTPayload: JWTPayload, Authenticatable {
    var subject: SubjectClaim
    var expiration: ExpirationClaim

    func verify(using algorithm: some JWTAlgorithm) throws {
        try expiration.verifyNotExpired()
    }
}

// MARK: - DTOs

struct RegisterRequest: Content, Validatable {
    var name: String
    var email: String
    var password: String

    static func validations(_ validations: inout Validations) {
        validations.add("name", as: String.self, is: !.empty)
        validations.add("email", as: String.self, is: .email)
        validations.add("password", as: String.self, is: .count(8...))
    }
}

struct LoginRequest: Content {
    var email: String
    var password: String
}

struct TokenResponse: Content {
    var token: String
}

// MARK: - Controller

struct AuthController: RouteCollection {
    func boot(routes: RoutesBuilder) throws {
        let auth = routes.grouped("api", "auth")
        auth.post("register", use: register)
        auth.post("login", use: login)
    }

    @Sendable
    func register(req: Request) async throws -> TokenResponse {
        try RegisterRequest.validate(content: req)
        let input = try req.content.decode(RegisterRequest.self)

        guard try await User.query(on: req.db).filter(\.$email == input.email).first() == nil else {
            throw Abort(.conflict, reason: "Email already registered")
        }

        let user = User(
            name: input.name,
            email: input.email,
            passwordHash: try Bcrypt.hash(input.password)
        )
        try await user.save(on: req.db)

        let token = try await generateToken(for: user, on: req)
        return TokenResponse(token: token)
    }

    @Sendable
    func login(req: Request) async throws -> TokenResponse {
        let input = try req.content.decode(LoginRequest.self)

        guard let user = try await User.query(on: req.db).filter(\.$email == input.email).first() else {
            throw Abort(.unauthorized, reason: "Invalid credentials")
        }

        guard try Bcrypt.verify(input.password, created: user.passwordHash) else {
            throw Abort(.unauthorized, reason: "Invalid credentials")
        }

        let token = try await generateToken(for: user, on: req)
        return TokenResponse(token: token)
    }

    private func generateToken(for user: User, on req: Request) async throws -> String {
        let payload = UserJWTPayload(
            subject: .init(value: user.id!.uuidString),
            expiration: .init(value: Date().addingTimeInterval(60 * 60 * 24))
        )
        return try await req.jwt.sign(payload)
    }
}
