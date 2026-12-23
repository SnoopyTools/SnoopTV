import SwiftUI

struct ChannelsView: View {
    @EnvironmentObject var model: AppModel
    @State private var search = ""
    @State private var onlyFavourites = false
    @State private var group: String?
    @State private var watching: Channel?
    @State private var editing: Schedule?

    private var shown: [Channel] {
        model.channels.filter { c in
            (!onlyFavourites || model.favourites.contains(c.id))
                && (group == nil || c.group == group)
                && (search.isEmpty || c.name.localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if model.channels.isEmpty { FirstRun() } else { list }
            }
            .navigationTitle("Channels")
            .toolbar {
                if !model.channels.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Menu {
                            Picker("Group", selection: $group) {
                                Text("All groups").tag(String?.none)
                                ForEach(model.groups, id: \.self) { Text($0).tag(String?.some($0)) }
                            }
                        } label: { Label(group ?? "All groups", systemImage: "line.3.horizontal.decrease.circle\(group == nil ? "" : ".fill")") }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { onlyFavourites.toggle() } label: {
                            Label("Favourites", systemImage: onlyFavourites ? "star.fill" : "star")
                        }
                    }
                }
            }
        }
        .fullScreenCover(item: $watching) { c in PlayerScreen(channel: c) }
        .sheet(item: $editing) { s in ScheduleEditor(schedule: s) }
    }

    private var list: some View {
        let items = shown
        return List {
            if let b = model.busy { HStack { ProgressView(); Text(b).foregroundStyle(.secondary) } }
            ForEach(items) { c in
                ChannelRow(channel: c)
                    .contentShape(Rectangle())
                    .onTapGesture { watching = c }
                    .accessibilityAddTraits(.isButton)
                    .swipeActions(edge: .leading) {
                        Button { model.toggleFavourite(c) } label: { Label("Favourite", systemImage: model.favourites.contains(c.id) ? "star.slash" : "star") }.tint(.yellow)
                    }
                    .swipeActions(edge: .trailing) {
                        Button { editing = model.newSchedule(c) } label: { Label("Schedule", systemImage: "calendar.badge.plus") }.tint(.indigo)
                        Button { model.startRecording(c) } label: { Label("Record", systemImage: "record.circle") }.tint(.red)
                    }
            }
        }
        .listStyle(.plain)
        .searchable(text: $search, prompt: "Search \(model.channels.count) channels")
        .refreshable { await model.refreshPlaylists() }
        .overlay {
            if items.isEmpty {
                if onlyFavourites && search.isEmpty {
                    ContentUnavailableView("No favourites here", systemImage: "star", description: Text("Swipe a channel right to add it."))
                } else { ContentUnavailableView.search(text: search) }
            }
        }
    }
}

struct ChannelRow: View {
    @EnvironmentObject var model: AppModel
    let channel: Channel

    var body: some View {
        let on = model.nowNext(channel).now
        HStack(spacing: 12) {
            ChannelLogo(channel: channel)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(channel.name).fontWeight(.semibold).lineLimit(1)
                    if model.favourites.contains(channel.id) { Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow) }
                    if model.activeRecording(channel) != nil { RecordingDot() }
                }
                Text(on?.title ?? ([channel.group] + channel.notes).filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }
}

/// Shown until there are some channels.
struct FirstRun: View {
    @EnvironmentObject var model: AppModel
    @State private var adding = false

    var body: some View {
        List {
            Section {
                Text("Add a channel list to get started. Use one of these, or your own .m3u or .m3u8 file or link.")
            }
            PresetRows()
            Section {
                Button { adding = true } label: { Label("Add my own playlist", systemImage: "plus") }
            }
            if let b = model.busy { HStack { ProgressView(); Text(b).foregroundStyle(.secondary) } }
        }
        .sheet(isPresented: $adding) { AddPlaylistView() }
    }
}

struct PresetRows: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        Section {
            ForEach(Playlist.presets) { p in
                let added = model.playlists.contains { $0.url?.absoluteString == p.url }
                Button {
                    guard let u = URL(string: p.url) else { return }
                    Task { await model.addPlaylist(url: u, name: p.name, isDirectory: true) }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name).foregroundStyle(.primary)
                            Text(p.about).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: added ? "checkmark.circle.fill" : "plus.circle").foregroundStyle(added ? Color.green : Color.accent)
                    }
                }
                .disabled(added || model.busy != nil)
            }
        } header: { Text("Free public lists") } footer: {
            Text("These are made by volunteers and collect streams found on the web. Some channels won't work, or only play in their own country.")
        }
    }
}
