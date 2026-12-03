import SwiftUI
import AVFoundation

let promptYellow = Color(red: 1.0, green: 0.824, blue: 0.247)

struct EditTarget: Identifiable {
    let id = UUID()
    let script: Script?
}

// MARK: - Scripts list

struct ContentView: View {
    @EnvironmentObject var store: ScriptStore
    @State private var path: [UUID] = []
    @State private var editing: EditTarget?

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    Button {
                        editing = EditTarget(script: nil)
                    } label: {
                        Label("New script", systemImage: "plus.circle.fill")
                            .font(.headline)
                    }
                }
                Section {
                    ForEach(store.scripts) { s in
                        NavigationLink(value: s.id) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(s.title.isEmpty ? "Untitled" : s.title)
                                    .font(.headline)
                                    .lineLimit(1)
                                Text("\(s.wordCount) words · ~\(max(1, Int(Double(s.wordCount) / store.settings.wpm * 60))) sec · \(s.updated.formatted(.relative(presentation: .named)))")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .onDelete { offsets in
                        let ids = offsets.map { store.scripts[$0].id }
                        ids.forEach { store.delete($0) }
                    }
                } footer: {
                    Text("10 scripts तक save होती हैं। 11वीं save करते ही सबसे पुरानी अपने-आप delete हो जाती है। Delete करने के लिए script को बाएँ swipe करें।")
                }
            }
            .navigationTitle("My Scripts")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Text("\(store.scripts.count)/\(ScriptStore.maxScripts)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .navigationDestination(for: UUID.self) { id in
                PrompterView(scriptID: id)
            }
            .sheet(item: $editing) { target in
                EditorView(original: target.script) { saved in
                    path = [saved.id]
                }
            }
        }
    }
}

// MARK: - Editor

struct EditorView: View {
    @EnvironmentObject var store: ScriptStore
    @Environment(\.dismiss) private var dismiss
    let original: Script?
    var onSaved: (Script) -> Void = { _ in }

    @State private var title = ""
    @State private var text = ""
    @State private var selection: TextSelection?
    @State private var note: String?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                TextField("Title (e.g. Skincare reel)", text: $title)
                    .font(.title3)
                    .padding(12)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))

                TextEditor(text: $text, selection: $selection)
                    .focused($focused)
                    .font(.system(size: 18))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))

                HStack {
                    Button(action: highlight) {
                        Label("Highlight", systemImage: "highlighter")
                    }
                    .buttonStyle(.bordered)
                    Spacer()
                    if let note {
                        Text(note).font(.footnote).foregroundStyle(promptYellow)
                    }
                }
                Text("Main point select करें → **Highlight**। वो teleprompter में yellow दिखेगा। (या खुद लिखें: \\*\\*main point\\*\\*)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding()
            .navigationTitle(original == nil ? "New script" : "Edit script")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .bold()
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Button(action: highlight) {
                        Label("Highlight", systemImage: "highlighter")
                    }
                    Spacer()
                    Button("Done") { focused = false }
                }
            }
            .onAppear {
                title = original?.title ?? ""
                text = original?.text ?? ""
            }
        }
    }

    private func highlight() {
        guard let sel = selection, case let .selection(range) = sel.indices, !range.isEmpty else {
            note = "पहले text select करें"
            return
        }
        let selected = String(text[range])
        let replacement: String
        if selected.hasPrefix("**") && selected.hasSuffix("**") && selected.count >= 4 {
            replacement = String(selected.dropFirst(2).dropLast(2))
        } else {
            replacement = "**" + selected.replacingOccurrences(of: "**", with: "") + "**"
        }
        selection = nil
        text.replaceSubrange(range, with: replacement)
        note = nil
    }

    private func save() {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        var t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty {
            t = body.replacingOccurrences(of: "**", with: " ")
                .split(whereSeparator: { $0.isWhitespace })
                .prefix(5)
                .joined(separator: " ")
        }
        var s = original ?? Script(title: t, text: body)
        s.title = t
        s.text = body
        store.upsert(s)
        dismiss()
        onSaved(s)
    }
}

// MARK: - Prompter

struct PrompterView: View {
    let scriptID: UUID
    @EnvironmentObject var store: ScriptStore
    @EnvironmentObject var engine: PrompterEngine
    @State private var editing: EditTarget?
    @State private var recording = false

    private var script: Script? { store.script(scriptID) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                DisplayLayerView(layer: engine.displayLayer)
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .background(Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.15)))
                    .onTapGesture { engine.togglePlay() }

                HStack(spacing: 12) {
                    controlButton("gobackward.5") { engine.seek(by: -5) }
                    controlButton(engine.isPlaying ? "pause.fill" : "play.fill", prominent: true) { engine.togglePlay() }
                    controlButton("goforward.5") { engine.seek(by: 5) }
                    controlButton("arrow.counterclockwise") { engine.restart() }
                }

                Button {
                    if engine.isPiPActive { engine.togglePiP() }
                    engine.pause()
                    recording = true
                } label: {
                    Label("Record with camera", systemImage: "record.circle")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 54)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)

                Button {
                    engine.togglePiP()
                } label: {
                    Label(engine.isPiPActive ? "Close floating window" : "Start floating window",
                          systemImage: engine.isPiPActive ? "pip.exit" : "pip.enter")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.bordered)
                .tint(promptYellow)
                .disabled(!engine.pipPossible && !engine.isPiPActive)
                Text("Floating window दूसरे apps (जैसे Instagram, Zoom) के ऊपर काम करती है। iPhone के Camera app में iOS इसे रोक देता है, उसके लिए ऊपर वाला **Record with camera** इस्तेमाल करें।")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                if let m = engine.message {
                    Text(m).font(.footnote).foregroundStyle(.red)
                }

                settingsCard
                stepsCard
            }
            .padding()
        }
        .navigationTitle(script?.title ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Edit") { editing = EditTarget(script: script) }
            }
        }
        .sheet(item: $editing) { target in
            EditorView(original: target.script)
        }
        .fullScreenCover(isPresented: $recording) {
            if let s = script {
                RecordView(script: s)
                    .environmentObject(store)
                    .environmentObject(engine)
            }
        }
        .onAppear {
            if let s = script { engine.load(script: s, settings: store.settings, keepTime: true) }
        }
        .onChange(of: store.settings) { _, newValue in
            if let s = script { engine.load(script: s, settings: newValue, keepTime: true) }
        }
        .onChange(of: script) { _, newValue in
            if let s = newValue { engine.load(script: s, settings: store.settings, keepTime: true) }
        }
    }

    private func controlButton(_ icon: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.title2.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 48)
        }
        .buttonStyle(.bordered)
        .tint(prominent ? promptYellow : .gray)
    }

    private var settingsCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Speed").bold()
                    Spacer()
                    Text("\(Int(store.settings.wpm)) words/min · ~\(Int(engine.totalSeconds)) sec")
                        .monospacedDigit()
                        .foregroundStyle(promptYellow)
                }
                Slider(value: $store.settings.wpm, in: 60...260, step: 5)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Lines in window").bold()
                Picker("Lines", selection: $store.settings.lines) {
                    ForEach([2, 3, 4], id: \.self) { Text("\($0)").tag($0) }
                }
                .pickerStyle(.segmented)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Countdown").bold()
                Picker("Countdown", selection: $store.settings.countdown) {
                    Text("5‑4‑3‑2‑1").tag(5)
                    Text("3‑2‑1").tag(3)
                    Text("Off").tag(0)
                }
                .pickerStyle(.segmented)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Phone position").bold()
                    Spacer()
                    Text(engine.isLandscape ? "Now: Horizontal" : "Now: Vertical")
                        .foregroundStyle(promptYellow)
                }
                Picker("Phone position", selection: $store.settings.orientation) {
                    ForEach(OrientationMode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Text("Auto: phone घुमाते ही floating window का text भी घूम जाएगा, Camera खुला हो तब भी।")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Video quality").bold()
                Picker("Video quality", selection: $store.settings.quality) {
                    ForEach(VideoQuality.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            Toggle(isOn: $store.settings.hdr) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("HDR video").bold()
                    Text("iPhone Camera app जैसा। Colors ज़्यादा bright और rich।")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: $store.settings.mirrorVideo) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mirror video (selfie)").bold()
                    Text("Camera app की तरह front video को mirror करके save करें।")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: $store.settings.mirror) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mirror text").bold()
                    Text("सिर्फ़ glass वाले prompter के लिए। आपको इसकी ज़रूरत नहीं।")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private var stepsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("कैसे इस्तेमाल करें").bold()
            Text("1. **Record with camera** दबाएँ। पूरी screen पर आपका camera दिखेगा।")
            Text("2. Text window को उंगली से front camera के पास खींचें। Pinch करके छोटा/बड़ा करें।")
            Text("3. लाल **Record** button दबाएँ → countdown → recording शुरू और text चलने लगेगा।")
            Text("4. Window पर tap = pause/play। नीचे के buttons से text पीछे/आगे।")
            Text("5. फिर से लाल button = stop। Video अपने-आप **Photos** में save होगी।")
            Text("6. Phone horizontal करें तो camera और text दोनों घूम जाएँगे।")
        }
        .font(.subheadline)
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
    }
}

// MARK: - Hosts the display layer inside SwiftUI

struct DisplayLayerView: UIViewRepresentable {
    let layer: AVSampleBufferDisplayLayer

    func makeUIView(context: Context) -> LayerHostView {
        let v = LayerHostView()
        v.backgroundColor = .black
        v.hosted = layer
        return v
    }

    func updateUIView(_ uiView: LayerHostView, context: Context) {
        if uiView.hosted !== layer { uiView.hosted = layer }
    }
}

final class LayerHostView: UIView {
    var hosted: CALayer? {
        didSet {
            if oldValue !== hosted { oldValue?.removeFromSuperlayer() }
            if let h = hosted {
                h.removeFromSuperlayer()
                layer.addSublayer(h)
                setNeedsLayout()
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hosted?.frame = bounds
        CATransaction.commit()
    }
}
