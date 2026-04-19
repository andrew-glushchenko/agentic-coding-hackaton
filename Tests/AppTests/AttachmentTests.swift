import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

@testable import App

@Suite("Attachment")
struct AttachmentTests {
  struct UploadResponse: Content {
    let attachmentId: String
    let originalFilename: String
    let byteSize: Int
    let contentType: String
  }

  static let boundary = "----AgenticTestBoundary"

  static func multipartBody(
    filename: String, contentType: String, bytes: Data, comment: String? = nil
  ) -> Data {
    var body = Data()
    let nl = "\r\n"
    let dashes = "--"
    body.append("\(dashes)\(boundary)\(nl)".data(using: .utf8)!)
    body.append(
      "Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\(nl)"
        .data(using: .utf8)!)
    body.append("Content-Type: \(contentType)\(nl)\(nl)".data(using: .utf8)!)
    body.append(bytes)
    body.append(nl.data(using: .utf8)!)
    if let comment {
      body.append("\(dashes)\(boundary)\(nl)".data(using: .utf8)!)
      body.append(
        "Content-Disposition: form-data; name=\"comment\"\(nl)\(nl)"
          .data(using: .utf8)!)
      body.append(comment.data(using: .utf8)!)
      body.append(nl.data(using: .utf8)!)
    }
    body.append("\(dashes)\(boundary)\(dashes)\(nl)".data(using: .utf8)!)
    return body
  }

  static func upload(
    _ app: Application, token: String, filename: String, contentType: String,
    bytes: Data, expect: HTTPResponseStatus = .created
  ) async throws -> UploadResponse? {
    var out: UploadResponse?
    let body = multipartBody(filename: filename, contentType: contentType, bytes: bytes)
    var headers = HTTPHeaders()
    headers.bearerAuthorization = BearerAuthorization(token: token)
    headers.add(name: .contentType, value: "multipart/form-data; boundary=\(boundary)")
    try await app.testing().test(
      .POST, "/api/attachments",
      headers: headers,
      body: .init(data: body),
      afterResponse: { res async throws in
        #expect(res.status == expect)
        if res.status == .created {
          out = try res.content.decode(UploadResponse.self)
        }
      }
    )
    return out
  }

  @Test("20 MB upload accepted; 20 MB + 1 byte rejected (AC-52)")
  func twentyMbBoundary() async throws {
    try await TestSupport.withApp { app in
      let u = try await FriendshipTests.ensureUser(
        app, email: "att1@example.com", username: "att1-user")

      let twentyMb = Data(repeating: 0x41, count: 20 * 1024 * 1024)
      let ok = try await Self.upload(
        app, token: u.accessToken, filename: "big.bin",
        contentType: "application/octet-stream", bytes: twentyMb)
      let body = try #require(ok)
      #expect(body.byteSize == 20 * 1024 * 1024)

      let tooBig = Data(repeating: 0x42, count: 20 * 1024 * 1024 + 1)
      _ = try await Self.upload(
        app, token: u.accessToken, filename: "toobig.bin",
        contentType: "application/octet-stream", bytes: tooBig,
        expect: .payloadTooLarge)
    }
  }

  @Test("3 MB image accepted; 3 MB + 1 byte image rejected (AC-53)")
  func threeMbImageBoundary() async throws {
    try await TestSupport.withApp { app in
      let u = try await FriendshipTests.ensureUser(
        app, email: "att2@example.com", username: "att2-user")

      let three = Data(repeating: 0x90, count: 3 * 1024 * 1024)
      let ok = try await Self.upload(
        app, token: u.accessToken, filename: "ok.png", contentType: "image/png",
        bytes: three)
      #expect(ok != nil)

      let over = Data(repeating: 0x91, count: 3 * 1024 * 1024 + 1)
      _ = try await Self.upload(
        app, token: u.accessToken, filename: "over.png", contentType: "image/png",
        bytes: over, expect: .payloadTooLarge)
    }
  }

  @Test("Attachment download requires membership in the message's room (AC-43)")
  func attachmentAccessRevokedOnMembershipLoss() async throws {
    try await TestSupport.withApp { app in
      let owner = try await FriendshipTests.ensureUser(
        app, email: "att3-o@example.com", username: "att3-o")
      let member = try await FriendshipTests.ensureUser(
        app, email: "att3-m@example.com", username: "att3-m")

      let room = try await RoomTests.createRoom(
        app, token: owner.accessToken, name: "Att3Room")

      try await app.testing().test(
        .POST, "/api/rooms/\(room.roomId)/join",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: member.accessToken)
        }
      )

      let bytes = Data(repeating: 0x66, count: 64)
      let uploaded = try #require(
        try await Self.upload(
          app, token: owner.accessToken, filename: "secret.txt",
          contentType: "text/plain", bytes: bytes))
      _ = try #require(
        try await MessageTests.postRoomMessage(
          app, token: owner.accessToken, roomId: room.roomId,
          body: "here", attachmentIds: [uploaded.attachmentId]))

      try await app.testing().test(
        .GET, "/api/attachments/\(uploaded.attachmentId)",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: member.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .ok)
        }
      )

      try await app.testing().test(
        .POST, "/api/rooms/\(room.roomId)/leave",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: member.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .noContent)
        }
      )

      try await app.testing().test(
        .GET, "/api/attachments/\(uploaded.attachmentId)",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: member.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .forbidden)
        }
      )
    }
  }
}
