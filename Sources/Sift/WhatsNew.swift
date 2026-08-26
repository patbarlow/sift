import SwiftUI

/// One changelog entry. Hand-maintained — add a new one right before
/// cutting a release. `id` just needs to be unique and stable; it's what
/// "have you seen this yet" is tracked against, so never reuse or edit one
/// once it's shipped (a body-text tweak is fine, changing the id isn't).
struct WhatsNewEntry: Identifiable {
    let id: String
    let date: Date
    let heading: String
    let body: String
    /// Bundled brand mark(s) shown on the hero. Falls back to a generic
    /// sparkle when empty; renders side by side when there's more than one.
    let heroIcons: [IntegrationLogo]
    /// Shows a "Connect now →" link under the body that opens Settings to
    /// Integrations — only for entries introducing something to connect.
    let showsConnectAction: Bool

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    init(id: String, date: String, heading: String, body: String,
         heroIcons: [IntegrationLogo] = [], showsConnectAction: Bool = false) {
        self.id = id
        self.date = Self.dateFormatter.date(from: date) ?? Date()
        self.heading = heading
        self.body = body
        self.heroIcons = heroIcons
        self.showsConnectAction = showsConnectAction
    }
}

enum WhatsNew {
    /// Newest first — the feed renders this order directly.
    static let entries: [WhatsNewEntry] = [
        WhatsNewEntry(
            id: "2026-08-linear-github",
            date: "2026-08-26",
            heading: "Linear + GitHub integrations",
            body: "You can now pull todos from Linear issues assigned to you, and from GitHub PRs you've opened or are waiting on your review.",
            heroIcons: [.linear, .github],
            showsConnectAction: true
        ),
        WhatsNewEntry(
            id: "2026-06-slack",
            date: "2026-06-17",
            heading: "Slack triage",
            body: "Sift watches your Slack for threads that actually need something from you and turns them into todos, with the original thread right there for context — not another inbox to check separately.",
            heroIcons: [.slack],
            showsConnectAction: true
        ),
        WhatsNewEntry(
            id: "2026-06-granola",
            date: "2026-06-20",
            heading: "Granola meeting notes",
            body: "Action items from your Granola notes come in as todos too, so a commitment made in a meeting doesn't just live in a transcript no one reopens.",
            heroIcons: [.granola],
            showsConnectAction: true
        ),
    ]

    /// The newest entry's id — what "seen everything" gets compared against.
    static var latestID: String? { entries.first?.id }
}

/// The feed itself: its own page (selected via `state.mainTab == .whatsNew`,
/// same as Completed/Archived/Activity) — a scrollable list of entries,
/// newest to oldest, each with a date, heading, hero image, and body,
/// flowing directly on the background with no per-entry card chrome.
/// Nothing to click into — read and scroll.
struct WhatsNewView: View {
    let onOpenSettings: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 36) {
                ForEach(WhatsNew.entries) { entry in
                    WhatsNewEntryView(entry: entry, onOpenSettings: onOpenSettings)
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct WhatsNewEntryView: View {
    let entry: WhatsNewEntry
    let onOpenSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(entry.date, format: .dateTime.month(.wide).day().year())
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            Text(entry.heading)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.primary)
            hero
            Text(entry.body)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            if entry.showsConnectAction {
                Button(action: onOpenSettings) {
                    HStack(spacing: 4) {
                        Text("Connect now")
                        Image(systemName: "arrow.right")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.themeAccent)
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    if hovering { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                }
            }
        }
    }

    private var hero: some View {
        ZStack {
            Color.primary.opacity(0.045)
            if entry.heroIcons.isEmpty {
                Image(systemName: "sparkles")
                    .font(.system(size: 36, weight: .medium))
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 20) {
                    ForEach(Array(entry.heroIcons.enumerated()), id: \.offset) { _, logo in
                        IntegrationLogoView(logo: logo, size: 44)
                    }
                }
            }
        }
        .frame(height: 140)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }
}
