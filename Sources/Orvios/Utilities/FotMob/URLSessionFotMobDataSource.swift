import Foundation
import OrviosCore

/// `URLSession`-backed implementation of `FotMobDataSource`.
public struct URLSessionFotMobDataSource: FotMobDataSource {
    private let session: URLSession
    private let timeoutInterval: TimeInterval

    public init(session: URLSession = .shared, timeoutInterval: TimeInterval = 15) {
        self.session = session
        self.timeoutInterval = timeoutInterval
    }

    public func fetchTeamData(teamID: Int) async throws -> Data {
        guard teamID > 0 else {
            throw FotMobError.invalidTeamID
        }
        guard let url = FotMobEndpoints.teamDataURL(teamID: teamID) else {
            throw FotMobError.invalidURL
        }
        return try await performGET(url: url)
    }

    public func searchTeams(query: String) async throws -> Data {
        guard let url = FotMobEndpoints.searchSuggestURL(query: query) else {
            throw FotMobError.invalidURL
        }
        return try await performGET(url: url)
    }

    private func performGET(url: URL) async throws -> Data {
        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: timeoutInterval
        )
        request.httpMethod = "GET"
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw FotMobError.networkError(error.localizedDescription)
        }

        if let httpResponse = response as? HTTPURLResponse {
            if httpResponse.statusCode == 404 {
                throw FotMobError.teamNotFound
            }
            guard (200...299).contains(httpResponse.statusCode) else {
                throw FotMobError.httpError(statusCode: httpResponse.statusCode)
            }
        }

        return data
    }
}
