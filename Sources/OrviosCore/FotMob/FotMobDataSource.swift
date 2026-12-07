import Foundation

/// Errors surfaced while fetching or parsing FotMob data.
public enum FotMobError: Error, LocalizedError, Equatable, Sendable {
    case invalidURL
    case invalidTeamID
    case teamNotFound
    case httpError(statusCode: Int)
    case networkError(String)
    case decodingError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Invalid FotMob request URL."
        case .invalidTeamID:
            return "Invalid FotMob team ID."
        case .teamNotFound:
            return "Team not found on FotMob."
        case .httpError(let statusCode):
            return "FotMob returned HTTP \(statusCode)."
        case .networkError(let message):
            return message.isEmpty ? "Network request failed." : message
        case .decodingError(let message):
            return message.isEmpty ? "Could not read FotMob response." : message
        }
    }
}

/// Endpoint builders for FotMob API and web deep-links.
public enum FotMobEndpoints {
    public static func teamDataURL(teamID: Int) -> URL? {
        guard teamID > 0 else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.fotmob.com"
        components.path = "/api/teams"
        components.queryItems = [
            URLQueryItem(name: "id", value: String(teamID))
        ]
        return components.url
    }

    public static func searchSuggestURL(query: String) -> URL? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.fotmob.com"
        components.path = "/api/search/suggest"
        components.queryItems = [
            URLQueryItem(name: "term", value: trimmed)
        ]
        return components.url
    }

    public static func teamCrestURL(teamID: Int) -> URL? {
        FotMobTeam.crestURL(forTeamID: teamID)
    }

    public static func teamPageURL(teamID: Int) -> URL? {
        FotMobTeam.pageURL(forTeamID: teamID)
    }
}

/// Protocol-isolated network data source for FotMob API payloads.
public protocol FotMobDataSource: Sendable {
    func fetchTeamData(teamID: Int) async throws -> Data
    func searchTeams(query: String) async throws -> Data
}
