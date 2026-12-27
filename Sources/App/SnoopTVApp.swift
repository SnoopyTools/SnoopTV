import SwiftUI

@main
struct SnoopTVApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()
    @StateObject private var exporter = Exporter()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(model.live)
                .environmentObject(exporter)
                .preferredColorScheme(.dark)
                .tint(Color.accent)
                .onOpenURL { url in open(url) }
                .onChange(of: phase) { _, p in
                    if p == .active { Task { await model.refreshGuide(); await model.autoRefreshPlaylists() } }
                }
                .task {
                    await model.refreshGuide()
                    await model.autoRefreshPlaylists()
                }
        }
    }

    /// .m3u / .m3u8 files shared to or opened in SnoopTV
    private func open(_ url: URL) {
        if url.isFileURL { model.addPlaylist(file: url) }
        else { Task { await model.addPlaylist(url: url, name: url.host ?? "Playlist") } }
    }
}

extension Color {
    static let accent = Color(red: 1.0, green: 0.42, blue: 0.36)
}

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var exporter: Exporter
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            ChannelsView().tabItem { Label("Channels", systemImage: "tv") }.tag(0)
            GuideView().tabItem { Label("Guide", systemImage: "list.bullet.rectangle") }.tag(1)
            RecordingsView().tabItem { Label("Recordings", systemImage: "recordingtape") }.tag(2)
                .badge(model.recordingNow.count)
            SchedulesView().tabItem { Label("Schedule", systemImage: "calendar.badge.clock") }.tag(3)
            SettingsView().tabItem { Label("Settings", systemImage: "gearshape") }.tag(4)
        }
        .alert("SnoopTV", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") {}
        } message: { Text(model.error ?? "") }
        .alert("Export didn't work", isPresented: Binding(get: { exporter.error != nil }, set: { if !$0 { exporter.error = nil } })) {
            Button("OK") {}
        } message: { Text(exporter.error ?? "") }
        .sheet(item: $exporter.finished) { f in ShareSheet(items: f.files) }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ c: UIActivityViewController, context: Context) {}
}
