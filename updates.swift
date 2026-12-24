// Updates through Sparkle (sparkle-project.org), the usual open source updater for Mac apps.
// The windowed apps share this file; Grids and TTS carry the `<slug>-cli update` part below (since 2026-12-09).
//
// - Once a day the app reads the feed named in Info.plist (SUFeedURL): appcast.xml attached to the
//   newest GitHub release. Nothing about the Mac is sent. A newer version is shown in Sparkle's window
//   and installed only when the person clicks Install Update; nothing is downloaded before that
//   (SUAllowsAutomaticUpdates is off, so Sparkle doesn't offer to do it by itself either).
// - `tts-cli update` is the menu's Check for Updates… typed in a terminal: the command itself is the person's yes, so
//   that one check answers Sparkle's questions by itself (install) and sends each step back to the command over the
//   control socket instead of showing a window. Every other check goes to Sparkle's standard window as before: the user
//   driver below passes each call on to SPUStandardUserDriver unless the running check was asked by the command.
// - The feed and the disk image are signed with an EdDSA key (SUPublicEDKey) and refused when a signature does not
//   fit. The Developer ID is compared only when a new version carries another key (SUUpdateValidator, 2.10.1), so a stolen
//   key is enough for a false update: it is guarded as such.
// - These apps have no Dock icon. Sparkle shows a found update in front only soon after launch or after
//   the Mac sat idle; otherwise it waits behind other windows, so it is not lost there: opening the app
//   (its window, or the menu for a menu bar app) brings it to the front.
// - These apps keep nothing of the network on disk. Sparkle downloads through URLSessionConfiguration.default,
//   which keeps a disk cache in ~/Library/Caches/<bundle id> and cookies in ~/Library/HTTPStorages/<bundle id>
//   (measured on macOS 14, 2026-11-08), and it has no setting for that. So before it starts, the default
//   configuration is swapped for the ephemeral one, memory only, the same STT's own downloads use. Nothing else
//   in these apps asks for the default one. Sparkle also leaves its emptied working folders after an install;
//   they are removed at the next launch, only when no file is left in them.

import AppKit
import Sparkle

extension URLSessionConfiguration {
    @objc fileprivate class func memoryOnly() -> URLSessionConfiguration { .ephemeral }
}

/// Sparkle opens «You're up to date» and its errors from a block of the main queue, which then stands until the alert is closed:
/// nothing sent there runs, and macOS tells the app of no change of the keyboard layout (27.2, 2026-12-24). Opened from the run
/// loop the same alert holds nothing.
private final class Driver: SPUStandardUserDriver {
    private func later(_ act: @escaping @MainActor () -> Void) {
        RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { act() } }
    }
    override func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        later { super.showUpdateNotFoundWithError(error, acknowledgement: acknowledgement) }
    }
    override func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        later { super.showUpdaterError(error, acknowledgement: acknowledgement) }
    }
}

@MainActor final class Updates: NSObject, SPUStandardUserDriverDelegate, SPUUserDriver {
    static let shared = Updates()
    private var updater: SPUUpdater!
    private var standard: SPUStandardUserDriver!
    private var waiting = false        // a found update sits behind other windows
    private var offered = false        // Sparkle's window with a found update is open, in front or behind
    private var asked: ControlReply?   // the running check was asked by the command line, which reads its steps
    private var found: String?         // the version that check found
    private var off: String?           // why Sparkle did not start

    override init() {
        let c: AnyClass = URLSessionConfiguration.self
        if let a = class_getClassMethod(c, NSSelectorFromString("defaultSessionConfiguration")),
           let b = class_getClassMethod(c, #selector(URLSessionConfiguration.memoryOnly)) { method_exchangeImplementations(a, b) }
        Self.removeEmptyLeftovers()
        super.init()
        standard = Driver(hostBundle: .main, delegate: self)
        updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: nil)
        do { try updater.start() } catch { off = error.localizedDescription; FileHandle.standardError.write(Data("Updates off: \(error)\n".utf8)) }
    }

    private static func removeEmptyLeftovers() {
        let fm = FileManager.default
        guard let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first, let id = Bundle.main.bundleIdentifier else { return }
        let mine = caches.appendingPathComponent(id), sparkle = mine.appendingPathComponent("org.sparkle-project.Sparkle")
        let files = (fm.enumerator(at: sparkle, includingPropertiesForKeys: [.isRegularFileKey])?.allObjects as? [URL] ?? [])
            .contains { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
        if !files { try? fm.removeItem(at: sparkle) }
        if (try? fm.contentsOfDirectory(atPath: mine.path))?.isEmpty == true { try? fm.removeItem(at: mine) }
    }

    @objc func check() { updater.checkForUpdates() }

    // The app was opened by the person: a waiting update comes to the front.
    func appOpened() { if waiting { check() } }

    /// `update` from the command line: one check, answered here, its steps sent back as lines «<state> <text>»:
    /// progress (more follows), current, installing (the app quits and Sparkle starts the new one), busy, error.
    func checkAsked(_ r: ControlReply) {
        // Asking again in a minute could not help: this session ends with the person's answer in that window.
        if offered { check(); return r.end("error", "\(name) already offers an update; its window is in front now.") }
        if let off { return r.end("error", "Updates are off (Sparkle did not start: \(off))") }
        guard asked == nil, updater.sessionInProgress == false, updater.canCheckForUpdates else {
            // «busy»: the command asks again a few times (right after a launch Sparkle's own first check runs).
            return r.end("busy", "An update is already being checked or installed; try again in a minute.")
        }
        asked = r
        found = nil
        updater.checkForUpdates()
    }

    private func reply(_ state: String, _ text: String) {
        guard let r = asked else { return }
        if state == "progress" { r.send(state, text) } else { r.end(state, text); asked = nil }
    }

    private var name: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "The app" }

    // MARK: SPUStandardUserDriverDelegate

    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool { true }

    nonisolated func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        let behind = !state.userInitiated
        MainActor.assumeIsolated { waiting = behind; offered = true }
    }

    nonisolated func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        MainActor.assumeIsolated { waiting = false }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated { waiting = false; offered = false }
    }

    // MARK: SPUUserDriver: Sparkle's own window, or the command's answers while `asked`

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        standard.show(request, reply: reply)
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        if asked != nil { reply("progress", "Checking for updates…") } else { standard.showUserInitiatedUpdateCheck(cancellation: cancellation) }
    }

    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply choice: @escaping (SPUUserUpdateChoice) -> Void) {
        guard asked != nil else { return standard.showUpdateFound(with: appcastItem, state: state, reply: choice) }
        let v = appcastItem.displayVersionString
        if appcastItem.isInformationOnlyUpdate {
            reply("error", "\(name) \(v) is only described, not downloadable.")
            return choice(.dismiss)
        }
        found = v
        reply("progress", "Found \(name) \(v); downloading…")
        choice(.install)
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {
        if asked == nil { standard.showUpdateReleaseNotes(with: downloadData) }
    }

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {
        if asked == nil { standard.showUpdateReleaseNotesFailedToDownloadWithError(error) }
    }

    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        guard asked != nil else { return standard.showUpdateNotFoundWithError(error, acknowledgement: acknowledgement) }
        let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        reply("current", "\(name) \(current) is the newest version.")
        acknowledgement()
    }

    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        guard asked != nil else { return standard.showUpdaterError(error, acknowledgement: acknowledgement) }
        reply("error", "Update failed: \(error.localizedDescription)")
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        if asked == nil { standard.showDownloadInitiated(cancellation: cancellation) }
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        if asked == nil { standard.showDownloadDidReceiveExpectedContentLength(expectedContentLength) }
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        if asked == nil { standard.showDownloadDidReceiveData(ofLength: length) }
    }

    func showDownloadDidStartExtractingUpdate() {
        if asked == nil { standard.showDownloadDidStartExtractingUpdate() }
    }

    func showExtractionReceivedProgress(_ progress: Double) {
        if asked == nil { standard.showExtractionReceivedProgress(progress) }
    }

    func showReady(toInstallAndRelaunch choice: @escaping (SPUUserUpdateChoice) -> Void) {
        guard asked != nil else { return standard.showReady(toInstallAndRelaunch: choice) }
        reply("installing", "\(found ?? "new") Installing \(name) \(found ?? "update"); it opens again by itself.")
        choice(.install)
    }

    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {
        standard.showInstallingUpdate(withApplicationTerminated: applicationTerminated, retryTerminatingApplication: retryTerminatingApplication)
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        standard.showUpdateInstalledAndRelaunched(relaunched, acknowledgement: acknowledgement)
    }

    func showUpdateInFocus() { standard.showUpdateInFocus() }

    func dismissUpdateInstallation() {
        // A session that ends without an answer yet (cancelled, or ended by Sparkle) still ends the command's wait.
        reply("error", "The update check ended.")
        standard.dismissUpdateInstallation()
    }
}
