// The window. Top: the voice (a list to choose and to listen, voices.swift), then the speed. Middle: the text. Bottom: the player, or the model
// download while there is no model yet.
//
// Keys: Space plays and pauses, ← and → jump 15 seconds, whenever the text has no cursor. With the cursor in the text
// they type as usual; a click anywhere outside the text, or Esc, takes the cursor out, and then ↑ ↓ ⇞ ⇟ ↖ ↘ scroll the text.
// ⌘↩ (Edit › Play from Here) reads from the sentence with the cursor; the same item in the text's context menu, from the
// sentence clicked. The Controls menu plays and jumps by ⌥⌘P, ⌥⌘← and ⌥⌘→, and sets the speed by ⌥⌘↑ and ⌥⌘↓, wherever
// the cursor is.

import AppKit
import UniformTypeIdentifiers

final class RootView: NSView, NSMenuItemValidation {
    weak var owner: MainWindow?
    override var acceptsFirstResponder: Bool { true }
    override func mouseDown(with e: NSEvent) { window?.makeFirstResponder(self) }
    override func keyDown(with e: NSEvent) {
        switch e.keyCode {
        case 49: owner?.togglePlay()
        case 123: owner?.skip(-15)
        case 124: owner?.skip(15)
        // Scrolled, not sent on as keys: those would move the cursor, which stands at the top of an opened file.
        case 125: owner?.scrollText { $0.scrollLineDown(nil) }
        case 126: owner?.scrollText { $0.scrollLineUp(nil) }
        case 121: owner?.scrollText { $0.scrollPageDown(nil) }
        case 116: owner?.scrollText { $0.scrollPageUp(nil) }
        case 115: owner?.scrollText { $0.scrollToBeginningOfDocument(nil) }
        case 119: owner?.scrollText { $0.scrollToEndOfDocument(nil) }
        default: super.keyDown(with: e)
        }
    }
    // Typing or pasting with the cursor out of the text goes back into the text.
    @objc func paste(_ s: Any?) { owner?.focusText(); owner?.textView.paste(s) }
    override func selectAll(_ s: Any?) { owner?.focusText(); owner?.textView.selectAll(s) }
    // What was selected before Play was clicked is still seen selected.
    @objc func copy(_ s: Any?) { owner?.textView.copy(s) }
    func validateMenuItem(_ i: NSMenuItem) -> Bool { i.action != #selector(copy(_:)) || (owner?.textView.selectedRange().length ?? 0) > 0 }
    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { owner?.dragOperation(s) ?? [] }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool { owner?.drop(s) ?? false }
}

/// Tells of the person's own scrolling: a mouse wheel starts no «live scroll».
final class TextScroll: NSScrollView {
    var onScroll: (() -> Void)?
    override func scrollWheel(with e: NSEvent) { if e.scrollingDeltaY != 0 { onScroll?() }; super.scrollWheel(with: e) }
}

final class TextView: WritingTextView {
    weak var owner: MainWindow?
    var placeholder = ""

    override func cancelOperation(_ s: Any?) { window?.makeFirstResponder(owner?.root) }

    /// Play from Here, then the system's menu, whole (textmenu.swift). No Speech: this app is what speaks here.
    override func menu(for event: NSEvent) -> NSMenu? {
        var own: [NSMenuItem] = []
        if !string.isEmpty, let owner { own = [owner.playItem(at: characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))), .separator()] }
        return TextMenu.menu(for: self, event, own: own, canPaste: NSPasteboard.general.string(forType: .string) != nil) {
            let m = super.menu(for: $0)
            for i in m?.items ?? [] where i.submenu?.items.contains(where: { $0.action == #selector(NSTextView.startSpeaking(_:)) }) == true { m?.removeItem(i) }
            return m
        }
    }

    /// AppKit lays the whole selection out at every change of it to place the Writing Tools button.
    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        if #available(macOS 15.0, *) {
            let want: NSWritingToolsBehavior = TextMenu.big(ranges) ? .none : .limited
            if writingToolsBehavior != want { writingToolsBehavior = want }
        }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
    }

    override func draw(_ r: NSRect) {
        super.draw(r)
        if string.isEmpty {
            let p = NSMutableParagraphStyle(); p.alignment = .center
            let a: [NSAttributedString.Key: Any] = [.font: font ?? .systemFont(ofSize: 13), .foregroundColor: NSColor.placeholderTextColor,
                                                    .paragraphStyle: p]
            let h = (font?.boundingRectForFont.height ?? 16)
            let rect = NSRect(x: 0, y: (enclosingScrollView?.contentView.bounds.height ?? bounds.height) / 2 - h, width: bounds.width, height: h * 2)
            placeholder.draw(in: rect, withAttributes: a)
        }
    }

    // Pasted Markdown loses its syntax at once. Any other text goes in as a plain string, typed in one go, not by
    // AppKit's paste: that paste turns the bidi embedding and override characters of a plain string (U+202A-U+202E) into
    // nested writing-direction attributes, and on macOS 26 and 27 a run nested deep after a shallower one makes
    // CoreFoundation's bidi pass trap («Size of noLongerSeeControlChars has exceeded allowed control character limit»).
    // Bidi control characters (U+202A-U+202E, U+2066-U+2069) are stripped too: invisible to speech synthesis, and
    // hostile runs trigger layout pathologies in TextKit 1.
    override func paste(_ s: Any?) {
        if owner?.fresh == true { selectAll(nil) }   // over the kept text, not before it; ⌘Z gives it back
        // A file copied in Finder: its text, not its name. Into an empty window as if opened, else where the cursor is.
        if let u = (NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first(where: MainWindow.readable) {
            if selectedRange().length == (string as NSString).length { owner?.open(u) } else if let t = owner?.read(u) { insertText(t, replacementRange: selectedRange()) }
            return
        }
        guard let raw = NSPasteboard.general.string(forType: .string) else { pasteAsPlainText(s); return }
        insertText(Self.plain(raw), replacementRange: selectedRange())
    }

    static func plain(_ raw: String) -> String {
        let t = TextImport.stripBidiControls(raw)
        return t.utf16.count <= 200_000 && TextImport.looksLikeMarkdown(t) ? TextImport.tidy(TextImport.markdown(t)) : t
    }

    // The same for text dropped or brought by a service: AppKit reads every pasteboard into the text here.
    override func readSelection(from pb: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard [.string, .rtf, .rtfd, .html].contains(type), let t = pb.string(forType: .string) else {
            return super.readSelection(from: pb, type: type)
        }
        insertText(TextImport.stripBidiControls(t), replacementRange: rangeForUserTextChange)
        return true
    }

    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation {
        owner?.hasFiles(s) == true ? owner?.dragOperation(s) ?? [] : super.draggingEntered(s)
    }
    override func draggingUpdated(_ s: NSDraggingInfo) -> NSDragOperation {
        owner?.hasFiles(s) == true ? owner?.dragOperation(s) ?? [] : super.draggingUpdated(s)
    }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        if owner?.hasFiles(s) == true { return owner?.drop(s) ?? false }   // AppKit's own way would type the path
        return super.performDragOperation(s)
    }
}

final class MainWindow: NSWindow, NSWindowDelegate, NSTextViewDelegate, NSPopoverDelegate {
    let root = RootView()
    // TextKit 1 on purpose: the highlight of the sentence being read is a temporary attribute (it never touches the
    // text, its undo or what is copied), and following it needs the sentence's exact place, which TextKit 1 lays out
    // for the whole text while TextKit 2 only estimates it outside the visible part.
    let textView = TextView(usingTextLayoutManager: false)
    let scroll = TextScroll()

    private let voicePopup = VoiceButton(frame: .zero, pullsDown: false)
    private let voicePopover = NSPopover()
    private let voiceList = VoiceList()
    private let speedSlider = NSSlider(value: Speed.standard, minValue: Speed.min, maxValue: Speed.max, target: nil, action: nil)
    private let speedValue = NSTextField(labelWithString: "")
    private let speedLabel = NSTextField(labelWithString: L("Speed"))
    private let topBar = NSView()

    private let bar = NSView()
    private let backButton = NSButton()
    private let playButton = NSButton()
    private let forwardButton = NSButton()
    private let timeLabel = NSTextField(labelWithString: "")
    private let saveButton = NSButton(title: L("Save MP3…"), target: nil, action: nil)

    // The text step of the text as it is now (made while typing stops, so Play starts at once), the voices chosen per
    // language, and the speech being heard.
    private var plan: Plan?
    private var textVersion: UInt64 = 1
    private var storageObserver: Any?
    private var scrollObserver: Any?
    private var planning = false
    private var planError: String?
    private var playWhenPlanned = false
    private var chosen: [String: String] = [:]      // language -> voice id, the person's choices
    private var gender = 2                          // 1 male, 2 female: for languages without a choice
    private var voiceMap: [String: String] = [:]    // language -> voice id, for this text
    private var speechSpeed = Speed.standard
    private let player = Player()
    private let samplePlayer = Player()
    private let nowPlaying = NowPlaying()           // ⏯, headphones, Control Center (nowplaying.swift)
    private var samples: [String: Speech] = [:]     // voice + speed -> its sample, spoken once a session
    private var listening: String?                  // the voice whose sample plays
    private var playFrom: Int?                      // Play from Here: the place in the text, until the speech starts
    private var resumePart = 0                      // the sentence Play goes on from
    private var resumeAt: Int?                      // ...and after an edit: where the sentence heard last begins in the text
    private var resumeTaken: UInt64 = 0             // the text version it was taken from the speech at
    private var saving: Saving?
    private var fileName: String?
    private var planTimer: Timer?
    private var speedTimer: Timer?
    private var cliSave: ((String?) -> Void)?       // `tts-cli save` waits for the MP3 it asked for
    private var lastProblem: String?                // the last alert, for `tts-cli status`

    // MARK: size

    /// Default size, the way TextEdit sizes a new window: so many characters wide and so many lines high in the text's
    /// own font (TextEdit's defaults are 75 and 30). The text column never gets wider than 80 characters: a wider window
    /// (or full screen) widens the margins instead, so lines stay readable.
    static let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    static func charWidth(_ font: NSFont = font) -> CGFloat {
        let sample = "the quick brown fox jumps over the lazy dog съешь же ещё этих мягких французских булок"
        return (sample as NSString).size(withAttributes: [.font: font]).width / CGFloat(sample.count)
    }

    /// Text sizes for ⌘+ and ⌘−, as TextEdit's Bigger and Smaller do it for plain text, but in steps the eye sees:
    /// one point at a time near the standard 13, wider steps further up (TextEdit adds one point, which from 24 on
    /// takes a dozen presses to notice). Kept between launches, like the voice and the speed.
    static let sizes: [CGFloat] = [9, 10, 11, 12, 13, 14, 15, 16, 18, 20, 22, 24, 28, 32, 36, 42, 48, 56, 64, 72]
    static let inset: CGFloat = 20
    static let barHeight: CGFloat = 52

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 560, height: 610),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable],
                   backing: .buffered, defer: false)
        title = "TTS"
        isReleasedWhenClosed = false
        isRestorable = false
        delegate = self
        collectionBehavior = [.fullScreenPrimary]
        tabbingMode = .disallowed
        build()
        applyMinimum()
        // The person's size and place, kept by AppKit with the system's tiling state (so a tiled half comes back as a
        // tile and leaving it restores the size from before); first launch gets the default size centred.
        if !setFrameUsingName("TTS Window") {
            setFrame(Self.firstFrame(on: screen ?? NSScreen.main, defaultSize: defaultFrameSize(), minimum: minSize), display: false)
        }
        fitOnScreen()
        setFrameAutosaveName("TTS Window")
        restoreSettings()
        Engine.shared.onVoices = { [weak self] in self?.voicesChanged() }
        Engine.shared.loadVoices()
        refreshControls()
        makeFirstResponder(textView)
    }

    /// A frame that lies within the screen is left alone: macOS's tiled halves reach a few points past visibleFrame
    /// (into the Dock margin), and AppKit's default clamping trims them on order-in before the window manager puts them back.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        if let s = screen ?? self.screen, s.frame.contains(frameRect) { return frameRect }
        return super.constrainFrameRect(frameRect, to: screen)
    }

    private func defaultFrameSize() -> NSSize {
        let lineHeight = NSLayoutManager().defaultLineHeight(for: Self.font)
        let scroller = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .overlay)
        let content = NSSize(width: (75 * Self.charWidth() + 2 * Self.inset + scroller).rounded(),
                             height: (30 * lineHeight + 2 * 12 + 2 * Self.barHeight + 2).rounded())
        return frameRect(forContentRect: NSRect(origin: .zero, size: content)).size
    }

    /// The smallest window that holds every control of the top and bottom bars whole without overlapping or clipping,
    /// plus five lines of text in the middle.
    private func measuredMinimum() -> NSSize {
        let m: CGFloat = 20
        let samplePopup = NSPopUpButton(frame: .zero, pullsDown: false)
        samplePopup.addItem(withTitle: String(format: L("Voice %d"), 10))
        let voiceWidth = max(voicePopup.fittingSize.width, samplePopup.fittingSize.width)
        let speedValueWidth = ("0,0×" as NSString).size(withAttributes: [.font: speedValue.font ?? Self.font]).width.rounded(.up) + 2
        let topWidth = m + voiceWidth + 20 + speedLabel.fittingSize.width + 8 + 140 + 8 + speedValueWidth + m

        let timeFont = timeLabel.font ?? .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize + 1, weight: .regular)
        let timeWidth = ("0:00:00 / 0:00:00" as NSString).size(withAttributes: [.font: timeFont]).width.rounded(.up)
        let saveWidth = saveButton.fittingSize.width.rounded(.up)
        let halfCenter: CGFloat = 18 + 14 + 30
        let bottomWidth = 2 * (halfCenter + 8 + max(timeWidth, saveWidth) + m)

        let placeholderWidth = (textView.placeholder as NSString).size(withAttributes: [.font: Self.font]).width.rounded(.up) + 2 * Self.inset
        let contentWidth = max(topWidth, bottomWidth, placeholderWidth).rounded(.up)

        let lineHeight = NSLayoutManager().defaultLineHeight(for: Self.font)
        let contentHeight = (2 * Self.barHeight + 2 + 5 * lineHeight + 2 * 12).rounded(.up)
        return frameRect(forContentRect: NSRect(x: 0, y: 0, width: contentWidth, height: contentHeight)).size
    }

    /// Applies the content-derived minimum, clamped to the current screen's visible area so the window always fits on
    /// smaller displays.
    func applyMinimum() {
        let need = measuredMinimum()
        let v = (screen ?? NSScreen.main)?.visibleFrame.size ?? need
        let w = max(200, min(need.width, v.width.rounded(.down)))
        let h = max(160, min(need.height, v.height.rounded(.down)))
        minSize = NSSize(width: w, height: h)
        if frame.width < minSize.width - 0.5 || frame.height < minSize.height - 0.5 { fitOnScreen() }
    }

    /// Brings an autosaved frame from a larger or rearranged display back into the visible area without disturbing
    /// frames that already lie on screen (including macOS tiles).
    func fitOnScreen() {
        guard let screen = screen ?? NSScreen.main else { return }
        if screen.frame.contains(frame) && frame.width >= minSize.width - 0.5 && frame.height >= minSize.height - 0.5 { return }
        let v = screen.visibleFrame
        var f = frame
        f.size.width = min(max(f.width, minSize.width), max(v.width, minSize.width))
        f.size.height = min(max(f.height, minSize.height), max(v.height, minSize.height))
        f.origin.x = min(max(f.minX, v.minX), max(v.maxX - f.width, v.minX))
        f.origin.y = min(max(f.minY, v.minY), max(v.maxY - f.height, v.minY))
        if f != frame { setFrame(f, display: isVisible) }
    }

    /// First-launch frame: default size clamped to the screen's visible area with an 8 pt margin (never below minimum),
    /// centred horizontally and placed a third of the way down as NSWindow.center() does.
    static func firstFrame(on screen: NSScreen?, defaultSize: NSSize, minimum: NSSize) -> NSRect {
        let v = screen?.visibleFrame ?? NSRect(origin: .zero, size: defaultSize)
        let margin: CGFloat = 8
        let w = max(minimum.width, min(defaultSize.width, v.width - 2 * margin))
        let h = max(minimum.height, min(defaultSize.height, v.height - 2 * margin))
        let x = (v.midX - w / 2).rounded()
        let y = (v.minY + (v.height - h) * 2 / 3).rounded()
        return NSRect(x: x, y: y, width: w, height: h)
    }

    // MARK: building

    private func build() {
        root.owner = self
        root.registerForDraggedTypes([.fileURL])
        contentView = root

        textView.owner = self
        textView.placeholder = L("Paste text or drop a file")
        textView.delegate = self
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.font = Self.font
        textView.textColor = .textColor
        textView.defaultParagraphStyle = Direction.ltr
        textView.typingAttributes[.paragraphStyle] = Direction.ltr
        textView.layoutManager?.allowsNonContiguousLayout = true
        textView.textContainerInset = NSSize(width: Self.inset, height: 12)
        storageObserver = NotificationCenter.default.addObserver(
            forName: NSTextStorage.willProcessEditingNotification, object: nil, queue: nil) { [weak self] note in
            guard let s = note.object as? NSTextStorage, NSMaxRange(s.editedRange) <= s.length else { return }
            MainActor.assumeIsolated {
                if s.editedRange.length > 0, s.editedMask.contains(.editedAttributes) || s.editedMask.contains(.editedCharacters) {
                    s.removeAttribute(.writingDirection, range: s.editedRange)
                }
                guard let self, s === self.textView.textStorage, s.editedMask.contains(.editedCharacters) else { return }
                self.keepPlace(edited: s.editedRange, delta: s.changeInLength)
                Direction.fix(s, around: s.editedRange)
            }
        }
        textView.isVerticallyResizable = true
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.takeSwitches()
        if #available(macOS 15.0, *) { textView.writingToolsBehavior = .limited; textView.allowedWritingToolsResultOptions = .plainText }
        textView.registerForDraggedTypes([.fileURL])
        scroll.documentView = textView
        scroll.onScroll = { [weak self] in self?.away = true }
        scrollObserver = NotificationCenter.default.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: scroll, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.away = true }
        }
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.backgroundColor = .textBackgroundColor
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(scroll)

        // Top bar, plain AppKit controls in the family's grammar (STT, #HEX, OCR: 13 pt labels, regular controls,
        // 20 pt margins), not an NSToolbar: on macOS 26+ a toolbar wraps every item in a Liquid Glass capsule, and the
        // speed slider looked like a foreign object in one (the author's remark, 2026-11-09).
        voicePopup.onPress = { [weak self] in self?.showVoices() }
        voicePopup.refusesFirstResponder = true
        voicePopup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        voicePopover.behavior = .transient
        voicePopover.contentViewController = voiceList
        voicePopover.delegate = self
        voiceList.onChoose = { [weak self] in self?.choose($0) }
        voiceList.onListen = { [weak self] in self?.listen($0) }
        voiceList.onDownload = { [weak self] in self?.openVoiceSettings() }

        speedSlider.target = self; speedSlider.action = #selector(speedChanged)
        speedSlider.isContinuous = true
        speedSlider.refusesFirstResponder = true
        speedSlider.setAccessibilityLabel(L("Speed"))
        voicePopup.setAccessibilityLabel(L("Voice"))
        speedValue.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        speedValue.alignment = .right
        speedLabel.font = .systemFont(ofSize: NSFont.systemFontSize)
        topBar.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(topBar)
        let topLine = NSBox(); topLine.boxType = .separator; topLine.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(topLine)
        for v in [voicePopup, speedLabel, speedSlider, speedValue] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            topBar.addSubview(v)
        }
        let valueWidth = ("0,0×" as NSString).size(withAttributes: [.font: speedValue.font!]).width.rounded(.up) + 2
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: root.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            topBar.heightAnchor.constraint(equalToConstant: Self.barHeight),
            topLine.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            topLine.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topLine.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            voicePopup.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 20),
            voicePopup.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            speedValue.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -20),
            speedValue.firstBaselineAnchor.constraint(equalTo: speedLabel.firstBaselineAnchor),
            speedValue.widthAnchor.constraint(equalToConstant: valueWidth),
            speedSlider.trailingAnchor.constraint(equalTo: speedValue.leadingAnchor, constant: -8),
            speedSlider.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            speedSlider.widthAnchor.constraint(equalToConstant: 140),
            speedLabel.trailingAnchor.constraint(equalTo: speedSlider.leadingAnchor, constant: -8),
            speedLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            speedLabel.leadingAnchor.constraint(greaterThanOrEqualTo: voicePopup.trailingAnchor, constant: 20),
        ])

        // bottom bar
        bar.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(bar)
        let line = NSBox(); line.boxType = .separator; line.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(line)

        for (b, name, tip, act) in [(backButton, "gobackward.15", L("Back 15 Seconds"), #selector(back)),
                                    (playButton, "play.fill", L("Play"), #selector(playPressed)),
                                    (forwardButton, "goforward.15", L("Forward 15 Seconds"), #selector(forward))] {
            b.isBordered = false
            b.bezelStyle = .regularSquare
            b.imagePosition = .imageOnly
            b.image = symbol(name, tip, size: b === playButton ? 22 : 17)
            b.toolTip = tip
            b.target = self; b.action = act
            b.refusesFirstResponder = true
            b.translatesAutoresizingMaskIntoConstraints = false
            bar.addSubview(b)
        }
        timeLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize + 1, weight: .regular)
        timeLabel.textColor = .secondaryLabelColor
        timeLabel.lineBreakMode = .byTruncatingTail
        timeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        timeLabel.translatesAutoresizingMaskIntoConstraints = false
        saveButton.target = self; saveButton.action = #selector(saveMP3)
        saveButton.bezelStyle = .rounded
        saveButton.refusesFirstResponder = true
        saveButton.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(timeLabel); bar.addSubview(saveButton)

        let m: CGFloat = 20
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topLine.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: line.topAnchor),
            line.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            line.bottomAnchor.constraint(equalTo: bar.topAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            bar.heightAnchor.constraint(equalToConstant: Self.barHeight),

            playButton.centerXAnchor.constraint(equalTo: bar.centerXAnchor),
            playButton.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            playButton.widthAnchor.constraint(equalToConstant: 36),
            playButton.heightAnchor.constraint(equalToConstant: 36),
            backButton.trailingAnchor.constraint(equalTo: playButton.leadingAnchor, constant: -14),
            backButton.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            backButton.widthAnchor.constraint(equalToConstant: 30),
            backButton.heightAnchor.constraint(equalToConstant: 30),
            forwardButton.leadingAnchor.constraint(equalTo: playButton.trailingAnchor, constant: 14),
            forwardButton.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            forwardButton.widthAnchor.constraint(equalToConstant: 30),
            forwardButton.heightAnchor.constraint(equalToConstant: 30),
            timeLabel.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: m),
            timeLabel.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            timeLabel.trailingAnchor.constraint(lessThanOrEqualTo: backButton.leadingAnchor, constant: -8),
            saveButton.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -m),
            saveButton.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            saveButton.leadingAnchor.constraint(greaterThanOrEqualTo: forwardButton.trailingAnchor, constant: 8),
        ])

        player.onChange = { [weak self] in self?.refreshPlayer() }
        nowPlaying.onPlay = { [weak self] in if let self, !self.player.isPlaying { self.togglePlay() } }
        nowPlaying.onPause = { [weak self] in if let self, self.player.isPlaying { self.togglePlay() } }
        nowPlaying.onToggle = { [weak self] in self?.togglePlay() }
        nowPlaying.onSkip = { [weak self] in self?.skip($0) }
        player.onError = { [weak self] e in self?.report(L("The sound could not start"), e) }
        player.onEnd = { [weak self] in   // the first one was said when it happened
            if let self, let s = self.player.speech, case let n = s.failedCount, n > 1, !s.leftOutSaid {
                s.leftOutSaid = true
                self.report(L("Speech could not be made"), "\(n) sentences were left out.")
            }
        }
        samplePlayer.onError = { [weak self] e in self?.stopListening(); self?.report(L("The sound could not start"), e) }
        samplePlayer.onEnd = { [weak self] in self?.stopListening() }
        samplePlayer.onOutputLost = { [weak self] in self?.stopListening() }
        samplePlayer.onChange = { [weak self] in self?.refreshVoices() }
    }

    private func symbol(_ name: String, _ label: String, size: CGFloat = 13) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .regular))
    }

    // MARK: the text, kept

    /// The one text, there again at the next start (the author's yes, 2026-12-23): a plain file only the person can read,
    /// written a second after the last change and on the way out, gone when the text is cleared.
    private static let kept = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("TTS/Text.txt")
    private var keptVersion: UInt64 = 1
    private var keepTimer: Timer?
    private var keepFailed = false   // said once, not after every pause in the typing
    /// The text of the last time, not touched yet: what is pasted now takes its place, as in the empty window of a first start.
    fileprivate(set) var fresh = false

    func keepText(leaving: Bool = false) {
        keepTimer?.invalidate(); keepTimer = nil
        guard textVersion != keptVersion else { return }
        let fm = FileManager.default
        do {
            if hasText {
                let mask = umask(0o077)   // closed from its first moment, the temporary file of the atomic write too
                defer { umask(mask) }
                try fm.createDirectory(at: Self.kept.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(textView.string.utf8).write(to: Self.kept, options: .atomic)
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.kept.path)
            } else {
                if fm.fileExists(atPath: Self.kept.path) { try fm.removeItem(at: Self.kept) }
                for f in Self.setAside { try fm.removeItem(at: f) }   // cleared is cleared, what was put aside too
            }
            keptVersion = textVersion
            keepFailed = false
        } catch {
            if !keepFailed, !leaving { keepFailed = true; report(L("The text could not be kept for the next start"), "\(error)") }
        }
    }

    private func keepSoon() {
        keepTimer?.invalidate()
        keepTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.keepText() } }
    }

    /// A text that hung or crashed the start would do so at every one: after two starts in a row that did not last ten seconds
    /// nor quit by themselves it is put aside, and where is said.
    private static var setAside: [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: kept.deletingLastPathComponent(), includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("Text, not opened") }
    }
    func bringBackSafely() {
        let d = UserDefaults.standard, key = "startsBroken", broken = d.integer(forKey: key)   // nosemgrep (the name of a settings key, not a secret)
        if broken >= 2, FileManager.default.fileExists(atPath: Self.kept.path) {
            let n = Self.setAside.count, aside = Self.kept.deletingLastPathComponent().appendingPathComponent("Text, not opened\(n > 0 ? " \(n + 1)" : "").txt")
            if (try? FileManager.default.moveItem(at: Self.kept, to: aside)) != nil {
                DispatchQueue.main.async { self.report(L("The last text was not opened: TTS had stopped twice right after its start"), aside.path) }
            }
        }
        d.set(broken >= 2 ? 0 : broken + 1, forKey: key)
        d.synchronize()   // on the disk before the text is touched
        bringBack()
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { d.removeObject(forKey: key) }
    }

    func bringBack() {
        guard let data = try? Data(contentsOf: Self.kept), let text = String(data: data, encoding: .utf8), !text.isEmpty else { return }
        textView.string = TextImport.stripBidiControls(text)
        textView.didChangeText()
        textView.undoManager?.removeAllActions()   // nothing before it to go back to
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.scrollToBeginningOfDocument(nil)
        makeFirstResponder(root)   // Space plays it, as an opened file
        keepTimer?.invalidate(); keepTimer = nil
        keptVersion = textVersion
        fresh = true
    }

    func textViewDidChangeSelection(_ n: Notification) { fresh = false }

    // MARK: settings

    private func restoreSettings() {
        let d = UserDefaults.standard
        chosen = d.dictionary(forKey: "voices") as? [String: String] ?? [:]
        gender = d.integer(forKey: "gender") == 1 ? 1 : 2
        let stored = d.object(forKey: "speed") as? Double ?? Speed.standard
        let s = Speed.round(min(Speed.max, max(Speed.min, stored)))
        speedSlider.doubleValue = s
        speedValue.stringValue = Speed.text(s)
        speechSpeed = s
        let size = d.double(forKey: "textSize")
        setTextSize(Self.sizes.contains(CGFloat(size)) ? CGFloat(size) : NSFont.systemFontSize)
    }

    // MARK: text size

    private var textSize: CGFloat { textView.font?.pointSize ?? NSFont.systemFontSize }

    private func setTextSize(_ size: CGFloat) {
        textView.font = .systemFont(ofSize: size)
        UserDefaults.standard.set(Double(size), forKey: "textSize")
        fitColumn()
        textView.needsDisplay = true
        if let r = highlighted { follow(r, always: true) }
    }

    @objc func biggerText(_ s: Any?) { if let n = Self.sizes.first(where: { $0 > textSize }) { setTextSize(n) } }
    @objc func smallerText(_ s: Any?) { if let n = Self.sizes.last(where: { $0 < textSize }) { setTextSize(n) } }
    @objc func actualSizeText(_ s: Any?) { setTextSize(NSFont.systemFontSize) }

    // MARK: voices

    /// The language whose voices the list shows: the text's main one; with no text, the app's, else the Mac's first.
    private var listLanguage: String {
        if let m = plan?.main, hasText { return m }
        let has = { (c: String) in Engine.shared.voices.contains { $0.code == c } }
        if has(appLanguage) { return appLanguage }
        for l in Locale.preferredLanguages {
            let c = Locale(identifier: l).language.languageCode?.identifier ?? ""
            if has(c) { return c }
        }
        return "en"
    }

    /// Voices appeared or went (at launch, or after a download in System Settings).
    private func voicesChanged() {
        if voicePopover.isShown { voiceList.build(language: listLanguage, voices: Engine.shared.voices); refreshVoices() }
        pickVoices { [weak self] in
            self?.restartSpeech()   // a voice that went, or a better one that came, goes on from the same sentence
            guard let self, let v = self.voiceMap[self.listLanguage] else { return }
            Engine.shared.warm(voice: v)
        }
    }

    /// The voice for every language of the text, from the choices (in `tts`, the same rule as the command line).
    private func pickVoices(then: (() -> Void)? = nil) {
        var langs = plan?.langs ?? []
        if !langs.contains(listLanguage) { langs.append(listLanguage) }
        let want = (chosen, gender)
        // Nothing chosen yet for the list's language: its voice of the same kind from the list itself (the list shows
        // the person's region, `tts` alone would take the language's main one)
        var ask = chosen
        let list = VoiceMenu.voices(of: listLanguage, in: Engine.shared.voices)
        // ...nor a voice the list no longer shows (Siri's were downloaded since): it would go on with no tick anywhere
        if !list.contains(where: { $0.id == ask[listLanguage] }), let v = list.first(where: { $0.gender == gender }) ?? list.first { ask[listLanguage] = v.id }
        Engine.shared.pick(langs: langs, chosen: ask, gender: gender) { [weak self] map in
            guard let self, self.chosen == want.0, self.gender == want.1 else { return }
            self.voiceMap = map
            self.refreshVoiceTitle()
            then?()
        }
    }

    private func refreshVoiceTitle() {
        let code = listLanguage
        let all = Engine.shared.voices
        let list = VoiceMenu.voices(of: code, in: all)
        if let id = voiceMap[code], let v = all.first(where: { $0.id == id }), v.code != code, hasText {
            voicePopup.show(String(format: L("No %@ Voice"), VoiceMenu.languageName(code)))   // another language's would read it
        } else if let id = voiceMap[code], let v = all.first(where: { $0.id == id }) {
            voicePopup.show(VoiceMenu.title(v, among: list))
        } else {
            voicePopup.show(L("Voice"))
        }
    }

    /// A click on a voice's name chooses it, silently (listening is the waveform button). While the text is being
    /// read, the new voice goes on from the start of the same sentence. Paused, Play goes on from there in the new voice.
    private func choose(_ v: VoiceInfo) {
        chosen[v.code] = v.id
        if v.gender == 1 || v.gender == 2 { gender = v.gender }
        UserDefaults.standard.set(chosen, forKey: "voices")
        UserDefaults.standard.set(gender, forKey: "gender")
        refreshVoices()
        pickVoices { [weak self] in self?.restartSpeech() }
    }

    /// The speech in another voice or at another speed: from the start of the sentence being heard. His wish
    /// (2026-11-10): the change is heard at once, and going back a little shows it changed.
    private func restartSpeech() {
        guard let s = player.speech, s.plan.version == textVersion else { return }
        guard s.voices != voiceMap || s.speed != speechSpeed else { return }
        let at = player.position.part
        let wasPlaying = player.isPlaying
        guard let new = try? Speech(plan: s.plan, voices: voiceMap, speed: speechSpeed) else { return }
        s.cancel()
        attach(new)
        // Paused, it waits at the same sentence: the time, the mark and the buttons stay, nothing is spoken before Play.
        player.load(new, part: at, speak: wasPlaying)
        refreshControls()
    }

    /// A speech made for a save waits here for Play.
    private var pending: Speech?

    private func attach(_ s: Speech) {
        s.onChange = { [weak self] in self?.refreshPlayer() }
        s.onError = { [weak self] e in if let self, self.saving == nil { self.report(L("Speech could not be made"), e) } }   // a save says it itself
    }

    private func openVoiceSettings() {
        interrupted = false   // he goes to System Settings: nothing starts behind him
        voicePopover.performClose(nil)
        // System Settings › Accessibility › Spoken Content (macOS 13 and later), where System Voice › Manage Voices
        // downloads Siri's voices; the app reads the voices again when it comes back to the front.
        for u in ["x-apple.systempreferences:com.apple.Accessibility-Settings.extension?SpokenContent",
                  "x-apple.systempreferences:com.apple.preference.universalaccess?SpeakableItems"] {
            if let url = URL(string: u), NSWorkspace.shared.open(url) { return }
        }
    }

    // MARK: text

    /// Another text in place of the whole one is no longer the file: its name would go to the MP3.
    func textView(_ v: NSTextView, shouldChangeTextIn r: NSRange, replacementString s: String?) -> Bool {
        if s != nil, r.location == 0, r.length > 0, r.length == v.textStorage?.length, let u = v.undoManager, !u.isUndoing, !u.isRedoing {
            name(nil, "TTS")
        }
        return true
    }

    /// The file's name and the window's title, which Undo gives back with the text.
    private func name(_ file: String?, _ shown: String) {
        let was = (fileName, title)
        textView.undoManager?.registerUndo(withTarget: self) { w in MainActor.assumeIsolated { w.name(was.0, was.1) } }
        fileName = file
        title = shown
    }

    func textDidChange(_ n: Notification) {
        textVersion &+= 1
        fresh = false
        keepSoon()
        let at = resumeAt
        stopAll()
        resumeAt = at
        plan = nil
        refreshControls()
        textView.needsDisplay = true
        schedulePlan()
    }

    /// An edit stops the reading, but not its place: a mistake heard is put right, and Play goes on from the same
    /// sentence, marked meanwhile. Called at every change of the text's storage, before textDidChange stops the
    /// speech: the first one finds the sentence being heard, the next ones (there may be several before textDidChange)
    /// move its place.
    private func keepPlace(edited: NSRange, delta: Int) {
        if resumeTaken != textVersion, let s = player.speech ?? pending, s.plan.version == textVersion {
            resumeTaken = textVersion
            let p = player.speech != nil ? player.position.part : resumePart
            resumeAt = p > 0 && p < s.parts.count ? s.parts[p].from : nil
        }
        if let at = resumeAt {
            let now = Plan.moved(at, edited: edited, delta: delta)
            resumeAt = now > 0 ? now : nil
        }
    }

    /// The text step runs when typing stops for a moment, so Play starts at once.
    private func schedulePlan(after: Double = 0.3) {
        planTimer?.invalidate()
        planTimer = Timer.scheduledTimer(withTimeInterval: after, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.makePlan() }
        }
    }

    private func makePlan() {
        let version = textVersion
        guard hasText else { plan = nil; refreshVoiceTitle(); return }
        if plan?.version == version || planning { return }
        let content = textView.string
        planning = true
        planError = nil
        var p = Plan(version: version)
        Engine.shared.plan(content, paragraph: { lang, sentences in
            let l = lang ?? "en"
            for (i, s) in sentences.enumerated() {
                guard let a = s["from"] as? Int, let b = s["to"] as? Int, let t = s["text"] as? String else { continue }
                let part = Part(from: a, to: b, lang: l, text: t, join: s["join"] as? String ?? (i == sentences.count - 1 ? "par" : "sent"))
                p.parts.append(part)
                p.chars[l, default: 0] += part.length
            }
        }, done: { [weak self] err in
            guard let self else { return }
            self.planning = false
            guard version == self.textVersion else { self.makePlan(); return }
            if let err, self.saving != nil { self.playWhenPlanned = false; self.planError = err; return }   // the save says it
            if let err { self.playWhenPlanned = false; self.report(L("Speech could not be made"), err); return }
            self.plan = p
            if let at = self.resumeAt { self.resumePart = p.part(at: at) ?? 0 }
            self.pickVoices {
                if self.playWhenPlanned { self.playWhenPlanned = false; self.togglePlay() }
            }
            self.refreshControls()
        })
    }

    func focusText() { makeFirstResponder(textView) }

    @objc func openDocument(_ s: Any?) {
        let p = NSOpenPanel()
        p.allowedContentTypes = TextImport.types
        p.allowsMultipleSelection = false
        p.beginSheetModal(for: self) { r in
            if r == .OK, let u = p.url { self.open(u) }
        }
    }

    /// A file's text; nil, and said, when there is none.
    func read(_ url: URL) -> String? {
        do { return TextImport.stripBidiControls(try TextImport.read(url)) } catch {
            report(L("This file could not be read"), "\(url.path)\n\(error)")
            return nil
        }
    }

    private var openAfterSave: URL?
    func open(_ url: URL) {
        // From Finder or the Dock under the sheet of a save: another text would end it.
        if saving != nil { openAfterSave = url; return }
        if let t = read(url) { put(t, name: url.deletingPathExtension().lastPathComponent, file: url.lastPathComponent) }
    }

    /// The Services menu of any app: the text chosen there in place of the one here, as an opened file's (⌘Z brings that back), read at
    /// once. Chosen in this very text: read from there, and the text stays. Not under a save, and nothing to read changes nothing.
    func readAloud(_ text: String) -> Bool {
        let t = TextView.plain(text)
        guard saving == nil, t.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted) != nil else { return false }
        let r = textView.selectedRange()
        if NSApp.isActive, r.length > 0, textView.textStorage?.mutableString.substring(with: r) == text { playFromHere(nil); return true }
        put(t, name: nil, file: nil)
        if !player.isPlaying, !playWhenPlanned { togglePlay() }
        return true
    }

    private func put(_ t: String, name title: String?, file: String?) {
        // As a paste over the whole text, so ⌘Z brings back what stood there.
        let all = NSRange(location: 0, length: textView.textStorage?.length ?? 0)
        textView.breakUndoCoalescing()
        if textView.shouldChangeText(in: all, replacementString: t) {
            textView.textStorage?.beginEditing()   // one edit: the directions of its paragraphs are set at its end
            textView.textStorage?.replaceCharacters(in: all, with: t)
            textView.textStorage?.setAttributes(textView.typingAttributes, range: NSRange(location: 0, length: textView.textStorage?.length ?? 0))
            textView.textStorage?.endEditing()
            textView.didChangeText()
        }
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.scrollToBeginningOfDocument(nil)
        if let title, let file { name(title, file) } else { fileName = nil; self.title = "TTS" }
        makeFirstResponder(root)
        plan = nil
        schedulePlan(after: 0)
        refreshControls()
        textView.needsDisplay = true
    }

    func hasFiles(_ s: NSDraggingInfo) -> Bool {
        s.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    }
    private func files(_ s: NSDraggingInfo) -> [URL] {
        s.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
    /// Not a picture, a sound, a film, an archive or a folder: those have no text to read.
    static func readable(_ u: URL) -> Bool {
        guard !["ts", "mts"].contains(u.pathExtension.lowercased()),   // TypeScript, which macOS takes for a film
              let t = (try? u.resourceValues(forKeys: [.contentTypeKey]))?.contentType else { return true }
        if TextImport.types.contains(where: { t.conforms(to: $0) }) { return true }
        return ![UTType.image, .audiovisualContent, .archive, .folder, .volume, .application, .diskImage].contains { t.conforms(to: $0) }
    }
    func dragOperation(_ s: NSDraggingInfo) -> NSDragOperation { files(s).contains(where: Self.readable) ? .copy : [] }
    func drop(_ s: NSDraggingInfo) -> Bool {
        guard let u = files(s).first(where: Self.readable) else { return false }
        open(u)
        return true
    }

    /// Whether there is anything to read: looks only as far as the first letter, so it costs nothing however long the
    /// text. Before, the whole text was copied and trimmed for it, and asked on every keystroke (refreshControls, menu
    /// validation) a pasted text of a few hundred thousand characters held the main thread up to 22 s a keystroke
    /// (stress matrix 2026-11-27).
    private var hasText: Bool {
        guard let s = textView.textStorage?.mutableString else { return false }
        return s.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted).location != NSNotFound
    }

    // MARK: playing

    func togglePlay() {
        stopListening()
        interrupted = false
        // Pause is always a pause, whatever voice or speed is on its way.
        if player.isPlaying { player.pause(); return }
        // The button says Pause while the text is still being prepared: pressed then, nothing starts.
        if playWhenPlanned { playWhenPlanned = false; refreshPlayer(); return }
        if let s = player.speech, s.plan.version == textVersion, s.voices == voiceMap, s.speed == speechSpeed {
            player.toggle()
            if player.isPlaying, let r = highlighted { away = false; follow(r, always: false) }   // he may have scrolled away meanwhile
            return
        }
        guard hasText else { return }
        // the voice of every language of the text is known (the pick after the text step comes a moment later)
        guard let plan, plan.version == textVersion, plan.langs.allSatisfy({ voiceMap[$0] != nil }) else {
            playWhenPlanned = true
            if let plan, plan.version == textVersion {
                // The text is ready and its voices are not: the pick was lost with its worker. Asked once more.
                pickVoices { [weak self] in
                    guard let self, self.playWhenPlanned else { return }
                    self.playWhenPlanned = false
                    if plan.langs.allSatisfy({ self.voiceMap[$0] != nil }) { self.togglePlay() } else {
                        self.refreshPlayer()
                        self.report(L("Speech could not be made"), L("The voices did not answer."))
                    }
                }
            } else if !planning { schedulePlan(after: 0) }
            refreshPlayer()
            return
        }
        guard !plan.parts.isEmpty else { refreshPlayer(); report(L("There is nothing to read"), L("The text has no letters or numbers.")); return }
        let s: Speech
        if let p = pending, p.plan.version == plan.version, p.voices == voiceMap, p.speed == speechSpeed { s = p }
        else {
            pending?.cancel()
            guard let n = try? Speech(plan: plan, voices: voiceMap, speed: speechSpeed) else { return }
            attach(n); s = n
        }
        pending = nil
        if let at = playFrom { resumePart = plan.part(at: at) ?? 0; playFrom = nil }
        let part = resumePart
        resumePart = 0; resumeAt = nil
        player.load(s, part: part)
        player.play()
    }

    /// Reads from the sentence with the cursor (Edit menu, ⌘↩) or the one clicked (context menu). With nothing to read
    /// after it, as right after pasting, from the start. The cursor leaves the text, so Space pauses at once.
    @objc func playFromHere(_ sender: Any?) {
        guard hasText else { return }
        let at = (sender as? NSMenuItem)?.representedObject as? Int ?? textView.selectedRange().location
        makeFirstResponder(root)
        away = false
        if let s = player.speech, s.plan.version == textVersion, s.voices == voiceMap, s.speed == speechSpeed {
            stopListening()
            player.seek(part: s.plan.part(at: at) ?? 0, frame: 0)
            if !player.isPlaying { player.play() }
            return
        }
        if player.isPlaying { player.pause() }   // another voice is on its way: togglePlay alone would only pause
        playFrom = at
        playWhenPlanned = false
        togglePlay()
    }

    func playItem(at character: Int) -> NSMenuItem {
        let i = NSMenuItem(title: L("Play from Here"), action: #selector(playFromHere(_:)), keyEquivalent: "")
        i.target = self
        i.representedObject = character
        return i
    }

    private func stopAll() {
        player.speech?.cancel()
        pending?.cancel(); pending = nil
        // Idle (nothing loaded, nothing playing), the player is left alone: every keystroke stops all, and stopping an
        // idle audio engine still asks CoreAudio's server, up to 2 s a keystroke in the stress matrix 2026-11-27.
        if player.speech != nil || player.isPlaying {
            player.pause()
            player.load(nil)
        }
        playFrom = nil
        resumePart = 0; resumeAt = nil
        playWhenPlanned = false
        stopListening()
        refreshControls()
    }

    /// The cursor leaves the text with the click, or the Space meant as a pause typed a space, and an edit stops the reading.
    @objc private func playPressed() { makeFirstResponder(root); togglePlay() }
    @objc func menuPlay(_ s: Any?) { togglePlay() }
    @objc func menuBack(_ s: Any?) { skip(-15) }
    @objc func menuForward(_ s: Any?) { skip(15) }
    @objc func menuFaster(_ s: Any?) { step(Speed.step) }
    @objc func menuSlower(_ s: Any?) { step(-Speed.step) }
    private func step(_ by: Double) {
        speedSlider.doubleValue = Speed.round(speedSlider.doubleValue + by)
        speedChanged()
    }
    @objc private func back() { makeFirstResponder(root); skip(-15) }
    @objc private func forward() { makeFirstResponder(root); skip(15) }

    /// Find, with the cursor out of the text (after Play or an opened file), is still the text's.
    @objc func performFindPanelAction(_ s: Any?) { away = true; textView.performFindPanelAction(s) }

    func skip(_ s: Double) {
        guard player.speech != nil else { return }
        bring = true
        player.skip(seconds: s)
        bring = false
    }

    @objc private func speedChanged() {
        let s = Speed.round(speedSlider.doubleValue)
        speedSlider.doubleValue = s
        speedValue.stringValue = Speed.text(s)
        UserDefaults.standard.set(s, forKey: "speed")
        // The voice speaks anew at the new speed once the slider rests (dragging would start it over and over).
        speedTimer?.invalidate()
        let up = NSApp.currentEvent?.type == .leftMouseUp
        speedTimer = Timer.scheduledTimer(withTimeInterval: up ? 0 : 0.35, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.speechSpeed != s else { return }
                self.speechSpeed = s
                self.stopListening()
                self.restartSpeech()
                self.refreshPlayer()
            }
        }
    }

    // MARK: listening

    private func showVoices() {
        if voicePopover.isShown { voicePopover.performClose(nil); return }
        voiceList.build(language: listLanguage, voices: Engine.shared.voices)
        refreshVoices()
        voicePopover.show(relativeTo: voicePopup.bounds, of: voicePopup, preferredEdge: .maxY)
    }

    func popoverDidClose(_ n: Notification) {
        stopListening()
        // What a sample had stopped goes on, but not aloud over the loudspeaker when the headphones went meanwhile.
        if interrupted, player.speech != nil, !player.isPlaying, !Player.isLoudspeaker(Player.output()) || Player.isLoudspeaker(player.device) { togglePlay() }
        interrupted = false
    }
    private var interrupted = false

    /// A voice reads its sample at the speed set; the same button again stops it. Reading the text pauses meanwhile.
    /// Samples are spoken on this Mac by its own voices (Apple's licence allows no recordings of them in the app) and
    /// kept in memory until the app quits.
    private func listen(_ v: VoiceInfo) {
        if listening == v.id { stopListening(); return }
        stopListening()
        if player.isPlaying { player.pause(); interrupted = voicePopover.isShown }
        listening = v.id
        let key = "\(v.id) \(speechSpeed)"
        if let s = samples[key] { play(sample: s); return }
        let sampleText: String
        if let preset = Samples.texts[v.code] {
            sampleText = preset
        } else if let all = textView.textStorage?.mutableString {
            let head = all.substring(with: all.rangeOfComposedCharacterSequences(for: NSRange(location: 0, length: min(all.length, 2_000))))
            sampleText = Samples.text(for: v.code, from: head)
        } else {
            sampleText = Samples.text(for: v.code, from: "")
        }
        var p = Plan(text: sampleText)
        Engine.shared.plan(sampleText, paragraph: { _, sentences in
            for (i, s) in sentences.enumerated() {
                guard let t = s["text"] as? String else { continue }
                p.parts.append(Part(from: 0, to: 0, lang: v.code, text: t, join: s["join"] as? String ?? (i == sentences.count - 1 ? "par" : "sent")))
            }
        }, done: { [weak self] err in
            guard let self, self.listening == v.id else { return }
            guard err == nil, !p.parts.isEmpty, let s = try? Speech(plan: p, voices: [v.code: v.id], speed: self.speechSpeed) else {
                self.stopListening()
                if let err { self.report(L("Speech could not be made"), err) }
                return
            }
            s.concurrency = 1
            self.samples[key] = s
            self.play(sample: s)
        })
        refreshVoices()
    }

    private func play(sample s: Speech) {
        s.onChange = { [weak self] in self?.refreshVoices() }
        s.onError = { [weak self, weak s] e in   // not kept: the next press tries again
            guard let self else { return }
            self.samples = self.samples.filter { $0.value !== s }
            s?.cancel()
            guard self.samplePlayer.speech === s else { return }   // another voice is being listened to by now
            self.stopListening()
            self.report(L("Speech could not be made"), e)
        }
        samplePlayer.load(s)
        samplePlayer.play()
        refreshVoices()
    }

    private func stopListening() {
        if samplePlayer.speech != nil { samplePlayer.pause(); samplePlayer.load(nil) }
        listening = nil
        refreshVoices()
    }

    private func refreshVoices() {
        guard voiceList.isViewLoaded else { return }
        let loading = listening != nil && (samplePlayer.speech == nil || samplePlayer.isWaiting)
        voiceList.show(chosen: voiceMap[listLanguage], listening: listening, loading: loading)
    }

    // MARK: save

    @objc func saveMP3() {
        guard hasText, saving == nil else { return }
        let p = NSSavePanel()
        p.allowedContentTypes = [.mp3]
        p.nameFieldStringValue = suggestedName() + ".mp3"
        p.beginSheetModal(for: self) { r in
            guard r == .OK, let u = p.url else { return }
            self.save(to: u)
        }
    }

    private func suggestedName() -> String {
        if let f = fileName { return f }
        // The first words are all it needs: the head of the text, not a copy of all of it.
        guard let all = textView.textStorage?.mutableString else { return "TTS" }
        let head = all.substring(with: all.rangeOfComposedCharacterSequences(for: NSRange(location: 0, length: min(all.length, 2_000))))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let words = head.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.prefix(6).joined(separator: " ")
        let clean = words.components(separatedBy: CharacterSet(charactersIn: "/:\\?*\"<>|")).joined()
            .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces))
        return clean.isEmpty ? "TTS" : String(clean.prefix(60))
    }

    /// The MP3 is the speech as heard: this voice, this speed, the same pauses. What is spoken already is used; the rest
    /// is spoken now by all the workers.
    @objc func save(to url: URL) {
        let s = Saving(window: self)
        saving = s
        refreshControls()
        func go() {
            guard let plan, plan.version == textVersion else { saveDone(url, L("The text changed")); return }
            guard !plan.parts.isEmpty else { saveDone(url, L("The text has no letters or numbers.")); return }   // it was an MP3 of nothing
            let speech: Speech
            if let cur = player.speech ?? pending, cur.plan.version == plan.version, cur.voices == voiceMap, cur.speed == speechSpeed { speech = cur }
            else {
                guard let n = try? Speech(plan: plan, voices: voiceMap, speed: speechSpeed) else { saveDone(url, "Speech"); return }
                attach(n); pending?.cancel(); pending = n; speech = n
            }
            speech.retryFailed()
            s.save(speech, to: url, title: url.deletingPathExtension().lastPathComponent) { [weak self] in self?.saveDone(url, $0) }
        }
        let ready = { self.plan?.version == self.textVersion && (self.plan?.langs.allSatisfy { self.voiceMap[$0] != nil } ?? false) }
        if ready() { go() } else {
            if plan?.version == textVersion { pickVoices() } else { schedulePlan(after: 0) }   // voices lost with their worker: asked again
            planError = nil
            var waited = 0
            Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] t in
                MainActor.assumeIsolated {
                    guard let self, self.saving === s else { t.invalidate(); return }
                    // Cancel pressed before the text step and the voices were ready: the sheet has no `done` to call
                    // yet, so this wait ends the save (it stayed up for ever when the text step failed).
                    if s.cancelled { t.invalidate(); self.saveDone(url, "cancelled"); return }
                    if ready() { t.invalidate(); go(); return }
                    if let e = self.planError, !self.planning { t.invalidate(); self.saveDone(url, e); return }
                    if self.plan?.version == self.textVersion { waited += 1 }
                    if waited > 600 { t.invalidate(); self.saveDone(url, L("The voices did not answer.")) }   // 30 s
                }
            }
        }
    }

    private func saveDone(_ url: URL, _ err: String?) {
        // MP3Writer puts the finished file in place whole, so a save that failed or was cancelled left whatever stood there.
        saving?.close()
        saving = nil
        cliSave?(err); cliSave = nil
        if err == nil { lastProblem = nil }
        if let err, err != "cancelled" { report(L("The MP3 could not be saved"), err) }
        refreshControls()
        if let u = openAfterSave { openAfterSave = nil; open(u) }
    }

    // MARK: state

    private func refreshControls() {
        let hasText = self.hasText
        playButton.isEnabled = hasText || player.speech != nil
        saveButton.isEnabled = hasText && saving == nil
        refreshPlayer()
    }

    /// Before Play: the length the text will have at the speed set, and the place an edit left it at (`resumeAt`). A second
    /// or two after a change of the text it is not known yet, and says 0:00.
    private var reckoned: (now: Double, total: Double) {
        guard let plan, plan.version == textVersion, !plan.parts.isEmpty else { return (0, 0) }
        if reckonedFor?.version != plan.version || reckonedFor?.part != resumePart || reckonedFor?.kept != (resumeAt != nil) {
            reckonedFor = (plan.version, resumePart, resumeAt != nil, resumeAt == nil ? 0 : plan.seconds(first: resumePart),
                           plan.seconds(first: plan.parts.count) - (plan.parts.last?.usualGap ?? 0))
        }
        return ((reckonedFor?.now ?? 0) / speechSpeed, (reckonedFor?.total ?? 0) / speechSpeed)
    }
    private var reckonedFor: (version: UInt64, part: Int, kept: Bool, now: Double, total: Double)?   // counted once a text

    private var shownPlaying: Bool?
    private func refreshPlayer() {
        let playing = player.isPlaying || playWhenPlanned
        if shownPlaying != playing {   // asked thirty times a second while reading
            shownPlaying = playing
            playButton.image = symbol(playing ? "pause.fill" : "play.fill", playing ? L("Pause") : L("Play"), size: 22)
            playButton.toolTip = playing ? L("Pause") : L("Play")
        }
        let has = player.speech != nil
        backButton.isEnabled = has
        forwardButton.isEnabled = player.canGoForward
        if has {
            let now = Double(player.now) / Double(Speech.rate), total = Double(player.total) / Double(Speech.rate)
            timeLabel.stringValue = "\(clock(now)) / \(clock(total))"
            nowPlaying.show(NowPlayingState(running: player.isPlaying && !player.isWaiting, playing: player.isPlaying,
                                            elapsed: now, total: total, at: ProcessInfo.processInfo.systemUptime))
        } else {
            // one made for a save waits for Play: the controls stay
            if pending == nil { nowPlaying.show(nil) }
            let (now, total) = reckoned
            timeLabel.stringValue = playWhenPlanned ? "–:–– / –:––" : "\(clock(now)) / \(clock(total))"
        }
        refreshHighlight()
    }

    // MARK: highlight

    private var highlighted: NSRange?
    private var bring = false   // his own jump: the text comes along wherever he had scrolled
    private var away = false    // he scrolled himself; a window made narrower is no such thing, there the text follows on
    func scrollText(_ f: (NSTextView) -> Void) { away = true; f(textView) }

    /// The sentence being read is marked in the text, which scrolls to keep it in view. Shown while playing, while
    /// paused in the middle and, without scrolling, after an edit, where Play goes on; gone when the text has played to
    /// its end (the player goes back to the start then, and jumping the view to the top would only lose the reader's
    /// place).
    private func refreshHighlight() {
        var r: NSRange?
        let len = textView.textStorage?.length ?? 0
        if let s = player.speech, s.plan.version == textVersion {
            let pos = player.position
            if (player.isPlaying || pos.part > 0 || pos.frame > 0), pos.part < s.parts.count {
                let p = s.parts[pos.part]
                let range = NSRange(location: p.from, length: p.to - p.from)
                if NSMaxRange(range) <= len { r = range }
            }
        } else if resumeAt != nil, resumePart > 0, let plan, plan.version == textVersion {
            let p = plan.parts[resumePart]
            r = NSRange(location: p.from, length: p.to - p.from)
        }
        guard r != highlighted else { if bring, let r { follow(r, always: false) }; return }
        guard let lm = textView.layoutManager else { return }
        // Scrolled away from the voice, he stays where he is; with its sentence in sight again the text follows on.
        if bring || highlighted.map({ NSMaxRange($0) <= len && sees($0) }) ?? true { away = false }
        if let old = highlighted {
            // after an edit the old range may run past the text
            let all = NSRange(location: 0, length: len)
            lm.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSIntersectionRange(old, all))
        }
        highlighted = r
        if let r {
            lm.addTemporaryAttribute(.backgroundColor, value: Self.highlightColor, forCharacterRange: r)
            if player.speech != nil, !away { follow(r, always: false) }
        }
    }

    private func sees(_ r: NSRange) -> Bool {
        guard let lm = textView.layoutManager, let tc = textView.textContainer else { return true }
        let rect = lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: r, actualCharacterRange: nil), in: tc)
            .offsetBy(dx: 0, dy: textView.textContainerOrigin.y)
        let v = scroll.contentView.bounds
        return rect.maxY > v.minY && rect.minY < v.maxY
    }

    /// The system's accent colour, faint, so the text stays black on light and white on dark; opaque, so it reads the
    /// same over any background. Follows the accent the user chose in System Settings.
    static let highlightColor = NSColor(name: nil) { a in
        let dark = a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return NSColor.textBackgroundColor.blended(withFraction: dark ? 0.38 : 0.22, of: .controlAccentColor) ?? .selectedTextBackgroundColor
    }

    /// Brings the sentence into view when it is not wholly visible: its top a quarter of the way down, so the text it
    /// leads into is seen too.
    private func follow(_ r: NSRange, always: Bool) {
        guard let lm = textView.layoutManager, let tc = textView.textContainer else { return }
        let glyphs = lm.glyphRange(forCharacterRange: r, actualCharacterRange: nil)
        var rect = lm.boundingRect(forGlyphRange: glyphs, in: tc)
        rect.origin.y += textView.textContainerOrigin.y
        let clip = scroll.contentView
        let visible = clip.bounds
        if !always && rect.minY >= visible.minY && rect.maxY <= visible.maxY { return }
        let line = textView.font.map { lm.defaultLineHeight(for: $0) } ?? 16
        var y = rect.height > visible.height * 0.7 ? rect.minY - line : rect.minY - visible.height * 0.25
        y = max(0, min(y, textView.frame.height - visible.height))
        let to = NSPoint(x: visible.minX, y: y.rounded())
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || always {
            clip.setBoundsOrigin(to)
        } else {
            NSAnimationContext.runAnimationGroup { c in
                c.duration = 0.3
                c.allowsImplicitAnimation = true
                clip.animator().setBoundsOrigin(to)
            }
        }
        scroll.reflectScrolledClipView(clip)
    }

    private func clock(_ t: Double) -> String {
        let s = Int(t.rounded(.down))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    // MARK: menus, closing

    override func validateMenuItem(_ i: NSMenuItem) -> Bool {
        switch i.action {
        case #selector(saveMP3): return hasText && saving == nil
        case #selector(playFromHere(_:)): return hasText
        case #selector(menuPlay(_:)):
            i.title = player.isPlaying || playWhenPlanned ? L("Pause") : L("Play")
            return (hasText || player.speech != nil) && (saving == nil || player.speech != nil)   // what is heard can be paused, and go on, under the sheet
        case #selector(menuFaster(_:)): return speedSlider.doubleValue < Speed.max - 0.01 && saving == nil
        case #selector(menuSlower(_:)): return speedSlider.doubleValue > Speed.min + 0.01 && saving == nil
        case #selector(performFindPanelAction(_:)): return textView.validateMenuItem(i)
        case #selector(menuBack(_:)): return player.speech != nil && saving == nil
        case #selector(menuForward(_:)): return player.canGoForward && saving == nil
        case #selector(biggerText(_:)): return textSize < Self.sizes.last!
        case #selector(smallerText(_:)): return textSize > Self.sizes.first!
        case #selector(actualSizeText(_:)): return textSize != NSFont.systemFontSize
        default: return super.validateMenuItem(i)
        }
    }

    func windowDidResize(_ n: Notification) { fitColumn() }
    func windowDidEndLiveResize(_ n: Notification) { fitColumn() }
    func windowDidChangeScreen(_ n: Notification) { applyMinimum() }
    func windowDidEnterFullScreen(_ n: Notification) { fitColumn() }
    func windowDidExitFullScreen(_ n: Notification) { fitColumn() }

    /// No line longer than 80 characters: extra width goes to the margins.
    private func fitColumn() {
        let w = scroll.contentSize.width
        let column = 80 * Self.charWidth(textView.font ?? Self.font)
        let side = max(Self.inset, ((w - column) / 2).rounded())
        if textView.textContainerInset.width != side {
            textView.textContainerInset = NSSize(width: side, height: 12)
        }
        // The text fills the whole area, so a click anywhere in it puts the cursor in the text.
        textView.minSize = NSSize(width: 0, height: scroll.contentSize.height)
    }

    override func becomeKey() { super.becomeKey(); fitColumn() }

    func shutDown() {
        UserDefaults.standard.removeObject(forKey: "startsBroken")
        if let o = storageObserver { NotificationCenter.default.removeObserver(o); storageObserver = nil }
        nowPlaying.show(nil)
        player.shutDown()
        samplePlayer.shutDown()
        player.speech?.cancel(); pending?.cancel()
        samples.values.forEach { $0.cancel() }
        Engine.shared.shutDown()
    }

    // MARK: messages

    /// Errors are shown in full and can be copied as a report.
    func report(_ t: String, _ detail: String) {
        lastProblem = "\(t): \(detail)"
        let a = NSAlert()
        a.messageText = t
        a.informativeText = detail
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: L("Copy"))
        a.beginSheetModal(for: self) { r in
            if r == .alertSecondButtonReturn {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("TTS \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] ?? "")\n\(t)\n\(detail)", forType: .string)
            }
        }
    }
}


/// Saving an MP3: a sheet with progress and Cancel; the sentences not spoken yet are spoken by all the workers, then
/// everything is encoded with the pauses as heard.
@MainActor final class Saving {
    private let sheet: NSWindow
    private let bar = NSProgressIndicator()
    private weak var window: NSWindow?
    private(set) var cancelled = false
    private var finishing = false
    private var activity: NSObjectProtocol?
    private var speech: Speech?
    private var watch: Timer?
    private var done: ((String?) -> Void)?

    init(window: NSWindow) {
        self.window = window
        // A long save goes on with the window hidden and nobody at the Mac: no App Nap, no idle sleep.
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Saving an MP3")
        sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        let label = NSTextField(labelWithString: L("Saving MP3…"))
        let cancel = NSButton(title: L("Cancel"), target: nil, action: nil)
        cancel.keyEquivalent = "\u{1b}"   // nosemgrep (the Escape key as the Cancel button's shortcut, not a secret)
        bar.isIndeterminate = false; bar.minValue = 0; bar.maxValue = 1; bar.style = .bar
        let v = sheet.contentView!
        for x in [label, bar, cancel] as [NSView] { x.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(x) }
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: v.topAnchor, constant: 20),
            label.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20),
            bar.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 10),
            bar.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20),
            bar.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -20),
            cancel.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 12),
            cancel.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -20),
            cancel.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -16),
        ])
        cancel.target = self; cancel.action = #selector(cancelPressed)
        window.beginSheet(sheet)
    }

    @objc private func cancelPressed() {
        guard !finishing else { return }   // the new file is being put in place
        cancelled = true
        restore()
        watch?.invalidate()
        done?("cancelled"); done = nil
    }

    func close() {
        watch?.invalidate(); window?.endSheet(sheet)
        if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
    }

    private func restore() { speech?.concurrency = 2; speech?.ahead = 600 }

    func save(_ s: Speech, to url: URL, title: String, done: @escaping (String?) -> Void) {
        speech = s
        self.done = done
        s.ahead = .infinity
        s.concurrency = Engine.limit
        let total = Double(max(1, s.parts.count))
        watch = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, !self.cancelled else { t.invalidate(); return }
                self.bar.doubleValue = 0.9 * Double(s.doneCount) / total
                guard s.isComplete else {
                    // The speech was stopped under the save (a file opened from the Dock or Finder, or `tts-cli open`,
                    // `speed` or `voice`, while the sheet was up): it will never complete, and the save waited for ever.
                    if s.cancelled { t.invalidate(); self.done?(L("The text, voice or speed changed")); self.done = nil }
                    return
                }
                t.invalidate()
                self.restore()
                self.encode(s, to: url, title: title)
            }
        }
    }

    private func encode(_ s: Speech, to url: URL, title: String) {
        if let p = s.parts.indices.first(where: { s.isFailed($0) }) {
            done?("«\(s.parts[p].text.prefix(80))»\n\(s.failure(p))"); done = nil; return
        }
        guard let layout = s.layout() else { done?("incomplete"); done = nil; return }
        let file = s.file
        let check = { [weak self] () -> Bool in self?.cancelled ?? true }
        DispatchQueue.global(qos: .userInitiated).async {
            let r: String? = {
                do {
                    let w = try MP3Writer(url: url, sampleRate: Speech.rate, title: title)
                    var buf = [Float](repeating: 0, count: 1 << 16)
                    let zeros = [Float](repeating: 0, count: 1 << 16)
                    for (k, x) in layout.enumerated() {
                        if k % 20 == 0, DispatchQueue.main.sync(execute: { MainActor.assumeIsolated { check() } }) { return "cancelled" }
                        var at = 0
                        while at < x.frames {
                            let got = buf.withUnsafeMutableBufferPointer { file.read(at: x.offset + at, count: min($0.count, x.frames - at), into: $0.baseAddress!) }
                            if got <= 0 { break }
                            try buf.withUnsafeBufferPointer { try w.write($0.baseAddress!, count: got) }
                            at += got
                        }
                        var g = x.gap
                        while g > 0 { let n = min(g, zeros.count); try zeros.withUnsafeBufferPointer { try w.write($0.baseAddress!, count: n) }; g -= n }
                        let f = 0.9 + 0.1 * Double(k + 1) / Double(layout.count)
                        DispatchQueue.main.async { MainActor.assumeIsolated { self.bar.doubleValue = f } }
                    }
                    // A Cancel pressed until this moment leaves the old file; after it the save is done.
                    if DispatchQueue.main.sync(execute: { MainActor.assumeIsolated { if check() { return true }; self.finishing = true; return false } }) { return "cancelled" }
                    try w.finish()
                    return nil
                } catch { return "\(url.path)\n\(error)" }
            }()
            DispatchQueue.main.async { MainActor.assumeIsolated { if r != "cancelled" { self.done?(r); self.done = nil } } }
        }
    }
}


// MARK: command line

/// What `tts-cli` asks of the window (control.swift brings the line, cli.swift says what each command is): the window's
/// own controls and menu items, nothing more.
extension MainWindow {
    func control(_ cmd: String, _ arg: String, _ r: ControlReply, waited: Int = 0) {
        if saving != nil, ["open", "paste", "speed", "voice"].contains(cmd) { return r.end("error", "An MP3 is being saved.") }
        // Right after `open` the language of the text is not known yet, and «Voice 2» would be the English one.
        let known = plan.map { p in p.version == textVersion && p.langs.allSatisfy { voiceMap[$0] != nil } } ?? false
        if ["voice", "voices", "sample"].contains(cmd), hasText, !known {
            guard waited < 160 else { return r.end("error", "The text is still being prepared.") }   // sooner than tts-cli stops waiting
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self.control(cmd, arg, r, waited: waited + 1) }
            return
        }
        let playing = player.isPlaying || playWhenPlanned
        switch cmd {
        case "status":
            var o: [String: Any] = [
                "speed": speechSpeed, "textSize": Double(textSize), "language": listLanguage,
                "characters": textView.textStorage?.length ?? 0, "playing": playing, "saving": saving != nil,
                "position": player.speech != nil ? Double(player.now) / Double(Speech.rate) : reckoned.now,
                "duration": player.speech != nil ? Double(player.total) / Double(Speech.rate) : reckoned.total,
            ]
            if let f = fileName { o["file"] = f }
            if let id = voiceMap[listLanguage], let v = Engine.shared.voices.first(where: { $0.id == id }), v.code == listLanguage {
                o["voice"] = VoiceMenu.title(v, among: VoiceMenu.voices(of: listLanguage, in: Engine.shared.voices))
            }
            if let p = lastProblem { o["lastProblem"] = p }
            guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes]) else {
                return r.end("error", "Could not encode the status.")
            }
            r.end("ok", String(decoding: d, as: UTF8.self))
        case "open", "paste":
            let url = URL(fileURLWithPath: arg)
            let text: String
            do { text = TextImport.stripBidiControls(try TextImport.read(url)) } catch {
                return r.end("error", "This file could not be read: \(url.path): \((error as? EngineError)?.description ?? error.localizedDescription)")
            }
            if cmd == "open" {
                open(url)
            } else {
                // Standard input: the whole text replaced, as Select All and Paste would, with no file name.
                textView.selectAll(nil)
                textView.insertText(TextImport.stripBidiControls(text), replacementRange: textView.selectedRange())
                textView.setSelectedRange(NSRange(location: 0, length: 0))
                textView.scrollToBeginningOfDocument(nil)
                fileName = nil
                title = "TTS"
            }
            r.end("ok", "\(text.count) characters")
        case "play":
            guard hasText || player.speech != nil else { return r.end("error", "There is no text to read.") }
            if let plan, plan.version == textVersion, plan.parts.isEmpty { return r.end("error", "The text has no letters or numbers.") }
            if !playing { togglePlay() }
            r.end("ok", "Playing.")
        case "pause":
            if player.isPlaying { togglePlay() }
            playWhenPlanned = false
            interrupted = false
            refreshPlayer()
            r.end("ok", "Paused.")
        case "back", "forward":
            guard player.speech != nil else { return r.end("error", "Nothing is being read.") }
            skip(cmd == "back" ? -15 : 15)
            r.end("ok", "\(clock(Double(player.now) / Double(Speech.rate))) / \(clock(Double(player.total) / Double(Speech.rate)))")
        case "speed":
            guard let v = Double(arg), v >= Speed.min - 0.001, v <= Speed.max + 0.001 else {
                return r.end("error", "Speed is \(Speed.min) to \(Speed.max).")
            }
            let s = Speed.round(v)
            speedSlider.doubleValue = s
            speedValue.stringValue = Speed.text(s)
            UserDefaults.standard.set(s, forKey: "speed")
            if speechSpeed != s { speechSpeed = s; stopListening(); restartSpeech(); refreshPlayer() }
            r.end("ok", "\(s)")
        case "size":
            switch arg {
            case "bigger": biggerText(nil)
            case "smaller": smallerText(nil)
            case "actual": actualSizeText(nil)
            default:
                guard let n = Double(arg), Self.sizes.contains(CGFloat(n)) else {
                    return r.end("error", "Text size is one of \(Self.sizes.map { String(Int($0)) }.joined(separator: ", ")), or bigger, smaller, actual.")
                }
                setTextSize(CGFloat(n))
            }
            r.end("ok", "\(Int(textSize))")
        case "voices":
            let all = Engine.shared.voices, code = listLanguage
            let list = VoiceMenu.voices(of: code, in: all)
            var o: [String: Any] = ["language": code, "voices": list.map { v -> [String: Any] in
                ["title": VoiceMenu.title(v, among: list), "name": v.name, "id": v.id, "region": v.lang, "kind": v.kind,
                 "gender": v.gender == 1 ? "male" : v.gender == 2 ? "female" : "", "chosen": voiceMap[code] == v.id]
            }]
            if VoiceMenu.needsDownload(code, in: all) {
                let way: String
                if #available(macOS 26, *) { way = String(format: L("System voice ⓘ › %@"), VoiceMenu.languageName(code)) }
                else { way = L("System voice › Manage Voices…") }
                o["downloadSiriVoices"] = "System Settings › Accessibility › Spoken Content › " + way
            }
            guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes]) else {
                return r.end("error", "Could not encode the voices.")
            }
            r.end("ok", String(decoding: d, as: UTF8.self))
        case "voice", "sample":
            let list = VoiceMenu.voices(of: listLanguage, in: Engine.shared.voices)
            let want = arg.lowercased()
            let found = arg.isEmpty && cmd == "sample" ? list.first { $0.id == voiceMap[listLanguage] }
                : list.first { VoiceMenu.title($0, among: list).lowercased() == want || $0.name.lowercased() == want || $0.id == arg }
            guard let v = found else {
                let names = list.map { VoiceMenu.title($0, among: list) }.joined(separator: ", ")
                return r.end("error", "No such voice for \(VoiceMenu.languageName(listLanguage)); the list has: \(names).")
            }
            if cmd == "voice" { choose(v); return r.end("ok", VoiceMenu.title(v, among: list)) }
            listen(v)
            r.end("ok", listening == v.id ? "Playing the sample of \(VoiceMenu.title(v, among: list))." : "Stopped.")
        case "save":
            guard hasText else { return r.end("error", "There is no text to save.") }
            guard saving == nil else { return r.end("error", "An MP3 is being saved already.") }
            let url = URL(fileURLWithPath: arg)
            guard url.pathExtension.lowercased() == "mp3" else { return r.end("error", "The file name ends in .mp3.") }
            guard FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path) else {
                return r.end("error", "No such folder: \(url.deletingLastPathComponent().path)")
            }
            cliSave = { err in
                if let err { r.end("error", err == "cancelled" ? "Saving was cancelled." : "The MP3 could not be saved: \(err)") }
                else { r.end("ok", url.path) }
            }
            r.send("progress", "Saving \(url.lastPathComponent)…")
            save(to: url)
        default:
            r.end("error", "Unknown command.")
        }
    }
}
