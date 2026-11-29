import AppKit
import Foundation
import Darwin

@main
struct UpdateInstallerSmoke {
    enum Injected: Error { case validation, move, launch }

    static let fixtureID = "org.winmackey.tests.update-installer"
    static let fixtureRequirement = "identifier \"\(fixtureID)\""

    static func main() async throws {
        setbuf(stdout, nil)
        let environment = ProcessInfo.processInfo.environment
        if let target = environment["WINMACKEY_FIXTURE_INSTALLATION"],
           let status = UpdateInstaller.runHelperIfRequested(installationPath: target, signingRequirement: fixtureRequirement, expectedIdentifier: fixtureID) {
            exit(status)
        }
        if CommandLine.arguments.dropFirst().first == "--fixture-parent" {
            let installed = URL(fileURLWithPath: environment["WINMACKEY_FIXTURE_INSTALLATION"]!, isDirectory: true)
            let candidate = URL(fileURLWithPath: environment["WINMACKEY_FIXTURE_CANDIDATE"]!, isDirectory: true)
            let handoff = try UpdateInstaller.prepareHandoff(installed: installed, candidate: candidate, version: "9.9.9")
            try handoff.path.write(toFile: environment["WINMACKEY_FIXTURE_RESULT"]!, atomically: true, encoding: .utf8)
            return
        }
        let legacyDirectory = Bundle.main.bundleURL.deletingLastPathComponent()
        if Bundle.main.bundleIdentifier == fixtureID,
           FileManager.default.fileExists(atPath: legacyDirectory.appendingPathComponent("legacy-case").path) {
            NSApplication.shared.setActivationPolicy(.prohibited)
            NSApplication.shared.finishLaunching()
            if UpdateInstaller.isManagedLaunch {
                let armed = try UpdateInstaller.armLegacyReopenIfNeeded()
                precondition(armed && UpdateInstaller.acknowledgeLaunch())
                let accepted = await UpdateInstaller.waitForLaunchAcceptance(timeout: 1.2)
                try String(accepted).write(to: legacyDirectory.appendingPathComponent("legacy-accepted"), atomically: true, encoding: .utf8)
            } else {
                let armed = try UpdateInstaller.armLegacyReopenIfNeeded()
                precondition(!armed && getppid() == 1 && environment[UpdateInstaller.launchServicesEnvironment] == nil)
                try String(getpid()).write(to: legacyDirectory.appendingPathComponent("ordinary.pid"), atomically: true, encoding: .utf8)
            }
            return
        }
        var fixtureMode = environment["WINMACKEY_FIXTURE_MODE"]
        if environment[UpdateInstaller.launchServicesEnvironment] == "1",
           let path = environment[UpdateInstaller.receiptEnvironment] {
            precondition(Bundle.main.bundleIdentifier == fixtureID && getppid() == 1)
            let directory = URL(fileURLWithPath: path).deletingLastPathComponent()
            fixtureMode = (try? String(contentsOf: directory.appendingPathComponent("fixture-mode"), encoding: .utf8)) ?? "ready"
            NSApplication.shared.setActivationPolicy(.prohibited)
            NSApplication.shared.finishLaunching()
            try String(getppid()).write(to: directory.appendingPathComponent("launch-parent.pid"), atomically: true, encoding: .utf8)
        }
        if let mode = fixtureMode {
            if mode == "ordinary-relaunch" || mode == "inherited-relaunch" {
                let environment = ProcessInfo.processInfo.environment
                assert(String(getpid()) != environment["WINMACKEY_FIXTURE_PARENT_PID"])
                assert(environment["WINMACKEY_FIXTURE_PRESERVED"] == "keep")
                let managed = UpdateInstaller.isManagedLaunch
                assert(UpdateInstaller.acknowledgeLaunch())
                let accepted = await UpdateInstaller.waitForLaunchAcceptance(timeout: 0.05)
                assert(managed == (mode == "inherited-relaunch"))
                assert(accepted == (mode == "ordinary-relaunch"))
                let result = "\(mode): pid=\(getpid()) managed=\(managed) accepted=\(accepted)"
                try Data(result.utf8).write(to: URL(fileURLWithPath: environment["WINMACKEY_FIXTURE_RESULT"]!))
                return
            }
            if let path = ProcessInfo.processInfo.environment[UpdateInstaller.receiptEnvironment] {
                try Data(String(getpid()).utf8).write(to: URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("child.pid"))
            }
            if mode == "ready" {
                assert(UpdateInstaller.acknowledgeLaunch())
                let accepted = await UpdateInstaller.waitForLaunchAcceptance(timeout: 2)
                assert(accepted, "Candidate must wait for helper acceptance before engine startup")
            }
            if mode == "wrongPID", let path = ProcessInfo.processInfo.environment[UpdateInstaller.receiptEnvironment] {
                let receipt = UpdateInstaller.Receipt(pid: getpid() + 100, token: ProcessInfo.processInfo.environment[UpdateInstaller.tokenEnvironment] ?? "")
                try JSONEncoder().encode(receipt).write(to: URL(fileURLWithPath: path))
            }
            if mode == "exit" { return }
            try await Task.sleep(nanoseconds: mode == "ready" ? 400_000_000 : 10_000_000_000)
            return
        }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("WinMacKey-update-tests-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // The parent builds the request before staging. The helper decodes it after the copy.
        let stagedURL = root.appendingPathComponent("Candidate.app", isDirectory: true)
        let beforeCopy = root.appendingPathComponent("Candidate.app", isDirectory: false)
        let requestURL = root.appendingPathComponent("request.json")
        try fm.createDirectory(at: stagedURL, withIntermediateDirectories: false)
        let helperDirectory = URL(fileURLWithPath: requestURL.path).standardizedFileURL.deletingLastPathComponent()
        for (url, expected) in [(beforeCopy, true), (stagedURL, true),
                                (root.appendingPathComponent("Other.app"), false),
                                (root.appendingPathComponent("other/Candidate.app"), false)] {
            let request = UpdateInstaller.Request(installed: root.appendingPathComponent("Installed.app"),
                                                  staged: url, backup: root.appendingPathComponent("Backup.app"),
                                                  expectedVersion: "9.9.9", parentPID: getpid(), token: "test")
            try JSONEncoder().encode(request).write(to: requestURL)
            let decoded = try JSONDecoder().decode(UpdateInstaller.Request.self, from: Data(contentsOf: requestURL))
            assert(UpdateInstaller.matchesStagedBundle(decoded.staged, in: helperDirectory) == expected)
        }
        print("PASS serialized candidate URLs with either directory hint and rejection of other paths")

        func fixture(_ name: String) throws -> (URL, URL, URL) {
            let dir = root.appendingPathComponent(name)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let old = dir.appendingPathComponent("WinMacKey.app")
            let staged = dir.appendingPathComponent("Candidate.app")
            let backup = dir.appendingPathComponent("backup.app")
            try Data("old".utf8).write(to: old)
            try Data("new".utf8).write(to: staged)
            return (old, staged, backup)
        }
        func content(_ url: URL) -> String { try! String(contentsOf: url, encoding: .utf8) }
        func expectFailure(_ operation: () throws -> Void) {
            do { try operation(); fatalError("Expected failure") } catch { }
        }

        do {
            let (old, staged, backup) = try fixture("success")
            var launched = false
            let transaction = UpdateReplacement(installed: old, staged: staged, backup: backup,
                validate: { assert(content($0) == "new") }, launchAndWait: {
                    assert(content($0) == "new")
                    assert(content(backup) == "old")
                    launched = true
                })
            try transaction.perform()
            assert(launched && !fm.fileExists(atPath: backup.path))
            assert(content(old) == "new")
            print("PASS replacement: backup retained through readiness, removed only after success")
        }
        do {
            let (old, staged, backup) = try fixture("validation")
            let transaction = UpdateReplacement(installed: old, staged: staged, backup: backup,
                validate: { _ in throw Injected.validation }, launchAndWait: { _ in fatalError("Must not launch") })
            expectFailure { try transaction.perform() }
            assert(content(old) == "old")
            assert(!fm.fileExists(atPath: backup.path))
            print("PASS validation failure: installed app untouched")
        }
        do {
            let (old, staged, backup) = try fixture("move")
            let transaction = UpdateReplacement(installed: old, staged: staged, backup: backup,
                validate: { _ in }, launchAndWait: { _ in fatalError("Must not launch") }, move: { from, to in
                    if from == staged { throw Injected.move }
                    try fm.moveItem(at: from, to: to)
                })
            expectFailure { try transaction.perform() }
            assert(content(old) == "old")
            assert(content(staged) == "new")
            print("PASS replacement move failure: old app restored")
        }
        do {
            let (old, staged, backup) = try fixture("launch")
            let transaction = UpdateReplacement(installed: old, staged: staged, backup: backup,
                validate: { _ in }, launchAndWait: { _ in throw Injected.launch })
            expectFailure { try transaction.perform() }
            assert(content(old) == "old")
            assert(content(staged) == "new")
            print("PASS launch failure: old app restored, candidate retained")
        }
        do {
            let (old, staged, backup) = try fixture("live-child")
            let transaction = UpdateReplacement(installed: old, staged: staged, backup: backup,
                validate: { _ in }, launchAndWait: { _ in throw UpdateInstallFailure.candidateStillRunning })
            expectFailure { try transaction.perform() }
            assert(content(old) == "new")
            assert(content(backup) == "old")
            print("PASS unkillable candidate: no unsafe rollback; backup retained")
        }
        do {
            let (old, staged, backup) = try fixture("restore-failure")
            let transaction = UpdateReplacement(installed: old, staged: staged, backup: backup,
                validate: { _ in }, launchAndWait: { _ in throw Injected.launch }, move: { from, to in
                    if from == backup { throw Injected.move }
                    try fm.moveItem(at: from, to: to)
                })
            expectFailure { try transaction.perform() }
            assert(content(backup) == "old")
            print("PASS restore failure: previous app backup retained")
        }
        expectFailure { try UpdateInstaller.waitForParentExit(getpid(), timeout: 0.05) }
        print("PASS parent still running: replacement cannot start")

        let receiptURL = root.appendingPathComponent("receipt.json")
        try JSONEncoder().encode(UpdateInstaller.Receipt(pid: 123, token: "token")).write(to: receiptURL)
        assert(UpdateInstaller.receiptMatches(receiptURL, pid: 123, token: "token"))
        assert(!UpdateInstaller.receiptMatches(receiptURL, pid: 124, token: "token"))
        assert(!UpdateInstaller.receiptMatches(receiptURL, pid: 123, token: "other"))
        print("PASS receipt requires both launched PID and request token")

        assert(UpdateInstaller.acknowledgeLaunch(environment: [:]))
        assert(!UpdateInstaller.acknowledgeLaunch(environment: [UpdateInstaller.receiptEnvironment: receiptURL.path]))
        assert(!UpdateInstaller.acknowledgeLaunch(environment: [UpdateInstaller.tokenEnvironment: "token"]))
        assert(!UpdateInstaller.acknowledgeLaunch(environment: [UpdateInstaller.receiptEnvironment: "", UpdateInstaller.tokenEnvironment: "token"]))
        let missingParent = root.appendingPathComponent("missing-parent/ready.json")
        assert(!UpdateInstaller.acknowledgeLaunch(environment: [UpdateInstaller.receiptEnvironment: missingParent.path, UpdateInstaller.tokenEnvironment: "token"]))
        assert(UpdateInstaller.acknowledgeLaunch(environment: [UpdateInstaller.receiptEnvironment: receiptURL.path, UpdateInstaller.tokenEnvironment: "valid-token"]))
        assert(UpdateInstaller.receiptMatches(receiptURL, pid: getpid(), token: "valid-token"))
        print("PASS readiness acknowledgement reports incomplete environment and failed receipt writes")

        let normalAccepted = await UpdateInstaller.waitForLaunchAcceptance(environment: [:], timeout: 0.05)
        assert(normalAccepted)
        let partialAccepted = await UpdateInstaller.waitForLaunchAcceptance(environment: [UpdateInstaller.tokenEnvironment: "token"], timeout: 0.05)
        assert(!partialAccepted)
        let acceptanceEnvironment = [UpdateInstaller.receiptEnvironment: receiptURL.path, UpdateInstaller.tokenEnvironment: "acceptance-token"]
        let acceptanceURL = root.appendingPathComponent("accepted.json")
        let missingAccepted = await UpdateInstaller.waitForLaunchAcceptance(environment: acceptanceEnvironment, timeout: 0.05)
        assert(!missingAccepted)
        try JSONEncoder().encode(UpdateInstaller.Receipt(pid: getpid() + 100, token: "acceptance-token")).write(to: acceptanceURL)
        let wrongPIDAccepted = await UpdateInstaller.waitForLaunchAcceptance(environment: acceptanceEnvironment, timeout: 0.05)
        assert(!wrongPIDAccepted)
        try JSONEncoder().encode(UpdateInstaller.Receipt(pid: getpid(), token: "wrong-token")).write(to: acceptanceURL)
        let wrongTokenAccepted = await UpdateInstaller.waitForLaunchAcceptance(environment: acceptanceEnvironment, timeout: 0.05)
        assert(!wrongTokenAccepted)
        try JSONEncoder().encode(UpdateInstaller.Receipt(pid: getpid(), token: "acceptance-token")).write(to: acceptanceURL)
        let validAccepted = await UpdateInstaller.waitForLaunchAcceptance(environment: acceptanceEnvironment, timeout: 0.05)
        assert(validAccepted)
        print("PASS two-way acceptance: missing, wrong PID/token time out; matching helper acceptance succeeds")

        for mode in ["inherited-relaunch", "ordinary-relaunch"] {
            let output = root.appendingPathComponent("\(mode).txt")
            var environment = ProcessInfo.processInfo.environment
            environment.merge(acceptanceEnvironment) { _, new in new }
            environment["WINMACKEY_FIXTURE_MODE"] = mode
            environment["WINMACKEY_FIXTURE_PARENT_PID"] = String(getpid())
            environment["WINMACKEY_FIXTURE_PRESERVED"] = "keep"
            environment["WINMACKEY_FIXTURE_RESULT"] = output.path
            let beforeReceipt = try Data(contentsOf: receiptURL)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", #"exec "$0""#, URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path]
            process.environment = mode == "ordinary-relaunch"
                ? UpdateInstaller.ordinaryLaunchEnvironment(from: environment) : environment
            try process.run()
            process.waitUntilExit()
            assert(process.terminationStatus == 0)
            if mode == "ordinary-relaunch" {
                let afterReceipt = try Data(contentsOf: receiptURL)
                assert(beforeReceipt == afterReceipt, "Ordinary relaunch must not reuse or overwrite an update receipt")
            }
            print("PASS real shell/child environment: \(content(output))")
        }

        let app = root.appendingPathComponent("Executable.app")
        let macOS = app.appendingPathComponent("Contents/MacOS")
        try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
        let executable = macOS.appendingPathComponent("fixture")
        try fm.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[0]), to: executable)
        let plist: [String: Any] = ["CFBundleExecutable": "fixture", "CFBundleIdentifier": fixtureID,
                                    "CFBundleShortVersionString": "9.9.9", "CFBundleVersion": "1",
                                    "CFBundlePackageType": "APPL", "LSUIElement": true]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        let signer = Process()
        signer.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        signer.arguments = ["--force", "--sign", "-", app.path]
        signer.standardError = FileHandle.nullDevice
        try signer.run()
        signer.waitUntilExit()
        assert(signer.terminationStatus == 0)
        let modernEnvironment = [UpdateInstaller.receiptEnvironment: "/unused/ready.json",
                                 UpdateInstaller.tokenEnvironment: "modern", UpdateInstaller.launchServicesEnvironment: "1", "keep": "yes"]
        let armedModern = try UpdateInstaller.armLegacyReopenIfNeeded(app: app, environment: modernEnvironment)
        assert(!armedModern && UpdateInstaller.ordinaryLaunchEnvironment(from: modernEnvironment) == ["keep": "yes"])
        print("PASS modern marker skips legacy reopen; an ordinary launch strips all update variables")

        for mode in ["accepted", "stale-token", "stale-pid"] {
            let dir = root.appendingPathComponent("legacy-" + mode)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let installed = dir.appendingPathComponent("Legacy.app")
            try fm.copyItem(at: app, to: installed)
            try Data().write(to: dir.appendingPathComponent("legacy-case"))
            let ready = dir.appendingPathComponent("ready.json")
            let ordinary = dir.appendingPathComponent("ordinary.pid")
            let token = UUID().uuidString
            let oldClientChild = Process()
            oldClientChild.executableURL = try UpdateInstaller.executableURL(in: installed)
            oldClientChild.environment = UpdateInstaller.ordinaryLaunchEnvironment().merging([
                UpdateInstaller.receiptEnvironment: ready.path, UpdateInstaller.tokenEnvironment: token
            ]) { _, new in new }
            try oldClientChild.run()
            let pid = oldClientChild.processIdentifier
            let readyDeadline = ProcessInfo.processInfo.systemUptime + 4
            while !fm.fileExists(atPath: ready.path) && ProcessInfo.processInfo.systemUptime < readyDeadline {
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            assert(UpdateInstaller.receiptMatches(ready, pid: pid, token: token))
            let result = UpdateInstaller.Receipt(pid: mode == "stale-pid" ? pid + 1 : pid,
                                                 token: mode == "stale-token" ? "stale" : token)
            try JSONEncoder().encode(result).write(to: dir.appendingPathComponent("accepted.json"), options: .atomic)
            oldClientChild.waitUntilExit()
            assert(oldClientChild.terminationStatus == 0)
            assert(content(dir.appendingPathComponent("legacy-accepted")) == String(mode == "accepted"))
            if mode == "accepted" {
                let deadline = ProcessInfo.processInfo.systemUptime + 5
                while !fm.fileExists(atPath: ordinary.path) && ProcessInfo.processInfo.systemUptime < deadline {
                    try await Task.sleep(nanoseconds: 20_000_000)
                }
                assert(fm.fileExists(atPath: ordinary.path) && Int32(content(ordinary)) != pid)
            } else {
                try await Task.sleep(nanoseconds: 450_000_000)
                assert(!fm.fileExists(atPath: ordinary.path))
            }
            print("PASS released direct-child helper and accepted-only ordinary LaunchServices reopen: \(mode)")
        }

        for mode in ["ready", "wrongPID", "timeout", "exit"] {
            let dir = root.appendingPathComponent("process-\(mode)")
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let launchApp = dir.appendingPathComponent("Test.app")
            try fm.copyItem(at: app, to: launchApp)
            try mode.write(to: dir.appendingPathComponent("fixture-mode"), atomically: true, encoding: .utf8)
            if mode == "ready" {
                try UpdateInstaller.launchAndWait(launchApp, directory: dir, token: "process-token", timeout: 2)
                let pid = Int32(content(dir.appendingPathComponent("child.pid")))!
                assert(UpdateInstaller.receiptMatches(dir.appendingPathComponent("accepted.json"), pid: pid, token: "process-token"))
                do {
                    try UpdateInstaller.launchAndWait(launchApp, directory: dir, token: "competing", timeout: 0.1)
                    fatalError("A live canonical fixture must not be replaced")
                } catch UpdateInstallFailure.candidateStillRunning { }
                assert(kill(pid, 0) == 0 && UpdateInstaller.receiptMatches(dir.appendingPathComponent("accepted.json"), pid: pid, token: "process-token"))
                print("PASS competing launch preserves the already running canonical PID and receipt")
            } else {
                expectFailure { try UpdateInstaller.launchAndWait(launchApp, directory: dir, token: "process-token", timeout: 0.15) }
                let pid = Int32(content(dir.appendingPathComponent("child.pid")))!
                assert(kill(pid, 0) == -1 && errno == ESRCH, "Failed child must be stopped and reaped before rollback")
            }
            assert(content(dir.appendingPathComponent("launch-parent.pid")) == "1")
            print("PASS LaunchServices launched unique temporary app with matching PID/token: \(mode)")
        }
        expectFailure { try UpdateInstaller.validateBundle(app, version: "9.9.9") }
        try UpdateInstaller.validateBundle(app, version: "9.9.9", signingRequirement: fixtureRequirement, expectedIdentifier: fixtureID)
        let installed = root.appendingPathComponent("Installed.app", isDirectory: true)
        try fm.copyItem(at: app, to: installed)
        let resultFile = root.appendingPathComponent("handoff-path")
        let parent = Process()
        parent.executableURL = try UpdateInstaller.executableURL(in: installed)
        parent.arguments = ["--fixture-parent"]
        parent.environment = environment.merging([
            "WINMACKEY_FIXTURE_INSTALLATION": installed.path,
            "WINMACKEY_FIXTURE_CANDIDATE": app.path,
            "WINMACKEY_FIXTURE_RESULT": resultFile.path,
            "WINMACKEY_FIXTURE_MODE": "ready"
        ]) { _, new in new }
        try parent.run()
        parent.waitUntilExit()
        assert(parent.terminationStatus == 0)
        let handoff = URL(fileURLWithPath: content(resultFile), isDirectory: true)
        defer { try? fm.removeItem(at: handoff) }
        let handoffRequest = try JSONDecoder().decode(UpdateInstaller.Request.self,
                                                      from: Data(contentsOf: handoff.appendingPathComponent("request.json")))
        let accepted = handoff.appendingPathComponent("accepted.json")
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        while (!fm.fileExists(atPath: accepted.path) || fm.fileExists(atPath: handoffRequest.backup.path))
                && ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        if !fm.fileExists(atPath: accepted.path) {
            print("fixture handoff result", (try? String(contentsOf: handoff.appendingPathComponent("failure.txt"), encoding: .utf8)) ?? "not ready",
                  (try? fm.contentsOfDirectory(atPath: handoff.path)) ?? [])
        }
        let receipt = try JSONDecoder().decode(UpdateInstaller.Receipt.self, from: Data(contentsOf: accepted))
        assert(receipt.token == handoffRequest.token)
        assert(content(handoff.appendingPathComponent("launch-parent.pid")) == "1")
        assert(!fm.fileExists(atPath: handoffRequest.backup.path))
        assert(!fm.fileExists(atPath: handoffRequest.staged.path))
        try UpdateInstaller.validateBundle(installed, version: "9.9.9", signingRequirement: fixtureRequirement, expectedIdentifier: fixtureID)
        print("PASS parent handoff, replacement, candidate launch, acceptance and backup cleanup in temporary install")
        expectFailure { try UpdateInstaller.validateBundle(app, version: "9.9.8", signingRequirement: fixtureRequirement, expectedIdentifier: fixtureID) }
        var alteredPlist = plist
        alteredPlist["CFBundleIdentifier"] = "other.app"
        try PropertyListSerialization.data(fromPropertyList: alteredPlist, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        expectFailure { try UpdateInstaller.validateBundle(app, version: "9.9.9", signingRequirement: fixtureRequirement, expectedIdentifier: fixtureID) }
        alteredPlist["CFBundleIdentifier"] = fixtureID
        alteredPlist["UnsealedChange"] = "tampered"
        try PropertyListSerialization.data(fromPropertyList: alteredPlist, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        expectFailure { try UpdateInstaller.validateBundle(app, version: "9.9.9", signingRequirement: fixtureRequirement, expectedIdentifier: fixtureID) }
        print("PASS staged bundle identity/version/codesign validation (signed temporary fixture)")
        // The successful short-lived fixture exits by itself; no app or HID engine is launched.
        try await Task.sleep(nanoseconds: 500_000_000)
        print("update_installer_smoke: PASS (temporary signed fixtures)")
    }
}
