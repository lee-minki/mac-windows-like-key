import AppKit
import Foundation
import Darwin

enum UpdateInstallFailure: LocalizedError {
    case invalidRequest
    case unexpectedSigner
    case parentStillRunning
    case candidateNotReady
    case candidateStillRunning
    case recoveryFailed(String)

    var errorDescription: String? {
        switch self {
        case .unexpectedSigner: return "기존 정식 WinMac Key의 Developer ID 서명을 확인할 수 없어 설치를 중단했습니다."
        case .invalidRequest: return "업데이트 설치 요청을 검증하지 못했습니다."
        case .parentStillRunning: return "기존 앱이 종료되지 않아 업데이트를 취소했습니다."
        case .candidateNotReady: return "새 앱의 시작을 확인하지 못해 이전 앱을 복원했습니다."
        case .candidateStillRunning: return "새 앱을 종료하지 못했습니다. 이전 앱 백업을 보존했습니다."
        case .recoveryFailed(let detail): return "업데이트 복원 실패: \(detail)"
        }
    }
}

/// A failed launch may be rolled back only after the launched process is gone.
struct UpdateReplacement {
    let installed: URL
    let staged: URL
    let backup: URL
    var validate: (URL) throws -> Void
    var launchAndWait: (URL) throws -> Void
    var move: (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }

    func perform() throws {
        try validate(staged)
        try move(installed, backup)
        do {
            try move(staged, installed)
            try launchAndWait(installed)
        } catch UpdateInstallFailure.candidateStillRunning {
            // Replacing files underneath a live candidate is unsafe. Keep both copies.
            throw UpdateInstallFailure.candidateStillRunning
        } catch {
            let originalError = error
            do {
                if FileManager.default.fileExists(atPath: installed.path) {
                    try FileManager.default.moveItem(at: installed, to: staged)
                }
                try move(backup, installed)
            } catch {
                throw UpdateInstallFailure.recoveryFailed("\(error.localizedDescription); backup: \(backup.path)")
            }
            throw originalError
        }
        // Cleanup failure must not roll back a healthy, running app.
        try? FileManager.default.removeItem(at: backup)
    }
}

enum UpdateInstaller {
    // Developer ID branch of the v1.8.6 designated requirement (stable across certificate renewal).
    static let releaseRequirement = #"anchor apple generic and identifier "com.winmackey.app" and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "H825VTJ47P""#
    static let installationPath = "/Applications/WinMacKey.app"
    static let helperArgument = "--winmackey-install-update"
    static let receiptEnvironment = "WINMACKEY_UPDATE_RECEIPT"
    static let tokenEnvironment = "WINMACKEY_UPDATE_TOKEN"
    static let launchServicesEnvironment = "WINMACKEY_UPDATE_LAUNCH_SERVICES"

    static var isManagedLaunch: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment[receiptEnvironment] != nil || environment[tokenEnvironment] != nil
    }

    /// Readiness belongs to one launched PID, never to a later ordinary relaunch.
    static func ordinaryLaunchEnvironment(from environment: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var result = environment
        result.removeValue(forKey: receiptEnvironment)
        result.removeValue(forKey: tokenEnvironment)
        result.removeValue(forKey: launchServicesEnvironment)
        return result
    }

    // A released helper launched the accepted PID as its child. Reopen once
    // through LaunchServices after that PID releases the instance lock.
    static func armLegacyReopenIfNeeded(app: URL = Bundle.main.bundleURL,
                                        environment: [String: String] = ProcessInfo.processInfo.environment) throws -> Bool {
        guard environment[launchServicesEnvironment] != "1",
              let path = environment[receiptEnvironment], let token = environment[tokenEnvironment],
              !token.isEmpty, !path.isEmpty else { return false }
        let accepted = URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("accepted.json")
        let reopen = Process()
        reopen.executableURL = URL(fileURLWithPath: "/bin/sh")
        reopen.arguments = ["-c", #"""
        remaining=600
        while kill -0 "$1" 2>/dev/null; do
            [ "$remaining" -gt 0 ] || exit 1
            remaining=$((remaining - 1))
            /bin/sleep 0.1
        done
        # Both receipts must belong to the PID and exchange that just ended.
        for file in "$3" "$4"; do
            [ "$(/usr/bin/plutil -extract pid raw -o - "$file" 2>/dev/null)" = "$1" ] || exit 0
        done
        ready_token=$(/usr/bin/plutil -extract token raw -o - "$3") || exit 0
        [ -n "$ready_token" ] && [ "$ready_token" = "$(/usr/bin/plutil -extract token raw -o - "$4")" ] || exit 0
        /usr/bin/open -g -a "$2" || /usr/bin/open -g -a "$2" || echo "LaunchServices reopen failed" > "${4%/*}/failure.txt"
        """#, "WinMacKey-update-reopen", String(getpid()), app.path, path, accepted.path]
        reopen.environment = ordinaryLaunchEnvironment(from: environment)
        reopen.standardOutput = FileHandle.nullDevice
        reopen.standardError = FileHandle.nullDevice
        try reopen.run()
        return true
    }

    struct Request: Codable {
        let installed: URL
        let staged: URL
        let backup: URL
        let expectedVersion: String
        let parentPID: Int32
        let token: String
    }

    struct Receipt: Codable {
        let pid: Int32
        let token: String
    }

    static func matchesStagedBundle(_ staged: URL, in directory: URL) -> Bool {
        // The directory may not have existed when the parent serialized this URL.
        staged == directory.appendingPathComponent("Candidate.app", isDirectory: staged.hasDirectoryPath)
    }

    static let helperBundleName = "Installer.app"

    static func copyHelper(from installed: URL, into directory: URL) throws -> URL {
        // Developer ID validation requires the executable's enclosing signed bundle.
        let bundle = directory.appendingPathComponent(helperBundleName, isDirectory: true)
        try FileManager.default.copyItem(at: installed, to: bundle)
        return try executableURL(in: bundle)
    }

    /// Stage both bundles before the old process terminates.
    static func prepareHandoff(installed: URL, candidate: URL, version: String) throws -> URL {
        guard !version.isEmpty else {
            throw UpdateInstallFailure.invalidRequest
        }
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("WinMacKey-install-\(UUID().uuidString)")
        try fm.createDirectory(at: directory, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        let staged = directory.appendingPathComponent("Candidate.app", isDirectory: true)
        do {
            try fm.copyItem(at: candidate, to: staged)
            let helper = try copyHelper(from: installed, into: directory)
            let request = Request(installed: installed, staged: staged,
                                  backup: installed.deletingLastPathComponent().appendingPathComponent(".WinMacKey-backup-\(UUID().uuidString).app"),
                                  expectedVersion: version, parentPID: getpid(), token: UUID().uuidString)
            let requestURL = directory.appendingPathComponent("request.json")
            try JSONEncoder().encode(request).write(to: requestURL, options: .atomic)
            let process = Process()
            process.executableURL = helper
            process.arguments = [helperArgument, requestURL.path]
            process.environment = ordinaryLaunchEnvironment()
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            let armed = directory.appendingPathComponent("armed")
            let deadline = ProcessInfo.processInfo.systemUptime + 5
            while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
                if let data = try? Data(contentsOf: armed), String(data: data, encoding: .utf8) == request.token { return directory }
                Thread.sleep(forTimeInterval: 0.05)
            }
            if process.isRunning { process.terminate() }
            throw UpdateInstallFailure.invalidRequest
        } catch {
            // No installed app has been touched; parent remains alive on handoff failure.
            try? fm.removeItem(at: directory)
            throw error
        }
    }

    /// Called before SingleInstanceGuard and AppState are constructed.
    static func runHelperIfRequested(arguments: [String] = CommandLine.arguments,
                                     installationPath: String = installationPath,
                                     signingRequirement: String = releaseRequirement,
                                     expectedIdentifier: String = "com.winmackey.app") -> Int32? {
        guard arguments.dropFirst().first == helperArgument else { return nil }
        guard arguments.count == 3 else { return 1 }
        let requestURL = URL(fileURLWithPath: arguments[2]).standardizedFileURL
        let directory = requestURL.deletingLastPathComponent()
        do {
            let request = try JSONDecoder().decode(Request.self, from: Data(contentsOf: requestURL))
            let helperBundle = directory.appendingPathComponent(helperBundleName, isDirectory: true)
            let helper = try executableURL(in: helperBundle)
            guard request.parentPID > 1, request.parentPID != getpid(),
                  request.installed.isFileURL, request.installed.path == installationPath,
                  matchesStagedBundle(request.staged, in: directory),
                  request.backup.deletingLastPathComponent() == request.installed.deletingLastPathComponent(),
                  request.backup.lastPathComponent.hasPrefix(".WinMacKey-backup-"),
                  !FileManager.default.fileExists(atPath: request.backup.path),
                  URL(fileURLWithPath: arguments[0]).standardizedFileURL == helper
            else { throw UpdateInstallFailure.invalidRequest }
            try validateBundle(request.staged, version: request.expectedVersion, signingRequirement: signingRequirement, expectedIdentifier: expectedIdentifier)
            try Data(request.token.utf8).write(to: directory.appendingPathComponent("armed"), options: .atomic)
            try waitForParentExit(request.parentPID)
            guard !hasRunningInstance(at: request.installed) else { throw UpdateInstallFailure.candidateStillRunning }
            let replacement = UpdateReplacement(installed: request.installed, staged: request.staged,
                                                backup: request.backup,
                                                validate: { try validateBundle($0, version: request.expectedVersion, signingRequirement: signingRequirement, expectedIdentifier: expectedIdentifier) },
                                                launchAndWait: { try launchAndWait($0, directory: directory, token: request.token) })
            do {
                try replacement.perform()
            } catch {
                if case UpdateInstallFailure.candidateStillRunning = error { throw error }
                if !FileManager.default.fileExists(atPath: request.backup.path) {
                    _ = try? openApplication(at: request.installed, environment: [:], newInstance: false)
                }
                throw error
            }
            // The candidate still needs to consume accepted.json before starting its engine.
            // Retain the private handoff directory instead of racing that acknowledgement.
            return 0
        } catch {
            try? Data(error.localizedDescription.utf8).write(to: directory.appendingPathComponent("failure.txt"), options: .atomic)
            return 1
        }
    }

    static func waitForParentExit(_ pid: Int32, timeout: TimeInterval = 60) throws {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while kill(pid, 0) == 0 || errno == EPERM {
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw UpdateInstallFailure.parentStillRunning }
            Thread.sleep(forTimeInterval: 0.05)
        }
        guard errno == ESRCH else { throw UpdateInstallFailure.parentStillRunning }
    }

    @discardableResult
    static func acknowledgeLaunch(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        if environment[receiptEnvironment] == nil && environment[tokenEnvironment] == nil { return true }
        guard let path = environment[receiptEnvironment], !path.isEmpty,
              let token = environment[tokenEnvironment], !token.isEmpty else { return false }
        let receipt = Receipt(pid: getpid(), token: token)
        do {
            try JSONEncoder().encode(receipt).write(to: URL(fileURLWithPath: path), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    static func receiptMatches(_ url: URL, pid: Int32, token: String) -> Bool {
        guard let data = try? Data(contentsOf: url), let receipt = try? JSONDecoder().decode(Receipt.self, from: data) else { return false }
        return receipt.pid == pid && receipt.token == token
    }

    static func waitForLaunchAcceptance(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        timeout: TimeInterval = 25
    ) async -> Bool {
        if environment[receiptEnvironment] == nil && environment[tokenEnvironment] == nil { return true }
        guard let path = environment[receiptEnvironment], !path.isEmpty,
              let token = environment[tokenEnvironment], !token.isEmpty else { return false }
        let accepted = URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("accepted.json")
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while !Task.isCancelled && ProcessInfo.processInfo.systemUptime < deadline {
            if receiptMatches(accepted, pid: getpid(), token: token) { return true }
            do { try await Task.sleep(nanoseconds: 50_000_000) } catch { return false }
        }
        return false
    }

    private final class LaunchReply: @unchecked Sendable {
        let done = DispatchSemaphore(value: 0)
        // The completion handler is the only writer. Read after done.wait().
        var result: Result<NSRunningApplication, Error>?
    }

    private static func openApplication(at app: URL, environment: [String: String], newInstance: Bool) throws -> NSRunningApplication {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false
        configuration.createsNewApplicationInstance = newInstance
        configuration.allowsRunningApplicationSubstitution = false
        configuration.environment = environment
        let reply = LaunchReply()
        NSWorkspace.shared.openApplication(at: app, configuration: configuration) { launched, error in
            if let launched { reply.result = .success(launched) }
            else { reply.result = .failure(error ?? UpdateInstallFailure.candidateNotReady) }
            reply.done.signal()
        }
        // A late callback could still start a process. Keep its installed
        // bundle and the previous backup until its identity is known.
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        while reply.done.wait(timeout: .now() + .milliseconds(10)) != .success {
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw UpdateInstallFailure.candidateStillRunning }
            if Thread.isMainThread {
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
            }
        }
        guard let result = reply.result else { throw UpdateInstallFailure.candidateStillRunning }
        let launched = try result.get()
        let pid = launched.processIdentifier
        if pid > 1, kill(pid, 0) == -1, errno == ESRCH { throw UpdateInstallFailure.candidateNotReady }
        guard pid > 1, pid != getpid(),
              launched.bundleURL?.resolvingSymlinksInPath().path == app.resolvingSymlinksInPath().path else {
            throw UpdateInstallFailure.candidateStillRunning
        }
        return launched
    }

    private static func hasRunningInstance(at app: URL) -> Bool {
        // NSWorkspace's app list can lag while this synchronous helper waits.
        // Check executing paths in the kernel before replacing a live bundle.
        guard let executable = try? executableURL(in: app),
              let realPath = realpath(executable.path, nil) else { return true }
        defer { free(realPath) }
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return true }
        var pids = [pid_t](repeating: 0, count: Int(count) + 128)
        let length = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        guard length > 0, Int(length) < pids.count else { return true }
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return pids.prefix(Int(length)).contains { pid in
            pid > 1 && pid != getpid() && proc_pidpath(pid, &path, UInt32(path.count)) > 0 && strcmp(path, realPath) == 0
        }
    }

    static func launchAndWait(_ app: URL, directory: URL, token: String, timeout: TimeInterval = 20) throws {
        guard !hasRunningInstance(at: app) else { throw UpdateInstallFailure.candidateStillRunning }
        let receipt = directory.appendingPathComponent("ready.json")
        let child: NSRunningApplication
        do {
            child = try openApplication(at: app, environment: [receiptEnvironment: receipt.path,
                                                               tokenEnvironment: token,
                                                               launchServicesEnvironment: "1"], newInstance: true)
        } catch {
            if hasRunningInstance(at: app) { throw UpdateInstallFailure.candidateStillRunning }
            throw error
        }
        let pid = child.processIdentifier
        func isAlive() -> Bool { !child.isTerminated && (kill(pid, 0) == 0 || errno == EPERM) }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while isAlive() && ProcessInfo.processInfo.systemUptime < deadline {
            if receiptMatches(receipt, pid: pid, token: token), isAlive() {
                let accepted = Receipt(pid: pid, token: token)
                do {
                    try JSONEncoder().encode(accepted).write(to: directory.appendingPathComponent("accepted.json"), options: .atomic)
                    return
                } catch { break }
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        if isAlive() { _ = child.terminate() }
        var stopDeadline = ProcessInfo.processInfo.systemUptime + 2
        while isAlive() && ProcessInfo.processInfo.systemUptime < stopDeadline { Thread.sleep(forTimeInterval: 0.05) }
        if isAlive() {
            _ = child.forceTerminate()
            stopDeadline = ProcessInfo.processInfo.systemUptime + 2
            while isAlive() && ProcessInfo.processInfo.systemUptime < stopDeadline { Thread.sleep(forTimeInterval: 0.05) }
        }
        guard !isAlive(), !hasRunningInstance(at: app) else { throw UpdateInstallFailure.candidateStillRunning }
        throw UpdateInstallFailure.candidateNotReady
    }

    static func executableURL(in app: URL) throws -> URL {
        let data = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let name = plist["CFBundleExecutable"] as? String, !name.isEmpty,
              name == URL(fileURLWithPath: name).lastPathComponent else { throw UpdateInstallFailure.invalidRequest }
        return app.appendingPathComponent("Contents/MacOS").appendingPathComponent(name)
    }

    static func validateBundle(_ app: URL, version: String, signingRequirement: String = releaseRequirement,
                               expectedIdentifier: String = "com.winmackey.app") throws {
        let data = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              plist["CFBundleIdentifier"] as? String == expectedIdentifier,
              plist["CFBundleShortVersionString"] as? String == version,
              FileManager.default.isExecutableFile(atPath: try executableURL(in: app).path)
        else { throw UpdateInstallFailure.invalidRequest }
        try verifySignature(of: app, requirement: signingRequirement)
    }

    static func verifySignature(of app: URL, requirement: String = releaseRequirement) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = ["--verify", "--deep", "--strict", "-R=" + requirement, app.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw UpdateInstallFailure.unexpectedSigner }
    }
}
