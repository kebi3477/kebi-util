//
//  SleepGuard.swift
//  KebiUtil
//
//  "닫아도 안 잠김": toggles `pmset -a disablesleep 1/0`, so work keeps running with
//  the lid closed. The current state is read from `pmset -g` (SleepDisabled).
//
//  Changing it needs root. It first tries `sudo -n` (works without a password once
//  /etc/sudoers.d allows exactly these two commands), and otherwise asks for an
//  administrator password through the standard macOS prompt.
//

import AppKit
import OSLog

@MainActor
@Observable
final class SleepGuard {
    static let shared = SleepGuard()

    private(set) var isSleepDisabled = false
    private(set) var isBusy = false
    private(set) var failed = false

    private let logger = Logger(subsystem: "dev.kebi.util", category: "SleepGuard")

    func refresh() {
        Task { @MainActor in
            let output = await Self.run("/usr/bin/pmset", ["-g"]).output
            isSleepDisabled = Self.parse(output)
        }
    }

    func toggle() {
        guard !isBusy else { return }
        isBusy = true
        failed = false
        let target = isSleepDisabled ? "0" : "1"
        Task { @MainActor in
            var ok = await Self.run("/usr/bin/sudo", ["-n", "/usr/bin/pmset", "-a", "disablesleep", target]).status == 0
            if !ok {
                // No passwordless rule: the system's administrator prompt.
                NSApp.activate()
                let script = NSAppleScript(source: "do shell script \"/usr/bin/pmset -a disablesleep \(target)\" with administrator privileges")
                var error: NSDictionary?
                script?.executeAndReturnError(&error)
                ok = error == nil
            }
            let output = await Self.run("/usr/bin/pmset", ["-g"]).output
            isSleepDisabled = Self.parse(output)
            failed = !ok
            isBusy = false
            logger.info("disablesleep \(target, privacy: .public) → \(ok ? "ok" : "failed", privacy: .public)")
        }
    }

    private static func parse(_ output: String) -> Bool {
        output.split(whereSeparator: \.isNewline).contains { line in
            let parts = line.split(whereSeparator: \.isWhitespace)
            return parts.first == "SleepDisabled" && parts.last == "1"
        }
    }

    private static func run(_ path: String, _ arguments: [String]) async -> (status: Int32, output: String) {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = Pipe()
            do { try process.run() } catch { return (-1, "") }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(decoding: data, as: UTF8.self))
        }.value
    }
}
