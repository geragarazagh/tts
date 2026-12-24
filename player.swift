// Playback: AVAudioPlayerNode -> output, fed in short buffers from a Speech while its sentences are still being spoken.
// The place is a part (sentence) and a frame inside its slot (its speech, then the pause after it); the time shown is
// the slots before it plus that frame, exact for what is spoken and estimated for the rest.

import AVFoundation
import CoreAudio

@MainActor final class Player {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: Double(Speech.rate), channels: 1)!
    private(set) var speech: Speech?
    private(set) var part = 0, frame = 0            // where it is when not playing, and where the node started
    private(set) var isPlaying = false
    private(set) var isWaiting = false               // playing, but the next sound is still being spoken
    private var segments: [(start: Int, part: Int, frame: Int, count: Int)] = []   // what the node got, in its samples
    /// The place at the last tick: when the output goes, the node's clock goes with it and cannot say.
    private var known: (part: Int, frame: Int)?
    private var cursor = (part: 0, frame: 0)        // the next sound to hand to the node
    private var scheduled = 0                        // node samples handed over
    private var timer: Timer?
    var onChange: (() -> Void)?
    var onEnd: (() -> Void)?
    var onOutputLost: (() -> Void)?
    var onError: ((String) -> Void)?

    init() {
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.outputChanged() }
        }
    }

    var volume: Float { get { engine.mainMixerNode.outputVolume } set { engine.mainMixerNode.outputVolume = newValue } }

    /// A new speech, from part `p` (its start). `speak` false: it waits there, and nothing is spoken before Play.
    func load(_ s: Speech?, part p: Int = 0, speak: Bool = true) {
        stopNode()
        speech = s
        ended = false
        part = max(0, min(p, (s?.parts.count ?? 1) - 1)); frame = 0
        if speak || isPlaying { s?.listen(from: part) } else { s?.askUsual() }   // the pauses alone, for the time shown
        if isPlaying { startNode() }
        onChange?()
    }

    /// Where it is now: part and frame in that part's slot.
    var position: (part: Int, frame: Int) {
        guard isPlaying, !isWaiting, let t = node.lastRenderTime, t.isSampleTimeValid,
              let p = node.playerTime(forNodeTime: t) else { return (part, frame) }
        let at = min(max(0, Int(p.sampleTime)), scheduled)
        guard let seg = segments.last(where: { $0.start <= at }) else { return (part, frame) }
        return (seg.part, seg.frame + min(at - seg.start, seg.count))
    }

    // MARK: time

    func time(_ pos: (part: Int, frame: Int)) -> Int {
        guard let s = speech else { return 0 }
        var t = 0
        for q in 0..<min(pos.part, s.parts.count) { t += s.slot(q) }
        return t + pos.frame
    }
    var now: Int { time(position) }
    var total: Int { speech?.totalFrames ?? 0 }

    // MARK: control

    func play() {
        guard let s = speech, !s.parts.isEmpty else { return }
        s.listen(from: part)
        isPlaying = true
        ended = false
        startNode()
        guard isPlaying else { onChange?(); return }   // the output did not start: said by onError
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        onChange?()
    }

    func pause() {
        let p = position
        part = p.part; frame = p.frame
        isPlaying = false
        isWaiting = false
        stopNode()
        timer?.invalidate(); timer = nil
        engine.pause()
        onChange?()
    }

    /// Forward never goes past what is spoken, and nothing is before a new voice or speed is heard.
    var canGoForward: Bool { speech.map { $0.available(position.part) > 0 } ?? false }

    func toggle() { isPlaying ? pause() : play() }

    func seek(part p: Int, frame f: Int) {
        guard let s = speech else { return }
        part = max(0, min(p, s.parts.count - 1)); frame = max(0, f)
        s.listen(from: part)
        if isPlaying { startNode() }
        onChange?()
    }

    /// Seconds back or forward as heard. Over sentences not spoken yet at this speed back goes by their estimate, and
    /// lands at the start of the one where the seconds are up;
    /// forward never goes past what is spoken.
    func skip(seconds: Double) {
        guard let s = speech else { return }
        // Played to its end it stands at the start again; back from there is back from the end.
        let atEnd = ended && seconds < 0 && !isPlaying && part == 0 && frame == 0
        let here = atEnd ? (part: s.parts.count - 1, frame: s.slot(s.parts.count - 1)) : position
        ended = false
        var p = here.part, f = here.frame + Int(seconds * Double(Speech.rate))
        while f < 0 && p > 0 {
            p -= 1
            f += s.slot(p)
            if !s.isDone(p), f >= 0 { f = 0 }
        }
        f = max(0, f)
        while p < s.parts.count {
            let len = s.isDone(p) ? s.slot(p) : (p == here.part ? s.available(p) : 0)
            if s.isFailed(p) { p += 1; continue }
            if f < len || !s.isDone(p) { f = min(f, max(0, s.available(p) - 1)); break }
            f -= len; p += 1
        }
        if p >= s.parts.count {   // past the end: its last second, not the start of the text
            guard let last = s.parts.indices.last(where: { !s.isFailed($0) }) else { finish(); return }
            let near = max(0, s.available(last) - Speech.rate)
            seek(part: last, frame: here.part == last ? max(here.frame, near) : near)
            return
        }
        seek(part: p, frame: f)
    }

    // MARK: the node

    private func startNode() {
        stopNode()
        known = nil
        cursor = (part, frame)
        scheduled = 0
        segments = []
        isWaiting = false
        if !engine.isRunning {
            engine.prepare()
            do { try engine.start() } catch { isPlaying = false; onError?(error.localizedDescription); return }
            device = engine.outputNode.auAudioUnit.deviceID
        }
        topUp()
        if scheduled > 0 { node.play() } else { isWaiting = true }
    }

    private func stopNode() {
        node.stop()
        node.reset()
    }

    private var ended = false   // it stands at the start because it has played to its end

    private func finish() {
        ended = true
        isPlaying = false
        isWaiting = false
        stopNode()
        timer?.invalidate(); timer = nil
        engine.pause()
        part = 0; frame = 0
        speech?.listen(from: 0)
        onChange?()
        onEnd?()
    }

    /// Keeps about a second queued, in buffers of up to a quarter of a second: speech while it is there, then the
    /// pause after the sentence (once the sentence is whole), then the next sentence.
    private func topUp() {
        guard let s = speech else { return }
        let block = Speech.rate / 4
        var heard = 0
        if let t = node.lastRenderTime, t.isSampleTimeValid, let pt = node.playerTime(forNodeTime: t) { heard = max(0, Int(pt.sampleTime)) }
        while scheduled - heard < Speech.rate && cursor.part < s.parts.count {
            let p = cursor.part
            if s.isFailed(p) { cursor = (p + 1, 0); continue }
            let have = s.available(p)
            var n = 0
            guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(block)) else { return }
            if cursor.frame < have {
                n = s.read(p, at: cursor.frame, count: min(block, have - cursor.frame), into: buf.floatChannelData![0])
                if n <= 0 { break }
            } else if s.isDone(p) && s.gapKnown(after: p) {
                let end = have + s.gap(after: p)
                if cursor.frame >= end { cursor = (p + 1, 0); continue }
                n = min(block, end - cursor.frame)
                memset(buf.floatChannelData![0], 0, n * 4)
            } else { break }
            buf.frameLength = AVAudioFrameCount(n)
            node.scheduleBuffer(buf, completionHandler: nil)
            segments.append((scheduled, p, cursor.frame, n))
            if segments.count > 64 { segments.removeFirst(segments.count - 64) }
            scheduled += n
            cursor.frame += n
        }
    }

    private func tick() {
        guard isPlaying, let s = speech else { return }
        if isWaiting {
            // goes on once a little sound is there (or the sentence is whole)
            let p = part
            if p >= s.parts.count { finish(); return }
            if s.isFailed(p) { part = p + 1; frame = 0; startNode(); onChange?(); return }
            let have = s.available(p)
            if s.isDone(p) || have - frame >= Speech.rate / 10 {   // Siri hands its buffers over far faster than real time
                if s.isDone(p) && s.gapKnown(after: p) && frame >= have + s.gap(after: p) { part = p + 1; frame = 0 }
                startNode()
            }
            onChange?()
            return
        }
        let pos = position
        if let t = node.lastRenderTime, t.isSampleTimeValid, node.playerTime(forNodeTime: t) != nil { known = pos }   // told by the clock
        if pos.part != s.listener { s.listen(from: pos.part) }
        if cursor.part >= s.parts.count, let t = node.lastRenderTime, let pt = node.playerTime(forNodeTime: t), Int(pt.sampleTime) >= scheduled {
            finish(); return
        }
        topUp()
        if let t = node.lastRenderTime, let pt = node.playerTime(forNodeTime: t), Int(pt.sampleTime) >= scheduled {
            // ran dry: the voice is behind
            part = cursor.part; frame = cursor.frame
            stopNode()
            isWaiting = true
        }
        onChange?()
    }

    private func outputChanged() {
        // Another output: the engine stops. Headphones put on: carry on from where it was. Headphones gone: stay paused, as
        // Apple's players do, or a private text would go on over the loudspeaker.
        let playing = isPlaying, pos = playing ? known ?? position : position
        isPlaying = false
        stopNode()
        part = pos.part; frame = pos.frame
        if playing, Self.isThere(device), !Self.isLoudspeaker(Self.output()) || Self.isLoudspeaker(device) { play(); return }
        timer?.invalidate(); timer = nil
        isWaiting = false
        onChange?()
        if playing { onOutputLost?() }
    }

    /// What it plays through since the engine started.
    var device = AudioDeviceID(0)
    private static func ask(_ d: AudioObjectID, _ what: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var v: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        var a = AudioObjectPropertyAddress(mSelector: what, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        return AudioObjectGetPropertyData(d, &a, 0, nil, &size, &v) == noErr ? v : nil
    }
    private static func isThere(_ d: AudioDeviceID) -> Bool { ask(d, kAudioDevicePropertyDeviceIsAlive) ?? 0 != 0 }
    static func output() -> AudioDeviceID { ask(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice) ?? 0 }
    /// The Mac's own loudspeaker: headphones given to the phone are still «there», yet the sound would go on here.
    static func isLoudspeaker(_ d: AudioDeviceID) -> Bool { ask(d, kAudioDevicePropertyDataSource, kAudioObjectPropertyScopeOutput) == 0x6973_706B }   // 'ispk'

    func shutDown() {
        timer?.invalidate(); timer = nil
        stopNode()
        engine.stop()
    }
}
