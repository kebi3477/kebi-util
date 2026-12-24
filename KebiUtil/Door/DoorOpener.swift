//
//  DoorOpener.swift
//  KebiUtil
//
//  Opens the office doors through the access-control server's REST API (Suprema
//  BioStar 2): log in → POST /api/doors/open. The door stays open for 5 s and locks
//  itself again.
//
//  Account and address come from a private file, never from the code:
//    ~/Library/Application Support/dev.kebi.util/biostar.env
//      BIOSTAR_URL=…            office network address
//      BIOSTAR_URL_FALLBACK=…   optional, e.g. the Tailscale address
//      BIOSTAR_USER=…
//      BIOSTAR_PASSWORD=…
//  Only people with that file on their Mac can open doors. BioStar itself only
//  records "opened by API", so every request is also written, with who/when/which
//  door, to ~/Library/Logs/KebiUtil/door-open.log.
//

import AppKit
import OSLog

@MainActor
@Observable
final class DoorOpener {
    static let shared = DoorOpener()

    struct Door: Identifiable, Hashable {
        let id: String
        let name: String
    }

    /// 1401호 (id "2") is left out on purpose.
    static let doors = [Door(id: "1", name: "1402호")]

    enum Status: Equatable {
        case idle, opening, opened, failed(String)
    }

    private(set) var status: [String: Status] = [:]

    func status(of door: Door) -> Status { status[door.id] ?? .idle }

    private let logger = Logger(subsystem: "dev.kebi.util", category: "Door")
    private var lastRequest: [String: Date] = [:]
    private var sessionID: String?
    /// The address that answered last; tried first next time.
    private var preferredBase: URL?
    private var resetTasks: [String: Task<Void, Never>] = [:]

    private static let debounce: TimeInterval = 4
    nonisolated private static let configURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/dev.kebi.util/biostar.env")
    nonisolated private static let logURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/KebiUtil/door-open.log")

    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 8
        return URLSession(configuration: configuration, delegate: BioStarTrust(), delegateQueue: nil)
    }()

    private struct Config {
        var bases: [URL]
        var user: String
        var password: String
    }

    private enum Failure: Error {
        case noConfig, unreachable, login, refused

        var message: String {
            switch self {
            case .noConfig: return "설정 파일이 없어요"
            case .unreachable: return "서버에 닿지 않아요"
            case .login: return "로그인하지 못했어요"
            case .refused: return "문을 열지 못했어요"
            }
        }
    }

    private struct Unauthorized: Error {}

    // MARK: - Opening

    func open(_ door: Door) {
        // The same door asked again within a few seconds goes out only once.
        if let last = lastRequest[door.id], Date().timeIntervalSince(last) < Self.debounce { return }
        lastRequest[door.id] = Date()
        resetTasks[door.id]?.cancel()
        status[door.id] = .opening

        Task { @MainActor in
            let result: Result<URL, Failure>
            do {
                result = .success(try await send(doorIDs: [door.id]))
            } catch let failure as Failure {
                result = .failure(failure)
            } catch {
                result = .failure(.refused)
            }
            finish(door, result)
        }
    }

    private func finish(_ door: Door, _ result: Result<URL, Failure>) {
        switch result {
        case .success(let base):
            status[door.id] = .opened
            record(door, outcome: "opened", via: base.host ?? "?")
            logger.info("door \(door.id, privacy: .public) opened")
        case .failure(let failure):
            status[door.id] = .failed(failure.message)
            record(door, outcome: "failed: \(failure)", via: preferredBase?.host ?? "-")
            logger.error("door \(door.id, privacy: .public) failed: \(String(describing: failure), privacy: .public)")
        }
        let id = door.id
        resetTasks[id] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.status[id] = .idle
        }
    }

    /// Returns the address that opened the door.
    private func send(doorIDs: [String]) async throws -> URL {
        guard let config = Self.loadConfig() else { throw Failure.noConfig }
        var bases = config.bases
        if let preferredBase, let index = bases.firstIndex(of: preferredBase) {
            bases.insert(bases.remove(at: index), at: 0)
        }

        var lastFailure = Failure.unreachable
        for base in bases {
            do {
                if preferredBase != base { sessionID = nil }
                if sessionID == nil { try await login(base, config) }
                preferredBase = base
                do {
                    try await openRequest(base, doorIDs: doorIDs)
                } catch is Unauthorized {
                    // Session expired: log in again and try once more.
                    try await login(base, config)
                    try await openRequest(base, doorIDs: doorIDs)
                }
                return base
            } catch let error as URLError {
                logger.error("BioStar unreachable at a configured address: \(error.code.rawValue, privacy: .public)")
                sessionID = nil
                lastFailure = .unreachable
                continue
            } catch let failure as Failure {
                throw failure
            } catch is Unauthorized {
                throw Failure.login
            }
        }
        throw lastFailure
    }

    private func login(_ base: URL, _ config: Config) async throws {
        var request = URLRequest(url: base.appendingPathComponent("api/login"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "User": ["login_id": config.user, "password": config.password],
        ])
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let id = http.value(forHTTPHeaderField: "bs-session-id"), !id.isEmpty
        else { throw Failure.login }
        sessionID = id
    }

    private func openRequest(_ base: URL, doorIDs: [String]) async throws {
        var request = URLRequest(url: base.appendingPathComponent("api/doors/open"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(sessionID, forHTTPHeaderField: "bs-session-id")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "DoorCollection": ["rows": doorIDs.map { ["id": $0] }],
        ])
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw Failure.refused }
        if http.statusCode == 401 { sessionID = nil; throw Unauthorized() }
        // Success is Response.code "0" and DeviceResponse.result "true". The body is
        // only read here, never shown or logged.
        guard http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (json["Response"] as? [String: Any])?["code"] as? String == "0",
              (json["DeviceResponse"] as? [String: Any])?["result"] as? String == "true"
        else { throw Failure.refused }
    }

    // MARK: - Config and audit log

    static var isConfigured: Bool { loadConfig() != nil }

    private static func loadConfig() -> Config? {
        guard let text = try? String(contentsOf: configURL, encoding: .utf8) else { return nil }
        var values: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let line = line.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("#"), let eq = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<eq]).trimmingCharacters(in: .whitespaces)
            var value = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let first = value.first, first == "\"" || first == "'", value.last == first {
                value = String(value.dropFirst().dropLast())
            }
            values[key] = value
        }
        let bases = [values["BIOSTAR_URL"], values["BIOSTAR_URL_FALLBACK"]]
            .compactMap { $0.flatMap { URL(string: $0.hasSuffix("/") ? String($0.dropLast()) : $0) } }
        guard !bases.isEmpty, let user = values["BIOSTAR_USER"], !user.isEmpty,
              let password = values["BIOSTAR_PASSWORD"], !password.isEmpty else { return nil }
        return Config(bases: bases, user: user, password: password)
    }

    /// Hosts the self-signed certificate is accepted for (and only those).
    nonisolated static func trustedHosts() -> Set<String> {
        guard let text = try? String(contentsOf: configURL, encoding: .utf8) else { return [] }
        var hosts: Set<String> = []
        for line in text.split(whereSeparator: \.isNewline) where line.hasPrefix("BIOSTAR_URL") {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let value = line[line.index(after: eq)...].trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            if let host = URL(string: value)?.host { hosts.insert(host) }
        }
        return hosts
    }

    /// One line per request: when, who (this Mac's user), which door, what happened.
    private func record(_ door: Door, outcome: String, via host: String) {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        let line = "\(formatter.string(from: Date()))\tuser=\(NSUserName()) (\(NSFullUserName()))\t"
            + "door=\(door.id) \(door.name)\t\(outcome)\tvia=\(host)\n"
        let url = Self.logURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }
}

/// Accepts the BioStar server's self-signed certificate, only for the configured hosts.
nonisolated private final class BioStarTrust: NSObject, URLSessionDelegate, @unchecked Sendable {
    private let hosts = DoorOpener.trustedHosts()

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              hosts.contains(challenge.protectionSpace.host),
              let trust = challenge.protectionSpace.serverTrust
        else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}
