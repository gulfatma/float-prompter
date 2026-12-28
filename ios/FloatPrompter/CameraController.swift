import AVFoundation
import Photos
import UIKit

/// Front-camera video recording (4K / HDR / HEVC when the iPhone supports it), saved to Photos.
final class CameraController: NSObject, ObservableObject {
    let session = AVCaptureSession()
    private let movieOutput = AVCaptureMovieFileOutput()
    private let queue = DispatchQueue(label: "fp.camera")
    private var videoDevice: AVCaptureDevice?
    private var configured = false
    private var coordinator: AVCaptureDevice.RotationCoordinator?
    private var previewObservation: NSKeyValueObservation?
    private weak var previewLayer: AVCaptureVideoPreviewLayer?

    @Published private(set) var isRecording = false
    @Published private(set) var recordStart: Date?
    @Published private(set) var formatLabel = ""
    @Published var problem: String?
    @Published var notice: String?
    /// The take that was just recorded, waiting for Keep / Retake / Delete.
    @Published var pendingRecording: URL?

    // MARK: start / stop

    func start(quality: VideoQuality, hdr: Bool) {
        requestAccess { [weak self] ok in
            guard let self else { return }
            guard ok else {
                self.problem = "Prompter needs the camera and microphone. Turn both on in iPhone Settings → Prompter."
                return
            }
            self.queue.async {
                self.configure(quality: quality, hdr: hdr)
                if !self.session.isRunning { self.session.startRunning() }
                DispatchQueue.main.async { self.setupRotation() }
            }
        }
    }

    func reconfigure(quality: VideoQuality, hdr: Bool) {
        queue.async {
            guard !self.movieOutput.isRecording else { return }
            self.configure(quality: quality, hdr: hdr)
        }
    }

    func stop() {
        queue.async {
            if self.movieOutput.isRecording { self.movieOutput.stopRecording() }
            if self.session.isRunning { self.session.stopRunning() }
            // back to the floating-window audio setup
            let s = AVAudioSession.sharedInstance()
            try? s.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
            try? s.setActive(true)
        }
    }

    private func requestAccess(_ done: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .video) { video in
            AVCaptureDevice.requestAccess(for: .audio) { audio in
                DispatchQueue.main.async { done(video && audio) }
            }
        }
    }

    // MARK: configuration (camera queue)

    private func configure(quality: VideoQuality, hdr: Bool) {
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        if !configured {
            session.sessionPreset = .inputPriority
            session.automaticallyConfiguresCaptureDeviceForWideColor = false
            let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
                ?? AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInTrueDepthCamera, .builtInUltraWideCamera],
                                                    mediaType: .video, position: .front).devices.first
            guard let device, let videoIn = try? AVCaptureDeviceInput(device: device), session.canAddInput(videoIn) else {
                report("The front camera could not be opened.")
                return
            }
            session.addInput(videoIn)
            videoDevice = device
            if let mic = AVCaptureDevice.default(for: .audio),
               let audioIn = try? AVCaptureDeviceInput(device: mic),
               session.canAddInput(audioIn) {
                session.addInput(audioIn)
            }
            if session.canAddOutput(movieOutput) { session.addOutput(movieOutput) }
            configured = true
        }

        guard let device = videoDevice else { return }
        var label = ""
        if let best = Self.bestFormat(device, quality: quality, hdr: hdr) {
            do {
                try device.lockForConfiguration()
                device.activeFormat = best.format
                let d = CMTime(value: 1, timescale: CMTimeScale(best.fps))
                device.activeVideoMinFrameDuration = d
                device.activeVideoMaxFrameDuration = d
                var hdrOn = false
                if hdr && best.format.supportedColorSpaces.contains(.HLG_BT2020) {
                    device.activeColorSpace = .HLG_BT2020
                    hdrOn = true
                } else if best.format.supportedColorSpaces.contains(.P3_D65) {
                    device.activeColorSpace = .P3_D65
                } else {
                    device.activeColorSpace = .sRGB
                }
                device.unlockForConfiguration()
                let res = best.width >= 3840 ? "4K" : "\(best.height)p"
                label = "\(res) · \(Int(best.fps)) fps" + (hdrOn ? " · HDR" : "")
            } catch {
                report("Could not change the camera setting: \(error.localizedDescription)")
            }
        }

        if let c = movieOutput.connection(with: .video) {
            if movieOutput.availableVideoCodecTypes.contains(.hevc) {
                movieOutput.setOutputSettings([AVVideoCodecKey: AVVideoCodecType.hevc], for: c)
            }
            if c.isVideoStabilizationSupported {
                c.preferredVideoStabilizationMode = .auto
            }
        }
        DispatchQueue.main.async { self.formatLabel = label }
    }

    /// Picks the sharpest 16:9 format that reaches the wanted frame rate (prefers 10-bit HDR when asked).
    private static func bestFormat(_ device: AVCaptureDevice, quality: VideoQuality, hdr: Bool)
        -> (format: AVCaptureDevice.Format, fps: Double, width: Int32, height: Int32)? {
        var best: (format: AVCaptureDevice.Format, fps: Double, width: Int32, height: Int32)?
        var bestScore = Int.min
        for f in device.formats {
            let dims = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            guard dims.width <= quality.maxWidth, dims.height > 0 else { continue }
            let ratio = Double(dims.width) / Double(dims.height)
            guard abs(ratio - 16.0 / 9.0) < 0.02 else { continue }
            let maxFps = f.videoSupportedFrameRateRanges.map { $0.maxFrameRate }.max() ?? 0
            let fps = min(quality.fps, maxFps)
            guard fps >= 24 else { continue }
            let tenBit = f.supportedColorSpaces.contains(.HLG_BT2020)
            var score = Int(dims.width) * Int(dims.height) * 100
            if fps >= quality.fps { score += 50 }
            if tenBit == hdr { score += 20 }
            if !f.isVideoBinned { score += 5 }
            if score > bestScore {
                bestScore = score
                best = (f, fps, dims.width, dims.height)
            }
        }
        return best
    }

    // MARK: preview & rotation (main thread)

    func attach(previewLayer: AVCaptureVideoPreviewLayer) {
        previewLayer.session = session
        previewLayer.videoGravity = .resizeAspectFill
        self.previewLayer = previewLayer
        setupRotation()
    }

    private func setupRotation() {
        guard coordinator == nil, let device = videoDevice, let layer = previewLayer else { return }
        let c = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: layer)
        coordinator = c
        previewObservation = c.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak self] c, _ in
            let angle = c.videoRotationAngleForHorizonLevelPreview
            DispatchQueue.main.async {
                if let conn = self?.previewLayer?.connection, conn.isVideoRotationAngleSupported(angle) {
                    conn.videoRotationAngle = angle
                }
            }
        }
    }

    // MARK: recording

    func startRecording(mirror: Bool) {
        let angle = coordinator?.videoRotationAngleForHorizonLevelCapture ?? 90
        queue.async {
            guard !self.movieOutput.isRecording, let c = self.movieOutput.connection(with: .video) else { return }
            if c.isVideoRotationAngleSupported(angle) { c.videoRotationAngle = angle }
            if c.isVideoMirroringSupported {
                c.automaticallyAdjustsVideoMirroring = false
                c.isVideoMirrored = mirror
            }
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("Prompter-\(UUID().uuidString).mov")
            self.movieOutput.startRecording(to: url, recordingDelegate: self)
        }
    }

    func stopRecording() {
        queue.async {
            if self.movieOutput.isRecording { self.movieOutput.stopRecording() }
        }
    }

    private func report(_ text: String) {
        DispatchQueue.main.async { self.problem = text }
    }

    /// Keep: save the take to Photos.
    func keep(_ url: URL) {
        pendingRecording = nil
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                self.report("Prompter is not allowed to save to Photos. In iPhone Settings → Prompter → Photos, choose \"Add Photos Only\".")
                return
            }
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.shouldMoveFile = true
                request.addResource(with: .video, fileURL: url, options: options)
            }) { success, error in
                DispatchQueue.main.async {
                    if success {
                        self.notice = "✓ Saved to Photos"
                    } else {
                        self.problem = "The video was not saved: \(error?.localizedDescription ?? "unknown error")"
                    }
                }
            }
        }
    }
}

extension CameraController {
    /// Retake or Delete: throw the take away.
    func discard(_ url: URL) {
        pendingRecording = nil
        try? FileManager.default.removeItem(at: url)
    }
}

extension CameraController: AVCaptureFileOutputRecordingDelegate {
    func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL, from connections: [AVCaptureConnection]) {
        DispatchQueue.main.async {
            self.isRecording = true
            self.recordStart = Date()
        }
    }

    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
                    from connections: [AVCaptureConnection], error: Error?) {
        DispatchQueue.main.async {
            self.isRecording = false
            self.recordStart = nil
        }
        var ok = error == nil
        if let e = error as NSError?, let finished = e.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool {
            ok = finished
        }
        guard ok else {
            report("The recording stopped with a problem: \(error?.localizedDescription ?? "")")
            return
        }
        DispatchQueue.main.async { self.pendingRecording = outputFileURL }
    }
}

// MARK: - Preview view

final class CameraPreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}
