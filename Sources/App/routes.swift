import Vapor

func routes(_ app: Application) throws {
    app.get("api", "health") { req async -> [String: String] in
        ["status": "ok"]
    }

    try app.register(collection: AuthController())
    try app.register(collection: UserController())

    // WebSocket echo
    app.webSocket("ws", "echo") { req, ws in
        ws.onText { ws, text in
            do {
                try await ws.send("Echo: \(text)")
            } catch {
                req.logger.error("WebSocket send error: \(error)")
            }
        }
    }
}
