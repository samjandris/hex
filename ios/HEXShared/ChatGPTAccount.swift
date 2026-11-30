import Foundation
import Security

enum ChatGPTSettings {
    static let selectionKey = "dictation.chatGPT"
    static var selected: Bool {
        get { UserDefaults(suiteName: KeyboardBridge.appGroup)?.bool(forKey: selectionKey) == true }
        set { UserDefaults(suiteName: KeyboardBridge.appGroup)?.set(newValue, forKey: selectionKey) }
    }
}

enum ChatGPTError: HexDescribedError {
    case signIn, expired, response, storage, http(Int)

    var errorDescription: String? {
        switch self {
        case .signIn: "Sign in to ChatGPT in Hex Settings › Dictation."
        case .expired: "The ChatGPT sign-in code expired. Start again."
        case .response: "ChatGPT returned an unreadable response."
        case .storage: "Hex couldn't access the ChatGPT account in Keychain."
        case .http(let status): "ChatGPT returned an error (\(status))."
        }
    }
}

struct ChatGPTSession: Codable, Sendable {
    let access: String
    let refresh: String
    let account: String
    let expires: TimeInterval
    var revision = UUID().uuidString

    static func claims(_ jwt: String?) -> [String: Any] {
        guard let part = jwt?.split(separator: ".").dropFirst().first else { return [:] }
        var base = part.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base += String(repeating: "=", count: (4 - base.count % 4) % 4)
        guard let data = Data(base64Encoded: base) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    init(tokens: Data, previous: Self? = nil) throws {
        struct Tokens: Decodable {
            let access_token: String
            let refresh_token: String?
            let id_token: String?
        }
        let fields = try JSONDecoder().decode(Tokens.self, from: tokens)
        let access = fields.access_token
        guard !access.isEmpty, let refresh = fields.refresh_token ?? previous?.refresh, !refresh.isEmpty else {
            throw ChatGPTError.response
        }
        self.access = access
        self.refresh = refresh
        let claims = Self.claims(access)
        let auth = claims["https://api.openai.com/auth"] as? [String: Any]
        guard let account = Self.claims(fields.id_token)["chatgpt_account_id"] as? String
            ?? claims["chatgpt_account_id"] as? String ?? auth?["chatgpt_account_id"] as? String
            ?? previous?.account else { throw ChatGPTError.response }
        self.account = account
        expires = claims["exp"] as? TimeInterval ?? 0
    }

}

enum ChatGPTAccount {
    static let network = URLSession(configuration: .ephemeral)
    private static let client = "app_EMoamEEZ73f0CkXaXp7hrann"
    private static let base = "https://auth.openai.com"
    // iOS includes application groups among an app's Keychain access groups.
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "hex.chatgpt",
         kSecAttrAccount as String: "dictation", kSecAttrAccessGroup as String: KeyboardBridge.appGroup]
    }

    static func session() throws -> ChatGPTSession {
        var request = query
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { throw ChatGPTError.signIn }
        guard status == errSecSuccess, let data = item as? Data else { throw ChatGPTError.storage }
        return try JSONDecoder().decode(ChatGPTSession.self, from: data)
    }

    private static func store(_ session: ChatGPTSession, replacing old: ChatGPTSession? = nil) throws {
        var match = query
        if let old { match[kSecAttrGeneric as String] = Data(old.revision.utf8) }
        let attributes: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(session),
            kSecAttrGeneric as String: Data(session.revision.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var status = SecItemUpdate(match as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            // Another process refreshed, or the user signed out during the request.
            if old != nil { return }
            status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw ChatGPTError.storage }
    }

    static func signOut() async throws {
        let current = try? session()
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw ChatGPTError.storage }
        if let current {
            _ = try? await post("/oauth/revoke", ["token": current.refresh, "token_type_hint": "refresh_token", "client_id": client])
        }
    }

    private static func post(_ path: String, _ fields: [String: String], form: Bool = false) async throws -> Data {
        var request = URLRequest(url: URL(string: base + path)!)
        request.httpMethod = "POST"
        if form {
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
            request.httpBody = Data(fields.map { key, value in
                key + "=" + (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
            }.joined(separator: "&").utf8)
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        } else {
            request.httpBody = try JSONEncoder().encode(fields)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await network.data(for: request)
        return try checked(data, response)
    }

    static func checked(_ data: Data, _ response: URLResponse) throws -> Data {
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw ChatGPTError.response }
        guard (200..<300).contains(status) else { throw ChatGPTError.http(status) }
        return data
    }

    struct Login {
        let id: String
        let code: String
        let interval: Double
    }

    static func begin() async throws -> Login {
        let data = try await post("/api/accounts/deviceauth/usercode", ["client_id": client])
        guard let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = fields["device_auth_id"] as? String,
              let code = (fields["user_code"] ?? fields["usercode"]) as? String else { throw ChatGPTError.response }
        let interval = fields["interval"] as? Double ?? Double(fields["interval"] as? String ?? "") ?? 5
        return Login(id: id, code: code, interval: min(60, max(1, interval)))
    }

    static func complete(_ login: Login) async throws {
        let deadline = Date().addingTimeInterval(900)
        while Date() < deadline {
            try await Task.sleep(for: .seconds(login.interval))
            let data: Data
            do {
                data = try await post("/api/accounts/deviceauth/token", ["device_auth_id": login.id, "user_code": login.code])
            } catch ChatGPTError.http(let status) where status == 403 || status == 404 { continue }
            let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            guard let code = fields?["authorization_code"] as? String,
                  let verifier = fields?["code_verifier"] as? String else { throw ChatGPTError.response }
            let tokens = try await post("/oauth/token", ["grant_type": "authorization_code", "code": code,
                "client_id": client, "redirect_uri": base + "/deviceauth/callback", "code_verifier": verifier], form: true)
            try Task.checkCancellation()
            try store(ChatGPTSession(tokens: tokens))
            return
        }
        throw ChatGPTError.expired
    }

    static func refresh(_ previous: ChatGPTSession) async throws -> ChatGPTSession {
        let current = try session()
        guard previous.revision == current.revision else { return current }
        do {
            let tokens = try await post("/oauth/token", ["grant_type": "refresh_token", "client_id": client,
                                                        "refresh_token": current.refresh])
            try store(ChatGPTSession(tokens: tokens, previous: current), replacing: current)
        } catch {
            let latest = try session()
            guard latest.revision == current.revision else { return latest }
            throw error
        }
        return try session()
    }
}
