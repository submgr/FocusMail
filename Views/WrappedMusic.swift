import AVFoundation

/// Background music for Inbox Wrapped that reacts to swiping between stories.
///
/// Chain: player → EQ (low-pass + high-pass) → reverb → output.
/// - Between two stories (while dragging or animating) the music gets muffled, a bit roomier
///   and slightly quieter, like it's behind a door; it opens up again when a story lands.
/// - Over the whole story it builds up: early slides are filtered and thinner,
///   the last slide gets the full bass and brightness.
@MainActor
final class WrappedMusic {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let eq = AVAudioUnitEQ(numberOfBands: 2)
    private let reverb = AVAudioUnitReverb()
    private var file: AVAudioFile?
    private var timer: Timer?
    private var running = false
    /// Bumped on every start/stop so stale loop callbacks are ignored.
    private var generation = 0

    // Targets set by the UI, and smoothed current values sent to the audio units.
    private var target = Mix(volume: 0, lowPass: 6000, highPass: 140, wet: 6)
    private var current = Mix(volume: 0, lowPass: 6000, highPass: 140, wet: 6)
    private var muted = false
    private var progress: Double = 0
    private var count = 1

    private struct Mix { var volume, lowPass, highPass, wet: Double }

    init() {
        let lp = eq.bands[0]
        lp.filterType = .lowPass
        lp.bypass = false
        let hp = eq.bands[1]
        hp.filterType = .highPass
        hp.bypass = false
        reverb.loadFactoryPreset(.mediumRoom)

        engine.attach(player)
        engine.attach(eq)
        engine.attach(reverb)
        file = Self.url.flatMap { try? AVAudioFile(forReading: $0) }
        let format = file?.processingFormat
        engine.connect(player, to: eq, format: format)
        engine.connect(eq, to: reverb, format: format)
        engine.connect(reverb, to: engine.mainMixerNode, format: format)
        apply()
    }

    // MARK: Control

    func start(muted: Bool) {
        guard !running, let file else { return }
        self.muted = muted
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            try engine.start()
        } catch {
            return
        }
        running = true
        generation += 1
        player.stop()  // clear anything left from a quick close/reopen
        current.volume = 0
        player.scheduleFile(file, at: nil)  // two copies queued → gapless loop
        scheduleLoop()
        player.play()
        retarget()
        startTimer()
    }

    func stop() {
        guard running else { return }
        running = false
        generation += 1
        target.volume = 0
        // Short fade out, then release the audio session so other apps' music resumes.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            guard !running else { return }
            timer?.invalidate()
            timer = nil
            player.stop()
            engine.stop()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    /// App went to background / came back.
    func pause() {
        guard running else { return }
        player.pause()
        engine.pause()
    }

    func resume() {
        guard running else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        try? engine.start()
        player.play()
    }

    func setMuted(_ value: Bool) {
        muted = value
        retarget()
    }

    /// `progress`: fractional story index from the scroll position (1.5 = halfway between 2nd and 3rd).
    func update(progress: Double, count: Int) {
        self.progress = progress
        self.count = max(count, 1)
        retarget()
    }

    // MARK: Mixing

    private func retarget() {
        let p = min(max(progress, 0), Double(count - 1))
        // 0 on a story, 1 exactly halfway between two.
        let between = min(1, abs(p - p.rounded()) * 2)
        let swipe = 1 - pow(1 - between, 2)  // ease out: reacts as soon as you start dragging
        // 0 on the first story, 1 on the last.
        let arc = count > 1 ? p / Double(count - 1) : 1

        let baseLowPass = 5500 * pow(20000 / 5500, arc)   // brighter as the story goes on
        let baseHighPass = 140 * pow(25 / 140, arc)        // fuller bass as the story goes on
        target.lowPass = baseLowPass * pow(900 / baseLowPass, swipe)
        target.highPass = baseHighPass + 160 * swipe
        target.wet = 6 + 30 * swipe
        target.volume = muted ? 0 : (0.85 + 0.15 * arc) * (1 - 0.25 * swipe)
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        // Fade-in is slower than the swipe reaction.
        let k = current.volume < target.volume && current.volume < 0.3 ? 0.04 : 0.18
        current.volume += (target.volume - current.volume) * k
        // Filters move in log space so sweeps sound even.
        current.lowPass = exp(log(current.lowPass) + (log(target.lowPass) - log(current.lowPass)) * 0.2)
        current.highPass = exp(log(current.highPass) + (log(target.highPass) - log(current.highPass)) * 0.2)
        current.wet += (target.wet - current.wet) * 0.15
        apply()
    }

    private func apply() {
        eq.bands[0].frequency = Float(current.lowPass)
        eq.bands[1].frequency = Float(current.highPass)
        reverb.wetDryMix = Float(current.wet)
        player.volume = Float(current.volume)
    }

    // MARK: Looping

    private func scheduleLoop() {
        guard let file else { return }
        let gen = generation
        player.scheduleFile(file, at: nil, completionCallbackType: .dataConsumed) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.running, self.generation == gen else { return }
                self.scheduleLoop()
            }
        }
    }

    private static var url: URL? {
        let name = "WrappedMusic", ext = "m4a"
        if let url = Bundle.main.url(forResource: name, withExtension: ext) { return url }
        for bundleURL in Bundle.main.urls(forResourcesWithExtension: "bundle", subdirectory: nil) ?? [] {
            if let url = Bundle(url: bundleURL)?.url(forResource: name, withExtension: ext) { return url }
        }
        return Bundle.allBundles.lazy.compactMap { $0.url(forResource: name, withExtension: ext) }.first
    }
}
