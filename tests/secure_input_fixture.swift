// Opt-in desktop QA. Launch with --arm, wait for "ready", then send SIGUSR1.
// Keep test input in the original editor. The native secure field stays empty.
import AppKit
import Carbon.HIToolbox

guard CommandLine.arguments.dropFirst() == ["--arm"] else {
    FileHandle.standardError.write(Data("Usage: secure-input-fixture --arm\n".utf8))
    exit(64)
}

@discardableResult
@MainActor func sample(_ phase: String) -> Bool {
    let secure = IsSecureEventInputEnabled()
    let editorFocused = field.currentEditor().map { window.firstResponder === $0 } ?? false
    let line = "phase=\(phase) uptime_ns=\(DispatchTime.now().uptimeNanoseconds) secure=\(secure ? 1 : 0)"
        + " active=\(app.isActive ? 1 : 0) key=\(window.isKeyWindow ? 1 : 0) editor=\(editorFocused ? 1 : 0)\n"
    FileHandle.standardOutput.write(Data(line.utf8))
    return secure
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 84),
                      styleMask: [.titled], backing: .buffered, defer: false)
window.title = "WinMacKey QA · Leave this field empty"
let field = NSSecureTextField(frame: NSRect(x: 20, y: 28, width: 320, height: 24))
window.contentView?.addSubview(field)
window.initialFirstResponder = field
window.center()

@MainActor func finish(_ status: Int32) {
    window.makeFirstResponder(nil)
    window.endEditing(for: nil)
    window.orderOut(nil)
    // Give AppKit a run-loop turn to end secure editing before measuring.
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(100)) {
        let stillSecure = sample("after")
        exit(status == 0 && stillSecure ? 2 : status)
    }
}

@MainActor func confirmSecureFocus(until deadline: DispatchTime) {
    // Establish editing after activation: a field selected while its window was
    // inactive can be first responder without owning a native field editor.
    if app.isActive, window.isKeyWindow, field.currentEditor() == nil {
        field.selectText(nil)
    }
    if app.isActive, window.isKeyWindow, let editor = field.currentEditor(),
       window.firstResponder === editor, IsSecureEventInputEnabled() {
        sample("during")
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(350)) {
            let stillSecure = sample("releasing")
            finish(app.isActive && window.isKeyWindow && stillSecure ? 0 : 2)
        }
    } else if DispatchTime.now() >= deadline {
        sample("focus-or-secure-timeout")
        finish(2)
    } else {
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(5)) {
            confirmSecureFocus(until: deadline)
        }
    }
}

var started = false
signal(SIGUSR1, SIG_IGN)
let start = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
start.setEventHandler {
    guard !started else { return }
    started = true
    guard !sample("before") else {
        sample("already-secure")
        exit(2)
    }
    // The unrelated foreground test app does not yield cooperative activation
    // to this command-line executable. Take focus only on the explicit signal.
    app.setActivationPolicy(.regular)
    app.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(field)
    confirmSecureFocus(until: .now() + .seconds(2))
}
start.resume()
DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(30)) {
    guard !started else { return }
    sample("arm-timeout")
    exit(2)
}
DispatchQueue.main.async { sample("ready") }
app.run()
