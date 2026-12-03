import SwiftUI
import AVFoundation

@main
struct FloatPrompterApp: App {
    @StateObject private var store = ScriptStore()
    @StateObject private var engine = PrompterEngine()

    init() {
        // Needed for the floating window. "Mix with others" so the Camera app is not interrupted.
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
        try? session.setActive(true)
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .environmentObject(engine)
                .preferredColorScheme(.dark)
                .tint(Color(red: 1.0, green: 0.824, blue: 0.247))
        }
    }
}
