import Foundation

/// Thin client over Linear's GraphQL API. Auth: OAuth user token (from
/// `LinearOAuthCoordinator`), sent as a bearer token per request.
actor LinearClient {
    enum LinearError: LocalizedError {
        case http(Int, String)
        case graphQL(String)
        case decode(String)

        var errorDescription: String? {
            switch self {
            case .http(let c, let body): return "Linear HTTP \(c): \(body.prefix(200))"
            case .graphQL(let msg): return "Linear GraphQL error: \(msg)"
            case .decode(let s): return "Linear decode: \(s)"
            }
        }
    }

    // Not `let` — a 401 refreshes this in place (see `query`) so every
    // subsequent call on this instance uses the new token too.
    private var token: String
    private let endpoint = URL(string: "https://api.linear.app/graphql")!

    init(token: String) {
        self.token = token
    }

    // MARK: - Public types (consumed by SyncWorker)

    struct AuthedUser {
        let id: String
        let name: String
    }

    struct Issue: Hashable {
        let id: String
        let identifier: String   // e.g. "CHOO-13"
        let title: String
        let url: URL
        let description: String?
        let updatedAt: Date
        let teamName: String
        let teamKey: String
    }

    struct Comment: Identifiable, Hashable {
        let id: String
        let authorName: String
        let avatarURL: URL?
        let body: String
        let createdAt: Date
    }

    /// A notification that the viewer was @mentioned — in an issue
    /// description or a comment. `commentBody`/`commentID` are nil for an
    /// issue-description mention.
    struct MentionNotification {
        let issueID: String
        let issueIdentifier: String
        let issueTitle: String
        let issueDescription: String?
        let issueURL: URL
        let teamName: String
        let teamKey: String
        let commentID: String?
        let commentBody: String?
        let createdAt: Date
    }

    // MARK: - Queries

    func currentUser() async throws -> AuthedUser {
        struct Resp: Decodable {
            let data: Payload
            struct Payload: Decodable { let viewer: Viewer }
            struct Viewer: Decodable { let id: String; let name: String }
        }
        let resp: Resp = try await query("{ viewer { id name } }")
        return AuthedUser(id: resp.data.viewer.id, name: resp.data.viewer.name)
    }

    /// Issues assigned to the viewer that are actually queued up to work on
    /// — Todo ("unstarted") or In Progress ("started"). Deliberately
    /// excludes Backlog (not yet prioritized — surfacing it as a todo would
    /// pressure the user over something nobody's decided to schedule yet),
    /// Triage, and the terminal states (completed/canceled/duplicate).
    func assignedIssues() async throws -> [Issue] {
        let q = """
        { viewer { assignedIssues(
            filter: { state: { type: { in: ["unstarted", "started"] } } },
            first: 50
          ) {
            nodes { id identifier title url description updatedAt team { name key } }
          } } }
        """
        struct Resp: Decodable {
            let data: Payload
            struct Payload: Decodable { let viewer: Viewer }
            struct Viewer: Decodable { let assignedIssues: Conn }
            struct Conn: Decodable { let nodes: [Node] }
            struct Node: Decodable {
                let id: String, identifier: String, title: String, url: String
                let description: String?
                let updatedAt: Date
                let team: Team
                struct Team: Decodable { let name: String; let key: String }
            }
        }
        let resp: Resp = try await query(q)
        return resp.data.viewer.assignedIssues.nodes.compactMap { n in
            guard let url = URL(string: n.url) else { return nil }
            return Issue(
                id: n.id, identifier: n.identifier, title: n.title, url: url,
                description: n.description, updatedAt: n.updatedAt,
                teamName: n.team.name, teamKey: n.team.key
            )
        }
    }

    /// Notifications where the viewer was @mentioned, most recent first.
    /// Filtered client-side (substring match on `type`) rather than
    /// server-side — `NotificationFilter` only supports exact/`in` string
    /// matching, and there's no publicly documented enum of valid `type`
    /// values worth hard-coding against.
    func mentionNotifications() async throws -> [MentionNotification] {
        let q = """
        { notifications(first: 50) {
            nodes {
              type
              createdAt
              ... on IssueNotification {
                issue { id identifier title description url team { name key } }
                comment { id body }
              }
            }
          } }
        """
        struct Resp: Decodable {
            let data: Payload
            struct Payload: Decodable { let notifications: Conn }
            struct Conn: Decodable { let nodes: [Node] }
            struct Node: Decodable {
                let type: String
                let createdAt: Date
                let issue: IssueRef?
                let comment: CommentRef?
                struct IssueRef: Decodable {
                    let id: String, identifier: String, title: String
                    let description: String?, url: String
                    let team: Team
                    struct Team: Decodable { let name: String; let key: String }
                }
                struct CommentRef: Decodable { let id: String; let body: String }
            }
        }
        let resp: Resp = try await query(q)
        return resp.data.notifications.nodes.compactMap { n -> MentionNotification? in
            guard n.type.lowercased().contains("mention"), let issue = n.issue,
                  let url = URL(string: issue.url) else { return nil }
            return MentionNotification(
                issueID: issue.id, issueIdentifier: issue.identifier, issueTitle: issue.title,
                issueDescription: issue.description, issueURL: url,
                teamName: issue.team.name, teamKey: issue.team.key,
                commentID: n.comment?.id, commentBody: n.comment?.body,
                createdAt: n.createdAt
            )
        }
    }

    /// Full comment thread on an issue, oldest first — context for
    /// assessing whether a mention is actually asking the user something.
    func comments(issueID: String) async throws -> [Comment] {
        let q = """
        { issue(id: "\(issueID)") {
            comments(first: 50) {
              nodes { id body createdAt user { name avatarUrl } botActor { name } }
            }
          } }
        """
        struct Resp: Decodable {
            let data: Payload
            struct Payload: Decodable { let issue: IssueData }
            struct IssueData: Decodable { let comments: Conn }
            struct Conn: Decodable { let nodes: [Node] }
            struct Node: Decodable {
                let id: String, body: String, createdAt: Date
                let user: User?
                let botActor: BotActor?
                struct User: Decodable { let name: String; let avatarUrl: String? }
                struct BotActor: Decodable { let name: String }
            }
        }
        let resp: Resp = try await query(q)
        return resp.data.issue.comments.nodes.map {
            // A comment with no `user` is Linear's own automation (a
            // workflow note, a GitHub-sync notice, ...) — `botActor.name`
            // ("Linear", "GitHub") beats a generic "Someone".
            Comment(
                id: $0.id,
                authorName: $0.user?.name ?? $0.botActor?.name ?? "Someone",
                avatarURL: $0.user?.avatarUrl.flatMap(URL.init(string:)),
                body: $0.body,
                createdAt: $0.createdAt
            )
        }
    }

    /// A single issue's description by ID — works regardless of whether
    /// it's assigned to the viewer (a mention-sourced todo often isn't),
    /// unlike filtering `assignedIssues()` client-side for this.
    func description(issueID: String) async throws -> String? {
        struct Resp: Decodable {
            let data: Payload
            struct Payload: Decodable { let issue: IssueData }
            struct IssueData: Decodable { let description: String? }
        }
        let resp: Resp = try await query("{ issue(id: \"\(issueID)\") { description } }")
        return resp.data.issue.description
    }

    /// The GitHub PR/issue URL linked to this issue via Linear's own GitHub
    /// integration, if any — Linear surfaces a synced PR as an `Attachment`
    /// rather than a dedicated field, so this fetches attachments and
    /// pattern-matches for a github.com pull/issue URL rather than trusting
    /// an undocumented `sourceType` value.
    func linkedGitHubURL(issueID: String) async throws -> URL? {
        struct Resp: Decodable {
            let data: Payload
            struct Payload: Decodable { let issue: IssueData }
            struct IssueData: Decodable { let attachments: Conn }
            struct Conn: Decodable { let nodes: [Node] }
            struct Node: Decodable { let url: String }
        }
        let resp: Resp = try await query(
            "{ issue(id: \"\(issueID)\") { attachments(first: 10) { nodes { url } } } }"
        )
        for node in resp.data.issue.attachments.nodes {
            if node.url.range(of: #"^https://github\.com/[^/]+/[^/]+/(pull|issues)/\d+"#, options: .regularExpression) != nil,
               let url = URL(string: node.url) {
                return url
            }
        }
        return nil
    }

    /// Current state (open/completed/canceled) for a tracked issue, used to
    /// detect closures without re-running the full assigned-issues query.
    func issueStateType(issueID: String) async throws -> String {
        struct Resp: Decodable {
            let data: Payload
            struct Payload: Decodable { let issue: IssueData }
            struct IssueData: Decodable { let state: State }
            struct State: Decodable { let type: String }
        }
        let resp: Resp = try await query("{ issue(id: \"\(issueID)\") { state { type } } }")
        return resp.data.issue.state.type
    }

    // MARK: - GraphQL plumbing

    private func query<T: Decodable>(_ graphQL: String, allowRefresh: Bool = true) async throws -> T {
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["query": graphQL])

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw LinearError.http(0, "no response") }
        if http.statusCode == 401, allowRefresh, await refreshAccessToken() {
            return try await query(graphQL, allowRefresh: false)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw LinearError.http(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        // Linear can return 200 with a top-level "errors" array on a bad query.
        if let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let errors = raw["errors"] as? [[String: Any]], !errors.isEmpty {
            throw LinearError.graphQL(errors.compactMap { $0["message"] as? String }.joined(separator: "; "))
        }
        let decoder = JSONDecoder()
        // Linear's timestamps include fractional seconds ("...23.410Z"),
        // which the plain .iso8601 strategy's formatter can't parse.
        decoder.dateDecodingStrategy = .custom { d in
            let container = try d.singleValueContainer()
            let s = try container.decode(String.self)
            let withFraction = ISO8601DateFormatter()
            withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = withFraction.date(from: s) { return date }
            if let date = ISO8601DateFormatter().date(from: s) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Bad date: \(s)")
        }
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw LinearError.decode("\(error) — \(String(data: data, encoding: .utf8)?.prefix(200) ?? "")")
        }
    }

    /// Linear's access tokens expire in ~24h (unlike Slack/GitHub's, which
    /// don't) — this exchanges the stored refresh token for a new one via
    /// the worker, updates this instance's in-memory token, and writes both
    /// tokens back to Keychain so the next launch/instance picks them up
    /// too. Returns false (leaving the original 401 to surface) if there's
    /// no refresh token or the exchange itself fails, e.g. because the
    /// refresh token was itself revoked.
    private func refreshAccessToken() async -> Bool {
        guard let refreshToken = Keychain.read(SecretKey.linearRefresh), !refreshToken.isEmpty else {
            return false
        }
        var req = URLRequest(url: Config.oauthWorkerBaseURL.appendingPathComponent("/oauth/linear/refresh"))
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = "refresh_token=\(refreshToken.addingPercentEncoding(withAllowedCharacters: .urlQueryValueAllowed) ?? refreshToken)".data(using: .utf8)

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let newAccessToken = json["access_token"] as? String, !newAccessToken.isEmpty
        else { return false }

        token = newAccessToken
        Keychain.write(newAccessToken, for: SecretKey.linear)
        if let newRefreshToken = json["refresh_token"] as? String, !newRefreshToken.isEmpty {
            Keychain.write(newRefreshToken, for: SecretKey.linearRefresh)
        }
        return true
    }
}

private extension CharacterSet {
    /// Safe charset for a application/x-www-form-urlencoded value.
    static let urlQueryValueAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()
}
