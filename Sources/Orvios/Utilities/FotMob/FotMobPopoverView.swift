import AppKit
import OrviosCore
import SwiftUI

public struct FotMobPopoverView: View {
    @Bindable var utility: FotMobUtility
    let openSettings: () -> Void

    public init(utility: FotMobUtility, openSettings: @escaping () -> Void) {
        self.utility = utility
        self.openSettings = openSettings
    }

    public var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let now = context.date
            VStack(alignment: .leading, spacing: 12) {
                headerRow

                Divider()
                    .opacity(0.6)

                if !utility.isEnabled {
                    disabledBanner
                } else if !utility.configuration.hasSelectedTeam {
                    noTeamEmptyState
                } else {
                    if let errorMessage = utility.lastErrorMessage {
                        errorBanner(errorMessage)
                    }

                    if utility.isLoading && utility.snapshot == nil {
                        loadingCard
                    } else if let snapshot = utility.snapshot {
                        matchesSection(snapshot: snapshot, now: now)
                    } else if utility.lastErrorMessage == nil {
                        emptyMatchesCard
                    }
                }

                Divider()
                    .opacity(0.6)

                footerRow(now: now)
            }
            .padding(14)
            .frame(width: 308)
        }
        .onAppear {
            utility.setPopoverVisible(true)
        }
        .onDisappear {
            utility.setPopoverVisible(false)
        }
    }

    // MARK: - Header

    private var headerRow: some View {
        HStack(spacing: 10) {
            Button {
                if utility.configuration.hasSelectedTeam {
                    utility.openTeamPage()
                } else {
                    openSettings()
                }
            } label: {
                HStack(spacing: 10) {
                    headerIcon

                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 5) {
                            Text(utility.selectedTeamDisplayName ?? utility.descriptor.name)
                                .font(.system(size: 13, weight: .semibold))
                                .lineLimit(1)

                            if utility.configuration.hasSelectedTeam {
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }

                        Text(headerSubtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(utility.configuration.hasSelectedTeam ? "Open team page in FotMob" : "Open FotMob settings")

            Spacer(minLength: 4)

            if utility.isEnabled && utility.configuration.hasSelectedTeam {
                Button {
                    utility.refreshNow()
                } label: {
                    Group {
                        if utility.isLoading {
                            ProgressView()
                                .controlSize(.small)
                                .scaleEffect(0.75)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 12, weight: .medium))
                        }
                    }
                    .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .disabled(utility.isLoading)
                .help("Refresh matches now")
            }

            Toggle("", isOn: $utility.isEnabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }

    private var headerIcon: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(iconTint.opacity(0.14))
                .frame(width: 30, height: 30)

            if let crestURL = utility.selectedTeamCrestURL, utility.isEnabled {
                FotMobCrestImage(url: crestURL, size: 20, fallbackTint: iconTint)
            } else {
                Image(systemName: utility.descriptor.symbolName)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(iconTint)
            }
        }
    }

    private var headerSubtitle: String {
        guard utility.isEnabled else { return "FotMob off" }
        guard utility.configuration.hasSelectedTeam else { return "No team selected" }
        if utility.snapshot?.isLive == true {
            return "Live match in progress"
        }
        if utility.isLoading && utility.snapshot == nil {
            return "Loading schedule…"
        }
        if let country = utility.snapshot?.team.country, !country.isEmpty {
            return "FotMob · \(country)"
        }
        return "FotMob"
    }

    // MARK: - Matches Content

    private func matchesSection(snapshot: FotMobTeamSnapshot, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let currentOrLast = snapshot.currentOrLastMatch {
                currentOrLastMatchCard(
                    match: currentOrLast,
                    teamID: snapshot.team.id
                )
            }

            if let next = snapshot.nextMatch {
                nextMatchCard(
                    match: next,
                    teamID: snapshot.team.id,
                    now: now
                )
            }

            if snapshot.currentOrLastMatch == nil && snapshot.nextMatch == nil {
                emptyMatchesCard
            }
        }
    }

    private func currentOrLastMatchCard(match: FotMobMatch, teamID: Int) -> some View {
        let isLive = match.status.isLive
        let outcome = match.outcome(forTeamID: teamID)

        return Button {
            utility.openMatch(match)
        } label: {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    if isLive {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 6, height: 6)
                            Text("LIVE")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.green)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill(Color.green.opacity(0.16))
                        )

                        if let clock = match.status.liveClockDisplay, clock != "LIVE" {
                            Text(clock)
                                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.green)
                        }
                    } else {
                        Text("LAST RESULT")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }

                    if let tournament = match.tournamentName {
                        Text("· \(tournament)")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    venuePill(badge: match.venueBadge(forTeamID: teamID))

                    if let outcome {
                        outcomeBadge(outcome)
                    }
                }

                matchScoreboardRow(match: match, teamID: teamID, showScore: true)

                HStack {
                    if isLive {
                        Text("\(match.venueLabel(forTeamID: teamID)) · Click to open in FotMob")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    } else if let kickoff = match.kickoff {
                        Text(kickoff.formatted(date: .abbreviated, time: .shortened))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    } else {
                        Text(match.venueLabel(forTeamID: teamID))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isLive ? Color.green.opacity(0.10) : Color.primary.opacity(0.055))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isLive ? Color.green.opacity(0.35) : Color.clear, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("Open match on FotMob")
    }

    private func nextMatchCard(match: FotMobMatch, teamID: Int, now: Date) -> some View {
        Button {
            utility.openMatch(match)
        } label: {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    Text("NEXT MATCH")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)

                    if let tournament = match.tournamentName {
                        Text("· \(tournament)")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    venuePill(badge: match.venueBadge(forTeamID: teamID))
                }

                matchScoreboardRow(match: match, teamID: teamID, showScore: false)

                HStack(spacing: 6) {
                    if let kickoff = match.kickoff {
                        Text(kickoff.formatted(date: .abbreviated, time: .shortened))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        Text(FotMobParser.formatCountdown(until: kickoff, from: now))
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(
                                Capsule()
                                    .fill(Color.accentColor.opacity(0.12))
                            )
                    } else {
                        Text("Kickoff TBD")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.055))
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("Open fixture on FotMob")
    }

    private func matchScoreboardRow(match: FotMobMatch, teamID: Int, showScore: Bool) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                FotMobCrestImage(url: match.home.crestURL, size: 18, fallbackTint: .secondary)
                Text(match.home.name)
                    .font(.system(size: 12, weight: match.home.id == teamID ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if showScore, let score = match.scoreDisplay {
                Text(score)
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .fixedSize()
                    .padding(.horizontal, 6)
            } else {
                Text("vs")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .padding(.horizontal, 4)
            }

            HStack(spacing: 6) {
                Text(match.away.name)
                    .font(.system(size: 12, weight: match.away.id == teamID ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.trailing)
                FotMobCrestImage(url: match.away.crestURL, size: 18, fallbackTint: .secondary)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func venuePill(badge: String) -> some View {
        Text(badge)
            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.primary.opacity(0.08))
            )
    }

    private func outcomeBadge(_ outcome: FotMobMatchOutcome) -> some View {
        let color: Color
        switch outcome {
        case .win:
            color = .green
        case .draw:
            color = .orange
        case .loss:
            color = .red
        }

        return Text(outcome.badgeText)
            .font(.system(size: 10, weight: .bold, design: .rounded))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(color.opacity(0.16))
            )
    }

    // MARK: - States & Banners

    private var noTeamEmptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "soccerball")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Pick your club")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text("Track live scores, last result, and upcoming fixtures from FotMob.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Button {
                openSettings()
            } label: {
                Label("Select Team in Settings…", systemImage: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    private var loadingCard: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text("Fetching fixtures from FotMob…")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    private var emptyMatchesCard: some View {
        HStack(spacing: 8) {
            Image(systemName: "calendar")
                .foregroundStyle(.secondary)
            Text("No recent or upcoming fixtures available.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.system(size: 12))
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                Text(utility.snapshot != nil ? "Showing cached data" : "Couldn't refresh FotMob")
                    .font(.system(size: 11, weight: .semibold))
                Text(message)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 4)

            Button("Retry") {
                utility.refreshNow()
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
            .disabled(utility.isLoading)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.orange.opacity(0.11))
        )
    }

    private var disabledBanner: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Color.secondary.opacity(0.45))
                .frame(width: 7, height: 7)
            Text("FotMob is off")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    // MARK: - Footer

    private func footerRow(now: Date) -> some View {
        HStack {
            Text(footerTimestamp(now: now))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer()

            Button("Settings…") {
                openSettings()
            }
            .buttonStyle(.link)
            .font(.system(size: 11.5, weight: .medium))
        }
    }

    private func footerTimestamp(now: Date) -> String {
        guard let fetchedAt = utility.snapshot?.fetchedAt else {
            return utility.configuration.hasSelectedTeam ? "Not updated yet" : "FotMob"
        }
        let elapsed = now.timeIntervalSince(fetchedAt)
        let relative = elapsed < 45
            ? "just now"
            : fetchedAt.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
        if utility.isUsingCachedData {
            return "Cached · \(relative)"
        }
        return "Updated \(relative)"
    }

    private var iconTint: Color {
        switch utility.healthState {
        case .active:
            return utility.snapshot?.isLive == true ? .green : .accentColor
        case .needsPermission, .error:
            return .orange
        case .disabled:
            return .secondary
        }
    }
}

/// Shared in-memory crest image cache and deduplicated network loader.
@MainActor
private final class FotMobCrestImageLoader {
    static let shared = FotMobCrestImageLoader()

    private let cache: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 128
        return cache
    }()
    private var inFlightTasks: [URL: Task<Data?, Never>] = [:]

    func cachedImage(for url: URL) -> NSImage? {
        cache.object(forKey: url as NSURL)
    }

    func loadImage(for url: URL) async -> NSImage? {
        if let cached = cache.object(forKey: url as NSURL) {
            return cached
        }

        let task: Task<Data?, Never>
        if let existing = inFlightTasks[url] {
            task = existing
        } else {
            let newTask = Task.detached(priority: .utility) { () -> Data? in
                var request = URLRequest(
                    url: url,
                    cachePolicy: .returnCacheDataElseLoad,
                    timeoutInterval: 10
                )
                request.httpMethod = "GET"
                guard let (data, response) = try? await URLSession.shared.data(for: request) else {
                    return nil
                }
                if let http = response as? HTTPURLResponse,
                   !(200...299).contains(http.statusCode) {
                    return nil
                }
                return data
            }
            inFlightTasks[url] = newTask
            task = newTask
        }

        let data = await task.value
        if inFlightTasks[url] == task {
            inFlightTasks[url] = nil
        }

        if let cached = cache.object(forKey: url as NSURL) {
            return cached
        }
        guard let data, let image = NSImage(data: data) else {
            return nil
        }
        cache.setObject(image, forKey: url as NSURL)
        return image
    }
}

/// Reusable cached team crest image with a clean soccerball placeholder.
struct FotMobCrestImage: View {
    let url: URL?
    let size: CGFloat
    let fallbackTint: Color

    @State private var loadedImage: NSImage?
    @State private var loadedURL: URL?

    var body: some View {
        let displayImage: NSImage? = {
            guard let url else { return nil }
            if let cached = FotMobCrestImageLoader.shared.cachedImage(for: url) {
                return cached
            }
            return loadedURL == url ? loadedImage : nil
        }()

        Group {
            if let displayImage {
                Image(nsImage: displayImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
            } else {
                fallbackIcon
            }
        }
        .frame(width: size, height: size)
        .task(id: url) {
            guard let url else {
                loadedImage = nil
                loadedURL = nil
                return
            }
            if let cached = FotMobCrestImageLoader.shared.cachedImage(for: url) {
                loadedImage = cached
                loadedURL = url
                return
            }
            let fetched = await FotMobCrestImageLoader.shared.loadImage(for: url)
            guard !Task.isCancelled else { return }
            loadedImage = fetched
            loadedURL = url
        }
    }

    private var fallbackIcon: some View {
        Image(systemName: "soccerball")
            .resizable()
            .scaledToFit()
            .padding(size * 0.14)
            .foregroundStyle(fallbackTint)
    }
}
