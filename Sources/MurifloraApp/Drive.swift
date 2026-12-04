import AppKit
import CryptoKit
import Foundation
import MurifloraKit
import Network
import Security

/// Small Keychain wrapper (login keychain, this app only).
enum Keychain {
    static let service = "Muriflora"

    static func get(_ account: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func set(_ account: String, _ value: String?) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var add = q
        add[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }
}

struct DriveError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

/// Google Drive through its REST API, signed in with Google's OAuth for desktop apps (loopback + PKCE).
/// Scope drive.file: Muriflora can only see and change files and folders it created itself.
@MainActor
final class Drive {
    static let shared = Drive()
    static let scope = "https://www.googleapis.com/auth/drive.file"

    private var accessToken: String?
    private var accessExpiry = Date.distantPast

    var clientSecret: String? {
        get { Keychain.get("google-client-secret") }
        set { Keychain.set("google-client-secret", newValue) }
    }
    var refreshToken: String? {
        get { Keychain.get("google-refresh-token") }
        set { Keychain.set("google-refresh-token", newValue) }
    }
    var isConnected: Bool { refreshToken != nil }

    func disconnect() {
        refreshToken = nil
        accessToken = nil
    }

    // MARK: sign-in

    func connect(clientID: String) async throws {
        guard !clientID.isEmpty, let secret = clientSecret, !secret.isEmpty else {
            throw DriveError("Enter the OAuth client ID and client secret first.")
        }
        let verifier = Self.randomString(64)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        let state = Self.randomString(24)
        let catcher = try await RedirectCatcher.start()
        let redirect = "http://127.0.0.1:\(catcher.port)"
        var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        c.queryItems = [
            .init(name: "client_id", value: clientID), .init(name: "redirect_uri", value: redirect),
            .init(name: "response_type", value: "code"), .init(name: "scope", value: Self.scope),
            .init(name: "code_challenge", value: challenge), .init(name: "code_challenge_method", value: "S256"),
            .init(name: "access_type", value: "offline"), .init(name: "prompt", value: "consent"),
            .init(name: "state", value: state),
        ]
        NSWorkspace.shared.open(c.url!)
        let query = try await catcher.waitForRedirect(timeout: 300)
        guard query["state"] == state else { throw DriveError("Sign-in answer didn't match (state). Try again.") }
        if let err = query["error"] { throw DriveError("Google sign-in: \(err)") }
        guard let code = query["code"] else { throw DriveError("Google sent no sign-in code.") }
        let tok = try await tokenRequest([
            "code": code, "client_id": clientID, "client_secret": secret, "redirect_uri": redirect,
            "grant_type": "authorization_code", "code_verifier": verifier,
        ])
        guard let refresh = tok["refresh_token"] as? String else { throw DriveError("Google gave no refresh token.") }
        refreshToken = refresh
        accessToken = tok["access_token"] as? String
        accessExpiry = Date().addingTimeInterval((tok["expires_in"] as? Double ?? 3600) - 60)
    }

    private func tokenRequest(_ form: [String: String]) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = form.map { "\($0.key)=\($0.value.formEncoded)" }.joined(separator: "&").data(using: .utf8)
        let (data, resp) = try await URLSession.shared.data(for: r)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw DriveError("Google token error: \(json["error_description"] ?? json["error"] ?? "HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)")")
        }
        return json
    }

    private func token() async throws -> String {
        if let t = accessToken, Date() < accessExpiry { return t }
        let s = Settings.load()
        guard let refresh = refreshToken, let secret = clientSecret else { throw DriveError("Not connected to Google Drive.") }
        let tok = try await tokenRequest(["client_id": s.googleClientID, "client_secret": secret,
                                          "refresh_token": refresh, "grant_type": "refresh_token"])
        guard let t = tok["access_token"] as? String else { throw DriveError("Google gave no access token.") }
        accessToken = t
        accessExpiry = Date().addingTimeInterval((tok["expires_in"] as? Double ?? 3600) - 60)
        return t
    }

    // MARK: API

    private func call(_ method: String, _ url: String, json: [String: Any]? = nil, body: Data? = nil,
                      contentType: String? = nil) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: url)!)
        r.httpMethod = method
        r.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
        if let json {
            r.httpBody = try JSONSerialization.data(withJSONObject: json)
            r.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        } else if let body {
            r.httpBody = body
            r.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        let (data, resp) = try await URLSession.shared.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let out = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (200..<300).contains(code) else {
            let msg = ((out["error"] as? [String: Any])?["message"] as? String) ?? "HTTP \(code)"
            throw DriveError("Google Drive: \(msg)")
        }
        return out
    }

    /// The folder path from Settings ("Muriflora/Transcripts"), created if needed; its ID is remembered.
    func folderID() async throws -> String {
        var s = Settings.load()
        let path = s.driveFolder.trimmingCharacters(in: .whitespaces)
        if let id = s.driveFolderID, s.driveFolderIDFor == path {
            // still there (and not trashed)?
            if let f = try? await call("GET", "https://www.googleapis.com/drive/v3/files/\(id)?fields=id,trashed"),
               f["trashed"] as? Bool != true { return id }
        }
        var parent = "root"
        for name in path.split(separator: "/").map({ $0.trimmingCharacters(in: .whitespaces) }) where !name.isEmpty {
            let q = "name = '\(name.replacingOccurrences(of: "'", with: "\\'"))' and mimeType = 'application/vnd.google-apps.folder' and '\(parent)' in parents and trashed = false"
            var c = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
            c.queryItems = [.init(name: "q", value: q), .init(name: "fields", value: "files(id)")]
            let found = try await call("GET", c.url!.absoluteString)
            if let id = (found["files"] as? [[String: Any]])?.first?["id"] as? String {
                parent = id
            } else {
                let made = try await call("POST", "https://www.googleapis.com/drive/v3/files",
                                          json: ["name": name, "mimeType": "application/vnd.google-apps.folder", "parents": [parent]])
                parent = made["id"] as! String
            }
        }
        s.driveFolderID = parent
        s.driveFolderIDFor = path
        try? s.save()
        return parent
    }

    /// Creates or updates the meeting's Google Doc (notes, then the transcript with chat). Returns (id, link).
    func upload(_ session: Session, existing: String?) async throws -> (String, String) {
        var md = "# \(session.title)\n\n"
        let f = DateFormatter(); f.dateStyle = .full; f.timeStyle = .short
        md += "_\(f.string(from: session.startDate)) · \(Int(session.duration / 60)) min"
        if !session.people.isEmpty { md += " · \(session.people.joined(separator: ", "))" }
        md += "_\n\n"
        if var notes = session.summary {
            if notes.hasPrefix("# ") { notes = notes.split(separator: "\n", maxSplits: 1).dropFirst().joined() }
            md += "## Notes\n\n\(notes.trimmingCharacters(in: .whitespacesAndNewlines))\n\n"
        }
        md += "## Transcript\n\n" + session.markdown(.withChat, heading: false)

        let boundary = "muriflora-\(UUID().uuidString)"
        var meta: [String: Any] = ["name": "\(Self.dayStamp(session.startDate)) \(session.title)",
                                   "mimeType": "application/vnd.google-apps.document"]
        if existing == nil { meta["parents"] = [try await folderID()] }
        var body = Data()
        body.append("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".data(using: .utf8)!)
        body.append(try JSONSerialization.data(withJSONObject: meta))
        body.append("\r\n--\(boundary)\r\nContent-Type: text/markdown; charset=UTF-8\r\n\r\n".data(using: .utf8)!)
        body.append(md.data(using: .utf8)!)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        let type = "multipart/related; boundary=\(boundary)"
        let out: [String: Any]
        if let existing {
            out = try await call("PATCH", "https://www.googleapis.com/upload/drive/v3/files/\(existing)?uploadType=multipart&fields=id,webViewLink",
                                 body: body, contentType: type)
        } else {
            out = try await call("POST", "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart&fields=id,webViewLink",
                                 body: body, contentType: type)
        }
        guard let id = out["id"] as? String else { throw DriveError("Google Drive returned no file id.") }
        return (id, out["webViewLink"] as? String ?? "https://docs.google.com/document/d/\(id)/edit")
    }

    /// Moves a Doc to the Drive trash (recoverable there for 30 days).
    func trash(_ id: String) async throws {
        _ = try await call("PATCH", "https://www.googleapis.com/drive/v3/files/\(id)", json: ["trashed": true])
    }

    static func dayStamp(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"; return f.string(from: d)
    }

    static func randomString(_ n: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: n)
        _ = SecRandomCopyBytes(kSecRandomDefault, n, &bytes)
        return Data(bytes).base64URL
    }
}

/// Catches Google's redirect to http://127.0.0.1:<port>/?code=… after sign-in in the browser.
final class RedirectCatcher: @unchecked Sendable {
    private let listener: NWListener
    private(set) var port: UInt16 = 0
    private var continuation: CheckedContinuation<[String: String], Error>?
    private let lock = NSLock()

    private init(listener: NWListener) { self.listener = listener }

    static func start() async throws -> RedirectCatcher {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let l = try NWListener(using: params)
        let c = RedirectCatcher(listener: l)
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, Error>) in
            var resumed = false
            l.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    c.port = l.port?.rawValue ?? 0
                    if !resumed { resumed = true; ready.resume() }
                case .failed(let e):
                    if !resumed { resumed = true; ready.resume(throwing: e) }
                default: break
                }
            }
            l.newConnectionHandler = { conn in c.handle(conn) }
            l.start(queue: .global())
        }
        return c
    }

    func waitForRedirect(timeout: TimeInterval) async throws -> [String: String] {
        defer { listener.cancel() }
        return try await withCheckedThrowingContinuation { cont in
            lock.lock(); continuation = cont; lock.unlock()
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.finish(.failure(DriveError("Timed out waiting for Google sign-in.")))
            }
        }
    }

    private func finish(_ r: Result<[String: String], Error>) {
        lock.lock(); let c = continuation; continuation = nil; lock.unlock()
        c?.resume(with: r)
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: .global())
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, _, _ in
            let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            // "GET /?code=…&state=… HTTP/1.1"
            let target = text.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            var query: [String: String] = [:]
            for item in URLComponents(string: "http://x\(target)")?.queryItems ?? [] { query[item.name] = item.value ?? "" }
            let html = "<html><body style='font-family:-apple-system;padding:40px'><h2>Muriflora is connected to Google Drive.</h2><p>You can close this tab.</p></body></html>"
            let resp = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
            conn.send(content: resp.data(using: .utf8), completion: .contentProcessed { _ in conn.cancel() })
            if query["code"] != nil || query["error"] != nil { self?.finish(.success(query)) }
        }
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

extension String {
    var formEncoded: String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return addingPercentEncoding(withAllowedCharacters: allowed) ?? self
    }
}
