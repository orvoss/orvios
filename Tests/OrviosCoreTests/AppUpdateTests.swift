import XCTest
@testable import OrviosCore

final class AppUpdateTests: XCTestCase {
    private func sampleManifest(
        sha: String = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
        shortSha: String = "bbbbbbb",
        buildNumber: Int? = 5
    ) -> AppReleaseManifest {
        AppReleaseManifest(
            sha: sha,
            shortSha: shortSha,
            buildNumber: buildNumber,
            title: "Add menu bar self-updater",
            notes: "- bbbbbbb Add menu bar self-updater\n- aaaaaaa Initial scaffold",
            builtAt: "2026-12-06T12:30:00Z",
            downloadURL: "https://github.com/orvoss/orvios/releases/download/latest/orvios.app.zip",
            sha256: "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
            sizeBytes: 2_500_000,
            runURL: "https://github.com/orvoss/orvios/actions/runs/123"
        )
    }

    func testManifestDecodingAndNoteLines() throws {
        let json = """
        {
          "sha": "1234567890abcdef",
          "shortSha": "1234567",
          "buildNumber": 4,
          "title": "Fix force click",
          "notes": "- 1234567 Fix force click\\n\\n  - 0000000 Initial\\n",
          "builtAt": "2026-12-06T12:00:00Z",
          "downloadURL": "https://github.com/orvoss/orvios/releases/download/latest/orvios.app.zip",
          "sha256": "deadbeef",
          "sizeBytes": 1048576,
          "runURL": "https://github.com/orvoss/orvios/actions/runs/42"
        }
        """

        let decoded = try JSONDecoder().decode(AppReleaseManifest.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.shortSha, "1234567")
        XCTAssertEqual(decoded.buildNumber, 4)
        XCTAssertEqual(decoded.noteLines, ["- 1234567 Fix force click", "- 0000000 Initial"])
        XCTAssertNotNil(decoded.formattedSize)
    }

    func testUpdateComparisonDetectsNewerCommit() {
        let installed = InstalledBuildInfo(
            shortVersion: "0.1.0",
            commit: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            shortCommit: "aaaaaaa",
            buildNumber: 4,
            buildDate: nil,
            isLocalDevelopmentBuild: false
        )
        XCTAssertTrue(UpdateComparison.hasUpdate(installed: installed, latest: sampleManifest(buildNumber: 5)))
    }

    func testUpdateComparisonMatchesSameCommitCaseInsensitive() {
        let installed = InstalledBuildInfo(
            shortVersion: "0.1.0",
            commit: "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB",
            shortCommit: "BBBBBBB",
            buildNumber: 5,
            buildDate: nil,
            isLocalDevelopmentBuild: false
        )
        XCTAssertFalse(UpdateComparison.hasUpdate(installed: installed, latest: sampleManifest(buildNumber: 5)))
    }

    func testUpdateComparisonIgnoresOlderBuildNumber() {
        let installed = InstalledBuildInfo(
            shortVersion: "0.1.0",
            commit: "cccccccccccccccccccccccccccccccccccccccc",
            shortCommit: "ccccccc",
            buildNumber: 10,
            buildDate: nil,
            isLocalDevelopmentBuild: false
        )
        XCTAssertFalse(UpdateComparison.hasUpdate(installed: installed, latest: sampleManifest(buildNumber: 5)))
    }

    func testUpdateComparisonSkipsLocalDevelopmentBuildWithoutCommit() {
        let localDev = InstalledBuildInfo(
            shortVersion: "0.1.0",
            commit: nil,
            shortCommit: nil,
            buildNumber: nil,
            buildDate: nil,
            isLocalDevelopmentBuild: true
        )
        XCTAssertFalse(UpdateComparison.hasUpdate(installed: localDev, latest: sampleManifest()))

        let unstampedApp = InstalledBuildInfo(
            shortVersion: "0.1.0",
            commit: nil,
            shortCommit: nil,
            buildNumber: nil,
            buildDate: nil,
            isLocalDevelopmentBuild: false
        )
        XCTAssertTrue(UpdateComparison.hasUpdate(installed: unstampedApp, latest: sampleManifest()))
    }

    func testDownloadPolicyValidatesGitHubRepoAndRejectsUntrustedHosts() {
        let valid = UpdateDownloadPolicy.validatedDownloadURL(
            "https://github.com/orvoss/orvios/releases/download/latest/orvios.app.zip",
            repository: "orvoss/orvios"
        )
        XCTAssertNotNil(valid)

        let wrongRepo = UpdateDownloadPolicy.validatedDownloadURL(
            "https://github.com/someone-else/orvios/releases/download/latest/orvios.app.zip",
            repository: "orvoss/orvios"
        )
        XCTAssertNil(wrongRepo)

        let insecureHTTP = UpdateDownloadPolicy.validatedDownloadURL(
            "http://github.com/orvoss/orvios/releases/download/latest/orvios.app.zip",
            repository: "orvoss/orvios"
        )
        XCTAssertNil(insecureHTTP)

        let evilHost = UpdateDownloadPolicy.validatedDownloadURL(
            "https://evil.example.com/orvoss/orvios/orvios.app.zip",
            repository: "orvoss/orvios"
        )
        XCTAssertNil(evilHost)

        XCTAssertTrue(
            UpdateDownloadPolicy.isTrustedRedirectTarget(
                URL(string: "https://objects.githubusercontent.com/github-production-release-asset/123")!
            )
        )
        XCTAssertFalse(
            UpdateDownloadPolicy.isTrustedRedirectTarget(
                URL(string: "https://evil.example.com/payload.zip")!
            )
        )
    }

    func testInstallTargetValidation() {
        XCTAssertNil(
            UpdateDownloadPolicy.validateInstallTarget(
                appPath: "/Applications/orvios.app",
                isParentWritable: true
            )
        )
        XCTAssertNotNil(
            UpdateDownloadPolicy.validateInstallTarget(
                appPath: "/Volumes/orvios/orvios.app",
                isParentWritable: true
            )
        )
        XCTAssertNotNil(
            UpdateDownloadPolicy.validateInstallTarget(
                appPath: "/private/var/folders/xx/AppTranslocation/1234/d/orvios.app",
                isParentWritable: true
            )
        )
        XCTAssertNotNil(
            UpdateDownloadPolicy.validateInstallTarget(
                appPath: "/Applications/orvios.app",
                isParentWritable: false
            )
        )
    }
}
