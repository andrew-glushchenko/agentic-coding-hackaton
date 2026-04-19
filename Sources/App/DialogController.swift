import Fluent
import Foundation
import Vapor

struct DialogController {
  struct DialogListItem: Content {
    let dialogId: String
    let peerUserId: String
    let peerUsername: String
    let peerPresence: String
    let frozen: Bool
    let unread: Bool
  }

  struct DialogsResponse: Content {
    let dialogs: [DialogListItem]
  }

  func listDialogs(_ req: Request) async throws -> DialogsResponse {
    let me = try req.requireUser()
    let meID = me.id!
    let asA = try await PersonalDialog.query(on: req.db).filter(\.$userAID == meID).all()
    let asB = try await PersonalDialog.query(on: req.db).filter(\.$userBID == meID).all()
    let dialogs = asA + asB
    let peerIDs = dialogs.map { $0.peerID(for: meID) }
    let users = try await User.query(on: req.db).filter(\.$id ~~ peerIDs).all()
    let byID = Dictionary(uniqueKeysWithValues: users.map { ($0.id!, $0) })

    let presenceService = req.application.presenceService
    var items: [DialogListItem] = []
    for d in dialogs {
      let peerID = d.peerID(for: meID)
      guard let peer = byID[peerID], peer.isActive else { continue }
      let presence = await presenceService.presence(for: peerID)
      let unread = false
      items.append(
        DialogListItem(
          dialogId: d.id!.uuidString,
          peerUserId: peerID.uuidString,
          peerUsername: peer.username,
          peerPresence: presence.rawValue,
          frozen: d.frozen,
          unread: unread
        ))
    }
    return DialogsResponse(dialogs: items)
  }

  struct OpenDialogPayload: Content {
    let peerUserId: String
  }

  struct OpenDialogResponse: Content {
    let dialogId: String
    let frozen: Bool
  }

  func openDialog(_ req: Request) async throws -> OpenDialogResponse {
    let me = try req.requireUser()
    let payload = try req.content.decode(OpenDialogPayload.self)
    guard let peerID = UUID(uuidString: payload.peerUserId) else {
      throw ApiError.validation(field: "peerUserId", reason: "invalid")
    }
    guard peerID != me.id else {
      throw ApiError.validation(field: "peerUserId", reason: "self")
    }
    guard let peer = try await User.find(peerID, on: req.db), peer.isActive else {
      throw ApiError.notFound()
    }

    let areFriends = try await FriendshipEdge.areMutualFriends(me.id!, peerID, on: req.db)
    let banned = try await UserBan.eitherDirectionExists(me.id!, peerID, on: req.db)
    guard areFriends, !banned else {
      throw ApiError.forbidden(reason: "not_mutual_friends")
    }

    let dialog = try await PersonalDialog.upsert(between: me.id!, and: peerID, on: req.db)
    return OpenDialogResponse(dialogId: dialog.id!.uuidString, frozen: dialog.frozen)
  }
}
