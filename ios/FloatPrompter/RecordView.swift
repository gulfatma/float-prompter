import SwiftUI
import AVFoundation

struct CameraPreview: UIViewRepresentable {
    let camera: CameraController

    func makeUIView(context: Context) -> CameraPreviewView {
        let v = CameraPreviewView()
        v.backgroundColor = .black
        camera.attach(previewLayer: v.previewLayer)
        return v
    }

    func updateUIView(_ uiView: CameraPreviewView, context: Context) {}
}

/// The scrolling text, drawn live (same drawing as the floating window).
struct PromptBox: View {
    @ObservedObject var engine: PrompterEngine
    let mirror: Bool

    var body: some View {
        TimelineView(.animation) { timeline in
            PromptFrame(engine: engine, mirror: mirror, date: timeline.date)
        }
    }
}

/// One frame. `date` changes every screen refresh, which makes SwiftUI redraw it.
private struct PromptFrame: View {
    let engine: PrompterEngine
    let mirror: Bool
    let date: Date

    var body: some View {
        let t = engine.currentTime
        let playing = engine.isPlaying
        return Canvas { ctx, size in
                _ = date
                guard let layout = engine.layout, let timing = engine.timing else { return }
                ctx.withCGContext { cg in
                    UIGraphicsPushContext(cg)
                    cg.scaleBy(x: size.width / PrompterLayout.LW, y: size.height / PrompterLayout.LH)
                    layout.draw(in: cg, t: t, timing: timing, playing: playing, mirror: mirror,
                                background: UIColor(white: 0, alpha: 0.82))
                    UIGraphicsPopContext()
                }
            }
    }
}

struct RecordView: View {
    let script: Script
    @EnvironmentObject var store: ScriptStore
    @EnvironmentObject var engine: PrompterEngine
    @Environment(\.dismiss) private var dismiss
    @StateObject private var camera = CameraController()

    @State private var offset: CGSize = .zero
    @State private var dragBase: CGSize = .zero
    @State private var scale: CGFloat = 1
    @State private var scaleBase: CGFloat = 1
    @State private var waitingForCountdown = false
    @State private var scrubStart: Double?
    @State private var scrubWasPlaying = false
    @State private var showNotice = false

    private let ticker = Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()

    private var busy: Bool { camera.isRecording || waitingForCountdown }

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            let baseWidth = min(landscape ? geo.size.width * 0.5 : geo.size.width - 24, 560)
            let w = min(max(baseWidth * scale, 180), geo.size.width - 8)

            ZStack(alignment: .top) {
                Color.black.ignoresSafeArea()
                CameraPreview(camera: camera).ignoresSafeArea()

                // floating text window:
                //  finger up/down on the text = scroll the text, tap = play/pause,
                //  ✥ handle = move the window, pinch = resize
                VStack(spacing: 6) {
                    PromptBox(engine: engine, mirror: store.settings.mirror)
                        .frame(width: w, height: w * 9 / 16)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .overlay(RoundedRectangle(cornerRadius: 16).stroke(promptYellow.opacity(0.7), lineWidth: 1.5))
                        .contentShape(Rectangle())
                        .onTapGesture { engine.togglePlay() }
                        .gesture(scrollTextGesture(boxHeight: w * 9 / 16))
                        .overlay(alignment: .bottomTrailing) { moveHandle }
                    boxControls
                }
                .offset(offset)
                .padding(.top, 4)
                .simultaneousGesture(
                    MagnifyGesture()
                        .onChanged { v in scale = min(max(scaleBase * v.magnification, 0.5), 2.2) }
                        .onEnded { _ in scaleBase = scale }
                )

                if waitingForCountdown, let timing = engine.timing {
                    let n = max(1, Int(ceil(timing.countdown - engine.currentTime)))
                    Text("\(n)")
                        .font(.system(size: 140, weight: .bold, design: .rounded))
                        .foregroundStyle(promptYellow)
                        .shadow(radius: 8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(false)
                }

                VStack {
                    Spacer()
                    if let p = camera.problem {
                        Text(p)
                            .font(.footnote.weight(.semibold))
                            .padding(10)
                            .background(.red.opacity(0.85), in: RoundedRectangle(cornerRadius: 10))
                            .padding(.horizontal)
                    }
                    if showNotice, let n = camera.notice {
                        Text(n)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 16).padding(.vertical, 10)
                            .background(promptYellow, in: Capsule())
                    }
                    bottomBar
                }
            }
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            engine.renderingPaused = true
            engine.load(script: script, settings: store.settings, keepTime: true)
            camera.start(quality: store.settings.quality, hdr: store.settings.hdr)
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            camera.stop()
            engine.pause()
            engine.renderingPaused = false
        }
        .onChange(of: store.settings) { _, newValue in
            engine.load(script: script, settings: newValue, keepTime: true)
        }
        .onReceive(ticker) { _ in
            guard waitingForCountdown, let timing = engine.timing else { return }
            if engine.currentTime >= timing.countdown {
                waitingForCountdown = false
                camera.startRecording(mirror: store.settings.mirrorVideo)
            }
        }
        .onChange(of: camera.notice) { _, newValue in
            guard newValue != nil else { return }
            showNotice = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                showNotice = false
                camera.notice = nil
            }
        }
    }

    /// Drag the text with a finger. Scrolling pauses while the finger is down
    /// and continues by itself when the finger is lifted (if it was running).
    private func scrollTextGesture(boxHeight: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { v in
                guard let timing = engine.timing, boxHeight > 0 else { return }
                if scrubStart == nil {
                    scrubWasPlaying = engine.isPlaying
                    engine.pause()
                    scrubStart = max(engine.currentTime, timing.start)
                }
                let dy = Double(v.translation.height) * Double(PrompterLayout.LH) / Double(boxHeight)
                engine.scrub(to: (scrubStart ?? timing.start) - dy / max(1, timing.pps))
            }
            .onEnded { _ in
                scrubStart = nil
                if scrubWasPlaying { engine.play() }
            }
    }

    /// Drag this handle to move the whole window.
    private var moveHandle: some View {
        Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
            .font(.system(size: 16, weight: .bold))
            .foregroundStyle(.black)
            .frame(width: 40, height: 40)
            .background(promptYellow, in: Circle())
            .padding(6)
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { v in
                        offset = CGSize(width: dragBase.width + v.translation.width,
                                        height: dragBase.height + v.translation.height)
                    }
                    .onEnded { _ in dragBase = offset }
            )
    }

    private var boxControls: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                smallButton("gobackward.5") { engine.seek(by: -5) }
                smallButton(engine.isPlaying ? "pause.fill" : "play.fill") { engine.togglePlay() }
                smallButton("goforward.5") { engine.seek(by: 5) }
                smallButton("arrow.counterclockwise") { engine.restart() }
            }
            HStack(spacing: 8) {
                smallButton("tortoise.fill") { changeSpeed(-10) }
                Text("Speed \(Int(store.settings.wpm))")
                    .font(.system(size: 14, weight: .bold).monospacedDigit())
                    .foregroundStyle(promptYellow)
                    .frame(minWidth: 86)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.6), in: Capsule())
                smallButton("hare.fill") { changeSpeed(10) }
                smallButton("textformat.size") { cycleLines() }
            }
        }
    }

    private func changeSpeed(_ delta: Double) {
        store.settings.wpm = min(260, max(60, store.settings.wpm + delta))
    }

    /// 2 → 3 → 4 lines in the window (bigger / smaller text)
    private func cycleLines() {
        store.settings.lines = store.settings.lines >= 4 ? 2 : store.settings.lines + 1
    }

    private func smallButton(_ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 32)
                .background(.black.opacity(0.6), in: Capsule())
        }
    }

    private var bottomBar: some View {
        HStack(alignment: .center) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background(.black.opacity(0.55), in: Circle())
            }
            .disabled(busy)
            .opacity(busy ? 0.3 : 1)

            Spacer()

            Button(action: recordTapped) {
                ZStack {
                    Circle().stroke(.white, lineWidth: 4).frame(width: 76, height: 76)
                    if busy {
                        RoundedRectangle(cornerRadius: 7).fill(.red).frame(width: 30, height: 30)
                    } else {
                        Circle().fill(.red).frame(width: 62, height: 62)
                    }
                }
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 4) {
                if let start = camera.recordStart {
                    TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
                        Text(Self.clock(ctx.date.timeIntervalSince(start)))
                            .font(.system(.subheadline, design: .monospaced).weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(.red, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
                Text(camera.formatLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.85))
            }
            .frame(width: 110, alignment: .trailing)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
    }

    private func recordTapped() {
        if busy {
            waitingForCountdown = false
            camera.stopRecording()
            engine.pause()
            return
        }
        camera.problem = nil
        engine.restart()
        engine.play()
        if (engine.timing?.countdown ?? 0) > 0 {
            waitingForCountdown = true      // recording starts when the countdown ends
        } else {
            camera.startRecording(mirror: store.settings.mirrorVideo)
        }
    }

    private static func clock(_ s: TimeInterval) -> String {
        let total = max(0, Int(s))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
