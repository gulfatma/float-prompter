import Foundation

struct Script: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var title: String
    var text: String
    var updated: Date = Date()
    var favorite: Bool = false

    init(title: String, text: String) {
        self.title = title
        self.text = text
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        updated = try c.decodeIfPresent(Date.self, forKey: .updated) ?? Date()
        favorite = try c.decodeIfPresent(Bool.self, forKey: .favorite) ?? false
    }

    /// First few words, used when a script has no title.
    static func autoTitle(for text: String) -> String {
        text.replacingOccurrences(of: "**", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .prefix(5)
            .joined(separator: " ")
    }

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
    /// 1.0 = normal (3 lines in the window). Bigger = larger text.
    var textSize: Double = 1.0
    /// How dark the text window is over the camera (0.3 = see-through, 1 = solid black).
    var boxOpacity: Double = 0.8

    /// Number of lines that fit in the window for the chosen text size.
    var linesVisible: Double { 3.0 / min(max(textSize, 0.5), 2.0) }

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
        textSize = try c.decodeIfPresent(Double.self, forKey: .textSize) ?? (3.0 / Double(max(1, lines)))
        boxOpacity = try c.decodeIfPresent(Double.self, forKey: .boxOpacity) ?? 0.8
    }
}

final class ScriptStore: ObservableObject {
    static let maxScripts = 20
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

    /// Saves the script. Returns true when the oldest script had to be removed (more than 20).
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
        // over the limit: remove the oldest script that is not a favourite
        while scripts.count > Self.maxScripts,
              let i = scripts.lastIndex(where: { !$0.favorite }) {
            scripts.remove(at: i)
            removed = true
        }
        saveScripts()
        return removed
    }

    /// Makes a new script from pasted or imported text.
    @discardableResult
    func add(text: String) -> Script {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let s = Script(title: Script.autoTitle(for: body), text: body)
        upsert(s)
        return script(s.id) ?? s
    }

    // MARK: Backup

    private struct Backup: Codable {
        var app = "Prompter"
        var version = 1
        var created = Date()
        var scripts: [Script]
    }

    /// All scripts as a backup file.
    func backupFile() throws -> URL {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        let data = try enc.encode(Backup(scripts: scripts))
        let day = Date().formatted(.iso8601.year().month().day())
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Prompter backup \(day).json")
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Restores scripts from a backup file. Scripts already in the app are kept.
    /// Returns how many scripts were added, or nil if the data is not a Prompter backup.
    func restore(from data: Data) -> Int? {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard let backup = try? dec.decode(Backup.self, from: data), backup.app == "Prompter" else { return nil }
        let have = Set(scripts.map(\.id))
        let haveText = Set(scripts.map(\.text))
        let new = backup.scripts.filter { !have.contains($0.id) && !haveText.contains($0.text) }
        scripts.append(contentsOf: new)
        scripts.sort { $0.updated > $1.updated }
        while scripts.count > Self.maxScripts,
              let i = scripts.lastIndex(where: { !$0.favorite }) {
            scripts.remove(at: i)
        }
        saveScripts()
        return new.count
    }

    func toggleFavorite(_ id: UUID) {
        guard let i = scripts.firstIndex(where: { $0.id == id }) else { return }
        scripts[i].favorite.toggle()
        saveScripts()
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
