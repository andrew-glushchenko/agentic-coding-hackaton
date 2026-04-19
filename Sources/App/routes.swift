import Vapor

func routes(_ app: Application) throws {
  let health = HealthController()
  app.get("api", "health", use: health.check)

  let api = app.grouped("api")

  let auth = AuthController()
  let authRateLimit = RateLimitMiddleware(scope: "auth")
  api.group("auth") { route in
    let limited = route.grouped(authRateLimit)
    limited.post("register", use: auth.register)
    limited.post("sign-in", use: auth.signIn)
    limited.post("refresh", use: auth.refresh)
    limited.post("password-reset", "request", use: auth.requestPasswordReset)
    limited.post("password-reset", "confirm", use: auth.confirmPasswordReset)
  }

  let protected = api.grouped(SessionAuthenticator())

  protected.post("auth", "sign-out", use: auth.signOut)
  protected.grouped(authRateLimit).post("auth", "password-change", use: auth.changePassword)

  let account = AccountController()
  protected.get("me", use: account.me)
  protected.delete("me", use: account.deleteMe)
  protected.get("me", "sessions", use: account.listSessions)
  protected.delete("me", "sessions", ":sessionId", use: account.revokeSession)

  let directory = UserDirectoryController()
  let lookupRateLimit = RateLimitMiddleware(scope: "lookup")
  protected.grouped(lookupRateLimit)
    .get("users", "by-username", ":username", use: directory.byUsername)

  let friends = FriendController()
  protected.get("me", "friends", use: friends.listFriends)
  protected.delete("me", "friends", ":userId", use: friends.removeFriend)
  protected.get("me", "friend-requests", use: friends.listFriendRequests)
  protected.post("me", "friend-requests", use: friends.sendFriendRequest)
  protected.post(
    "me", "friend-requests", ":requestId", "accept", use: friends.acceptRequest)
  protected.post(
    "me", "friend-requests", ":requestId", "decline", use: friends.declineRequest)
  protected.delete("me", "friend-requests", ":requestId", use: friends.cancelRequest)

  let bans = UserBanController()
  protected.get("me", "user-bans", use: bans.listBans)
  protected.post("me", "user-bans", use: bans.banUser)
  protected.delete("me", "user-bans", ":userId", use: bans.unbanUser)

  let dialogs = DialogController()
  protected.get("me", "dialogs", use: dialogs.listDialogs)
  protected.post("me", "dialogs", use: dialogs.openDialog)

  let rooms = RoomController()
  protected.get("rooms", "public", use: rooms.publicCatalog)
  protected.post("rooms", use: rooms.create)
  protected.get("rooms", ":roomId", use: rooms.details)
  protected.on(.PATCH, "rooms", ":roomId", use: rooms.update)
  protected.delete("rooms", ":roomId", use: rooms.delete)
  protected.post("rooms", ":roomId", "join", use: rooms.join)
  protected.post("rooms", ":roomId", "leave", use: rooms.leave)
  protected.get("rooms", ":roomId", "members", use: rooms.listMembers)

  let roomMembers = RoomMembershipController()
  protected.put(
    "rooms", ":roomId", "members", ":userId", "admin", use: roomMembers.grantAdmin)
  protected.delete(
    "rooms", ":roomId", "members", ":userId", "admin", use: roomMembers.revokeAdmin)
  protected.delete(
    "rooms", ":roomId", "members", ":userId", use: roomMembers.removeAndBan)
  protected.get("rooms", ":roomId", "bans", use: roomMembers.listBans)
  protected.delete("rooms", ":roomId", "bans", ":userId", use: roomMembers.liftBan)

  let roomInvites = RoomInvitationController()
  protected.post("rooms", ":roomId", "invitations", use: roomInvites.invite)
  protected.get(
    "rooms", ":roomId", "invitations", use: roomInvites.listRoomInvitations)

  protected.get("me", "invitations", use: account.listMyInvitations)
  protected.post("me", "invitations", ":invitationId", "accept", use: account.acceptInvitation)
  protected.post("me", "invitations", ":invitationId", "decline", use: account.declineInvitation)

  let attachments = AttachmentController()
  protected.on(.POST, "attachments", body: .collect(maxSize: "25mb"), use: attachments.upload)
  protected.get("attachments", ":attachmentId", use: attachments.download)

  let messages = MessageController()
  protected.get("rooms", ":roomId", "messages", use: messages.listRoomMessages)
  protected.post("rooms", ":roomId", "messages", use: messages.postRoomMessage)
  protected.get("dialogs", ":dialogId", "messages", use: messages.listDialogMessages)
  protected.post("dialogs", ":dialogId", "messages", use: messages.postDialogMessage)
  protected.on(.PATCH, "messages", ":messageId", use: messages.editMessage)
  protected.delete("messages", ":messageId", use: messages.deleteMessage)
  protected.post("rooms", ":roomId", "read", use: messages.markRoomRead)
  protected.post("dialogs", ":dialogId", "read", use: messages.markDialogRead)

  protected.get("me", "unread", use: account.unreadSummary)
  protected.post("me", "activity", use: account.tabActivity)

  WebSocketController.register(on: app.routes)
}
