import CryptoKit
import Foundation
import Network

/// What a connected Google account is used for, each with the one scope it needs. Connect asks for both; Google's
/// consent screen lets the user untick either, and the feature whose scope is missing stays off.
public enum GoogleScope: String, CaseIterable, Codable, Sendable {
    /// The primary calendar's events, read-only, to name Meetings.
    case calendar = "https://www.googleapis.com/auth/calendar.events.readonly"
    /// Only the folder and files OpenOats creates; nothing else in the user's Drive.
    case drive = "https://www.googleapis.com/auth/drive.file"

    /// The scopes in a token response's space-separated `scope`.
    public static func granted(_ scope: String) -> [GoogleScope] {
        let names = Set(scope.split(separator: " ").map(String.init))
        return allCases.filter { names.contains($0.rawValue) }
    }
}

public enum GoogleError: LocalizedError, Equatable {
    case notConnected
    case denied
    case badRedirect
    case http(status: Int, message: String?)
    case badResponse

    public var errorDescription: String? {
        switch self {
        case .notConnected: "OpenOats no longer has access to your Google account. Connect it again in Settings."
        case .denied: "Nothing was allowed on Google's consent screen."
        case .badRedirect: "Google sign-in didn't finish. Try again."
        case let .http(status, message): "Google request failed (HTTP \(status))" + (message.map { ": \($0)" } ?? ".")
        case .badResponse: "Google returned a response OpenOats couldn't read."
        }
    }
}

/// One Connect attempt in the installed-app flow (RFC 8252): a loopback redirect, PKCE (S256) and `state`.
public struct GoogleSignIn: Sendable {
    public let verifier: String
    public let state: String

    public init(verifier: String = Self.random(), state: String = Self.random()) {
        self.verifier = verifier
        self.state = state
    }

    public var challenge: String { Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))) }

    /// `access_type=offline` and `prompt=consent` so Google returns a refresh token every time.
    public func authorizationURL(clientID: String, redirect: String) -> URL {
        var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        c.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirect),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: GoogleScope.allCases.map(\.rawValue).joined(separator: " ")),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
        ]
        return c.url!
    }

    /// The code in a redirect's request target (`/?code=…&state=…`); nil for other requests, such as the favicon.
    public func code(fromRedirect target: String) throws -> String? {
        let items = URLComponents(string: target)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard value("state") != nil || value("code") != nil || value("error") != nil else { return nil }
        guard value("state") == state else { throw GoogleError.badRedirect }
        if value("error") != nil { throw GoogleError.denied }
        guard let code = value("code") else { throw GoogleError.badRedirect }
        return code
    }

    public static func random() -> String {
        var generator = SystemRandomNumberGenerator()
        return base64URL(Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// A one-shot HTTP server on 127.0.0.1 for the sign-in redirect. `ready` gets the redirect address once it listens;
/// the first request `accept` returns a code for ends it, answered with a page saying the tab can be closed.
enum Loopback {
    static func receive(ready: @escaping @Sendable (String) -> Void,
                        accept: @escaping @Sendable (String) throws -> String?) async throws -> (code: String, redirect: String) {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "com.openoats.google-redirect")
        let once = Once<(code: String, redirect: String)>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                once.set(continuation)
                listener.stateUpdateHandler = { state in
                    switch state {
                    case .ready: if let port = listener.port { ready("http://127.0.0.1:\(port.rawValue)") }
                    case let .failed(error): once.finish(.failure(error))
                    case .cancelled: once.finish(.failure(CancellationError()))
                    default: break
                    }
                }
                listener.newConnectionHandler = { connection in
                    connection.start(queue: queue)
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
                        let line = String(decoding: data ?? Data(), as: UTF8.self).prefix { $0 != "\r" && $0 != "\n" }
                        let target = line.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                        var outcome: Result<String, Error>?
                        do { outcome = try accept(target).map { .success($0) } } catch { outcome = .failure(error) }
                        let text = switch outcome {
                        case .success: "OpenOats is connected to your Google account. You can close this tab."
                        case .failure: "Google sign-in didn't finish. You can close this tab and try again in OpenOats."
                        case nil: "Not found."
                        }
                        let body = "<!doctype html><meta charset=utf-8><title>OpenOats</title>"
                            + "<p style=\"font:16px -apple-system,sans-serif;margin:4em auto;max-width:30em\">\(text)</p>"
                        let head = "HTTP/1.1 \(outcome == nil ? "404 Not Found" : "200 OK")\r\nContent-Type: text/html; charset=utf-8\r\n"
                            + "Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
                        connection.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in connection.cancel() })
                        guard let outcome, let port = listener.port else { return }
                        once.finish(outcome.map { ($0, "http://127.0.0.1:\(port.rawValue)") })
                        listener.cancel()
                    }
                }
                if Task.isCancelled { return once.finish(.failure(CancellationError())) }
                listener.start(queue: queue)
            }
        } onCancel: {
            listener.cancel()
        }
    }

    /// Resumes a continuation once, whichever of the listener's callbacks gets there first.
    private final class Once<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, Error>?

        func set(_ continuation: CheckedContinuation<T, Error>) { lock.withLock { self.continuation = continuation } }

        func finish(_ result: Result<T, Error>) {
            let continuation = lock.withLock { defer { self.continuation = nil }; return self.continuation }
            continuation?.resume(with: result)
        }
    }
}

/// The user's Google account, for naming Meetings after Google Calendar events and copying them to Drive. The
/// refresh token lives in the Keychain; access tokens only in memory.
public actor GoogleAccount {
    public static let tokenAccount = "v2.google.refreshToken"
    static let drive = "https://www.googleapis.com/drive/v3"
    static let folderType = "application/vnd.google-apps.folder"

    let clientID: String
    let clientSecret: String
    let secrets: any SecretStore
    let session: URLSession
    private var access: (token: String, expiry: Date)?

    public init(clientID: String, clientSecret: String, secrets: any SecretStore = Keychain(),
                session: URLSession = URLSession(configuration: .ephemeral)) {
        self.clientID = clientID
        self.clientSecret = clientSecret
        self.secrets = secrets
        self.session = session
    }

    /// Signs in through the browser `open` shows and keeps the refresh token. Returns the scopes the user allowed.
    public func connect(open: @escaping @Sendable (URL) -> Void) async throws -> [GoogleScope] {
        let signIn = GoogleSignIn(), clientID = clientID
        let (code, redirect) = try await Loopback.receive { open(signIn.authorizationURL(clientID: clientID, redirect: $0)) }
            accept: { try signIn.code(fromRedirect: $0) }
        let token = try await tokenRequest([
            "code": code, "code_verifier": signIn.verifier, "grant_type": "authorization_code", "redirect_uri": redirect,
        ])
        let scopes = GoogleScope.granted(token.scope ?? "")
        guard let refresh = token.refreshToken else { throw GoogleError.badResponse }
        guard !scopes.isEmpty else {
            _ = try? await post("https://oauth2.googleapis.com/revoke", ["token": refresh])
            throw GoogleError.denied
        }
        secrets.setSecret(refresh, Self.tokenAccount)
        access = (token.accessToken, Date() + token.expiresIn - 60)
        return scopes
    }

    /// Revokes the token at Google (best effort: offline, it is still forgotten here) and deletes it.
    public func disconnect() async {
        if let token = secrets.secret(Self.tokenAccount) { _ = try? await post("https://oauth2.googleapis.com/revoke", ["token": token]) }
        secrets.setSecret(nil, Self.tokenAccount)
        access = nil
    }

    /// The primary calendar's events overlapping `interval` that can be a Meeting.
    public func events(in interval: DateInterval) async throws -> [CalendarEvent] {
        var c = URLComponents(string: "https://www.googleapis.com/calendar/v3/calendars/primary/events")!
        let f = ISO8601DateFormatter()
        c.queryItems = [
            URLQueryItem(name: "timeMin", value: f.string(from: interval.start)),
            URLQueryItem(name: "timeMax", value: f.string(from: interval.end)),
            URLQueryItem(name: "singleEvents", value: "true"),
            URLQueryItem(name: "maxResults", value: "50"),
            URLQueryItem(name: "fields", value: "items(summary,status,start,end,location,description,hangoutLink,"
                + "conferenceData(entryPoints(uri)),attendees(self,responseStatus))"),
        ]
        // Short: Stop waits for this before queueing the Meeting.
        return try CalendarEvent.google(await send(URLRequest(url: c.url!, timeoutInterval: 10)).0)
    }

    /// The account's address, shown in Settings. `about` is readable with `drive.file`, so no profile scope is needed.
    public func email() async throws -> String? {
        struct About: Decodable { struct User: Decodable { var emailAddress: String? }; var user: User? }
        let data = try await send(URLRequest(url: URL(string: "\(Self.drive)/about?fields=user(emailAddress)")!)).0
        return try JSONDecoder().decode(About.self, from: data).user?.emailAddress
    }

    /// The folder Meetings are copied to: `id` while it exists outside the trash (wherever the user moved it), else a
    /// new folder named `name`.
    public func driveFolder(id: String?, name: String) async throws -> String {
        if let id {
            struct File: Decodable { var trashed: Bool? }
            do {
                let data = try await send(URLRequest(url: URL(string: "\(Self.drive)/files/\(id)?fields=trashed")!)).0
                if try JSONDecoder().decode(File.self, from: data).trashed != true { return id }
            } catch GoogleError.http(status: 404, _) {}
        }
        var request = URLRequest(url: URL(string: "\(Self.drive)/files?fields=id")!)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["name": name, "mimeType": Self.folderType])
        return try Self.fileID(await send(request).0)
    }

    /// Uploads a file into `folder`, or replaces the content and name of its earlier copy. Returns its Drive ID.
    public func upload(_ upload: DriveUpload, to folder: String) async throws -> String {
        if let id = upload.fileID {
            do { return try await put(upload, id: id, parent: nil) } catch GoogleError.http(status: 404, _) {} // deleted in Drive
        }
        return try await put(upload, id: nil, parent: folder)
    }

    /// Markdown goes up in one multipart request; audio in a resumable session, streamed from disk.
    private func put(_ upload: DriveUpload, id: String?, parent: String?) async throws -> String {
        var metadata: [String: Any] = ["name": upload.name]
        if let parent { metadata["parents"] = [parent] }
        let json = try JSONSerialization.data(withJSONObject: metadata)
        let audio = upload.mimeType.hasPrefix("audio/")
        let path = "https://www.googleapis.com/upload/drive/v3/files\(id.map { "/\($0)" } ?? "")"
        var request = URLRequest(url: URL(string: "\(path)?uploadType=\(audio ? "resumable" : "multipart")&fields=id")!)
        request.httpMethod = id == nil ? "POST" : "PATCH"
        if audio {
            request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            request.setValue(upload.mimeType, forHTTPHeaderField: "X-Upload-Content-Type")
            request.httpBody = json
            guard let location = try await send(request).1.value(forHTTPHeaderField: "Location").flatMap(URL.init) else {
                throw GoogleError.badResponse
            }
            var put = URLRequest(url: location)
            put.httpMethod = "PUT"
            put.setValue(upload.mimeType, forHTTPHeaderField: "Content-Type")
            return try Self.fileID(await send(put, file: upload.file).0)
        }
        let boundary = "oats-\(UUID().uuidString)"
        var body = Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8) + json
        body += Data("\r\n--\(boundary)\r\nContent-Type: \(upload.mimeType)\r\n\r\n".utf8)
        body += try Data(contentsOf: upload.file) + Data("\r\n--\(boundary)--\r\n".utf8)
        request.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return try Self.fileID(await send(request).0)
    }

    static func fileID(_ data: Data) throws -> String {
        struct File: Decodable { var id: String }
        guard let file = try? JSONDecoder().decode(File.self, from: data) else { throw GoogleError.badResponse }
        return file.id
    }

    /// A request with a fresh access token; throws `GoogleError.http` for anything but 2xx.
    private func send(_ request: URLRequest, file: URL? = nil) async throws -> (Data, HTTPURLResponse) {
        var request = request
        request.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
        let (data, response) = if let file { try await session.upload(for: request, fromFile: file) } else { try await session.data(for: request) }
        return try (data, Self.checked(data, response))
    }

    private func accessToken() async throws -> String {
        if let access, access.expiry > Date() { return access.token }
        guard let refresh = secrets.secret(Self.tokenAccount) else { throw GoogleError.notConnected }
        let token: Token
        do {
            token = try await tokenRequest(["refresh_token": refresh, "grant_type": "refresh_token"])
        } catch let GoogleError.http(status, _) where status == 400 || status == 401 {
            throw GoogleError.notConnected // invalid_grant: access removed in the Google account, or the token expired
        }
        access = (token.accessToken, Date() + token.expiresIn - 60)
        return token.accessToken
    }

    struct Token: Decodable {
        var accessToken: String
        var expiresIn: TimeInterval
        var refreshToken: String?
        var scope: String?
    }

    private func tokenRequest(_ fields: [String: String]) async throws -> Token {
        let data = try await post("https://oauth2.googleapis.com/token", fields.merging(["client_id": clientID, "client_secret": clientSecret]) { $1 })
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let token = try? decoder.decode(Token.self, from: data) else { throw GoogleError.badResponse }
        return token
    }

    private func post(_ url: String, _ fields: [String: String]) async throws -> Data {
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        request.httpBody = Data(fields.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&").utf8)
        let (data, response) = try await session.data(for: request)
        _ = try Self.checked(data, response)
        return data
    }

    private static func checked(_ data: Data, _ response: URLResponse) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse else { throw GoogleError.badResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw GoogleError.http(status: http.statusCode, message: CloudClient.message(in: data))
        }
        return http
    }
}

extension CalendarEvent {
    /// Call links in a location or notes make an event a meeting even without other attendees.
    public static let callHosts = ["meet.google.com", "zoom.us", "teams.microsoft.com", "teams.live.com", "webex.com",
                                   "whereby.com", "around.co", "facetime.apple.com"]

    /// The events of a Calendar API `events.list` reply that can be a Meeting: all-day, cancelled and declined ones
    /// are left out, as with the local calendar.
    public static func google(_ data: Data) throws -> [CalendarEvent] {
        struct Reply: Decodable { var items: [Item]? }
        struct Item: Decodable {
            struct Time: Decodable { var dateTime: Date? }
            struct Attendee: Decodable {
                var isSelf: Bool?
                var responseStatus: String?
                enum CodingKeys: String, CodingKey { case isSelf = "self", responseStatus }
            }
            struct Conference: Decodable { struct Entry: Decodable { var uri: String? }; var entryPoints: [Entry]? }
            var summary, status, location, description, hangoutLink: String?
            var start, end: Time?
            var attendees: [Attendee]?
            var conferenceData: Conference?
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Reply.self, from: data).items?.compactMap { item in
            let me = item.attendees?.first { $0.isSelf == true }
            guard let start = item.start?.dateTime, let end = item.end?.dateTime, item.status != "cancelled",
                  me?.responseStatus != "declined" else { return nil }
            let others = item.attendees?.contains { $0.isSelf != true } ?? false
            let text = [item.location, item.description].compactMap { $0?.lowercased() }.joined(separator: " ")
            let link = item.hangoutLink != nil || item.conferenceData?.entryPoints?.isEmpty == false
                || callHosts.contains { text.contains($0) }
            return CalendarEvent(title: item.summary ?? "", start: start, end: end, withOthers: others || link)
        } ?? []
    }
}
