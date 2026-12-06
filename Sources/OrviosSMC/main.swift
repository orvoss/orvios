import Foundation
import IOKit
import OrviosCore

private let helperProtocolVersion = 1

private struct HelperResponse: Encodable {
    let ok: Bool
    let helperVersion: Int
    let strategy: String?
    let inhibited: Bool?
    let error: String?
    let errorCode: String?
}

private enum ChargeStrategy: String, CaseIterable {
    case chte = "CHTE"
    case ch0b = "CH0B/CH0C"
    case bclm = "BCLM"
}

private enum SMCClientError: Error {
    case serviceUnavailable
    case openFailed(kern_return_t)
    case notPrivileged
    case keyUnavailable(String)
    case ioError(String, kern_return_t)
    case smcError(String, UInt8)
}

private final class SMCClient {
    private var connection: io_connect_t = 0

    init() throws {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != IO_OBJECT_NULL else {
            throw SMCClientError.serviceUnavailable
        }
        defer { IOObjectRelease(service) }

        let kr = IOServiceOpen(service, mach_task_self_, 0, &connection)
        guard kr == kIOReturnSuccess else {
            if kr == kIOReturnNotPrivileged {
                throw SMCClientError.notPrivileged
            }
            throw SMCClientError.openFailed(kr)
        }
    }

    deinit {
        if connection != 0 {
            IOServiceClose(connection)
            connection = 0
        }
    }

    func keyInfo(for key: String) throws -> (dataSize: UInt32, dataType: UInt32) {
        guard let request = SMCPacket.makeKeyInfoRequest(key: key) else {
            throw SMCClientError.keyUnavailable(key)
        }
        let response = try call(request, keyLabel: key)
        guard response.dataSize > 0 else {
            throw SMCClientError.keyUnavailable(key)
        }
        return (response.dataSize, response.dataType)
    }

    func readBytes(for key: String, expectedSize: UInt32? = nil) throws -> [UInt8] {
        let info = try keyInfo(for: key)
        if let expectedSize, info.dataSize != expectedSize {
            throw SMCClientError.keyUnavailable(key)
        }
        guard let request = SMCPacket.makeReadRequest(key: key, dataSize: info.dataSize) else {
            throw SMCClientError.keyUnavailable(key)
        }
        let response = try call(request, keyLabel: key)
        return response.payloadBytes(count: Int(info.dataSize))
    }

    func writeBytes(_ bytes: [UInt8], for key: String) throws {
        let info = try keyInfo(for: key)
        guard Int(info.dataSize) == bytes.count else {
            throw SMCClientError.keyUnavailable(key)
        }
        guard let request = SMCPacket.makeWriteRequest(key: key, bytes: bytes) else {
            throw SMCClientError.keyUnavailable(key)
        }
        _ = try call(request, keyLabel: key)
    }

    private func call(_ request: SMCPacket, keyLabel: String) throws -> SMCPacket {
        let input = request.buffer
        var output = Array<UInt8>(repeating: 0, count: SMCPacket.size)
        var outputSize = SMCPacket.size

        let kr: kern_return_t = input.withUnsafeBytes { inBuf in
            output.withUnsafeMutableBytes { outBuf in
                IOConnectCallStructMethod(
                    connection,
                    UInt32(SMCPacket.Selector.handleYPCEvent.rawValue),
                    inBuf.baseAddress,
                    SMCPacket.size,
                    outBuf.baseAddress,
                    &outputSize
                )
            }
        }

        if kr == kIOReturnNotPrivileged {
            throw SMCClientError.notPrivileged
        }
        guard kr == kIOReturnSuccess else {
            throw SMCClientError.ioError(keyLabel, kr)
        }

        let response = SMCPacket(buffer: output)
        if response.result == SMCPacket.ResultCode.keyNotFound.rawValue {
            throw SMCClientError.keyUnavailable(keyLabel)
        }
        guard response.result == SMCPacket.ResultCode.success.rawValue else {
            throw SMCClientError.smcError(keyLabel, response.result)
        }
        return response
    }
}

private func detectAvailableStrategies(client: SMCClient) -> [ChargeStrategy] {
    var strategies: [ChargeStrategy] = []

    if let info = try? client.keyInfo(for: "CHTE"), info.dataSize == 4 {
        strategies.append(.chte)
    }
    if let info = try? client.keyInfo(for: "CH0B"), info.dataSize == 1 {
        strategies.append(.ch0b)
    }
    if let info = try? client.keyInfo(for: "BCLM"), info.dataSize == 1 {
        strategies.append(.bclm)
    }

    return strategies
}

private func readInhibitedState(client: SMCClient, strategy: ChargeStrategy) throws -> Bool {
    switch strategy {
    case .chte:
        let bytes = try client.readBytes(for: "CHTE", expectedSize: 4)
        return bytes.contains { $0 != 0 }
    case .ch0b:
        let ch0b = try client.readBytes(for: "CH0B", expectedSize: 1)
        if ch0b.first != 0 {
            return true
        }
        if let ch0c = try? client.readBytes(for: "CH0C", expectedSize: 1), ch0c.first != 0 {
            return true
        }
        return false
    case .bclm:
        let bytes = try client.readBytes(for: "BCLM", expectedSize: 1)
        guard let value = bytes.first else { return false }
        return value > 0 && value < 100
    }
}

private func applyInhibit(client: SMCClient, strategy: ChargeStrategy, limitPercent: Int) throws {
    let clamped = BatteryLimitConfiguration.clampLimit(limitPercent)
    switch strategy {
    case .chte:
        try client.writeBytes([0x01, 0x00, 0x00, 0x00], for: "CHTE")
    case .ch0b:
        try client.writeBytes([0x02], for: "CH0B")
        // CH0C accompanies CH0B on most Apple Silicon MacBooks; write best-effort if present.
        if (try? client.keyInfo(for: "CH0C").dataSize) == 1 {
            try? client.writeBytes([0x02], for: "CH0C")
        }
    case .bclm:
        try client.writeBytes([UInt8(clamped)], for: "BCLM")
    }
}

private func applyAllow(client: SMCClient, strategy: ChargeStrategy) throws {
    switch strategy {
    case .chte:
        try client.writeBytes([0x00, 0x00, 0x00, 0x00], for: "CHTE")
    case .ch0b:
        try client.writeBytes([0x00], for: "CH0B")
        if (try? client.keyInfo(for: "CH0C").dataSize) == 1 {
            try? client.writeBytes([0x00], for: "CH0C")
        }
    case .bclm:
        try client.writeBytes([100], for: "BCLM")
    }
}

private func emit(_ response: HelperResponse, exitCode: Int32) -> Never {
    let encoder = JSONEncoder()
    if let data = try? encoder.encode(response), let text = String(data: data, encoding: .utf8) {
        print(text)
    }
    exit(exitCode)
}

private func fail(message: String, code: String) -> Never {
    emit(
        HelperResponse(
            ok: false,
            helperVersion: helperProtocolVersion,
            strategy: nil,
            inhibited: nil,
            error: message,
            errorCode: code
        ),
        exitCode: 1
    )
}

private func run() {
    let args = Array(CommandLine.arguments.dropFirst())
    guard let command = args.first else {
        fail(message: "Missing command. Use --version, --probe, --status, --inhibit, --limit <50-100>, or --allow.", code: "invalid_args")
    }

    if command == "--version" {
        print("\(helperProtocolVersion)")
        exit(0)
    }

    let client: SMCClient
    do {
        client = try SMCClient()
    } catch SMCClientError.serviceUnavailable {
        fail(message: "AppleSMC service is unavailable on this Mac.", code: "smc_unavailable")
    } catch SMCClientError.notPrivileged {
        fail(message: "Root privileges are required to access AppleSMC.", code: "not_privileged")
    } catch {
        fail(message: "Could not connect to AppleSMC (\(error)).", code: "smc_open_failed")
    }

    let strategies = detectAvailableStrategies(client: client)

    switch command {
    case "--probe":
        if let primary = strategies.first {
            let inhibited = try? readInhibitedState(client: client, strategy: primary)
            emit(
                HelperResponse(
                    ok: true,
                    helperVersion: helperProtocolVersion,
                    strategy: primary.rawValue,
                    inhibited: inhibited,
                    error: nil,
                    errorCode: nil
                ),
                exitCode: 0
            )
        } else {
            fail(
                message: "This Mac's SMC firmware does not expose writable charge-limit keys (CHTE/CH0B/BCLM). Use macOS System Settings → Battery instead.",
                code: "unsupported_hardware"
            )
        }

    case "--status":
        guard let primary = strategies.first else {
            fail(
                message: "No supported SMC battery charge-control keys found on this Mac.",
                code: "unsupported_hardware"
            )
        }
        do {
            let inhibited = try readInhibitedState(client: client, strategy: primary)
            emit(
                HelperResponse(
                    ok: true,
                    helperVersion: helperProtocolVersion,
                    strategy: primary.rawValue,
                    inhibited: inhibited,
                    error: nil,
                    errorCode: nil
                ),
                exitCode: 0
            )
        } catch {
            fail(message: "Failed to read SMC charge state (\(error)).", code: "read_failed")
        }

    case "--inhibit", "--limit":
        let limitPercent: Int
        if command == "--limit" {
            guard args.count == 2,
                  let parsed = Int(args[1]),
                  parsed >= BatteryLimitConfiguration.minLimitPercent,
                  parsed <= BatteryLimitConfiguration.maxLimitPercent
            else {
                fail(message: "Invalid limit percentage. Expected an integer between 50 and 100.", code: "invalid_args")
            }
            limitPercent = parsed
        } else {
            limitPercent = BatteryLimitConfiguration.defaultLimitPercent
        }

        guard !strategies.isEmpty else {
            fail(
                message: "This Mac does not expose supported SMC charge-limit keys (CHTE/CH0B/BCLM).",
                code: "unsupported_hardware"
            )
        }

        var sawPrivilegeError = false
        for strategy in strategies {
            do {
                try applyInhibit(client: client, strategy: strategy, limitPercent: limitPercent)
                emit(
                    HelperResponse(
                        ok: true,
                        helperVersion: helperProtocolVersion,
                        strategy: strategy.rawValue,
                        inhibited: true,
                        error: nil,
                        errorCode: nil
                    ),
                    exitCode: 0
                )
            } catch SMCClientError.notPrivileged {
                sawPrivilegeError = true
                continue
            } catch {
                continue
            }
        }

        if sawPrivilegeError {
            if geteuid() != 0 {
                fail(message: "Root privileges are required to write SMC charge-control keys.", code: "not_privileged")
            } else {
                fail(
                    message: "macOS firmware blocked direct SMC charge writes on this system. Check System Settings → Battery for native charge-limit controls.",
                    code: "firmware_blocked"
                )
            }
        } else {
            fail(message: "Could not inhibit charging through any supported SMC key.", code: "write_failed")
        }

    case "--allow":
        guard !strategies.isEmpty else {
            fail(
                message: "This Mac does not expose supported SMC charge-limit keys (CHTE/CH0B/BCLM).",
                code: "unsupported_hardware"
            )
        }

        var succeededStrategy: ChargeStrategy?
        var sawPrivilegeError = false

        for strategy in strategies {
            do {
                try applyAllow(client: client, strategy: strategy)
                if succeededStrategy == nil {
                    succeededStrategy = strategy
                }
            } catch SMCClientError.notPrivileged {
                sawPrivilegeError = true
            } catch {
                continue
            }
        }

        if let succeededStrategy {
            emit(
                HelperResponse(
                    ok: true,
                    helperVersion: helperProtocolVersion,
                    strategy: succeededStrategy.rawValue,
                    inhibited: false,
                    error: nil,
                    errorCode: nil
                ),
                exitCode: 0
            )
        } else if sawPrivilegeError {
            if geteuid() != 0 {
                fail(message: "Root privileges are required to restore SMC charging.", code: "not_privileged")
            } else {
                fail(
                    message: "macOS firmware blocked direct SMC charge writes on this system.",
                    code: "firmware_blocked"
                )
            }
        } else {
            fail(message: "Could not restore charging through any supported SMC key.", code: "write_failed")
        }

    default:
        fail(message: "Unknown command '\(command)'.", code: "invalid_args")
    }
}

run()
