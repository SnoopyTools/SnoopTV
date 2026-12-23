import SwiftUI

struct RecordingsView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var exporter: Exporter
    @State private var playing: Recording?
    @State private var renaming: Recording?
    @State private var deleting: Recording?
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            List {
                if !model.recordingNow.isEmpty {
                    Section("Recording now") { ForEach(model.recordingNow) { active($0) } }
                }
                if !model.library.isEmpty {
                    Section {
                        ForEach(model.library) { row($0) }
                    } header: { Text("Saved") } footer: {
                        Text("\(Format.size(model.library.reduce(0) { $0 + $1.bytes })) used")
                    }
                }
            }
            .navigationTitle("Recordings")
            .overlay {
                if model.recordingNow.isEmpty && model.library.isEmpty {
                    ContentUnavailableView("Nothing recorded yet", systemImage: "recordingtape",
                                           description: Text("Tap Record while watching a channel, or schedule something from the Guide."))
                }
            }
        }
        .fullScreenCover(item: $playing) { RecordingPlayer(recording: $0) }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { r in
            TextField("Name", text: $newName)
            Button("Save") { model.rename(r.id, newName) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete this recording?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { r in
            Button("Delete \(r.title)", role: .destructive) { model.deleteRecording(r.id) }
        }
    }

    private func active(_ r: Recording) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            RecordingStatus(recording: r)
            HStack {
                Button("Watch from start") { playing = r }.buttonStyle(.bordered)
                Menu("Stop at") {
                    Button("When I stop it") { model.setEnd(r.id, nil) }
                    ForEach([15, 30, 60, 120], id: \.self) { m in
                        Button("\(m) minutes from now") { model.setEnd(r.id, Date().addingTimeInterval(Double(m * 60))) }
                    }
                }.buttonStyle(.bordered)
                Spacer()
                Button("Stop", role: .destructive) { model.stop(r.id) }.buttonStyle(.borderedProminent).tint(.red)
            }
        }
    }

    private func row(_ r: Recording) -> some View {
        HStack(spacing: 12) {
            ChannelLogo(channel: r.channel)
            VStack(alignment: .leading, spacing: 3) {
                Text(r.title).fontWeight(.semibold).lineLimit(2)
                Text("\(r.channel.name) · \(Format.day(r.started)) \(Format.time(r.started))").font(.caption).foregroundStyle(.secondary)
                if r.state == .done {
                    Text("\(Format.length(r.seconds)) · \(Format.size(r.bytes))").font(.caption).foregroundStyle(.secondary)
                }
                if let m = r.message { Text(m).font(.caption).foregroundStyle(.orange) }
                if let p = exporter.progress[r.id] {
                    HStack { ProgressView(value: p); Button("Cancel") { exporter.cancel(r.id) }.font(.caption).buttonStyle(.borderless) }
                }
            }
            Spacer(minLength: 0)
            Menu {
                if r.state == .done {
                    Button { exporter.export(r, asTS: false) } label: { Label("Save as MP4", systemImage: "square.and.arrow.down") }
                    if Exporter.canTS(r) {
                        Button { exporter.export(r, asTS: true) } label: { Label("Save exact copy (.ts)", systemImage: "doc") }
                    }
                    Button { newName = r.title; renaming = r } label: { Label("Rename", systemImage: "pencil") }
                }
                Button(role: .destructive) { deleting = r } label: { Label("Delete", systemImage: "trash") }
            } label: { Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44) }
            .buttonStyle(.borderless)
            .accessibilityLabel("Options for \(r.title)")
        }
        .contentShape(Rectangle())
        .onTapGesture { if r.state == .done { playing = r } }
        .swipeActions { Button(role: .destructive) { deleting = r } label: { Label("Delete", systemImage: "trash") }.tint(.red) }
    }
}

struct RecordingStatus: View {
    @EnvironmentObject var live: LiveStats
    let recording: Recording
    var body: some View {
        let s = live.stats[recording.id]
        HStack(spacing: 10) {
            RecordingDot()
            VStack(alignment: .leading, spacing: 2) {
                Text(recording.title).fontWeight(.semibold).lineLimit(1)
                Text(line(s)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }
    private func line(_ s: RecorderStats?) -> String {
        guard let s, s.pieces > 0 else { return s?.reconnecting == true ? "Trying to connect…" : "Starting…" }
        var t = "\(Format.length(s.seconds)) · \(Format.size(s.bytes))"
        if s.reconnecting { t += " · signal lost, reconnecting…" }
        else if let e = recording.plannedEnd { t += " · until \(Format.time(e))" }
        return t
    }
}
