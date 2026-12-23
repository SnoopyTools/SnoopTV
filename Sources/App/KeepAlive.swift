import AVFoundation

/// Keeps SnoopTV running in the background by playing silence, while it's recording or standing by for a schedule.
@MainActor
final class KeepAlive {
    private var player: AVAudioPlayer?
    private var wanted = false
    /// True while a video is on screen, which needs the audio to itself
    var videoPlaying = false { didSet { if oldValue != videoPlaying { configure() } } }

    init() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard raw == AVAudioSession.InterruptionType.ended.rawValue else { return }
            Task { @MainActor in self?.restart() }
        }
        nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.player = nil; self?.restart() }
        }
    }

    func set(_ on: Bool) {
        // Checked every few seconds, so silence that was stopped by a call or another app comes back
        if on == wanted && (!on || player?.isPlaying == true) { return }
        wanted = on
        if on { restart() } else { player?.stop() }
    }

    private func configure() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: videoPlaying ? .moviePlayback : .default, options: videoPlaying ? [] : [.mixWithOthers])
        try? s.setActive(true)
    }

    private func restart() {
        guard wanted else { return }
        configure()
        if player == nil {
            player = try? AVAudioPlayer(data: Self.silence)
            player?.numberOfLoops = -1
            player?.volume = 0.01
        }
        player?.play()
    }

    /// Ten seconds of silence as a WAV file
    private static let silence: Data = {
        let rate: UInt32 = 8000, bytes = rate * 2 * 10
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + bytes); d.append(contentsOf: Array("WAVEfmt ".utf8))
        u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(bytes)
        d.append(Data(count: Int(bytes)))
        return d
    }()
}
