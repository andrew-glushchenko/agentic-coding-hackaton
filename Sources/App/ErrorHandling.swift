import Foundation
import Vapor

struct ApiError: AbortError, DebuggableError {
  let status: HTTPResponseStatus
  let code: String
  let details: [String: String]?
  let retryAfterSeconds: Int?

  var reason: String { code }
  var identifier: String { code }

  init(
    status: HTTPResponseStatus,
    code: String,
    details: [String: String]? = nil,
    retryAfterSeconds: Int? = nil
  ) {
    self.status = status
    self.code = code
    self.details = details
    self.retryAfterSeconds = retryAfterSeconds
  }

  static func validation(field: String, reason: String) -> ApiError {
    ApiError(
      status: .badRequest, code: "validation_failed",
      details: ["field": field, "reason": reason])
  }

  static func conflict(field: String, reason: String) -> ApiError {
    ApiError(
      status: .conflict, code: "conflict",
      details: ["field": field, "reason": reason])
  }

  static func unauthorized(reason: String = "unauthorized") -> ApiError {
    ApiError(status: .unauthorized, code: reason)
  }

  static func forbidden(reason: String = "forbidden") -> ApiError {
    ApiError(status: .forbidden, code: reason)
  }

  static func notFound(reason: String = "not_found") -> ApiError {
    ApiError(status: .notFound, code: reason)
  }

  static func unprocessable(reason: String) -> ApiError {
    ApiError(status: .unprocessableEntity, code: "unprocessable", details: ["reason": reason])
  }

  static func payloadTooLarge(reason: String) -> ApiError {
    ApiError(status: .payloadTooLarge, code: "payload_too_large", details: ["reason": reason])
  }

  static func rateLimited(retryAfterSeconds: Int = 60) -> ApiError {
    ApiError(
      status: .tooManyRequests, code: "rate_limited",
      details: ["retry_after_seconds": String(retryAfterSeconds)],
      retryAfterSeconds: retryAfterSeconds)
  }
}

func apiErrorMiddleware() -> ErrorMiddleware {
  ErrorMiddleware { req, error in
    if let api = error as? ApiError {
      return renderApiError(api)
    }
    req.logger.report(error: error)
    let status: HTTPResponseStatus
    let code: String
    if let abort = error as? AbortError {
      status = abort.status
      if status.code >= 500 {
        code = "internal_error"
      } else {
        code = abort.reason.isEmpty ? "error" : abort.reason
      }
    } else {
      status = .internalServerError
      code = "internal_error"
    }
    let payload: [String: String] = ["error": code]
    return encodeError(status: status, payload: payload)
  }
}

private func renderApiError(_ err: ApiError) -> Response {
  var payload: [String: Any] = ["error": err.code]
  if let details = err.details { payload["details"] = details }
  var headers = HTTPHeaders()
  headers.contentType = .json
  if let retry = err.retryAfterSeconds {
    headers.add(name: .retryAfter, value: String(retry))
  }
  let data: Data
  if let json = try? JSONSerialization.data(withJSONObject: payload) {
    data = json
  } else {
    data = Data("{\"error\":\"\(err.code)\"}".utf8)
  }
  return Response(status: err.status, headers: headers, body: .init(data: data))
}

private func encodeError(status: HTTPResponseStatus, payload: [String: String]) -> Response {
  var headers = HTTPHeaders()
  headers.contentType = .json
  let data = (try? JSONEncoder().encode(payload)) ?? Data("{\"error\":\"internal_error\"}".utf8)
  return Response(status: status, headers: headers, body: .init(data: data))
}
