// Any text file to plain text, with the system's own readers: AppKit for plain text, RTF, Word, OpenDocument, HTML and
// web archives, PDFKit for PDF, Foundation's Markdown parser for Markdown (its syntax goes, its words stay).

import AppKit
import PDFKit
import UniformTypeIdentifiers

enum TextImport {
    static let types: [UTType] = [.plainText, .rtf, .rtfd, .html, .pdf, .webArchive,
                                  UTType("net.daringfireball.markdown"), UTType("org.openxmlformats.wordprocessingml.document"),
                                  UTType("com.microsoft.word.doc"), UTType("org.oasis-open.opendocument.text")].compactMap { $0 }

    static func read(_ url: URL) throws -> String {
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType) ?? UTType(filenameExtension: url.pathExtension)
        guard url.isFileURL else { throw EngineError(description: url.absoluteString) }   // the readers below would fetch it
        var text: String
        if let t = type, t.conforms(to: .pdf) {
            guard let d = PDFDocument(url: url) else { throw EngineError(description: url.path) }
            if d.isLocked { throw EngineError(description: L("This PDF opens only with a password.")) }
            text = d.string ?? ""
            if text.allSatisfy(\.isWhitespace), d.pageCount > 0 { throw EngineError(description: L("The pages are pictures: this PDF has no text in it.")) }
        } else if ["md", "markdown", "mdown", "mkd"].contains(url.pathExtension.lowercased())
                    || type?.identifier == "net.daringfireball.markdown" {
            text = markdown(try plain(url))
        } else if let t = type, t.conforms(to: .plainText) {
            text = try plain(url)
            if looksLikeMarkdown(text) { text = markdown(text) }
        } else {
            text = try NSAttributedString(url: url, options: [:], documentAttributes: nil).string
        }
        text = tidy(text)
        if text.isEmpty { throw EngineError(description: L("There is no text in this file.")) }   // it would only wipe what stands in the window
        return text
    }

    /// The encoding the file names or its bytes tell; else one of the two old Windows ones. In Cyrillic a word is all
    /// letters over 0x7F, in Western languages an accented letter stands among plain ones: the words themselves say which.
    static func plain(_ url: URL) throws -> String {
        var enc = String.Encoding.utf8
        if let t = try? String(contentsOf: url, usedEncoding: &enc) { return t }
        let d = try Data(contentsOf: url)
        var whole = 0, mixed = 0, high = 0, low = 0
        func word() { if high + low > 1, high > 0 { if low == 0 { whole += 1 } else { mixed += 1 } }; high = 0; low = 0 }
        for b in d.prefix(200_000) {
            switch b {
            case 0x41...0x5A, 0x61...0x7A: low += 1
            case 0xC0...0xFF, 0xA8, 0xB8, 0xAA, 0xBA, 0xAF, 0xBF, 0xB2, 0xB3: high += 1
            default: word()
            }
        }
        word()
        return try String(contentsOf: url, encoding: mixed > whole ? .windowsCP1252 : .windowsCP1251)
    }

    static func tidy(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n").replacingOccurrences(of: "\u{2029}", with: "\n\n")
            .replacingOccurrences(of: "\u{FFFC}", with: "").replacingOccurrences(of: "\u{00AD}", with: "")
        // Line by line, not by "[ \t]+\n": on a million spaces in a row (a padded table) that expression never ended.
        t = t.utf8.split(separator: 10, omittingEmptySubsequences: false).map { line in
            String(decoding: line[..<(line.lastIndex { $0 != 32 && $0 != 9 }.map(line.index(after:)) ?? line.startIndex)], as: UTF8.self)
        }.joined(separator: "\n")
        t = t.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Drops Unicode bidi embedding, override and isolate controls (U+202A-U+202E, U+2066-U+2069): invisible to speech
    /// synthesis, and deeply nested or repeated runs trigger CoreFoundation/TextKit layout pathologies. In a text with a
    /// right-to-left script a tab becomes a space: Arabic, tabs and joined emoji in one line can send CoreText's line
    /// filling round for ever (TRunReorder, measured on macOS 27.2, 2026-12-23: 26 of 40 random texts, none without tabs),
    /// and the text is kept for the next start, so it would hang there too.
    static func stripBidiControls(_ s: String) -> String {
        func control(_ v: UInt32) -> Bool { (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v) }
        var controls = false, rtl = false, tab = false
        for u in s.utf16 {
            if u == 9 { tab = true } else if control(UInt32(u)) { controls = true }
            else if u >= 0x590, u <= 0x8FF || (0xFB1D...0xFDFF).contains(u) || (0xFE70...0xFEFC).contains(u) { rtl = true }
        }
        guard controls || rtl && tab else { return s }
        return String(String.UnicodeScalarView(s.unicodeScalars.lazy.filter { !control($0.value) }.map { rtl && $0 == "\t" ? " " : $0 }))
    }

    /// Two or more marks that plain prose doesn't have. Looks only at the head of a huge paste.
    static func looksLikeMarkdown(_ s: String) -> Bool {
        let sample = s.utf16.count > 32_768 ? (String(s.utf16.prefix(32_768)) ?? s) : s
        let marks = ["(?m)^#{1,6} \\S", "\\*\\*[^*\\n]+\\*\\*", "\\[[^\\]\\n]+\\]\\([^)\\s]+\\)", "(?m)^```", "(?m)^> \\S",
                     "(?m)^\\s*[-*+] \\S", "`[^`\\n]+`", "__[^_\\n]+__"]
        var hits = 0
        for m in marks {
            if sample.range(of: m, options: .regularExpression) != nil {
                hits += 1
                if hits >= 2 { return true }
            }
        }
        return false
    }

    static func markdown(_ s: String) -> String {
        guard let a = try? AttributedString(markdown: s, options: .init(allowsExtendedAttributes: false, interpretedSyntax: .full,
                                                                          failurePolicy: .returnPartiallyParsedIfPossible)) else { return s }
        var out = ""
        var lastBlock: Int?
        var lastWasListItem = false
        var lastItem: Int?
        for run in a.runs {
            let intent = run.presentationIntent
            let block = intent?.components.first?.identity
            let isItem = intent?.components.contains { if case .listItem = $0.kind { return true } else { return false } } ?? false
            if let b = block, b != lastBlock, lastBlock != nil {
                out += (isItem && lastWasListItem) ? "\n" : "\n\n"
            }
            // The numbers of an ordered list are its text too.
            if block != lastBlock, let c = intent?.components, c.count > 1, case .listItem(let n) = c[1].kind, c.count > 2, case .orderedList = c[2].kind, c[1].identity != lastItem {
                lastItem = c[1].identity   // an item of two paragraphs has one number
                out += "\(n). "
            }
            if let b = block { lastBlock = b }
            lastWasListItem = isItem
            out += String(a[run.range].characters)
        }
        return out
    }
}

/// Each paragraph's base writing direction, set explicitly (.leftToRight / .rightToLeft) instead of being left .natural.
/// TextKit 1 resolves .natural anew for every laid-out line via CFAttributedStringGetStatisticalWritingDirections, which
/// walks attribute runs across the storage and hangs the main thread for minutes on large mixed-script pastes (monkey
/// matrix 2026-11-28: 54 s on paste, 252 s on resize). An explicit paragraph direction skips that pass completely while
/// preserving UBA P2/P3 RTL layout for Hebrew and Arabic paragraphs.
@MainActor enum Direction {
    static let ltr = style(.leftToRight)
    static let rtl = style(.rightToLeft)
    private static func style(_ d: NSWritingDirection) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.baseWritingDirection = d
        return (p.copy() as? NSParagraphStyle) ?? p
    }

    static func fix(_ s: NSTextStorage, around range: NSRange) {
        let str = s.mutableString
        guard str.length > 0 else { return }
        let at = min(range.location, str.length)
        let whole = str.paragraphRange(for: NSRange(location: at, length: min(range.length + 1, str.length - at)))
        var pending: (style: NSParagraphStyle, range: NSRange)?
        func flush() { if let p = pending { s.addAttribute(.paragraphStyle, value: p.style, range: p.range) }; pending = nil }
        paragraphs(str, whole) { para, rtl in
            let want = rtl ? Self.rtl : Self.ltr
            let target: NSRange
            if para.location >= range.location, NSMaxRange(para) <= NSMaxRange(range) {
                target = para
            } else if (s.attribute(.paragraphStyle, at: para.location, effectiveRange: nil) as? NSParagraphStyle)?
                        .baseWritingDirection == want.baseWritingDirection {
                target = NSIntersectionRange(para, range)
                guard target.length > 0 else { return }
            } else {
                target = para
            }
            if let p = pending, p.style === want, NSMaxRange(p.range) == target.location {
                pending = (want, NSRange(location: p.range.location, length: p.range.length + target.length))
            } else {
                flush()
                pending = (want, target)
            }
        }
        flush()
    }

    static func paragraphs(_ str: NSString, _ range: NSRange, _ body: (NSRange, Bool) -> Void) {
        let chunk = 16_384
        let buf = UnsafeMutablePointer<unichar>.allocate(capacity: chunk + 1)
        defer { buf.deallocate() }
        var start = range.location, i = range.location
        let end = NSMaxRange(range)
        var decided: Bool?
        var isolates = 0
        while i < end {
            let n = min(chunk, end - i)
            let extra = i + n < str.length ? 1 : 0
            str.getCharacters(buf, range: NSRange(location: i, length: n + extra))
            var k = 0
            while k < n {
                if decided != nil {
                    while k < n, buf[k] != 0x0A, buf[k] != 0x0D, buf[k] != 0x2029 { k += 1 }
                    if k == n { break }
                }
                let c = buf[k]
                if c == 0x0A || c == 0x0D || c == 0x2029 {
                    var len = k + 1
                    if c == 0x0D, k + 1 < n + extra, buf[k + 1] == 0x0A { len += 1 }
                    let paraEnd = i + len
                    body(NSRange(location: start, length: paraEnd - start), decided ?? false)
                    start = paraEnd; decided = nil; isolates = 0
                    k = len
                    continue
                }
                var step = 1
                if decided == nil {
                    var scalar = UInt32(c)
                    if UTF16.isLeadSurrogate(c), k + 1 < n + extra, UTF16.isTrailSurrogate(buf[k + 1]) {
                        scalar = 0x10000 + ((UInt32(c) - 0xD800) << 10) + (UInt32(buf[k + 1]) - 0xDC00)
                        step = 2
                    }
                    if scalar < 0x80 {
                        if isolates == 0, (scalar | 0x20) >= 0x61, (scalar | 0x20) <= 0x7A { decided = false }
                    } else {
                        switch u_charDirection(Int32(bitPattern: scalar)) {
                        case 19, 20, 21: isolates += 1                    // FSI, LRI, RLI
                        case 22: if isolates > 0 { isolates -= 1 }        // PDI
                        case 0: if isolates == 0 { decided = false }      // L
                        case 1, 13: if isolates == 0 { decided = true }   // R, AL
                        default: break
                        }
                    }
                }
                k += step
            }
            i += k
        }
        if start < end { body(NSRange(location: start, length: end - start), decided ?? false) }
    }
}

@_silgen_name("u_charDirection") private func u_charDirection(_ c: Int32) -> Int32
