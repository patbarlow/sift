import Foundation

/// Thin client over GitHub's REST API. Auth: OAuth user token (from
/// `GitHubOAuthCoordinator`), set per-request.
actor GitHubClient {
    enum GitHubError: LocalizedError {
        case http(Int, String)
        case decode(String)

        var errorDescription: String? {
            switch self {
            case .http(let c, let body): return "GitHub HTTP \(c): \(body.prefix(200))"
            case .decode(let s): return "GitHub decode: \(s)"
            }
        }
    }

    private let token: String
    private let base = URL(string: "https://api.github.com")!

    init(token: String) {
        self.token = token
    }

    // MARK: - Public types (consumed by SyncWorker)

    struct Item: Hashable {
        let repoFullName: String   // "owner/repo"
        let number: Int
        let title: String
        let htmlURL: URL
        let isPullRequest: Bool
        let updatedAt: Date
        let authorLogin: String
        let state: String          // "open" | "closed"

        var key: String { "\(repoFullName)#\(number)" }
    }

    struct AuthedUser {
        let login: String
        let id: String
    }

    // MARK: - Endpoints

    func currentUser() async throws -> AuthedUser {
        struct Resp: Decodable {
            let login: String
            let id: Int
        }
        let resp: Resp = try await get("/user", params: [])
        return AuthedUser(login: resp.login, id: String(resp.id))
    }

    /// Search issues/PRs. `query` is a GitHub search-syntax string, e.g.
    /// "is:open review-requested:@me" — `@me` resolves to the token's owner.
    func search(query: String) async throws -> [Item] {
        struct SearchItem: Decodable {
            let number: Int
            let title: String
            let html_url: String
            let updated_at: Date
            let state: String
            let pull_request: PR?
            let user: User?
            let repository_url: String
            struct PR: Decodable {}
            struct User: Decodable { let login: String }
        }
        struct Resp: Decodable {
            let items: [SearchItem]
        }

        let params = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "sort", value: "updated"),
            URLQueryItem(name: "order", value: "desc"),
            URLQueryItem(name: "per_page", value: "50"),
        ]
        let resp: Resp = try await get("/search/issues", params: params)

        return resp.items.compactMap { item -> Item? in
            guard let url = URL(string: item.html_url) else { return nil }
            // repository_url is ".../repos/{owner}/{repo}" — last two path
            // components give us "owner/repo" without a second request.
            let repoFullName = item.repository_url
                .split(separator: "/")
                .suffix(2)
                .joined(separator: "/")
            guard !repoFullName.isEmpty else { return nil }
            return Item(
                repoFullName: repoFullName,
                number: item.number,
                title: item.title,
                htmlURL: url,
                isPullRequest: item.pull_request != nil,
                updatedAt: item.updated_at,
                authorLogin: item.user?.login ?? "",
                state: item.state
            )
        }
    }

    /// Current state of a single issue/PR — used to detect merges/closes for
    /// todos we already created, without re-running a full search.
    func issueState(repoFullName: String, number: Int) async throws -> String {
        struct Resp: Decodable { let state: String }
        let resp: Resp = try await get("/repos/\(repoFullName)/issues/\(number)", params: [])
        return resp.state
    }

    // MARK: - HTTP plumbing

    private func get<T: Decodable>(_ path: String, params: [URLQueryItem]) async throws -> T {
        var comps = URLComponents(string: base.absoluteString + path)!
        if !params.isEmpty { comps.queryItems = params }
        var req = URLRequest(url: comps.url!)
        req.httpMethod = "GET"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        // GitHub rejects requests with no User-Agent.
        req.setValue("Sift-App", forHTTPHeaderField: "User-Agent")

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw GitHubError.http(0, "no response") }
        guard (200..<300).contains(http.statusCode) else {
            throw GitHubError.http(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw GitHubError.decode("\(error) — \(String(data: data, encoding: .utf8)?.prefix(200) ?? "")")
        }
    }
}
