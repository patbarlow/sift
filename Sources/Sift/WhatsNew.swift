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
    /// Bundled brand mark shown on the hero, if this entry is about a
    /// specific integration. Falls back to a generic sparkle when nil.
    let heroIcon: IntegrationLogo?
    let heroAccent: Color

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    init(id: String, date: String, heading: String, body: String,
         heroIcon: IntegrationLogo? = nil, heroAccent: Color) {
        self.id = id
        self.date = Self.dateFormatter.date(from: date) ?? Date()
        self.heading = heading
        self.body = body
        self.heroIcon = heroIcon
        self.heroAccent = heroAccent
    }
}

enum WhatsNew {
    /// Newest first — the feed renders this order directly.
    static let entries: [WhatsNewEntry] = [
        WhatsNewEntry(
            id: "2026-08-linear",
            date: "2026-08-24",
            heading: "Linear, right in your list",
            body: "Connect Linear and Sift pulls in issues assigned to you, plus comments that mention you and actually look like they're asking something — not every passing @mention. Each one comes with the surrounding thread for context, and closes itself out automatically when the issue is done.",
            heroIcon: .linear,
            heroAccent: Color(red: 0.31, green: 0.24, blue: 0.62)
        ),
        WhatsNewEntry(
            id: "2026-08-github",
            date: "2026-08-20",
            heading: "GitHub PRs and issues, sorted",
            body: "PRs where you're requested for review, issues assigned to you, and the ones you've opened yourself now show up as todos — with a real summary of what they're about, not just \"you're assigned to this.\" Merge conflicts and open review requests get their own badge so you know the status without opening anything.",
            heroIcon: .github,
            heroAccent: Color(red: 0.14, green: 0.14, blue: 0.16)
        ),
    ]

    /// The newest entry's id — what "seen everything" gets compared against.
    static var latestID: String? { entries.first?.id }
}

/// The feed itself: a scrollable list of entries, newest to oldest, each
/// with a hero, heading, date, and body. Nothing to click into — read and
/// scroll.
struct WhatsNewView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                ForEach(WhatsNew.entries) { entry in
                    WhatsNewEntryCard(entry: entry)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: 480, idealWidth: 560, minHeight: 420)
        .background(Color.themeSettingsBackground.ignoresSafeArea())
    }
}

private struct WhatsNewEntryCard: View {
    let entry: WhatsNewEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            hero
            VStack(alignment: .leading, spacing: 6) {
                Text(entry.date, format: .dateTime.month(.wide).day().year())
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(entry.heading)
                    .font(.system(.title3, design: .serif).weight(.semibold))
                    .foregroundStyle(.primary)
                Text(entry.body)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
        }
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.themeCard)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var hero: some View {
        ZStack {
            LinearGradient(
                colors: [entry.heroAccent, entry.heroAccent.opacity(0.75)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            if let icon = entry.heroIcon {
                // Always the dark-mode (light-colored) glyph variant, not the
                // ambient colorScheme's — the hero background is always a
                // solid accent, so it always wants the light-on-dark mark
                // regardless of whether the app itself is in light or dark
                // mode right now.
                HeroBrandMark(logo: icon)
            } else {
                Image(systemName: "sparkles")
                    .font(.system(size: 36, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
            }
        }
        .frame(height: 120)
    }
}

@MainActor
private struct HeroBrandMark: View {
    let logo: IntegrationLogo

    var body: some View {
        if let nsImage = logo.image(for: .dark) {
            Image(nsImage: nsImage)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 44, height: 44)
                .opacity(0.92)
        } else {
            Image(systemName: "sparkles")
                .font(.system(size: 36, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
        }
    }
}
