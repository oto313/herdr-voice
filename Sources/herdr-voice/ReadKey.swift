import AppKit

/// `herdr-voice read-key`: nothing but two global hotkeys. ⌥⌘R reads the chat in view aloud as one short sentence
/// (claude-read-aloud --read); pressing it while that speaks stops it. ⌥⇧⌘R turns auto-read on or off for the chat in
/// view (it then speaks each time that chat finishes, while it's in view). No microphone, models or orb, so it
/// can stay running all the time (see bin/install-read-key).
func runReadKey() -> Never {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    let script = readAloudScript()
    guard FileManager.default.isExecutableFile(atPath: script) else {
        print("✖ \(script) not found or not executable")
        exit(1)
    }
    func launch(_ argument: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: script)
        p.arguments = [argument]
        try? p.run()
    }
    guard Hotkey.registerRead({ launch("--read") }) else {
        print("✖ could not register \(Hotkey.readLabel); another app may be using it")
        exit(1)
    }
    if !Hotkey.registerAutoToggle({ launch("--toggle-auto") }) {
        print("⚠ could not register \(Hotkey.autoLabel); auto-read can't be switched by key")
    }
    print("🔊 \(Hotkey.readLabel) reads the chat in view aloud (again to stop); \(Hotkey.autoLabel) turns auto-read on or off for it")
    app.run()
    exit(0)
}

/// The script beside this checkout's binary (repo/bin), or one on PATH in ~/.local/bin.
private func readAloudScript() -> String {
    if let path = ProcessInfo.processInfo.environment["HERDR_VOICE_READ_SCRIPT"] { return path }
    var dir = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
    for _ in 0..<6 {
        let candidate = dir.appendingPathComponent("bin/claude-read-aloud").path
        if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        dir = dir.deletingLastPathComponent()
    }
    return NSHomeDirectory() + "/.local/bin/claude-read-aloud"
}
