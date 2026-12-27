import SwiftUI
import AVKit
import Combine

@MainActor
final class PlayerModel: ObservableObject {
    let player = AVPlayer()
    @Published var problem: String?
    @Published var loading = true
    private var watches: Set<AnyCancellable> = []

    init() {
        player.allowsExternalPlayback = true
        player.publisher(for: \.timeControlStatus).receive(on: DispatchQueue.main)
            .sink { [weak self] s in if s == .playing { self?.loading = false } }.store(in: &watches)
    }

    func play(_ url: URL, headers: [String: String] = [:], from start: Double? = nil) {
        problem = nil
        loading = true
        let asset = AVURLAsset(url: url, options: headers.isEmpty ? nil : ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let item = AVPlayerItem(asset: asset)
        item.publisher(for: \.status).receive(on: DispatchQueue.main).sink { [weak self, weak item] s in
            guard let self, let item, self.player.currentItem === item else { return }
            if s == .failed {
                self.loading = false
                self.problem = item.error?.localizedDescription ?? "This channel isn't available."
            } else if s == .readyToPlay, let start {
                item.seek(to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .positiveInfinity, completionHandler: nil)
            }
        }.store(in: &watches)
        player.replaceCurrentItem(with: item)
        player.play()
    }

    func stop() { player.pause(); player.replaceCurrentItem(with: nil) }
}

struct VideoView: UIViewControllerRepresentable {
    let player: AVPlayer
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let c = AVPlayerViewController()
        c.player = player
        c.allowsPictureInPicturePlayback = true
        c.canStartPictureInPictureAutomaticallyFromInline = true
        return c
    }
    func updateUIViewController(_ c: AVPlayerViewController, context: Context) {}
}

/// Watching a live channel.
struct PlayerScreen: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var live: LiveStats
    @Environment(\.dismiss) private var dismiss
    @StateObject private var video = PlayerModel()
    @State private var editing: Schedule?
    @State private var buffer: Recording?       // rewinding live TV plays from this
    @State private var switched = false
    @State private var fullScreen = false
    let channel: Channel

    var body: some View {
        Group {
            if fullScreen {
                ZStack(alignment: .topLeading) {
                    Color.black.ignoresSafeArea()
                    VideoView(player: video.player).ignoresSafeArea()
                    status
                    FullScreenButton(isOn: true) { setFullScreen(false) }
                }
            } else {
                NavigationStack {
                    VStack(spacing: 0) {
                        VideoView(player: video.player)
                            .aspectRatio(16 / 9, contentMode: .fit)
                            .background(.black)
                            .overlay { status }
                            .overlay(alignment: .bottomTrailing) {
                                FullScreenButton(isOn: false) { setFullScreen(true) }
                            }
                        List {
                            Section { controls }
                            let list = model.programmes(channel).filter { $0.end > Date() }.prefix(30)
                            if !list.isEmpty {
                                Section("On this channel") {
                                    ForEach(Array(list)) { p in
                                        ProgrammeRow(programme: p, channel: channel) {
                                            editing = model.schedule(for: p, on: channel) ?? model.newSchedule(channel, p)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .navigationTitle(channel.name)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) { Button("Close") { dismiss() } }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button { model.toggleFavourite(channel) } label: {
                                Label("Favourite", systemImage: model.favourites.contains(channel.id) ? "star.fill" : "star")
                            }
                        }
                    }
                }
            }
        }
        .statusBar(hidden: fullScreen)
        .sheet(item: $editing) { ScheduleEditor(schedule: $0) }
        .onAppear {
            model.keepAlive.videoPlaying = true
            if video.player.currentItem == nil { video.play(channel.url, headers: channel.headers) }
        }
        .onDisappear {
            video.stop()
            model.keepAlive.videoPlaying = false
            if fullScreen { Orientation.set(allow: .allButUpsideDown, andRotateTo: .portrait) }
            if let b = buffer, model.recordings.first(where: { $0.id == b.id })?.temporary == true { model.deleteRecording(b.id) }
        }
        .onChange(of: buffer.flatMap { live.stats[$0.id]?.pieces } ?? 0) { _, n in
            // Move over to the saved copy once there's enough of it to play smoothly
            guard n >= 3, !switched, let b = buffer else { return }
            switched = true
            Task {
                if let u = await LocalServer.shared.url(for: b.id) { video.play(u) }
            }
        }
    }

    private func setFullScreen(_ on: Bool) {
        fullScreen = on
        Orientation.set(allow: on ? .landscape : .allButUpsideDown, andRotateTo: on ? .landscapeRight : .portrait)
    }

    @ViewBuilder private var status: some View {
        if let p = video.problem {
            VStack(spacing: 10) {
                Text("Can't play this channel").font(.headline)
                Text(channel.notes.contains("Geo-blocked") ? "It's marked as only available in its own country." : p)
                    .font(.caption).multilineTextAlignment(.center)
                Button("Try again") { video.play(channel.url, headers: channel.headers) }.buttonStyle(.bordered)
            }
            .padding().frame(maxWidth: .infinity, maxHeight: .infinity).background(.black.opacity(0.85))
        } else if video.loading {
            ProgressView().controlSize(.large).allowsHitTesting(false)
        }
    }

    @ViewBuilder private var controls: some View {
        if let r = model.activeRecording(channel) {
            RecordingStatus(recording: r)
            Button(role: .destructive) { model.stop(r.id) } label: { Label("Stop recording", systemImage: "stop.circle.fill") }
        } else {
            RecordMenu(channel: channel) { Label("Record now", systemImage: "record.circle").foregroundStyle(.red) }
        }
        Button { editing = model.newSchedule(channel) } label: { Label("Schedule a recording", systemImage: "calendar.badge.plus") }
        if let b = buffer {
            if model.recordings.first(where: { $0.id == b.id })?.temporary == true {
                HStack {
                    Label(switched ? "Pause and rewind are on" : "Getting ready to rewind…", systemImage: "gobackward")
                    Spacer()
                    Button("Keep as a recording") { model.keep(b.id) }.buttonStyle(.bordered).font(.caption)
                }
            }
        } else {
            Button {
                switched = false
                buffer = model.startRecording(channel, title: channel.name, temporary: true)
            } label: { Label("Pause and rewind live TV", systemImage: "gobackward") }
        }
    }
}

/// Watching a recording, including one that's still going.
struct RecordingPlayer: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var video = PlayerModel()
    @State private var fullScreen = false
    let recording: Recording

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            VideoView(player: video.player).ignoresSafeArea()
            if let p = video.problem { Text(p).padding().frame(maxWidth: .infinity, maxHeight: .infinity) }
            if fullScreen { FullScreenButton(isOn: true) { setFullScreen(false) } }
        }
        .statusBar(hidden: fullScreen)
        .safeAreaInset(edge: .top) {
            if !fullScreen {
                HStack {
                    Button("Done") { dismiss() }
                    Spacer()
                    Text(recording.title).font(.subheadline).lineLimit(1)
                    Spacer()
                    FullScreenButton(isOn: false) { setFullScreen(true) }
                }
                .padding(.horizontal).padding(.vertical, 8).background(.black)
            }
        }
        .task {
            model.keepAlive.videoPlaying = true
            guard let u = await LocalServer.shared.url(for: recording.id) else { video.problem = "Couldn't open this recording."; return }
            // Start again if it was watched to the end
            let near = recording.state == .done && recording.position > recording.seconds - 20
            video.play(u, from: near ? 0 : recording.position)
        }
        .onDisappear {
            let t = video.player.currentTime().seconds
            if t.isFinite, t > 0 { model.setPosition(recording.id, t) }
            video.stop()
            model.keepAlive.videoPlaying = false
            if fullScreen { Orientation.set(allow: .allButUpsideDown, andRotateTo: .portrait) }
        }
    }

    private func setFullScreen(_ on: Bool) {
        fullScreen = on
        Orientation.set(allow: on ? .landscape : .allButUpsideDown, andRotateTo: on ? .landscapeRight : .portrait)
    }
}

/// Turns the screen sideways and fills it with the video, or undoes that.
struct FullScreenButton: View {
    let isOn: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: isOn ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .padding(10)
                .background(.black.opacity(0.55), in: Circle())
        }
        .padding(isOn ? 16 : 10)
        .accessibilityLabel(isOn ? "Exit fullscreen" : "Fullscreen")
    }
}
