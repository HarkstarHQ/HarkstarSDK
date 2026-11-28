import CryptoKit
import Foundation
@testable import HarkstarCore
import XCTest

/// The conformance scenarios (`conformance/scenarios`), run against `Engine` — the driver the
/// conformance README describes, in Swift, as `ConformanceTest.kt` is in Kotlin.
///
/// It starts the fake server, plays each scenario's steps on a clock it controls, and hands what the
/// server received to `conformance/runner/check.mjs`, the one place expectations are checked. Needs
/// Node 20 or later on the PATH.
///
///     swift test --filter ConformanceTests                           every scenario
///     HARKSTAR_SCENARIO=reset swift test --filter ConformanceTests   those whose file name contains "reset"
final class ConformanceTests: XCTestCase {
    /// Where every scenario starts on the library's clock: 2026-11-10T08:00:00.000Z.
    private let start: Int64 = 1_794_297_600_000

    private static let conformance: URL = {
        // ios/Tests/HarkstarCoreTests/ConformanceTests.swift → the repository's conformance/.
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("conformance")
    }()

    private let device = FixedDevice(platform: "ios", appVersion: "3.1.0", osVersion: "18.1",
                                     model: "iPhone16,2", locale: "bn-BD", timezone: "Asia/Dhaka")

    func testScenarios() async throws {
        let server = try startServer()
        defer { server.process.terminate() }

        let filter = ProcessInfo.processInfo.environment["HARKSTAR_SCENARIO"] ?? ""
        let directory = Self.conformance.appendingPathComponent("scenarios")
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasSuffix(".json") && (filter.isEmpty || $0.contains(filter)) }
            .sorted()

        var failed = 0
        for name in files {
            let data = try Data(contentsOf: directory.appendingPathComponent(name))
            let scenario = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let failures = try await run(scenario, endpoint: server.endpoint)
            if failures.isEmpty {
                print("  ok   \(name)")
            } else {
                failed += 1
                print("  FAIL \(name)\n" + failures.map { "         \($0)" }.joined(separator: "\n"))
            }
        }
        print("\n\(files.count - failed)/\(files.count) scenarios passed")
        XCTAssertEqual(failed, 0, "\(failed) of \(files.count) scenarios failed")
    }

    // — one scenario —

    private final class VirtualClock: Clock, @unchecked Sendable {
        var t: Int64
        init(_ t: Int64) { self.t = t }
        func nowMillis() -> Int64 { t }
    }

    /// The disk, kept across a restart: a restart reads the queue back from the log.
    private final class MemoryStorage: Storage {
        var state: String?
        var log = ""
        func loadState() throws -> String? { state }
        func saveState(_ value: String) throws { state = value }
        func readLog(_ line: (String) -> Void) throws { log.components(separatedBy: "\n").forEach(line) }
        func appendLog(_ text: String) throws { log += text }
        func replaceLog(_ text: String) throws { log = text }
    }

    private struct Silent: Log {
        func debug(_ message: String) {}
        func warn(_ message: String) {}
    }

    private func run(_ scenario: [String: Any], endpoint: String) async throws -> [String] {
        _ = try await control(endpoint, "POST", "/_control/reset")
        _ = try await control(endpoint, "POST", "/_control/scenario", body: scenario["server"] ?? [String: Any]())

        let clock = VirtualClock(start)
        let disk = MemoryStorage()
        var failures: [String] = []
        let base = scenario["config"] as? [String: Any] ?? [:]

        func engine(_ overrides: Any?) throws -> Engine {
            let c = base.merging(overrides as? [String: Any] ?? [:]) { _, new in new }
            return try Engine(
                config: Configuration(
                    apiKey: c["apiKey"] as? String ?? "pk_live_test_key",
                    endpoint: endpoint,
                    flushAt: c["flushAt"] as? Int ?? 20,
                    flushIntervalSeconds: c["flushInterval"] as? Int ?? 10,
                    maxQueueSize: c["maxQueueSize"] as? Int ?? 10000,
                    startOptedOut: c["startOptedOut"] as? Bool ?? false
                ),
                device: device,
                library: LibraryInfo(name: "harkstar-ios", version: "0.0.0-test"),
                transport: URLSessionTransport(),
                storage: disk,
                clock: clock,
                ids: RandomIds(),
                random: SystemRandomness(),
                log: Silent()
            )
        }

        func requestCount() async throws -> Int {
            (try await control(endpoint, "GET", "/_control/requests") as? [Any])?.count ?? 0
        }

        // Each call, then the flush it asks for — as the facade does, but waited for here.
        func then(_ client: Engine, _ due: Bool) async {
            if due { await client.flush() }
        }

        var client: Engine?
        let steps = scenario["steps"] as? [[String: Any]] ?? []
        for (i, step) in steps.enumerated() {
            guard let name = step.keys.first(where: { $0 != "expect_error" }) else { continue }
            let arg = step[name]
            let args = arg as? [String: Any] ?? [:]
            do {
                switch name {
                case "start":
                    let expected = step["expect_error"] as? String
                    do {
                        let created = try engine(arg)
                        client = created
                        await then(created, created.start())
                        if let expected { failures.append("step \(i): expected start to fail with \(expected)") }
                    } catch is SecretKeyError {
                        if expected != "secret_key" { throw SecretKeyError() }
                    }
                case "restart":
                    let created = try engine(arg)
                    client = created
                    await then(created, created.start())
                case "launch_in_background":
                    let created = try engine(arg)
                    client = created
                    _ = created.start(inBackground: true)
                case "track":
                    let c = try XCTUnwrap(client)
                    await then(c, c.track(args["event"] as! String, properties: properties(args["properties"])))
                case "track_many":
                    let c = try XCTUnwrap(client)
                    let count = args["count"] as! Int
                    let event = args["event"] as? String ?? "item"
                    for n in 0 ..< count {
                        var props = properties(args["properties"])
                        props["n"] = .int(Int64(n))
                        await then(c, c.track(event, properties: props))
                    }
                case "screen":
                    let c = try XCTUnwrap(client)
                    await then(c, c.screen(args["name"] as! String, properties: properties(args["properties"])))
                case "identify":
                    let c = try XCTUnwrap(client)
                    let userId = args["user_id"] as! String
                    let hash = (args["user_hash"] as? String).map { $0 == "valid" ? hmac(userId) : $0 }
                    await then(c, c.identify(userId, traits: properties(args["traits"]), userHash: hash))
                case "reset":
                    let c = try XCTUnwrap(client)
                    await then(c, c.reset())
                case "flush":
                    let c = try XCTUnwrap(client)
                    await c.flush()
                case "set_push_token":
                    let c = try XCTUnwrap(client)
                    await then(c, c.setPushToken(arg as! String))
                case "installation_id_registered":
                    let c = try XCTUnwrap(client)
                    await then(c, c.installationIdRegistered(arg as! String))
                case "notification_opened":
                    let c = try XCTUnwrap(client)
                    let data = (args["data"] as? [String: Any] ?? [:]).mapValues { "\($0)" }
                    let opened = c.handleNotificationOpened(data, messageId: args["message_id"] as? String)
                    await then(c, opened.flush)
                case "background":
                    let c = try XCTUnwrap(client)
                    await then(c, c.background())
                case "foreground":
                    let c = try XCTUnwrap(client)
                    await then(c, c.foreground())
                case "opt_out":
                    try XCTUnwrap(client).optOut()
                case "opt_in":
                    let c = try XCTUnwrap(client)
                    await then(c, c.optIn())
                case "advance":
                    let c = try XCTUnwrap(client)
                    for _ in 0 ..< (arg as! Int) {
                        clock.t += 1000
                        await then(c, c.tick())
                    }
                case "expect_request_within":
                    let c = try XCTUnwrap(client)
                    let before = try await requestCount()
                    var arrived = false
                    var s = 0
                    while s < (arg as! Int), !arrived {
                        clock.t += 1000
                        await then(c, c.tick())
                        arrived = try await requestCount() > before
                        s += 1
                    }
                    if !arrived { failures.append("step \(i): no request within \(arg!) seconds") }
                case "assert_requests":
                    let got = try await requestCount()
                    if got != arg as! Int { failures.append("step \(i): expected \(arg!) requests so far, got \(got)") }
                default:
                    failures.append("step \(i): unknown step \(name)")
                }
            } catch {
                failures.append("step \(i) (\(name)): \(error)")
            }
        }

        let input: [String: Any] = [
            "scenario": scenario,
            "requests": try await control(endpoint, "GET", "/_control/requests"),
            "violations": try await control(endpoint, "GET", "/_control/violations"),
        ]
        return failures + (try check(input))
    }

    // — helpers —

    private func properties(_ value: Any?) -> [String: JSONValue] {
        (value as? [String: Any] ?? [:]).mapValues { JSONValue(any: $0) }
    }

    /// The hash a tenant's server computes, under the fake server's test secret.
    private func hmac(_ userId: String) -> String {
        let key = SymmetricKey(data: Data(String(repeating: "0", count: 64).utf8))
        return HMAC<SHA256>.authenticationCode(for: Data(userId.utf8), using: key).map { String(format: "%02x", $0) }.joined()
    }

    private func control(_ endpoint: String, _ method: String, _ path: String, body: Any? = nil) async throws -> Any {
        var request = URLRequest(url: URL(string: endpoint + path)!)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, _) = try await URLSession.shared.data(for: request)
        return try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    private func check(_ input: [String: Any]) throws -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["node", Self.conformance.appendingPathComponent("runner/check.mjs").path]
        let stdin = Pipe()
        let stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stdout
        try process.run()
        stdin.fileHandleForWriting.write(try JSONSerialization.data(withJSONObject: input))
        try stdin.fileHandleForWriting.close()
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard let failures = try? JSONSerialization.jsonObject(with: output) as? [String] else {
            return ["check.mjs failed: \(String(decoding: output, as: UTF8.self))"]
        }
        return failures
    }

    private struct Server {
        let process: Process
        let endpoint: String
    }

    private func startServer() throws -> Server {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["node", Self.conformance.appendingPathComponent("server/server.mjs").path,
                             "--port", "0", "--host", "127.0.0.1"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = out
        try process.run()
        // The first line names the address it bound.
        var line = Data()
        while true {
            let byte = out.fileHandleForReading.readData(ofLength: 1)
            if byte.isEmpty || byte == Data([0x0A]) { break }
            line.append(byte)
        }
        let text = String(decoding: line, as: UTF8.self)
        guard let range = text.range(of: #"http://[^\s]+"#, options: .regularExpression) else {
            throw NSError(domain: "conformance", code: 1, userInfo: [NSLocalizedDescriptionKey: "unexpected fake server output: \(text)"])
        }
        return Server(process: process, endpoint: String(text[range]))
    }
}
