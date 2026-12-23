import SwiftUI

struct ChannelLogo: View {
    let channel: Channel
    var size: CGFloat = 46

    var body: some View {
        AsyncImage(url: channel.logo) { phase in
            if let image = phase.image {
                image.resizable().scaledToFit().padding(5)
            } else {
                Text(initials).font(.system(size: size * 0.32, weight: .bold, design: .rounded)).foregroundStyle(.secondary)
            }
        }
        .frame(width: size * 1.25, height: size)
        .background(Color(white: 0.2), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityHidden(true)
    }

    private var initials: String {
        let words = channel.name.split(separator: " ").prefix(2)
        return words.count > 1 ? words.compactMap(\.first).map(String.init).joined().uppercased() : String(channel.name.prefix(3)).uppercased()
    }
}

struct RecordingDot: View {
    @State private var dim = false
    var body: some View {
        Circle().fill(.red).frame(width: 9, height: 9).opacity(dim ? 0.35 : 1)
            .onAppear { withAnimation(.easeInOut(duration: 0.8).repeatForever()) { dim = true } }
            .accessibilityLabel("Recording")
    }
}

/// Start recording now, for a chosen length.
struct RecordMenu<L: View>: View {
    @EnvironmentObject var model: AppModel
    let channel: Channel
    @ViewBuilder var label: () -> L

    var body: some View {
        Menu {
            if let p = model.nowNext(channel).now {
                Button("Until \(p.title) ends (\(Format.time(p.end)))") {
                    model.startRecording(channel, title: p.title, until: p.end.addingTimeInterval(Double(model.settings.minutesAfter * 60)))
                }
            }
            Button("Until I stop it") { model.startRecording(channel) }
            ForEach([30, 60, 120, 180], id: \.self) { m in
                Button(m < 60 ? "\(m) minutes" : "\(m / 60) hour\(m > 60 ? "s" : "")") {
                    model.startRecording(channel, until: Date().addingTimeInterval(Double(m * 60)))
                }
            }
        } label: { label() }
    }
}

struct ProgrammeRow: View {
    @EnvironmentObject var model: AppModel
    let programme: Programme
    let channel: Channel
    var showsChannel = false
    var record: () -> Void

    var body: some View {
        let scheduled = model.schedule(for: programme, on: channel) != nil
        let past = programme.end < Date()
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                if showsChannel {
                    Text("\(channel.name) · \(Format.day(programme.start))").font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    Text(Format.time(programme.start)).monospacedDigit().foregroundStyle(.secondary)
                    Text(programme.title).fontWeight(.semibold)
                }
                if let s = programme.subtitle { Text(s).font(.subheadline) }
                if let a = programme.about { Text(a).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
            }
            Spacer(minLength: 0)
            if !past {
                Button(action: record) {
                    Image(systemName: scheduled ? "record.circle.fill" : "record.circle").font(.title2)
                        .foregroundStyle(scheduled ? Color.red : Color.accent)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(scheduled ? "Edit recording" : "Record \(programme.title)")
            }
        }
        .opacity(past ? 0.45 : 1)
    }
}
