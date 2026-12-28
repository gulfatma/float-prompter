import AVKit
import AVFoundation
import CoreMedia
import CoreMotion
import UIKit

/// Drives the prompter: draws frames ~30 times a second into a display layer,
/// and shows that layer as a Picture-in-Picture (floating) window.
final class PrompterEngine: NSObject, ObservableObject {
    let displayLayer = AVSampleBufferDisplayLayer()

    @Published private(set) var isPlaying = false
    @Published private(set) var isPiPActive = false
    @Published private(set) var pipPossible = false
    @Published private(set) var isLandscape = false
    @Published private(set) var totalSeconds: Double = 0
    @Published var message: String?

    private var timebase: CMTimebase!
    private var pip: AVPictureInPictureController?
    private var possibleObservation: NSKeyValueObservation?
    private var timer: DispatchSourceTimer?
    private let frames = FrameMaker()
    private let motion = CMMotionManager()

    private var scriptID: UUID?
    private(set) var layout: PrompterLayout?
    private(set) var timing: Timing?
    /// While the in-app camera is open, the floating-window layer is not drawn (saves power).
    var renderingPaused = false
    private var settings = PrompterSettings()

    /// 0 = vertical, 90 / -90 = horizontal (which way the phone is turned)
    private var rotation = 0
    private var lastLandscapeRotation = 90
    private var pendingRotation = 0
    private var pendingCount = 0
    private var dirty = true

    override init() {
        super.init()
        var tb: CMTimebase?
        CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault,
                                        sourceClock: CMClockGetHostTimeClock(),
                                        timebaseOut: &tb)
        timebase = tb
        CMTimebaseSetTime(timebase, time: .zero)
        CMTimebaseSetRate(timebase, rate: 0)

        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = UIColor.black.cgColor
        displayLayer.controlTimebase = timebase

        if motion.isAccelerometerAvailable {
            motion.accelerometerUpdateInterval = 0.15
            motion.startAccelerometerUpdates()
        }
        setupPiP()
        startTimer()
    }

    // MARK: content

    func load(script: Script, settings: PrompterSettings, keepTime: Bool = false) {
        let sameScript = script.id == scriptID
        let oldTiming = timing
        let oldT = currentTime
        scriptID = script.id
        self.settings = settings
        layout = PrompterLayout(text: script.text, linesVisible: settings.linesVisible)
        if let layout { timing = Timing(layout: layout, settings: settings) }
        totalSeconds = timing?.total ?? 0
        if !(sameScript && keepTime) {
            pauseInternal()
            setTime(0)
        } else if let old = oldTiming, let new = timing, oldT > old.start {
            // keep the same place in the script when speed or lines change
            let progress = min(1, (oldT - old.start) / max(0.001, old.speak))
            setTime(min(new.start + progress * new.speak, totalSeconds))
        } else {
            setTime(min(oldT, totalSeconds))
        }
        dirty = true
        pip?.invalidatePlaybackState()
    }

    // MARK: playback

    /// Our own clock (does not depend on the display layer's timebase).
    private var baseTime: Double = 0
    private var playStartedAt: CFTimeInterval?

    var currentTime: Double {
        if let start = playStartedAt { return baseTime + (CACurrentMediaTime() - start) }
        return baseTime
    }

    func togglePlay() { isPlaying ? pause() : play() }

    func play() {
        guard timing != nil else { return }
        if currentTime >= totalSeconds - 0.05 { setTime(0) }
        baseTime = currentTime
        playStartedAt = CACurrentMediaTime()
        CMTimebaseSetTime(timebase, time: CMTime(seconds: baseTime, preferredTimescale: 600))
        CMTimebaseSetRate(timebase, rate: 1)
        isPlaying = true
        dirty = true
        pip?.invalidatePlaybackState()
    }

    func pause() {
        pauseInternal()
        pip?.invalidatePlaybackState()
    }

    private func pauseInternal() {
        baseTime = currentTime
        playStartedAt = nil
        CMTimebaseSetRate(timebase, rate: 0)
        CMTimebaseSetTime(timebase, time: CMTime(seconds: baseTime, preferredTimescale: 600))
        isPlaying = false
        dirty = true
    }

    func restart() {
        pauseInternal()
        setTime(0)
        pip?.invalidatePlaybackState()
    }

    /// Jump to an exact time (used when the text is dragged with a finger).
    func scrub(to t: Double) {
        setTime(min(max(0, t), totalSeconds))
        dirty = true
        pip?.invalidatePlaybackState()
    }

    func seek(by seconds: Double) {
        setTime(min(max(0, currentTime + seconds), totalSeconds))
        dirty = true
        pip?.invalidatePlaybackState()
    }

    private func setTime(_ t: Double) {
        baseTime = t
        if playStartedAt != nil { playStartedAt = CACurrentMediaTime() }
        CMTimebaseSetTime(timebase, time: CMTime(seconds: t, preferredTimescale: 600))
    }

    // MARK: floating window

    private func setupPiP() {
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            message = "This iPhone does not support floating windows."
            return
        }
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: displayLayer,
                                                                playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        possibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] c, _ in
            DispatchQueue.main.async { self?.pipPossible = c.isPictureInPicturePossible }
        }
        pip = controller
    }

    func togglePiP() {
        guard let pip else { return }
        if pip.isPictureInPictureActive {
            pip.stopPictureInPicture()
        } else {
            message = nil
            pip.startPictureInPicture()
        }
    }

    // MARK: keep running in background

    /// A silent, looping sound while the floating window is open, so iOS keeps the app
    /// running (and drawing text) while the Camera app is in front. Mixes with other audio.
    private var silentPlayer: AVAudioPlayer?

    private func setKeepAlive(_ on: Bool) {
        if on {
            if silentPlayer == nil {
                silentPlayer = try? AVAudioPlayer(data: Self.silentWAV())
                silentPlayer?.numberOfLoops = -1
                silentPlayer?.volume = 0
            }
            try? AVAudioSession.sharedInstance().setActive(true)
            silentPlayer?.play()
        } else {
            silentPlayer?.stop()
        }
    }

    private static func silentWAV(seconds: Int = 1, rate: Int = 8000) -> Data {
        let dataSize = seconds * rate * 2
        var d = Data()
        func u32(_ v: Int) { var x = UInt32(v).littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        func u16(_ v: Int) { var x = UInt16(v).littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + dataSize)
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(dataSize)
        d.append(Data(count: dataSize))
        return d
    }

    // MARK: frame loop

    private func startTimer() {
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now(), repeating: 1.0 / 30.0)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    private func tick() {
        guard let layout, let timing else { return }
        var t = currentTime
        if isPlaying && t >= timing.total {
            t = timing.total
            pauseInternal()
            setTime(t)
            pip?.invalidatePlaybackState()
        }
        updateRotation()
        if renderingPaused { return }
        guard isPlaying || dirty else { return }
        dirty = false
        render(layout: layout, timing: timing, t: t)
    }

    private func render(layout: PrompterLayout, timing: Timing, t: Double) {
        let LW = Int(PrompterLayout.LW), LH = Int(PrompterLayout.LH)
        let rot = rotation
        let w = rot == 0 ? LW : LH
        let h = rot == 0 ? LH : LW
        let playing = isPlaying
        let mirror = settings.mirror
        guard let sb = frames.make(width: w, height: h, draw: { ctx in
            if rot == 90 {
                ctx.translateBy(x: CGFloat(w), y: 0)
                ctx.rotate(by: .pi / 2)
            } else if rot == -90 {
                ctx.translateBy(x: 0, y: CGFloat(h))
                ctx.rotate(by: -.pi / 2)
            }
            layout.draw(in: ctx, t: t, timing: timing, playing: playing, mirror: mirror)
        }) else { return }

        let renderer = displayLayer.sampleBufferRenderer
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            renderer.flush()
        }
        renderer.enqueue(sb)
    }

    /// Uses the accelerometer, so it keeps working while the Camera app is in front.
    private func updateRotation() {
        var desired = rotation
        let a = motion.accelerometerData?.acceleration
        switch settings.orientation {
        case .vertical:
            desired = 0
        case .horizontal:
            if let a, abs(a.x) > 0.5 { lastLandscapeRotation = a.x < 0 ? 90 : -90 }
            desired = lastLandscapeRotation
        case .auto:
            if let a {
                if abs(a.x) > 0.65 && abs(a.x) > abs(a.y) {
                    desired = a.x < 0 ? 90 : -90
                } else if abs(a.y) > 0.65 && abs(a.y) > abs(a.x) {
                    desired = 0
                }
            }
        }
        if desired == rotation {
            pendingCount = 0
            return
        }
        // wait ~0.4 s of steady position before switching (avoids flicker)
        if desired != pendingRotation { pendingRotation = desired; pendingCount = 0 }
        pendingCount += 1
        let needed = settings.orientation == .auto ? 12 : 1
        if pendingCount >= needed {
            rotation = desired
            if desired != 0 { lastLandscapeRotation = desired }
            isLandscape = desired != 0
            pendingCount = 0
            displayLayer.sampleBufferRenderer.flush()
            dirty = true
        }
    }
}

// MARK: - PiP delegates

extension PrompterEngine: AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        isPiPActive = true
        setKeepAlive(true)
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        isPiPActive = false
        setKeepAlive(false)
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        message = "Floating window could not start: \(error.localizedDescription)"
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        completionHandler(true)
    }
}

extension PrompterEngine: AVPictureInPictureSampleBufferPlaybackDelegate {
    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, setPlaying playing: Bool) {
        playing ? play() : pause()
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: CMTime(seconds: max(1, totalSeconds), preferredTimescale: 600))
    }

    func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        !isPlaying
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    didTransitionToRenderSize newRenderSize: CMVideoDimensions) {
        dirty = true
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    skipByInterval skipInterval: CMTime,
                                    completion completionHandler: @escaping () -> Void) {
        seek(by: skipInterval.seconds)
        completionHandler()
    }
}
