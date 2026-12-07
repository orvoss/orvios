import Foundation
import XCTest
@testable import OrviosCore

final class DeskflowTests: XCTestCase {
    // MARK: - Constants

    func testConstants() {
        XCTAssertEqual(DeskflowConfigParser.bundleIdentifier, "org.deskflow.deskflow")
        XCTAssertEqual(DeskflowConfigParser.defaultPort, 24800)
        XCTAssertEqual(DeskflowConfigParser.coreExecutableName, "deskflow-core")
        XCTAssertEqual(
            DeskflowConfigParser.releasesURLString,
            "https://github.com/deskflow/deskflow/releases/latest"
        )
    }

    // MARK: - INI Parsing (Deskflow.conf)

    func testParsesQtINIClientConfiguration() {
        let conf = """
        # Deskflow user configuration
        [core]
        lastRole = client
        screenName = "MacBook-Air"
        port = 24801
        interface =
        tlsEnabled = true
        ; ignored Qt blob
        geometry = @ByteArray(\\x01\\xd9)

        [client]
        remoteHost = 192.168.1.42 # studio workstation
        """

        let parsed = DeskflowConfigParser.parseConf(conf)
        XCTAssertEqual(parsed.role, .client)
        XCTAssertEqual(parsed.screenName, "MacBook-Air")
        XCTAssertEqual(parsed.serverAddress, "192.168.1.42")
        XCTAssertEqual(parsed.configuredPort, 24801)
        XCTAssertEqual(parsed.port, 24801)
        XCTAssertEqual(parsed.tlsEnabled, true)
        XCTAssertEqual(parsed.tlsStatusLabel, "TLS On")
        XCTAssertNil(parsed.bindInterface)
    }

    func testParsesQtINIServerConfigurationWithExternalConfig() {
        let conf = """
        [core]
        serverMode = true
        clientMode = false
        computerName = Studio-Mac
        port = 24800
        interface = 192.168.1.10
        cryptoEnabled = false

        [server]
        externalConfig = true
        externalConfigFile = "/Users/alex/Library/Deskflow/layout.conf"
        """

        let parsed = DeskflowConfigParser.parseConf(conf)
        XCTAssertEqual(parsed.role, .server)
        XCTAssertEqual(parsed.screenName, "Studio-Mac")
        XCTAssertEqual(parsed.bindInterface, "192.168.1.10")
        XCTAssertEqual(parsed.port, 24800)
        XCTAssertEqual(parsed.tlsEnabled, false)
        XCTAssertEqual(parsed.tlsStatusLabel, "TLS Off")
        XCTAssertTrue(parsed.useExternalConfig)
        XCTAssertEqual(parsed.externalConfigPath, "/Users/alex/Library/Deskflow/layout.conf")
    }

    func testIgnoresInvalidPortsAndProcessModeDoesNotOverrideRole() {
        let conf = """
        [core]
        processMode = desktop
        port = 99999
        """

        let parsed = DeskflowConfigParser.parseConf(conf)
        XCTAssertEqual(parsed.role, .unconfigured)
        XCTAssertNil(parsed.configuredPort)
        XCTAssertEqual(parsed.port, DeskflowConfigParser.defaultPort)
    }

    // MARK: - Synergy / Deskflow Screen Layout Parsing

    func testParsesSynergyScreenLayoutSections() {
        let layoutConf = """
        # Server topology
        section: screens
            macbook:
                halfDuplexCapsLock = false
                halfDuplexNumLock = false
            workstation:
            ipad:
        end

        section: aliases
            macbook:
                macbook.local
                alex-mbp
        end

        section: links
            macbook:
                right = workstation
                left(0,50) = ipad(0,100)
            workstation:
                left = macbook
                up = studio-display
        end

        section: options
            heartbeat = 5000
            clipboardSharing = true
            relativeMouseMoves = false
        end
        """

        let parsed = DeskflowConfigParser.parseConf(layoutConf)
        XCTAssertEqual(parsed.role, .server)
        XCTAssertEqual(parsed.layout.screens, ["macbook", "workstation", "ipad"])
        XCTAssertEqual(parsed.layout.aliases["macbook"], ["macbook.local", "alex-mbp"])
        XCTAssertEqual(parsed.layout.options["heartbeat"], "5000")
        XCTAssertEqual(parsed.layout.options["clipboardSharing"], "true")
        XCTAssertEqual(parsed.layout.options["relativeMouseMoves"], "false")

        XCTAssertEqual(parsed.layout.links.count, 4)
        XCTAssertEqual(
            parsed.layout.links[0],
            DeskflowScreenLink(sourceScreen: "macbook", direction: .right, targetScreen: "workstation")
        )
        XCTAssertEqual(parsed.layout.links[0].summary, "macbook → workstation (right)")

        XCTAssertEqual(
            parsed.layout.links[1],
            DeskflowScreenLink(
                sourceScreen: "macbook",
                direction: .left,
                targetScreen: "ipad",
                rangeDescription: "(0,50)"
            )
        )
        XCTAssertEqual(parsed.layout.links[1].summary, "macbook → ipad (left(0,50))")

        XCTAssertEqual(
            parsed.layout.links[2],
            DeskflowScreenLink(sourceScreen: "workstation", direction: .left, targetScreen: "macbook")
        )
        XCTAssertEqual(
            parsed.layout.links[3],
            DeskflowScreenLink(sourceScreen: "workstation", direction: .up, targetScreen: "studio-display")
        )
    }

    func testParsesCombinedINIAndScreenLayoutInSameFile() {
        let combined = """
        [core]
        lastRole = server
        screenName = macbook
        port = 24802
        tlsEnabled = true

        section: screens
            macbook:
            linux-box:
        end

        section: links
            macbook:
                right = linux-box
            linux-box:
                left = macbook
        end
        """

        let parsed = DeskflowConfigParser.parseConf(combined)
        XCTAssertEqual(parsed.role, .server)
        XCTAssertEqual(parsed.screenName, "macbook")
        XCTAssertEqual(parsed.port, 24802)
        XCTAssertEqual(parsed.tlsEnabled, true)
        XCTAssertEqual(parsed.layout.screens, ["macbook", "linux-box"])
        XCTAssertEqual(parsed.layout.links.count, 2)
    }

    // MARK: - Plist Parsing & Merging

    func testParsesXMLAndBinaryPlistData() throws {
        let plistObject: [String: Any] = [
            "core": [
                "lastRole": "client",
                "screenName": "MacMini",
                "port": 24805,
                "tlsEnabled": true
            ],
            "client": [
                "remoteHost": "studio.local"
            ]
        ]

        let xmlData = try PropertyListSerialization.data(
            fromPropertyList: plistObject,
            format: .xml,
            options: 0
        )
        let xmlParsed = try XCTUnwrap(DeskflowConfigParser.parse(plistData: xmlData))
        XCTAssertEqual(xmlParsed.role, .client)
        XCTAssertEqual(xmlParsed.screenName, "MacMini")
        XCTAssertEqual(xmlParsed.serverAddress, "studio.local")
        XCTAssertEqual(xmlParsed.port, 24805)
        XCTAssertEqual(xmlParsed.tlsEnabled, true)

        let binaryData = try PropertyListSerialization.data(
            fromPropertyList: plistObject,
            format: .binary,
            options: 0
        )
        let binaryParsed = try XCTUnwrap(DeskflowConfigParser.parse(plistData: binaryData))
        XCTAssertEqual(binaryParsed, xmlParsed)

        XCTAssertNil(DeskflowConfigParser.parse(plistData: Data("not a plist".utf8)))
    }

    func testParsesFlatSlashKeysInPlist() {
        let dict: [String: Any] = [
            "core/serverMode": true,
            "core/screenName": "MacBookPro",
            "core/port": 24810,
            "security/tlsEnabled": false
        ]

        let parsed = DeskflowConfigParser.parse(plistDictionary: dict)
        XCTAssertEqual(parsed.role, .server)
        XCTAssertEqual(parsed.screenName, "MacBookPro")
        XCTAssertEqual(parsed.port, 24810)
        XCTAssertEqual(parsed.tlsEnabled, false)
    }

    func testMergesPlistConfAndServerLayoutCleanly() {
        let plist = DeskflowConfigParser.parse(plistDictionary: [
            "core/screenName": "PlistMac",
            "core/port": 24800,
            "core/tlsEnabled": true
        ])

        let conf = DeskflowConfigParser.parseConf("""
        [core]
        lastRole = server
        port = 24899
        """)

        let layoutConf = DeskflowConfigParser.parseConf("""
        section: screens
            PlistMac:
            WindowsPC:
        end
        section: links
            PlistMac:
                right = WindowsPC
        end
        """)

        let merged = DeskflowConfigParser.merge(
            plist: plist,
            conf: conf,
            serverLayoutConf: layoutConf
        )
        XCTAssertEqual(merged.role, .server)
        XCTAssertEqual(merged.screenName, "PlistMac")
        XCTAssertEqual(merged.port, 24899)
        XCTAssertEqual(merged.tlsEnabled, true)
        XCTAssertEqual(merged.layout.screens, ["PlistMac", "WindowsPC"])
        XCTAssertEqual(merged.layout.links.count, 1)
    }

    // MARK: - Permission Denied Detection

    func testPermissionDeniedErrorDetection() {
        let cocoaDenied = NSError(
            domain: NSCocoaErrorDomain,
            code: CocoaError.fileReadNoPermission.rawValue
        )
        let posixPerm = NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(POSIXErrorCode.EPERM.rawValue)
        )
        let posixAccess = NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(POSIXErrorCode.EACCES.rawValue)
        )
        let wrapped = NSError(
            domain: NSCocoaErrorDomain,
            code: CocoaError.fileReadUnknown.rawValue,
            userInfo: [NSUnderlyingErrorKey: posixPerm]
        )
        let missing = NSError(
            domain: NSCocoaErrorDomain,
            code: CocoaError.fileReadNoSuchFile.rawValue
        )

        XCTAssertTrue(DeskflowConfigParser.isPermissionDeniedError(cocoaDenied))
        XCTAssertTrue(DeskflowConfigParser.isPermissionDeniedError(posixPerm))
        XCTAssertTrue(DeskflowConfigParser.isPermissionDeniedError(posixAccess))
        XCTAssertTrue(DeskflowConfigParser.isPermissionDeniedError(wrapped))
        XCTAssertFalse(DeskflowConfigParser.isPermissionDeniedError(missing))
    }

    // MARK: - deskflow-core CLI Argument Builder

    func testBuildsHeadlessServerArguments() {
        let settings = DeskflowParsedSettings(
            role: .server,
            screenName: "StudioMac",
            bindInterface: "192.168.1.5",
            configuredPort: 24800,
            tlsEnabled: true,
            useExternalConfig: true,
            externalConfigPath: "/Users/alex/Library/Deskflow/Deskflow.conf"
        )
        let config = DeskflowConfiguration(launchMode: .headlessCore)

        let result = DeskflowConfigParser.buildCoreArguments(
            settings: settings,
            configuration: config
        )

        XCTAssertEqual(
            result,
            .success(
                DeskflowCoreLaunchPlan(
                    role: .server,
                    arguments: [
                        "server",
                        "--name", "StudioMac",
                        "--address", "192.168.1.5:24800",
                        "--config", "/Users/alex/Library/Deskflow/Deskflow.conf",
                        "--enable-crypto"
                    ]
                )
            )
        )
    }

    func testBuildsHeadlessServerArgumentsWithDefaultInterfaceAndTLSDisabled() {
        let settings = DeskflowParsedSettings(
            role: .server,
            configuredPort: 24805,
            tlsEnabled: false
        )
        let config = DeskflowConfiguration(
            launchMode: .headlessCore,
            customScreenName: "OverrideMac",
            customServerConfigPath: "/tmp/deskflow-server.conf"
        )

        let result = DeskflowConfigParser.buildCoreArguments(
            settings: settings,
            configuration: config,
            fallbackScreenName: "FallbackHost"
        )

        XCTAssertEqual(
            result,
            .success(
                DeskflowCoreLaunchPlan(
                    role: .server,
                    arguments: [
                        "server",
                        "--name", "OverrideMac",
                        "--address", ":24805",
                        "--config", "/tmp/deskflow-server.conf",
                        "--disable-crypto"
                    ]
                )
            )
        )
    }

    func testBuildsHeadlessClientArgumentsAndFormatsTargets() {
        let settings = DeskflowParsedSettings(
            role: .client,
            screenName: "Laptop",
            serverAddress: "192.168.1.10",
            configuredPort: 24800,
            tlsEnabled: true
        )
        let config = DeskflowConfiguration(launchMode: .headlessCore)

        let result = DeskflowConfigParser.buildCoreArguments(
            settings: settings,
            configuration: config
        )

        XCTAssertEqual(
            result,
            .success(
                DeskflowCoreLaunchPlan(
                    role: .client,
                    arguments: [
                        "client",
                        "--name", "Laptop",
                        "--enable-crypto",
                        "192.168.1.10:24800"
                    ]
                )
            )
        )

        // Preserves explicit port and brackets IPv6 addresses properly.
        XCTAssertEqual(
            DeskflowConfigParser.formatClientServerTarget(address: "192.168.1.10:24900", port: 24800),
            "192.168.1.10:24900"
        )
        XCTAssertEqual(
            DeskflowConfigParser.formatClientServerTarget(address: "fe80::1", port: 24800),
            "[fe80::1]:24800"
        )
        XCTAssertEqual(
            DeskflowConfigParser.formatClientServerTarget(address: "[fe80::1]:24801", port: 24800),
            "[fe80::1]:24801"
        )
        XCTAssertEqual(
            DeskflowConfigParser.formatServerBindAddress(interface: "::1", port: 24800),
            "[::1]:24800"
        )
    }

    func testCoreArgumentValidationErrors() {
        let emptySettings = DeskflowParsedSettings()
        let config = DeskflowConfiguration(launchMode: .headlessCore)

        XCTAssertEqual(
            DeskflowConfigParser.buildCoreArguments(settings: emptySettings, configuration: config),
            .failure(.unconfiguredRole)
        )

        let serverWithoutConfig = DeskflowParsedSettings(role: .server)
        XCTAssertEqual(
            DeskflowConfigParser.buildCoreArguments(settings: serverWithoutConfig, configuration: config),
            .failure(.missingServerConfig)
        )

        let clientWithoutHost = DeskflowParsedSettings(role: .client)
        XCTAssertEqual(
            DeskflowConfigParser.buildCoreArguments(settings: clientWithoutHost, configuration: config),
            .failure(.missingServerAddress)
        )
    }

    // MARK: - Status & Menu Bar Formatting

    func testStatusLineAndMenuBarTitleFormatting() {
        let disabledConfig = DeskflowConfiguration(isEnabled: false)
        let installedServerRunning = DeskflowStatusSnapshot(
            isInstalled: true,
            applicationPath: "/Applications/Deskflow.app",
            coreBinaryPath: "/Applications/Deskflow.app/Contents/MacOS/deskflow-core",
            runState: .runningApp,
            isCoreDaemonActive: true,
            settings: DeskflowParsedSettings(
                role: .server,
                layout: DeskflowScreenLayout(screens: ["mac", "linux"])
            )
        )

        XCTAssertEqual(
            DeskflowConfigParser.formatStatusLine(snapshot: installedServerRunning, configuration: disabledConfig),
            "Off"
        )
        XCTAssertEqual(
            DeskflowConfigParser.formatMenuBarTitle(snapshot: installedServerRunning, configuration: disabledConfig),
            "Off"
        )

        let enabledConfig = DeskflowConfiguration(isEnabled: true, menuBarLabelStyle: .compactStatus)
        XCTAssertEqual(
            DeskflowConfigParser.formatStatusLine(snapshot: .notDetected, configuration: enabledConfig),
            "Deskflow not installed"
        )
        XCTAssertEqual(
            DeskflowConfigParser.formatMenuBarTitle(snapshot: .notDetected, configuration: enabledConfig),
            "Off"
        )

        XCTAssertEqual(
            DeskflowConfigParser.formatStatusLine(snapshot: installedServerRunning, configuration: enabledConfig),
            "Server · App · 2 screens"
        )
        XCTAssertEqual(
            DeskflowConfigParser.formatMenuBarTitle(snapshot: installedServerRunning, configuration: enabledConfig),
            "Server"
        )

        let clientHeadless = DeskflowStatusSnapshot(
            isInstalled: true,
            runState: .runningHeadlessCore(managedByOrvios: true),
            settings: DeskflowParsedSettings(role: .client, serverAddress: "192.168.1.20")
        )
        XCTAssertEqual(
            DeskflowConfigParser.formatStatusLine(snapshot: clientHeadless, configuration: enabledConfig),
            "Client · 192.168.1.20"
        )
        XCTAssertEqual(
            DeskflowConfigParser.formatMenuBarTitle(snapshot: clientHeadless, configuration: enabledConfig),
            "Client"
        )

        let stoppedServer = DeskflowStatusSnapshot(
            isInstalled: true,
            runState: .stopped,
            settings: DeskflowParsedSettings(role: .server)
        )
        XCTAssertEqual(
            DeskflowConfigParser.formatStatusLine(snapshot: stoppedServer, configuration: enabledConfig),
            "Stopped · Server"
        )
        XCTAssertEqual(
            DeskflowConfigParser.formatMenuBarTitle(snapshot: stoppedServer, configuration: enabledConfig),
            "Off"
        )

        let iconOnlyConfig = DeskflowConfiguration(isEnabled: true, menuBarLabelStyle: .iconOnly)
        XCTAssertNil(
            DeskflowConfigParser.formatMenuBarTitle(snapshot: installedServerRunning, configuration: iconOnlyConfig)
        )
    }

    // MARK: - RunState & NetworkInfo

    func testRunStateResolutionAndNetworkInfo() {
        XCTAssertEqual(
            DeskflowRunState.resolve(isAppRunning: false, isCoreDaemonRunning: false, isManagedCoreRunning: false),
            .stopped
        )
        XCTAssertEqual(
            DeskflowRunState.resolve(isAppRunning: true, isCoreDaemonRunning: true, isManagedCoreRunning: false),
            .runningApp
        )
        XCTAssertEqual(
            DeskflowRunState.resolve(isAppRunning: false, isCoreDaemonRunning: true, isManagedCoreRunning: false),
            .runningHeadlessCore(managedByOrvios: false)
        )
        XCTAssertEqual(
            DeskflowRunState.resolve(isAppRunning: false, isCoreDaemonRunning: true, isManagedCoreRunning: true),
            .runningHeadlessCore(managedByOrvios: true)
        )

        let fullNet = DeskflowNetworkInfo(hostName: "macbook.local", primaryIPv4: "192.168.1.50")
        XCTAssertEqual(fullNet.preferredPairingTarget, "192.168.1.50")
        XCTAssertEqual(fullNet.pairingSummary, "192.168.1.50 · macbook.local")

        let hostOnly = DeskflowNetworkInfo(hostName: "macbook.local", primaryIPv4: nil)
        XCTAssertEqual(hostOnly.preferredPairingTarget, "macbook.local")
        XCTAssertEqual(hostOnly.pairingSummary, "macbook.local")
    }

    // MARK: - Configuration Codable

    func testConfigurationCodableRoundTripAndTolerantDecoding() throws {
        let original = DeskflowConfiguration(
            isEnabled: true,
            launchMode: .headlessCore,
            menuBarLabelStyle: .iconOnly,
            toggleShortcut: GlobalHotkey(keyCode: 2, modifiers: [.command, .option]),
            preferredRoleOverride: .client,
            customScreenName: "MacMini",
            customServerAddress: "10.0.0.5",
            customServerConfigPath: "/Users/alex/Deskflow.conf"
        )

        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(DeskflowConfiguration.self, from: encoded)
        XCTAssertEqual(decoded, original)

        let partial = try JSONDecoder().decode(DeskflowConfiguration.self, from: Data("{}".utf8))
        XCTAssertEqual(partial, DeskflowConfiguration())
    }
}
