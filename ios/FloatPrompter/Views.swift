import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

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
    @State private var search = ""
    @State private var importing = false
    @State private var importError: String?
    @State private var importNote: String?
    @State private var exportURL: ExportFile?

    private var shown: [Script] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        let list = q.isEmpty ? store.scripts : store.scripts.filter {
            $0.title.lowercased().contains(q) || $0.text.lowercased().contains(q)
        }
        // favourites first, then newest
        return list.sorted { a, b in
            a.favorite != b.favorite ? a.favorite : a.updated > b.updated
        }
    }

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
                    Button {
                        if let text = UIPasteboard.general.string,
                           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            path = [store.add(text: text).id]
                        } else {
                            importError = "Nothing to paste. Copy your script in Notes or WhatsApp first."
                        }
                    } label: {
                        Label("Paste copied script", systemImage: "doc.on.clipboard")
                    }
                    Button {
                        importing = true
                    } label: {
                        Label("Import text file", systemImage: "square.and.arrow.down")
                    }
                } footer: {
                    if let importError {
                        Text(importError).foregroundStyle(.red)
                    } else if let importNote {
                        Text(importNote).foregroundStyle(promptYellow)
                    }
                }
                Section {
                    Button {
                        importError = nil
                        importNote = nil
                        do {
                            exportURL = ExportFile(url: try store.backupFile())
                        } catch {
                            importError = "The backup could not be made: \(error.localizedDescription)"
                        }
                    } label: {
                        Label("Back up all scripts", systemImage: "externaldrive.badge.checkmark")
                    }
                    .disabled(store.scripts.isEmpty)
                    Button {
                        importing = true
                    } label: {
                        Label("Restore from backup", systemImage: "arrow.counterclockwise.circle")
                    }
                } header: {
                    Text("Backup")
                } footer: {
                    Text("Back up saves all your scripts in one file. Choose \"Save to Files\" to keep it on your iPhone. Restore adds the scripts from that file; scripts already here are kept.")
                }
                Section {
                    ForEach(shown) { s in
                        NavigationLink(value: s.id) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    if s.favorite {
                                        Image(systemName: "star.fill")
                                            .font(.caption)
                                            .foregroundStyle(promptYellow)
                                    }
                                    Text(s.title.isEmpty ? "Untitled" : s.title)
                                        .font(.headline)
                                        .lineLimit(1)
                                }
                                Text("\(s.wordCount) words · ~\(max(1, Int(Double(s.wordCount) / store.settings.wpm * 60))) sec · \(s.updated.formatted(.relative(presentation: .named)))")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 4)
                        }
                        .swipeActions(edge: .leading) {
                            Button {
                                store.toggleFavorite(s.id)
                            } label: {
                                Label(s.favorite ? "Unfavourite" : "Favourite",
                                      systemImage: s.favorite ? "star.slash" : "star")
                            }
                            .tint(promptYellow)
                        }
                    }
                    .onDelete { offsets in
                        let ids = offsets.map { shown[$0].id }
                        ids.forEach { store.delete($0) }
                    }
                } footer: {
                    Text("Up to 20 scripts are saved. When you save the 21st, the oldest one is deleted automatically (favourites ⭐ are kept). Swipe right for favourite, swipe left to delete.")
                }
            }
            .searchable(text: $search, prompt: "Search scripts")
            .navigationTitle("My Scripts")
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .plainText, .text]) { result in
                guard case let .success(url) = result else { return }
                openFile(url)
            }
            .onOpenURL { url in
                // a text or backup file shared to Prompter from another app
                openFile(url)
            }
            .sheet(item: $exportURL) { file in
                ShareSheet(items: [file.url])
                    .presentationDetents([.medium, .large])
            }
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

extension ContentView {
    /// A Prompter backup is restored; any other text file becomes a new script.
    fileprivate func openFile(_ url: URL) {
        importError = nil
        importNote = nil
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            importError = "This file could not be opened."
            return
        }
        if let added = store.restore(from: data) {
            path = []
            importNote = added == 0
                ? "Backup restored. All its scripts were already here."
                : "✓ Backup restored: \(added) script\(added == 1 ? "" : "s") added."
            return
        }
        if let text = String(data: data, encoding: .utf8),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            path = [store.add(text: text).id]
        } else {
            importError = "This file is not a Prompter backup or a text file."
        }
    }
}

struct ExportFile: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

/// The iPhone share sheet (Save to Files, AirDrop, WhatsApp, Mail…).
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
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
                Text("Select a main point and tap **Highlight**. It shows in yellow in the teleprompter. (Or type it yourself: \\*\\*main point\\*\\*)")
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
            note = "Select some text first"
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
            t = Script.autoTitle(for: body)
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
                Text("The floating window works over other apps, such as Instagram or Zoom. iOS blocks it in the iPhone Camera app, so use **Record with camera** above for that.")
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
            SettingSlider(title: "Text size", value: $store.settings.textSize, range: 0.6...1.6, step: 0.05,
                          label: "\(Int((store.settings.textSize * 100).rounded()))% · ~\(String(format: "%.1f", store.settings.linesVisible)) lines")
            SettingSlider(title: "Window darkness", value: $store.settings.boxOpacity, range: 0.3...1.0, step: 0.05,
                          label: "\(Int((store.settings.boxOpacity * 100).rounded()))%")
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
                Text("Auto: the text turns when you turn the phone.")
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
                    Text("Like the iPhone Camera app. Brighter, richer colours.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: $store.settings.mirrorVideo) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mirror video (selfie)").bold()
                    Text("Save the front camera video mirrored, like the Camera app.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: $store.settings.mirror) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mirror text").bold()
                    Text("Only for a glass (beam-splitter) prompter. You don't need it.")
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
            Text("How to use").bold()
            Text("1. Tap **Record with camera**. Your camera fills the screen.")
            Text("2. Drag the yellow ✥ handle to move the text window near the front camera. Pinch to resize. It stays where you put it next time.")
            Text("3. Tap the red **Record** button → countdown → recording starts and the text scrolls.")
            Text("4. Slide the text up or down with your finger. Tap the window to pause or play.")
            Text("5. Use **A− / A+** for text size and 🐢 / 🐇 for speed. The ⚙︎ button has more settings.")
            Text("6. Tap the red button again to stop. Watch the take, then choose **Keep**, **Retake** or **Delete**.")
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
