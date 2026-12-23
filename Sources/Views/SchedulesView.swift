import SwiftUI

struct SchedulesView: View {
    @EnvironmentObject var model: AppModel
    @State private var editing: Schedule?
    @State private var picking = false

    var body: some View {
        NavigationStack {
            List {
                if let u = model.upcoming {
                    Section {
                        Label {
                            if model.settings.standby {
                                Text("On standby for **\(u.schedule.title)**, \(Format.day(u.showing.recordFrom).lowercased()) at \(Format.time(u.showing.recordFrom)). You can lock the phone or use other apps, but don't swipe SnoopTV away.")
                            } else {
                                Text("Standby is off, so SnoopTV must be open on screen when a recording is due. You can turn it on in Settings.")
                            }
                        } icon: {
                            Image(systemName: model.settings.standby ? "moon.zzz.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(model.settings.standby ? Color.indigo : Color.orange)
                        }
                        .font(.subheadline)
                    }
                }
                ForEach(model.schedules) { s in
                    Button { editing = s } label: { ScheduleRow(schedule: s) }
                        .swipeActions { Button("Delete", role: .destructive) { model.delete(s) } }
                }
            }
            .navigationTitle("Schedule")
            .toolbar {
                Button { picking = true } label: { Label("New", systemImage: "plus") }.disabled(model.channels.isEmpty)
            }
            .overlay {
                if model.schedules.isEmpty {
                    ContentUnavailableView("Nothing scheduled", systemImage: "calendar.badge.clock",
                                           description: Text("Pick a programme in the Guide, or tap + to choose a channel and time."))
                }
            }
        }
        .sheet(item: $editing) { ScheduleEditor(schedule: $0) }
        .sheet(isPresented: $picking) { ChannelPicker { c in editing = model.newSchedule(c) } }
    }
}

struct ScheduleRow: View {
    let schedule: Schedule
    var body: some View {
        let next = schedule.next(from: Date())
        let start = next?.start ?? schedule.start
        HStack(spacing: 12) {
            ChannelLogo(channel: schedule.channel)
            VStack(alignment: .leading, spacing: 3) {
                Text(schedule.title).fontWeight(.semibold).foregroundStyle(.primary)
                Text("\(Format.day(start)), \(Format.time(start)) – \(Format.time(start.addingTimeInterval(schedule.end.timeIntervalSince(schedule.start))))")
                    .font(.subheadline).foregroundStyle(.secondary)
                Text(schedule.channel.name + (schedule.repeats == .once ? "" : " · " + schedule.repeats.label) + (schedule.enabled ? "" : " · Off"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .opacity(schedule.enabled ? 1 : 0.5)
    }
}

struct ScheduleEditor: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State var schedule: Schedule
    @State private var picking = false

    private var exists: Bool { model.schedules.contains { $0.id == schedule.id } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { picking = true } label: {
                        HStack { ChannelLogo(channel: schedule.channel, size: 36); Text(schedule.channel.name); Spacer(); Text("Change").font(.caption) }
                    }
                    TextField("Name", text: $schedule.title)
                }
                Section {
                    DatePicker("Starts", selection: $schedule.start)
                    DatePicker("Ends", selection: $schedule.end)
                    Picker("Repeat", selection: $schedule.repeats) { ForEach(Schedule.Repeats.allCases) { Text($0.label).tag($0) } }
                } footer: {
                    if schedule.end <= schedule.start { Text("The end needs to be after the start.").foregroundStyle(.red) }
                    else if Calendar.current.dateInterval(of: .hour, for: schedule.start) != nil {
                        Text("\(Format.length(schedule.end.timeIntervalSince(schedule.start))) long")
                    }
                }
                Section {
                    Stepper("Start \(schedule.minutesBefore) min early", value: $schedule.minutesBefore, in: 0...30)
                    Stepper("End \(schedule.minutesAfter) min late", value: $schedule.minutesAfter, in: 0...120, step: 5)
                } footer: { Text("Live streams run a little behind broadcast, so it's worth ending late.") }
                if exists {
                    Section {
                        Toggle("On", isOn: $schedule.enabled)
                        Button("Delete", role: .destructive) { model.delete(schedule); dismiss() }
                    }
                }
            }
            .onChange(of: schedule.start) { old, new in
                schedule.end = schedule.end.addingTimeInterval(new.timeIntervalSince(old))   // keep the length
            }
            .navigationTitle(exists ? "Edit recording" : "Schedule recording")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(schedule.end <= schedule.start || schedule.title.isEmpty)
                }
            }
            .sheet(isPresented: $picking) { ChannelPicker { schedule.channel = $0 } }
        }
    }

    private func save() {
        var s = schedule
        // A changed time counts as a new showing
        if let old = model.schedules.first(where: { $0.id == s.id }), old.start != s.start { s.handled = nil }
        model.save(s)
        dismiss()
    }
}

struct ChannelPicker: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    let pick: (Channel) -> Void

    var body: some View {
        let list = model.channels.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
        let favourites = list.filter { model.favourites.contains($0.id) }
        NavigationStack {
            List {
                if !favourites.isEmpty { Section("Favourites") { rows(favourites) } }
                Section(favourites.isEmpty ? "" : "All") { rows(list) }
            }
            .listStyle(.plain)
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always))
            .navigationTitle("Choose a channel")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
    private func rows(_ list: [Channel]) -> some View {
        ForEach(list) { c in
            Button {
                dismiss()
                // Let this sheet close before another opens
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { pick(c) }
            } label: { ChannelRow(channel: c) }
            .buttonStyle(.plain)
        }
    }
}
