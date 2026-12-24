// tts-cli: the TTS window's controls and menu items as commands (2026-12-09: the windowed apps get full command-line
// control beside their window, dev/apps.md «CLI editions»), nothing more. Run as tts-cli (a symlink to
// TTS.app/Contents/MacOS/TTS) or as TTS with a command. The text-to-speech command line itself, text in and audio
// out with no window, is the bundled script Contents/Resources/tts, linked as `tts`.
//
// Settings (speed, text size) are set in the running window, or in TTS's settings when it is not running; everything
// else acts on the running window, over the control socket (control.swift).

import AppKit

private let cliName = "tts-cli"

private var ttsID: String { ttsAppBundle.bundleIdentifier ?? "com.geragaraza.tts" }
private var ttsVersion: String { ttsAppBundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

/// Standard input handed over as a file: gone however the command ends.
nonisolated(unsafe) private var handedOver: URL?
nonisolated(unsafe) private var handedPath: UnsafeMutablePointer<CChar>?, handedDir: UnsafeMutablePointer<CChar>?

private func fail(_ s: String) -> Never {
    if let d = handedOver { try? FileManager.default.removeItem(at: d) }
    FileHandle.standardError.write(Data((s + "\n").utf8))
    exit(1)
}

private func answersForItself() -> Bool {
    typealias Lookup = @convention(c) (pid_t) -> pid_t
    let me = getpid()
    if let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") {
        let r = unsafeBitCast(f, to: Lookup.self)(me)
        if r > 0 { return r == me }
    }
    return getppid() == 1
}

private func printJSON(_ obj: Any) -> Never {
    guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
          let text = String(data: data, encoding: .utf8) else { fail("Could not encode JSON.") }
    print(text)
    exit(0)
}

private func others() -> [NSRunningApplication] {
    NSRunningApplication.runningApplications(withBundleIdentifier: ttsID).filter { $0.processIdentifier != getpid() }
}

private func running() -> Bool { controlRequest("status") { _, _ in } }

// Runs the main run loop until `done` or the time is up; true when done.
@MainActor private func waitFor(_ seconds: Double, _ done: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if done() { return true }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    }
    return done()
}

// The settings TTS keeps (its defaults domain), read and written by CFPreferences: this process may be the app's own
// binary, for which UserDefaults(suiteName:) of its own id is refused.
private func pref(_ key: String) -> Any? { CFPreferencesCopyAppValue(key as CFString, ttsID as CFString) }
private func setPref(_ key: String, _ value: Any) {
    CFPreferencesSetAppValue(key as CFString, value as CFPropertyList, ttsID as CFString)
    CFPreferencesAppSynchronize(ttsID as CFString)
}

private let sizes: [Double] = [9, 10, 11, 12, 13, 14, 15, 16, 18, 20, 22, 24, 28, 32, 36, 42, 48, 56, 64, 72]   // MainWindow.sizes
private var storedSpeed: Double { Speed.round(min(Speed.max, max(Speed.min, pref("speed") as? Double ?? Speed.standard))) }
private var storedSize: Double {
    let s = pref("textSize") as? Double ?? 0
    return sizes.contains(s) ? s : Double(NSFont.systemFontSize)
}

// Sends a command whose answer is one line; returns its text, or fails with it.
private func one(_ command: String, timeout: Double = 10) -> String {
    var state = "", text = ""
    guard controlRequest(command, timeout: timeout, { state = $0; text = $1 }) else { fail("TTS is not running; start it first: \(cliName) start") }
    guard state == "ok" else { fail(text.isEmpty ? "No answer from TTS." : text) }
    return text
}

// Opens TTS the way a double-click does (LaunchServices, not a child of this process), with a file when given.
@MainActor private func launch(_ file: String? = nil) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    p.arguments = ["-a", ttsAppBundle.bundlePath] + (file.map { [$0] } ?? [])
    do { try p.run() } catch { fail("TTS could not be opened: \(error.localizedDescription)") }
    p.waitUntilExit()
    guard controlRequest("status", wait: 15, { _, _ in }) else { fail("TTS did not start.") }
}

@MainActor func runTTSCLI(_ rawArgs: [String]) -> Bool {
    let exe = ttsAppBundle.object(forInfoDictionaryKey: "CFBundleExecutable") as? String ?? "TTS"
    let named = URL(fileURLWithPath: rawArgs[0]).lastPathComponent != exe
    let rest = Array(rawArgs.dropFirst())
    let script = ttsAppBundle.resourceURL?.appendingPathComponent("tts").path ?? "/Applications/TTS.app/Contents/Resources/tts"
    let usage = """
    Usage: \(cliName) status [--json]               version, running, settings; while running the text, voice and player
           \(cliName) start | stop                  opens TTS / quits it
           \(cliName) open FILE | open -            puts a file's text, or standard input, in the window (Open…, Paste)
           \(cliName) play | pause                  reads the text from where it is / pauses
           \(cliName) back | forward                15 seconds back / forward
           \(cliName) speed [0.6-3.5]               prints or sets the speed
           \(cliName) size [N|bigger|smaller|actual]   prints or sets the text size
           \(cliName) voices [--json]               the voices the list shows for the text's language
           \(cliName) voice [NAME]                  prints or chooses the voice («Voice 2», «Milena»)
           \(cliName) sample [NAME]                 plays a voice's sample, the chosen one by default; again stops it
           \(cliName) save FILE.mp3                 saves the speech as a new MP3 (Save MP3…)
           \(cliName) update                        checks for an update now and installs it (Check for Updates…)
           \(cliName) --version | --help
    Text to audio without the window: \(script) --help
    """
    guard let cmd = rest.first else {
        if named { print(usage); exit(0) }
        return false
    }
    let commands: Set = ["status", "start", "stop", "open", "play", "pause", "back", "forward", "speed", "size", "voices",
                         "voice", "sample", "save", "update"]
    switch cmd {
    case "--help", "-h":
        print(usage); exit(0)
    case "--version", "-V":
        print("TTS \(ttsVersion)"); exit(0)
    default:
        if commands.contains(cmd) { break }
        // Started by LaunchServices there are no arguments; a bare path from a terminal is not a command either.
        if named || cmd.hasPrefix("-") { fail(usage) }
        return false
    }
    if answersForItself() {
        fail("\(cliName) runs from a terminal or script, not launched as an app or launchd job.")
    }
    let tail = Array(rest.dropFirst())
    func noArgs() { if !tail.isEmpty { fail(usage) } }

    switch cmd {
    case "status":
        let json = tail == ["--json"]
        guard tail.isEmpty || json else { fail(usage) }
        var live: [String: Any]?
        let isRunning = controlRequest("status") { state, text in
            if state == "ok" { live = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] }
        }
        var o: [String: Any] = ["version": ttsVersion, "running": isRunning, "speed": storedSpeed, "textSize": storedSize]
        if let chosen = pref("voices") as? [String: String] { o["chosenVoices"] = chosen }
        live?.forEach { o[$0.key] = $0.value }
        if json { printJSON(o) }
        let order = ["version", "running", "speed", "textSize", "language", "voice", "characters", "file", "playing",
                     "position", "duration", "saving", "lastProblem"]
        for k in order { if let v = o[k] { print("\(k): \(text(v))") } }
        if let c = o["chosenVoices"] as? [String: String] {
            for (lang, id) in c.sorted(by: { $0.key < $1.key }) { print("chosenVoice.\(lang): \(id)") }
        }
        exit(0)

    case "start":
        noArgs()
        if !running() { launch() }
        print("running: yes"); exit(0)

    case "stop":
        noArgs()
        // Quitting is refused under the sheet of a save, and the kill after five seconds took the MP3 with it.
        _ = controlRequest("status") { state, text in
            if state == "ok", ((try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any])?["saving"] as? Bool == true { fail("An MP3 is being saved.") }
        }
        others().forEach { $0.terminate() }
        if !waitFor(5, { others().isEmpty }) { others().forEach { $0.forceTerminate() } }
        guard waitFor(5, { others().isEmpty }) else { fail("TTS did not quit.") }
        print("running: no"); exit(0)

    case "open":
        guard tail.count == 1 else { fail(usage) }
        if tail[0] == "-" {
            let data = FileHandle.standardInput.readDataToEndOfFile()
            guard let text = String(data: data, encoding: .utf8) else { fail("Standard input is not UTF-8 text.") }
            guard text.contains(where: { !$0.isWhitespace }) else { fail("There is no text on standard input.") }
            // Handed over as a private file in this user's temp folder, removed once the window has read it.
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tts-cli-\(UUID().uuidString)")
            handedOver = dir
            handedPath = strdup(dir.appendingPathComponent("text.txt").path); handedDir = strdup(dir.path)
            for sig in [SIGINT, SIGTERM, SIGHUP] {
                signal(sig) { s in   // only what a signal handler may call
                    if let p = handedPath { unlink(p) }
                    if let d = handedDir { rmdir(d) }
                    _exit(128 + s)
                }
            }
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                try Data(text.utf8).write(to: dir.appendingPathComponent("text.txt"))
            } catch { fail("Could not hand the text over: \(error.localizedDescription)") }
            if !running() { launch() }
            let r = one("paste \(dir.appendingPathComponent("text.txt").path)", timeout: 60)
            try? FileManager.default.removeItem(at: dir)
            print(r); exit(0)
        }
        let path = URL(fileURLWithPath: tail[0]).standardizedFileURL.path
        guard FileManager.default.isReadableFile(atPath: path) else { fail("No such file: \(path)") }
        if !running() { launch() }
        print(one("open \(path)", timeout: 60)); exit(0)

    case "play", "pause", "back", "forward":
        noArgs()
        print(one(cmd)); exit(0)

    case "speed":
        guard tail.count <= 1 else { fail(usage) }
        guard let a = tail.first else { print(running() ? jsonField("speed") : text(storedSpeed)); exit(0) }
        guard let v = Double(a), v >= Speed.min - 0.001, v <= Speed.max + 0.001 else { fail("Speed is \(Speed.min) to \(Speed.max).") }
        if running() { print(one("speed \(v)")); exit(0) }
        setPref("speed", Speed.round(v))
        print(text(Speed.round(v))); exit(0)

    case "size":
        guard tail.count <= 1 else { fail(usage) }
        guard let a = tail.first else { print(running() ? jsonField("textSize") : text(storedSize)); exit(0) }
        if running() { print(one("size \(a)")); exit(0) }
        let cur = storedSize
        let next: Double?
        switch a {
        case "bigger": next = sizes.first { $0 > cur } ?? cur
        case "smaller": next = sizes.last { $0 < cur } ?? cur
        case "actual": next = Double(NSFont.systemFontSize)
        default: next = Double(a).flatMap { sizes.contains($0) ? $0 : nil }
        }
        guard let next else { fail("Text size is one of \(sizes.map { String(Int($0)) }.joined(separator: ", ")), or bigger, smaller, actual.") }
        setPref("textSize", next)
        print(Int(next)); exit(0)

    case "voices":
        let json = tail == ["--json"]
        guard tail.isEmpty || json else { fail(usage) }
        let raw = one("voices")
        guard let o = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] else { fail("No answer from TTS.") }
        if json { printJSON(o) }
        print("language: \(o["language"] as? String ?? "")")
        for v in o["voices"] as? [[String: Any]] ?? [] {
            let mark = v["chosen"] as? Bool == true ? "*" : " "
            let detail = [v["name"] as? String, v["kind"] as? String, v["gender"] as? String, v["region"] as? String]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
            print("\(mark) \(v["title"] as? String ?? "")\t\(detail)")
        }
        if let d = o["downloadSiriVoices"] as? String { print("Siri voices not downloaded: \(d)") }
        exit(0)

    case "voice":
        guard !tail.isEmpty else { print(jsonField("voice")); exit(0) }
        print(one("voice \(tail.joined(separator: " "))")); exit(0)

    case "sample":
        print(one("sample \(tail.joined(separator: " "))".trimmingCharacters(in: .whitespaces))); exit(0)

    case "save":
        guard tail.count == 1 else { fail(usage) }
        let path = URL(fileURLWithPath: tail[0]).standardizedFileURL.path
        // The window's panel asks before it replaces a file; here nobody would be asked.
        if FileManager.default.fileExists(atPath: path) { fail("\(path) is there already: remove it or give another name.") }
        var state = "", last = ""
        guard controlRequest("save \(path)", timeout: 6 * 3600, { s, t in
            state = s; last = t
            if s == "progress" { print(t); fflush(stdout) }
        }) else { fail("TTS is not running; start it first: \(cliName) start") }
        guard state == "ok" else { fail(last.isEmpty ? "No answer from TTS." : last) }
        print(last); exit(0)

    case "update":
        noArgs()
        update()

    default:
        fail(usage)
    }
}

private func text(_ v: Any) -> String {
    if let n = v as? NSNumber {
        if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "yes" : "no" }
        return String(format: "%g", n.doubleValue)
    }
    return "\(v)"
}

// A field of the running window's status, printed as `status` prints it.
private func jsonField(_ key: String) -> String {
    let raw = one("status")
    guard let o = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] else { fail("No answer from TTS.") }
    guard let v = o[key] else { fail("TTS has no \(key) yet.") }
    return text(v)
}

// The running app owns its updater (the install replaces the bundle it runs from), so the check is asked of it and its
// steps are printed as they come. An installed update quits TTS and Sparkle opens the new one.
@MainActor private func update() -> Never {
    var last = "", lastText = "", installing: String?
    var answered = false
    for _ in 0..<30 {   // busy: another check runs (Sparkle's own, right after a launch); asked again for up to a minute
        last = ""
        answered = controlRequest("update", timeout: 600) { state, text in
            last = state; lastText = text
            if state == "busy" { return }
            if state == "installing" {
                let p = text.split(separator: " ", maxSplits: 1).map(String.init)
                installing = p.first
                print(p.count > 1 ? p[1] : text)
            } else if state == "error" {
                FileHandle.standardError.write(Data((text + "\n").utf8))
            } else {
                print(text)
            }
            fflush(stdout)
        }
        if last != "busy" { break }
        usleep(2_000_000)
    }
    if last == "busy" { fail(lastText) }
    guard answered else { fail("TTS is not running; start it first: \(cliName) start") }
    guard let installing else {
        if last == "current" { exit(0) }
        if last.isEmpty { fail("No answer from TTS.") }
        exit(1)
    }
    let plist = ttsAppBundle.bundleURL.appendingPathComponent("Contents/Info.plist")
    let before = ttsVersion
    let updated = waitFor(120) {
        let v = (NSDictionary(contentsOf: plist)?["CFBundleShortVersionString"] as? String) ?? before
        return v != before && running()
    }
    guard updated else { fail("The update to \(installing) did not finish in 2 minutes.") }
    print("Updated to \(installing); running.")
    exit(0)
}
