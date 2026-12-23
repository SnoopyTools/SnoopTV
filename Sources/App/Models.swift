import Foundation

struct Playlist: Codable, Identifiable, Hashable {
    var id = UUID().uuidString
    var name: String
    /// nil when it came from a file or pasted text
    var url: URL?
    /// A public directory of channels, where re-streams on unnamed servers can be hidden
    var isDirectory = false
    var updated = Date()
    var count = 0

    struct Preset: Identifiable {
        let name: String, about: String, url: String
        var id: String { url }
    }
    static let presets = [
        Preset(name: "Free-TV", about: "Mainstream free channels worldwide, by country",
               url: "https://raw.githubusercontent.com/Free-TV/IPTV/master/playlist.m3u8"),
        Preset(name: "iptv-org UK", about: "UK channels that stream publicly",
               url: "https://iptv-org.github.io/iptv/countries/uk.m3u"),
        Preset(name: "iptv-org News", about: "News channels worldwide",
               url: "https://iptv-org.github.io/iptv/categories/news.m3u"),
        Preset(name: "iptv-org English", about: "Everything in English (large)",
               url: "https://iptv-org.github.io/iptv/languages/eng.m3u"),
    ]
}

struct Recording: Codable, Identifiable, Hashable {
    enum State: String, Codable { case recording, done, failed }
    var id = UUID()
    var title: String
    var channel: Channel
    var started = Date()
    /// nil = until stopped by hand
    var plannedEnd: Date?
    var seconds = 0.0
    var bytes: Int64 = 0
    var state = State.recording
    var message: String?
    /// Only kept while rewinding live TV
    var temporary = false
    var position = 0.0
}

struct Settings: Codable, Equatable {
    var maxHeight = 0
    var minutesBefore = 1
    var minutesAfter = 5
    var standby = true
    var cellular = false
    var hideUnnamed = true
    var guides = [URL(string: "https://epgshare01.online/epgshare01/epg_ripper_UK1.xml.gz")!]
}

/// Small JSON files in Application Support.
enum Store {
    static let root: URL = {
        var u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("SnoopTV", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        try? u.setResourceValues(v)
        return u
    }()
    static let recordings: URL = {
        let u = root.appendingPathComponent("Recordings", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()

    static func load<T: Decodable>(_ name: String, _ fallback: T) -> T {
        guard let d = try? Data(contentsOf: root.appendingPathComponent(name + ".json")) else { return fallback }
        return (try? JSONDecoder().decode(T.self, from: d)) ?? fallback
    }
    static func save<T: Encodable>(_ name: String, _ value: T) {
        guard let d = try? JSONEncoder().encode(value) else { return }
        try? d.write(to: root.appendingPathComponent(name + ".json"), options: .atomic)
    }
    static func remove(_ name: String) {
        try? FileManager.default.removeItem(at: root.appendingPathComponent(name + ".json"))
    }
}

enum Format {
    static func length(_ s: Double) -> String {
        let t = Int(s)
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
    static func size(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
    static func time(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }
    static func day(_ d: Date) -> String {
        let c = Calendar.current
        if c.isDateInToday(d) { return "Today" }
        if c.isDateInTomorrow(d) { return "Tomorrow" }
        if c.isDateInYesterday(d) { return "Yesterday" }
        return d.formatted(.dateTime.weekday(.wide).day().month())
    }
    static func fileName(_ s: String) -> String {
        let ok = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " ._-"))
        let t = String(s.unicodeScalars.map { ok.contains($0) ? Character($0) : " " })
            .split(separator: " ").joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return t.isEmpty ? "Recording" : String(t.prefix(80))
    }
}
