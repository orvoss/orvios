import AppKit
import Foundation
import Observation
import OrviosCore
import SwiftUI

@MainActor
@Observable
public final class FotMobUtility: OrviosUtility {
    private static let configStorageKey = "orvios.utility.fotmob.configuration"
    private static let snapshotStorageKey = "orvios.utility.fotmob.cachedSnapshot"

    public let descriptor = UtilityDescriptor(
        id: "fotmob",
        name: "FotMob",
        shortName: "FotMob",
        subtitle: "Live scores, last result, and next fixture",
        symbolName: "soccerball"
    )

    public let requiresAccessibilityPermission = false
    public var onStateChange: (() -> Void)?

    public var configuration: FotMobConfiguration {
        didSet {
            guard !suppressConfigDidSet, configuration != oldValue else { return }
            persistConfiguration()
            handleConfigurationChange(from: oldValue, to: configuration)
        }
    }

    public private(set) var snapshot: FotMobTeamSnapshot?
    public private(set) var isLoading: Bool = false
    public private(set) var lastErrorMessage: String?
    public private(set) var consecutiveFailures: Int = 0
    public private(set) var isUsingCachedData: Bool = false
    public private(set) var nextPollDate: Date?
    public private(set) var displayTick: Int = 0

    public private(set) var isSearching: Bool = false
    public private(set) var searchResults: [FotMobTeamSearchResult] = []
    public private(set) var searchErrorMessage: String?

    @ObservationIgnored
    private let defaults: UserDefaults
    @ObservationIgnored
    private let dataSource: any FotMobDataSource
    @ObservationIgnored
    private var isStarted: Bool = false
    @ObservationIgnored
    private var isSystemAsleep: Bool = false
    @ObservationIgnored
    private var suppressConfigDidSet: Bool = false
    @ObservationIgnored
    private var fetchGeneration: Int = 0
    @ObservationIgnored
    private var searchGeneration: Int = 0
    @ObservationIgnored
    private nonisolated(unsafe) var workspaceObservers: [NSObjectProtocol] = []
    @ObservationIgnored
    private nonisolated(unsafe) var pollingTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var searchTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var displayTickTask: Task<Void, Never>?

    public var isEnabled: Bool {
        get { configuration.isEnabled }
        set { configuration.isEnabled = newValue }
    }

    public var healthState: UtilityHealthState {
        guard configuration.isEnabled else {
            return .disabled
        }
        if let error = lastErrorMessage {
            return .error(error)
        }
        return .active
    }

    public var menuBarTitle: String? {
        _ = displayTick
        guard configuration.isEnabled else { return nil }
        return FotMobParser.formatMenuBarTitle(
            snapshot: snapshot,
            style: configuration.menuBarStyle,
            now: Date()
        )
    }

    public var statusLine: String {
        _ = displayTick
        guard configuration.isEnabled else {
            return "FotMob off"
        }
        guard configuration.hasSelectedTeam else {
            return "Select a team in Settings"
        }
        if isLoading && snapshot == nil {
            let teamLabel = configuration.selectedTeamName ?? "team"
            return "Loading \(teamLabel)…"
        }
        if let snapshot {
            if let live = snapshot.liveMatch {
                let score = live.compactScoreDisplay ?? "0-0"
                let clock = live.status.liveClockDisplay ?? "LIVE"
                return "\(live.home.abbreviation) \(score) \(live.away.abbreviation) · \(clock)"
            }
            if let next = snapshot.nextMatch {
                let opponent = next.opponent(forTeamID: snapshot.team.id).name
                let prefix = next.isHome(teamID: snapshot.team.id) ? "vs" : "@"
                if let kickoff = next.kickoff {
                    let countdown = FotMobParser.formatCountdown(until: kickoff, from: Date())
                    return "\(snapshot.team.name) · \(prefix) \(opponent) \(countdown)"
                }
                return "\(snapshot.team.name) · \(prefix) \(opponent)"
            }
            if let last = snapshot.lastCompletedMatch {
                let opponent = last.opponent(forTeamID: snapshot.team.id).name
                if let scores = last.scoreForTeam(teamID: snapshot.team.id) {
                    let badge = last.outcome(forTeamID: snapshot.team.id)?.badgeText
                    let prefix = badge.map { "\($0) " } ?? ""
                    return "\(snapshot.team.name) · \(prefix)\(scores.team)-\(scores.opponent) vs \(opponent)"
                }
                return "\(snapshot.team.name) · vs \(opponent)"
            }
            return snapshot.team.name
        }
        if let error = lastErrorMessage {
            return error
        }
        return configuration.selectedTeamName ?? "No team selected"
    }

    public var selectedTeamDisplayName: String? {
        snapshot?.team.name ?? configuration.selectedTeamName
    }

    public var selectedTeamCrestURL: URL? {
        if let team = snapshot?.team {
            return team.crestURL
        }
        if let id = configuration.selectedTeamID {
            return FotMobTeam.crestURL(forTeamID: id)
        }
        return nil
    }

    public init(
        defaults: UserDefaults = .standard,
        dataSource: any FotMobDataSource = URLSessionFotMobDataSource()
    ) {
        self.defaults = defaults
        self.dataSource = dataSource
        let loadedConfig = Self.loadConfiguration(from: defaults)
        self.configuration = loadedConfig

        if let cached = Self.loadSnapshot(from: defaults),
           cached.team.id == loadedConfig.selectedTeamID {
            self.snapshot = cached
            self.isUsingCachedData = true
        }
    }

    deinit {
        pollingTask?.cancel()
        searchTask?.cancel()
        displayTickTask?.cancel()
        if !workspaceObservers.isEmpty {
            let center = NSWorkspace.shared.notificationCenter
            for observer in workspaceObservers {
                center.removeObserver(observer)
            }
        }
    }

    // MARK: - OrviosUtility

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        installWorkspaceObserversIfNeeded()
        if configuration.isEnabled && configuration.hasSelectedTeam {
            startDisplayTickIfNeeded()
            restartPolling(immediate: true)
        }
        onStateChange?()
    }

    public func stop() {
        isStarted = false
        stopPolling()
        stopDisplayTick()
        cancelSearch()
        removeWorkspaceObservers()
    }

    public func refreshPermissions() {}

    public func makePopoverView(openSettings: @escaping () -> Void) -> AnyView {
        AnyView(
            FotMobPopoverView(utility: self, openSettings: openSettings)
        )
    }

    public func makeSettingsView() -> AnyView {
        AnyView(
            FotMobSettingsView(utility: self)
        )
    }

    // MARK: - Public Actions

    public func refreshNow() {
        guard configuration.isEnabled, configuration.hasSelectedTeam else { return }
        isSystemAsleep = false
        if isStarted {
            startDisplayTickIfNeeded()
        }
        restartPolling(immediate: true)
    }

    public func selectTeam(id: Int, name: String? = nil, shortName: String? = nil) {
        guard id > 0 else { return }
        var updated = configuration
        updated.selectedTeamID = id
        updated.selectedTeamName = name ?? (id == configuration.selectedTeamID ? configuration.selectedTeamName : nil)
        updated.selectedTeamShortName = shortName ?? (id == configuration.selectedTeamID ? configuration.selectedTeamShortName : nil)
        configuration = updated
    }

    public func selectTeam(_ result: FotMobTeamSearchResult) {
        selectTeam(id: result.id, name: result.name, shortName: result.shortName)
    }

    @discardableResult
    public func selectTeam(fromInput input: String) -> Bool {
        guard let teamID = FotMobParser.parseTeamID(from: input) else {
            return false
        }
        let knownTeam = FotMobTeamSearchResult.popularTeams.first { $0.id == teamID }
        selectTeam(id: teamID, name: knownTeam?.name, shortName: knownTeam?.shortName)
        return true
    }

    public func clearSelectedTeam() {
        var updated = configuration
        updated.selectedTeamID = nil
        updated.selectedTeamName = nil
        updated.selectedTeamShortName = nil
        configuration = updated
    }

    public func searchTeams(query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearSearch()
            return
        }

        searchTask?.cancel()
        searchGeneration += 1
        let generation = searchGeneration
        isSearching = true
        searchErrorMessage = nil

        searchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let data = try await self.dataSource.searchTeams(query: trimmed)
                let results = try FotMobParser.parseSearchResults(from: data)
                guard !Task.isCancelled, generation == self.searchGeneration else { return }
                self.searchResults = results
                self.searchErrorMessage = results.isEmpty ? "No matching teams found." : nil
                self.isSearching = false
            } catch is CancellationError {
                if generation == self.searchGeneration {
                    self.isSearching = false
                }
            } catch {
                guard !Task.isCancelled, generation == self.searchGeneration else { return }
                self.searchResults = []
                self.searchErrorMessage = error.localizedDescription
                self.isSearching = false
            }
        }
    }

    public func clearSearch() {
        cancelSearch()
        searchResults = []
        searchErrorMessage = nil
    }

    public func openTeamPage() {
        let url = snapshot?.team.pageURL
            ?? configuration.selectedTeamID.flatMap(FotMobTeam.pageURL(forTeamID:))
        guard let url else { return }
        NSWorkspace.shared.open(url)
    }

    public func openMatch(_ match: FotMobMatch) {
        guard let url = match.matchURL else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Configuration & Polling Lifecycle

    private func handleConfigurationChange(
        from oldValue: FotMobConfiguration,
        to newValue: FotMobConfiguration
    ) {
        if !newValue.isEnabled {
            stopPolling()
            stopDisplayTick()
            isLoading = false
            onStateChange?()
            return
        }

        let teamChanged = newValue.selectedTeamID != oldValue.selectedTeamID
        let justEnabled = !oldValue.isEnabled && newValue.isEnabled
        let scheduleChanged = newValue.liveRefreshSeconds != oldValue.liveRefreshSeconds
            || newValue.idleRefreshMinutes != oldValue.idleRefreshMinutes

        if teamChanged {
            stopPolling()
            lastErrorMessage = nil
            consecutiveFailures = 0

            if let newID = newValue.selectedTeamID, newID > 0 {
                if snapshot?.team.id != newID {
                    snapshot = nil
                    isUsingCachedData = false
                    clearPersistedSnapshot()
                }
                if isStarted {
                    startDisplayTickIfNeeded()
                }
                restartPolling(immediate: true)
            } else {
                snapshot = nil
                isUsingCachedData = false
                clearPersistedSnapshot()
                stopDisplayTick()
            }
            onStateChange?()
            return
        }

        if justEnabled && newValue.hasSelectedTeam {
            if isStarted {
                startDisplayTickIfNeeded()
                restartPolling(immediate: true)
            }
        } else if scheduleChanged && isStarted && newValue.hasSelectedTeam && !isSystemAsleep {
            restartPolling(immediate: false)
        }

        onStateChange?()
    }

    private func restartPolling(immediate: Bool) {
        stopPolling()

        guard configuration.isEnabled,
              let teamID = configuration.selectedTeamID,
              teamID > 0,
              !isSystemAsleep
        else {
            return
        }

        pollingTask = Task { @MainActor [weak self] in
            guard let self else { return }

            if immediate {
                await self.performFetch(teamID: teamID)
            }

            while !Task.isCancelled {
                guard self.isStarted,
                      self.configuration.isEnabled,
                      self.configuration.selectedTeamID == teamID,
                      !self.isSystemAsleep
                else {
                    self.nextPollDate = nil
                    return
                }

                let decision = FotMobPollingPolicy.nextPollDecision(
                    snapshot: self.snapshot,
                    configuration: self.configuration,
                    consecutiveFailures: self.consecutiveFailures,
                    now: Date()
                )
                let delaySeconds = max(decision.interval, 15)
                self.nextPollDate = Date().addingTimeInterval(delaySeconds)

                do {
                    try await Task.sleep(for: .seconds(delaySeconds))
                } catch {
                    return
                }

                guard !Task.isCancelled,
                      self.isStarted,
                      self.configuration.isEnabled,
                      self.configuration.selectedTeamID == teamID,
                      !self.isSystemAsleep
                else {
                    return
                }

                await self.performFetch(teamID: teamID)
            }
        }
    }

    private func stopPolling() {
        pollingTask?.cancel()
        pollingTask = nil
        nextPollDate = nil
    }

    private func performFetch(teamID: Int) async {
        fetchGeneration += 1
        let generation = fetchGeneration
        isLoading = true
        onStateChange?()

        do {
            let data = try await dataSource.fetchTeamData(teamID: teamID)
            let parsed = try FotMobParser.parseTeamSnapshot(from: data, now: Date())

            guard !Task.isCancelled,
                  generation == fetchGeneration,
                  configuration.selectedTeamID == teamID
            else {
                return
            }

            snapshot = parsed
            isUsingCachedData = false
            lastErrorMessage = nil
            consecutiveFailures = 0
            isLoading = false
            persistSnapshot(parsed)

            if configuration.selectedTeamName != parsed.team.name
                || configuration.selectedTeamShortName != parsed.team.shortName {
                suppressConfigDidSet = true
                configuration.selectedTeamName = parsed.team.name
                configuration.selectedTeamShortName = parsed.team.shortName
                suppressConfigDidSet = false
                persistConfiguration()
            }

            onStateChange?()
        } catch is CancellationError {
            if generation == fetchGeneration {
                isLoading = false
                onStateChange?()
            }
        } catch {
            guard !Task.isCancelled,
                  generation == fetchGeneration,
                  configuration.selectedTeamID == teamID
            else {
                return
            }

            consecutiveFailures += 1
            lastErrorMessage = error.localizedDescription
            if snapshot != nil {
                isUsingCachedData = true
            }
            isLoading = false
            onStateChange?()
        }
    }

    private func cancelSearch() {
        searchTask?.cancel()
        searchTask = nil
        isSearching = false
    }

    // MARK: - Display Tick & Sleep/Wake

    private func startDisplayTickIfNeeded() {
        guard displayTickTask == nil else { return }
        displayTickTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(60))
                } catch {
                    return
                }
                guard !Task.isCancelled, let self else { return }
                self.displayTick &+= 1
                self.onStateChange?()
            }
        }
    }

    private func stopDisplayTick() {
        displayTickTask?.cancel()
        displayTickTask = nil
    }

    private func installWorkspaceObserversIfNeeded() {
        guard workspaceObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter

        let sleepObserver = center.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSystemAsleep = true
                self.stopPolling()
                self.stopDisplayTick()
            }
        }

        let wakeObserver = center.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSystemAsleep = false
                guard self.isStarted, self.configuration.isEnabled, self.configuration.hasSelectedTeam else {
                    return
                }
                self.startDisplayTickIfNeeded()
                self.restartPolling(immediate: true)
            }
        }

        workspaceObservers = [sleepObserver, wakeObserver]
    }

    private func removeWorkspaceObservers() {
        guard !workspaceObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            center.removeObserver(observer)
        }
        workspaceObservers.removeAll()
    }

    // MARK: - Persistence

    private func persistConfiguration() {
        if let data = try? JSONEncoder().encode(configuration) {
            defaults.set(data, forKey: Self.configStorageKey)
        }
    }

    private func persistSnapshot(_ snapshot: FotMobTeamSnapshot) {
        if let data = try? JSONEncoder().encode(snapshot) {
            defaults.set(data, forKey: Self.snapshotStorageKey)
        }
    }

    private func clearPersistedSnapshot() {
        defaults.removeObject(forKey: Self.snapshotStorageKey)
    }

    private static func loadConfiguration(from defaults: UserDefaults) -> FotMobConfiguration {
        guard let data = defaults.data(forKey: configStorageKey),
              let decoded = try? JSONDecoder().decode(FotMobConfiguration.self, from: data)
        else {
            return FotMobConfiguration()
        }
        return decoded
    }

    private static func loadSnapshot(from defaults: UserDefaults) -> FotMobTeamSnapshot? {
        guard let data = defaults.data(forKey: snapshotStorageKey),
              let decoded = try? JSONDecoder().decode(FotMobTeamSnapshot.self, from: data)
        else {
            return nil
        }
        return decoded
    }
}
