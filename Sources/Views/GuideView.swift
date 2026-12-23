import SwiftUI

struct GuideView: View {
    @EnvironmentObject var model: AppModel
    @State private var search = ""
    @State private var editing: Schedule?

    private struct Hit: Identifiable {
        let channel: Channel, programme: Programme
        var id: String { channel.id + programme.id }
    }

    /// Channels with listings, one per name, favourites first
    private var listed: [Channel] {
        var seen = Set<String>()
        let all = model.channels.filter { !model.programmes($0).isEmpty && seen.insert(Guide.key(name: $0.name)).inserted }
        return all.filter { model.favourites.contains($0.id) } + all.filter { !model.favourites.contains($0.id) }
    }

    private func hits(_ channels: [Channel]) -> [Hit] {
        let now = Date()
        var out: [Hit] = []
        for c in channels {
            for p in model.programmes(c) where p.end > now && p.title.localizedCaseInsensitiveContains(search) { out.append(Hit(channel: c, programme: p)) }
        }
        return Array(out.sorted { $0.programme.start < $1.programme.start }.prefix(150))
    }

    var body: some View {
        let channels = listed
        NavigationStack {
            List {
                if let b = model.busy { HStack { ProgressView(); Text(b).foregroundStyle(.secondary) } }
                if search.count >= 2 {
                    ForEach(hits(channels)) { h in
                        ProgrammeRow(programme: h.programme, channel: h.channel, showsChannel: true) {
                            editing = model.schedule(for: h.programme, on: h.channel) ?? model.newSchedule(h.channel, h.programme)
                        }
                    }
                } else {
                    ForEach(channels) { c in
                        NavigationLink(value: c) { NowNextRow(channel: c) }
                    }
                }
            }
            .listStyle(.plain)
            .navigationTitle("Guide")
            .navigationDestination(for: Channel.self) { ChannelGuide(channel: $0) }
            .searchable(text: $search, prompt: "Find a programme to record")
            .refreshable { await model.refreshGuide(force: true) }
            .overlay {
                if channels.isEmpty && model.busy == nil {
                    ContentUnavailableView("No listings yet", systemImage: "list.bullet.rectangle",
                                           description: Text("Listings appear for channels the TV guide knows about. You can add other guides in Settings, and schedule any channel by time."))
                }
            }
        }
        .sheet(item: $editing) { ScheduleEditor(schedule: $0) }
    }
}

struct NowNextRow: View {
    @EnvironmentObject var model: AppModel
    let channel: Channel
    var body: some View {
        let now = Date(), nn = model.nowNext(channel, at: now)
        HStack(spacing: 12) {
            ChannelLogo(channel: channel)
            VStack(alignment: .leading, spacing: 4) {
                Text(channel.name).font(.caption).foregroundStyle(.secondary)
                if let p = nn.now {
                    Text(p.title).fontWeight(.semibold).lineLimit(1)
                    ProgressView(value: min(1, max(0, now.timeIntervalSince(p.start) / p.end.timeIntervalSince(p.start))))
                }
                if let n = nn.next {
                    Text("\(Format.time(n.start))  \(n.title)").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
    }
}

struct ChannelGuide: View {
    @EnvironmentObject var model: AppModel
    let channel: Channel
    @State private var editing: Schedule?
    @State private var watching: Channel?

    var body: some View {
        let list = model.programmes(channel).filter { $0.end > Date() }
        let days = Dictionary(grouping: list) { Calendar.current.startOfDay(for: $0.start) }
        List {
            ForEach(days.keys.sorted(), id: \.self) { d in
                Section(Format.day(d)) {
                    ForEach(days[d] ?? []) { p in
                        ProgrammeRow(programme: p, channel: channel) {
                            editing = model.schedule(for: p, on: channel) ?? model.newSchedule(channel, p)
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle(channel.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button { watching = channel } label: { Label("Watch", systemImage: "play.fill") } }
        .sheet(item: $editing) { ScheduleEditor(schedule: $0) }
        .fullScreenCover(item: $watching) { PlayerScreen(channel: $0) }
    }
}
