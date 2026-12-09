// The control socket between tts-cli and the running TTS (the same as Grids'): a 0600 Unix socket in the user's temp
// folder that answers only a peer carrying the app's own signature (LOCAL_PEERTOKEN checked against the designated
// requirement). The CLI sends one command line; the app answers with lines «<state> <text>» (ok, error; for `update`
// also progress, current, installing, busy; for `save` progress) and closes the connection after the last one.

import AppKit
import Security

let ttsAppBundle: Bundle = {
    // executableURL, not argv[0] or Bundle.main: run through a symlink (a Homebrew or ~/.local/bin link to this binary)
    // Bundle.main is not the app, and the version read 0 (measured 2026-11-24, as the other apps on 11-23).
    let real = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath()
    return Bundle(url: real.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()) ?? .main
}()

var ttsSocketPath: String {
    var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
    let dir = confstr(_CS_DARWIN_USER_TEMP_DIR, &buf, buf.count) > 0 ? String(cString: buf) : NSTemporaryDirectory()
    let base = dir.hasSuffix("/") ? dir : dir + "/"
    return base + (ttsAppBundle.bundleIdentifier ?? "com.geragaraza.tts") + ".sock"
}

private func unixAddress(_ path: String) -> sockaddr_un {
    var a = sockaddr_un()
    a.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8.prefix(MemoryLayout.size(ofValue: a.sun_path) - 1))
    withUnsafeMutableBytes(of: &a.sun_path) { dst in for (i, b) in bytes.enumerated() { dst[i] = b } }
    return a
}

private func readSocket(_ fd: Int32, limit: Int, seconds: Double, toNewline: Bool) -> Data {
    let end = DispatchTime.now().uptimeNanoseconds + UInt64(max(0, seconds) * 1e9)
    var data = Data(), buf = [UInt8](repeating: 0, count: 4096)
    while data.count < limit, !(toNewline && data.last == 10) {
        let now = DispatchTime.now().uptimeNanoseconds
        guard now < end else { break }
        let left = end - now
        var t = timeval(tv_sec: Int(left / 1_000_000_000), tv_usec: Int32(max(1, (left % 1_000_000_000) / 1000)))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
        let n = read(fd, &buf, min(buf.count, limit - data.count))
        if n <= 0 { break }
        data.append(contentsOf: buf[0..<n])
    }
    return data
}

/// Sends one command to the running app and calls `line` with each answer (state, text) as it comes; false when no app
/// answers (not running, or not listening yet after `wait` seconds).
func controlRequest(_ command: String, wait: Double = 0, timeout: Double = 5, _ line: (String, String) -> Void) -> Bool {
    let start = DispatchTime.now().uptimeNanoseconds
    var fd: Int32 = -1
    while true {
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        var a = unixAddress(ttsSocketPath)
        let ok = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } } == 0
        if ok { break }
        close(fd)
        guard Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9 < wait else { return false }
        usleep(100_000)   // an app just started opens its socket a moment later
    }
    defer { close(fd) }
    var noSigPipe: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
    _ = (command + "\n").withCString { write(fd, $0, strlen($0)) }
    var pending = Data()
    let end = DispatchTime.now().uptimeNanoseconds + UInt64(timeout * 1e9)
    while true {
        let chunk = readSocket(fd, limit: 65536, seconds: Double(end - min(end, DispatchTime.now().uptimeNanoseconds)) / 1e9, toNewline: true)
        if chunk.isEmpty { break }
        pending.append(chunk)
        while let nl = pending.firstIndex(of: 10) {
            let text = String(decoding: pending[pending.startIndex..<nl], as: UTF8.self)
            pending = Data(pending[(nl + 1)...])
            let parts = text.split(separator: " ", maxSplits: 1).map(String.init)
            line(parts.first ?? "", parts.count > 1 ? parts[1] : "")
        }
    }
    return true
}

/// One client of the control socket, answered with lines «<state> <text>»; `end` sends the last and closes.
@MainActor final class ControlReply {
    private var fd: Int32
    init(_ fd: Int32) { self.fd = fd }
    var isOpen: Bool { fd >= 0 }
    func send(_ state: String, _ text: String = "") {
        guard fd >= 0 else { return }
        let line = (text.isEmpty ? state : state + " " + text).replacingOccurrences(of: "\n", with: " ") + "\n"
        _ = line.withCString { write(fd, $0, strlen($0)) }
    }
    func end(_ state: String, _ text: String = "") { send(state, text); if fd >= 0 { close(fd); fd = -1 } }
    deinit { if fd >= 0 { close(fd) } }
}

@MainActor final class Control {
    static let shared = Control()
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    private var requirement: SecRequirement?
    private var inode: ino_t = 0
    var handle: (String, ControlReply) -> Void = { _, r in r.end("error", "Unknown command.") }

    func start() {
        var me: SecCode?, staticMe: SecStaticCode?, req: SecRequirement?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
              SecCodeCopyStaticCode(me, [], &staticMe) == errSecSuccess, let staticMe,
              SecCodeCopyDesignatedRequirement(staticMe, [], &req) == errSecSuccess else { return }
        requirement = req
        let path = ttsSocketPath
        unlink(path)
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var a = unixAddress(path)
        let bound = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } } == 0
        var st = stat()
        guard bound, chmod(path, 0o600) == 0, listen(fd, 4) == 0, lstat(path, &st) == 0 else {
            close(fd); fd = -1; unlink(path); return
        }
        inode = st.st_ino
        let s = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        s.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.accept() } }
        s.resume()
        source = s
    }

    func stop() {
        source?.cancel(); source = nil
        var st = stat()
        if fd >= 0 {
            close(fd); fd = -1
            if lstat(ttsSocketPath, &st) == 0, st.st_ino == inode { unlink(ttsSocketPath) }
        }
    }

    private func accept() {
        let c = Darwin.accept(fd, nil, nil)
        guard c >= 0 else { return }
        var noSigPipe: Int32 = 1
        setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        let r = ControlReply(c)
        guard trusted(c) else { return r.end("error", "Refused: not tts-cli.") }
        let line = String(decoding: readSocket(c, limit: 4096, seconds: 1, toNewline: true), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        handle(line, r)
    }

    private func trusted(_ c: Int32) -> Bool {
        var token = audit_token_t(), size = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(c, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0, let requirement else { return false }
        let data = withUnsafeBytes(of: &token) { Data($0) }
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: data] as CFDictionary, [], &code) == errSecSuccess, let code else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }
}
