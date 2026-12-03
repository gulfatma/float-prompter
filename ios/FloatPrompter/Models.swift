import Foundation

struct Script: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var title: String
    var text: String
    var updated: Date = Date()

    var wordCount: Int {
        text.replacingOccurrences(of: "**", with: " ")
            .split(whereSeparator: { $0.isWhitespace }).count
    }

    static let example = Script(
        title: "Example – Morning routine",
        text: """
        Hi everyone, welcome back to my channel!
        आज मैं आपको बताने वाली हूँ मेरी **5-minute morning routine** के बारे में।
        The first step is simple: **drink one glass of water** right after you wake up.
        इससे body hydrate होती है और energy मिलती है।
        Second, take **two minutes for deep breathing.**
        And finally, write down **one goal for the day.**
        अगर video पसंद आई तो **like और subscribe** ज़रूर करें। See you soon!
        """
    )
}

enum OrientationMode: String, Codable, CaseIterable, Identifiable {
    case auto, vertical, horizontal
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "Auto"
        case .vertical: return "Vertical"
        case .horizontal: return "Horizontal"
        }
    }
}

enum VideoQuality: String, Codable, CaseIterable, Identifiable {
    case uhd30, uhd60, hd30
    var id: String { rawValue }
    var label: String {
        switch self {
        case .uhd30: return "4K · 30"
        case .uhd60: return "4K · 60"
        case .hd30: return "1080p · 30"
        }
    }
    var maxWidth: Int32 { self == .hd30 ? 1920 : 3840 }
    var fps: Double { self == .uhd60 ? 60 : 30 }
}

struct PrompterSettings: Codable, Equatable {
    var wpm: Double = 140
    var lines: Int = 3
    var countdown: Int = 5
    var mirror: Bool = false
    var orientation: OrientationMode = .auto
    var quality: VideoQuality = .uhd30
    var hdr: Bool = true
    var mirrorVideo: Bool = true

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        wpm = try c.decodeIfPresent(Double.self, forKey: .wpm) ?? 140
        lines = try c.decodeIfPresent(Int.self, forKey: .lines) ?? 3
        countdown = try c.decodeIfPresent(Int.self, forKey: .countdown) ?? 5
        mirror = try c.decodeIfPresent(Bool.self, forKey: .mirror) ?? false
        orientation = try c.decodeIfPresent(OrientationMode.self, forKey: .orientation) ?? .auto
        quality = try c.decodeIfPresent(VideoQuality.self, forKey: .quality) ?? .uhd30
        hdr = try c.decodeIfPresent(Bool.self, forKey: .hdr) ?? true
        mirrorVideo = try c.decodeIfPresent(Bool.self, forKey: .mirrorVideo) ?? true
    }
}

final class ScriptStore: ObservableObject {
    static let maxScripts = 10
    private let scriptsKey = "fp.scripts"
    private let settingsKey = "fp.settings"

    @Published private(set) var scripts: [Script] = []
    @Published var settings: PrompterSettings {
        didSet { saveSettings() }
    }

    init() {
        let d = UserDefaults.standard
        if let data = d.data(forKey: settingsKey),
           let s = try? JSONDecoder().decode(PrompterSettings.self, from: data) {
            settings = s
        } else {
            settings = PrompterSettings()
        }
        if let data = d.data(forKey: scriptsKey),
           let s = try? JSONDecoder().decode([Script].self, from: data) {
            scripts = s
        } else {
            scripts = [Script.example]
            saveScripts()
        }
    }

    func script(_ id: UUID) -> Script? { scripts.first { $0.id == id } }

    /// Saves the script. Returns true when the oldest script had to be removed (more than 10).
    @discardableResult
    func upsert(_ script: Script) -> Bool {
        var s = script
        s.updated = Date()
        if let i = scripts.firstIndex(where: { $0.id == s.id }) {
            scripts[i] = s
        } else {
            scripts.append(s)
        }
        scripts.sort { $0.updated > $1.updated }
        var removed = false
        while scripts.count > Self.maxScripts {
            scripts.removeLast()
            removed = true
        }
        saveScripts()
        return removed
    }

    func delete(_ id: UUID) {
        scripts.removeAll { $0.id == id }
        saveScripts()
    }

    private func saveScripts() {
        if let data = try? JSONEncoder().encode(scripts) {
            UserDefaults.standard.set(data, forKey: scriptsKey)
        }
    }

    private func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: settingsKey)
        }
    }
}
