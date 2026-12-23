import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var adding = false
    @State private var addingGuide = false
    @State private var guideLink = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(model.playlists) { p in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name)
                            Text("\(p.count) channels · updated \(p.updated.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(.secondary)
                        }
                        .swipeActions { Button("Delete", role: .destructive) { model.deletePlaylist(p) } }
                    }
                    Button { adding = true } label: { Label("Add playlist", systemImage: "plus") }
                    if model.playlists.contains(where: { $0.url != nil }) {
                        Button { Task { await model.refreshPlaylists() } } label: { Label("Refresh all", systemImage: "arrow.clockwise") }
                    }
                    if let b = model.busy { HStack { ProgressView(); Text(b).foregroundStyle(.secondary) } }
                } header: {
                    Text("Playlists")
                } footer: {
                    if model.playlists.contains(where: { $0.url != nil }) {
                        Text("Lists from a link check themselves for new and changed channels once a day, whenever SnoopTV is opened.")
                    }
                }
                Section {
                    Toggle("Hide re-streams on unnamed servers", isOn: $model.settings.hideUnnamed)
                } footer: {
                    Text("Public lists include some channels on servers with only a number for an address. Those usually aren't the broadcaster's own. Your own playlists aren't affected.")
                }
                Section("Recording") {
                    Picker("Quality", selection: $model.settings.maxHeight) {
                        Text("Best available").tag(0)
                        Text("Up to 1080p").tag(1080)
                        Text("Up to 720p").tag(720)
                        Text("Up to 480p").tag(480)
                    }
                    Stepper("Start \(model.settings.minutesBefore) min early", value: $model.settings.minutesBefore, in: 0...30)
                    Stepper("End \(model.settings.minutesAfter) min late", value: $model.settings.minutesAfter, in: 0...120, step: 5)
                    Toggle("Record over mobile data", isOn: $model.settings.cellular)
                    LabeledContent("Free space", value: free)
                }
                Section {
                    Toggle("Stand by for scheduled recordings", isOn: $model.settings.standby)
                } footer: {
                    Text("Keeps SnoopTV running quietly in the background so recordings start by themselves. It uses a little battery. Swiping the app away or restarting the phone stops it, and you'll get a reminder instead.")
                }
                Section {
                    ForEach(model.settings.guides, id: \.self) { g in
                        Text(g.lastPathComponent).lineLimit(1)
                            .swipeActions { Button("Delete", role: .destructive) { model.settings.guides.removeAll { $0 == g } } }
                    }
                    Button { guideLink = ""; addingGuide = true } label: { Label("Add TV guide link", systemImage: "plus") }
                    Button { Task { await model.refreshGuide(force: true) } } label: { Label("Update now", systemImage: "arrow.clockwise") }
                } header: { Text("TV guide") } footer: {
                    Text("XMLTV links (.xml or .xml.gz)." + (model.guideUpdated.map { " Updated \($0.formatted(.relative(presentation: .named)))." } ?? ""))
                }
                Section {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                } footer: {
                    Text("In the UK you need a TV Licence to watch or record live TV on any device. SnoopTV doesn't provide any channels, and can't record encrypted ones.")
                }
            }
            .navigationTitle("Settings")
        }
        .sheet(isPresented: $adding) { AddPlaylistView() }
        .alert("TV guide link", isPresented: $addingGuide) {
            TextField("https://…", text: $guideLink).textInputAutocapitalization(.never).keyboardType(.URL)
            Button("Add") {
                if let u = URL(string: guideLink.trimmingCharacters(in: .whitespacesAndNewlines)), u.scheme?.hasPrefix("http") == true, !model.settings.guides.contains(u) {
                    model.settings.guides.append(u)
                    Task { await model.refreshGuide(force: true) }
                } else { model.error = "That doesn't look like a web link." }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var free: String {
        let v = try? Store.root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return Format.size(v?.volumeAvailableCapacityForImportantUsage ?? 0)
    }
}

struct AddPlaylistView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var name = ""
    @State private var choosing = false

    private var types: [UTType] {
        ["m3u", "m3u8"].compactMap { UTType(filenameExtension: $0) } + [.plainText, .text, .data]
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://…/playlist.m3u8", text: $link)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    TextField("Name (optional)", text: $name)
                    Button("Add link") { addLink() }.disabled(link.isEmpty || model.busy != nil)
                } header: { Text("From a link") } footer: {
                    Text("Works with a list of channels, or a link to one channel's own stream.")
                }
                Section {
                    Button { choosing = true } label: { Label("Choose .m3u or .m3u8 files", systemImage: "folder") }
                    Button { paste() } label: { Label("Paste from clipboard", systemImage: "doc.on.clipboard") }
                } header: { Text("From this iPhone") } footer: {
                    Text("In LiveContainer, turn on Fix File Picker for SnoopTV if choosing a file doesn't work.")
                }
                PresetRows()
                if let b = model.busy { HStack { ProgressView(); Text(b).foregroundStyle(.secondary) } }
            }
            .navigationTitle("Add playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .fileImporter(isPresented: $choosing, allowedContentTypes: types, allowsMultipleSelection: true) { r in
                switch r {
                case .success(let files):
                    let added = files.map { model.addPlaylist(file: $0) }
                    if added.allSatisfy({ $0 }) { dismiss() } else { showErrorAfterClosing() }
                case .failure(let e): model.error = e.localizedDescription; showErrorAfterClosing()
                }
            }
        }
    }

    /// Alerts belong to the main screen, which can't show one while this sheet is up.
    private func showErrorAfterClosing() {
        let e = model.error
        model.error = nil
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { model.error = e }
    }

    private func addLink() {
        let t = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let u = URL(string: t), u.scheme?.lowercased().hasPrefix("http") == true else {
            model.error = "That doesn't look like a web link."; showErrorAfterClosing(); return
        }
        let n = name.isEmpty ? (u.host ?? "Playlist") : name
        Task { if await model.addPlaylist(url: u, name: n) { dismiss() } else { showErrorAfterClosing() } }
    }

    private func paste() {
        guard let t = UIPasteboard.general.string, !t.isEmpty else { model.error = "There's no text on the clipboard."; showErrorAfterClosing(); return }
        if t.contains("#EXTINF") || t.contains("#EXTM3U") {
            if model.addPlaylist(text: t, name: name.isEmpty ? "Pasted playlist" : name) { dismiss() } else { showErrorAfterClosing() }
        } else { link = t; addLink() }
    }
}
