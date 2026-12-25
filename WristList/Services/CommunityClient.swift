import Foundation
import Observation
import Security

struct CommunityPerson: Codable, Hashable, Identifiable {
    let id: String
    let handle: String
    let name: String
    let bio: String
}

struct CommunityAccount: Codable, Equatable {
    let id: String
    let handle: String
    var name: String
    var bio: String
    var discoverable: Bool
    var attendance: Bool
    var reviews: Bool
    var plans: Bool
}

struct CommunityEdition: Codable, Hashable, Identifiable {
    let id: String
    let series: String
    let name: String
    let label: String?
    let city: String
    let region: String
    let venue: String
    let start: String
    let end: String
    let genres: [String]
    let artists: [String]
    let source: String

    var title: String {
        let year = start.prefix(4)
        let edition = "\(name) \(year)"
        if let label { return "\(edition) · \(label)" }
        return edition
    }
}

struct CommunityReview: Codable, Equatable {
    let notes: String
    let sets: [String]
    let score: Double?
    let lineup: Double?
    let vibe: Double?
}

struct CommunityActivity: Decodable, Identifiable {
    let person: CommunityPerson
    let edition: CommunityEdition
    let status: String?
    let rank: Int?
    let review: CommunityReview?
    let updated: Int

    var id: String { "\(person.id)/\(edition.id)" }
}

struct CommunityProfile: Decodable {
    let person: CommunityPerson
    let following: Bool
    let mutual: Bool
    let activity: [CommunityActivity]
}

struct CommunityBlockedAccount: Decodable, Identifiable {
    let id: String
    let handle: String
}

struct CommunityManualEdition: Codable, Equatable {
    let name: String
    let label: String
    let city: String
    let region: String
    let country: String
    let venue: String
    let genre: String
    let year: Int
    let start: String?
    let end: String?
}

struct CommunityJournalEntry: Codable, Equatable {
    let edition: String
    let manual: CommunityManualEdition?
    let status: String
    let rank: Int
    let review: CommunityReview?
    let attended: String?
}

struct CommunityJournal: Codable {
    let revision: Int
    let entries: [CommunityJournalEntry]
}

struct CommunityRequest: Encodable {
    let action: String
    var handle: String? = nil
    var password: String? = nil
    var name: String? = nil
    var bio: String? = nil
    var discoverable: Bool? = nil
    var attendance: Bool? = nil
    var reviews: Bool? = nil
    var plans: Bool? = nil
    var query: String? = nil
    var target: String? = nil
    var following: Bool? = nil
    var edition: String? = nil
    var reason: String? = nil
    var revision: Int? = nil
    var entries: [CommunityJournalEntry]? = nil
    var notes: String? = nil
    var source: String? = nil
}

private struct CommunityFailure: Decodable {
    let code: String
    let message: String
}

struct CommunityError: LocalizedError {
    let code: String
    let message: String
    var errorDescription: String? { message }
}

private struct AccountReply: Decodable { let account: CommunityAccount }
private struct LoginReply: Decodable { let token: String; let account: CommunityAccount }
private struct CatalogReply: Decodable { let editions: [CommunityEdition] }
private struct SearchReply: Decodable { let people: [CommunityPerson] }
private struct ActivityReply: Decodable { let activity: [CommunityActivity] }
private struct BlockedReply: Decodable { let blocked: [CommunityBlockedAccount] }
private struct EmptyReply: Decodable {}

@MainActor
@Observable
final class CommunitySession {
    private(set) var account: CommunityAccount?
    private(set) var sessionError: String?
    private(set) var needsSessionRestore = false
    private(set) var activityRevision = 0
    private let endpoint: URL?
    private let credentialKey: String?
    private var token: String?
    private let network: URLSession

    var isConfigured: Bool { endpoint != nil }
    var serverIdentity: String { endpoint?.absoluteString ?? "" }

    init(developmentEndpoint: URL? = nil) {
        let configured = Self.configuredEndpoint(developmentEndpoint: developmentEndpoint)
        endpoint = configured
        #if DEBUG
        let store = ProcessInfo.processInfo.environment["WRISTLIST_UI_TEST_STORE"].flatMap(UUID.init(uuidString:))
        credentialKey = configured.map { url in
            store.map { url.absoluteString + "#ui-test-" + $0.uuidString } ?? url.absoluteString
        }
        #else
        credentialKey = configured?.absoluteString
        #endif
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 20
        network = URLSession(configuration: configuration, delegate: CommunityNoRedirect(), delegateQueue: nil)
    }

    func restoreSession() async {
        guard let credentialKey, account == nil else { return }
        if token == nil { token = CommunityKeychain.read(credentialKey) }
        guard token != nil else { return }
        needsSessionRestore = true
        sessionError = nil
        do {
            let reply: AccountReply = try await request(.init(action: "me"))
            if token != nil {
                account = reply.account
                activityRevision += 1
            }
            needsSessionRestore = false
        } catch {
            sessionError = error.localizedDescription
            needsSessionRestore = token != nil
        }
    }

    func authenticate(register: Bool, handle: String, password: String, name: String) async throws {
        guard let credentialKey else { throw unavailable }
        let reply: LoginReply = try await request(.init(action: register ? "register" : "login",
                                                        handle: handle, password: password, name: name),
                                                   authenticated: false)
        try CommunityKeychain.write(reply.token, service: credentialKey)
        token = reply.token
        needsSessionRestore = false
        sessionError = nil
        account = reply.account
        activityRevision += 1
    }

    func signOut() async throws {
        if token != nil {
            do { let _: EmptyReply = try await request(.init(action: "logout")) }
            catch let error as CommunityError where error.code == "expired_session" { }
        }
        forgetSession()
    }

    func deleteAccount(password: String) async throws {
        let _: EmptyReply = try await request(.init(action: "deleteAccount", password: password))
        forgetSession()
    }

    func forgetSession() {
        if let credentialKey { CommunityKeychain.remove(credentialKey) }
        account = nil
        token = nil
        needsSessionRestore = false
        sessionError = nil
        activityRevision += 1
    }

    func update(_ value: CommunityAccount) async throws {
        let reply: AccountReply = try await request(.init(action: "profile", name: value.name, bio: value.bio,
                                                          discoverable: value.discoverable, attendance: value.attendance,
                                                          reviews: value.reviews, plans: value.plans))
        account = reply.account
    }

    func catalog() async throws -> [CommunityEdition] {
        let reply: CatalogReply = try await request(.init(action: "catalog"), authenticated: false)
        return reply.editions
    }

    func people(matching query: String) async throws -> [CommunityPerson] {
        let reply: SearchReply = try await request(.init(action: "search", query: query))
        return reply.people
    }

    func person(_ id: String) async throws -> CommunityProfile {
        try await request(.init(action: "person", target: id))
    }

    func activity(edition: String? = nil) async throws -> [CommunityActivity] {
        let reply: ActivityReply = try await request(.init(action: edition == nil ? "feed" : "editionActivity",
                                                           edition: edition))
        return reply.activity
    }

    func setFollowing(_ following: Bool, person: String) async throws {
        let _: EmptyReply = try await request(.init(action: "follow", target: person, following: following))
        activityRevision += 1
    }

    func setBlocked(_ blocked: Bool, person: String) async throws {
        let _: EmptyReply = try await request(.init(action: blocked ? "block" : "unblock", target: person))
        activityRevision += 1
    }

    func blockedAccounts() async throws -> [CommunityBlockedAccount] {
        let reply: BlockedReply = try await request(.init(action: "blocked"))
        return reply.blocked
    }

    func report(person: String, edition: String?, reason: String) async throws {
        let _: EmptyReply = try await request(.init(action: "report", target: person, edition: edition, reason: reason))
    }

    func journal() async throws -> CommunityJournal {
        try await request(.init(action: "journal"))
    }

    func putJournal(_ journal: CommunityJournal) async throws -> CommunityJournal {
        try await request(.init(action: "putJournal", revision: journal.revision, entries: journal.entries))
    }

    func suggest(name: String, edition: String?, source: String, notes: String) async throws {
        let _: EmptyReply = try await request(.init(action: "eventRequest", name: name, edition: edition,
                                                   notes: notes, source: source))
    }

    private func request<T: Decodable>(_ body: CommunityRequest, authenticated: Bool = true) async throws -> T {
        guard let endpoint else { throw unavailable }
        let requestToken = authenticated ? token : nil
        var request = URLRequest(url: endpoint.appending(path: "v1/action"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if authenticated {
            guard let requestToken else {
                throw CommunityError(code: "expired_session", message: "Sign in to continue.")
            }
            request.setValue("Bearer \(requestToken)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await network.data(for: request)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw CommunityError(code: "connection", message: "WristList couldn’t reach the server. Please try again.")
        }
        if authenticated && token != requestToken { throw CancellationError() }
        guard let response = response as? HTTPURLResponse, data.count <= 3_000_000 else {
            throw CommunityError(code: "response", message: "The server returned an invalid response.")
        }
        guard (200..<300).contains(response.statusCode) else {
            if response.statusCode == 401 && authenticated { forgetSession() }
            let failure = try? JSONDecoder().decode(CommunityFailure.self, from: data)
            throw CommunityError(code: failure?.code ?? "response", message: failure?.message ?? "The request couldn’t be completed.")
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private var unavailable: CommunityError {
        CommunityError(code: "configuration", message: "Account services are unavailable in this build.")
    }

    private static func configuredEndpoint(developmentEndpoint: URL?) -> URL? {
        let infoValue = Bundle.main.object(forInfoDictionaryKey: "WristListAPIURL") as? String
        let configured = infoValue.flatMap { $0.isEmpty || $0.hasPrefix("$(") ? nil : $0 }
        #if DEBUG
        let override = developmentEndpoint?.absoluteString ?? ProcessInfo.processInfo.environment["WRISTLIST_API_URL"]
        let raw = override ?? configured.flatMap { $0.isEmpty ? nil : $0 } ?? "http://127.0.0.1:8765"
        #else
        let raw = configured ?? ""
        #endif
        guard let parts = URLComponents(string: raw), let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/" else { return nil }
        if parts.scheme?.lowercased() == "https" { return parts.url }
        #if DEBUG
        if parts.scheme == "http", ["127.0.0.1", "localhost"].contains(host) { return parts.url }
        #endif
        return nil
    }
}

private final class CommunityNoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask,
                                willPerformHTTPRedirection response: HTTPURLResponse,
                                newRequest request: URLRequest,
                                completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private enum CommunityKeychain {
    private static func query(_ endpoint: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "WristList.session",
         kSecAttrAccount as String: endpoint]
    }

    static func read(_ endpoint: String) -> String? {
        var query = query(endpoint)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &value) == errSecSuccess,
              let data = value as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ token: String, service: String) throws {
        var key = query(service)
        let data = Data(token.utf8)
        let changed = SecItemUpdate(key as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if changed == errSecSuccess { return }
        if changed == errSecItemNotFound {
            key[kSecValueData as String] = data
            #if !os(macOS)
            key[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            #endif
            if SecItemAdd(key as CFDictionary, nil) == errSecSuccess { return }
        }
        throw CommunityError(code: "keychain", message: "The device couldn’t securely save your session.")
    }

    static func remove(_ endpoint: String) {
        SecItemDelete(query(endpoint) as CFDictionary)
    }
}
