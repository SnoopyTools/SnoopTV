import SwiftUI

/// Size and length of recordings in progress. Kept apart from AppModel so a long channel list isn't redrawn every few seconds.
@MainActor
final class LiveStats: ObservableObject {
    @Published var stats: [UUID: RecorderStats] = [:]
}

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var playlists: [Playlist] = Store.load("playlists", [])
    @Published private(set) var channels: [Channel] = []
    @Published private(set) var groups: [String] = []
    @Published private(set) var favourites: Set<String> = Set(Store.load("favourites", [String]()))
    @Published private(set) var schedules: [Schedule] = Store.load("schedules", [])
    @Published private(set) var recordings: [Recording] = Store.load("recordings", [])
    @Published private(set) var guide: [String: [Programme]] = [:]
    @Published private(set) var guideUpdated: Date?
    @Published private(set) var busy: String?
    @Published var error: String?
    @Published var settings: Settings = Store.load("settings", Settings()) {
        didSet {
            Store.save("settings", settings)
            if oldValue.hideUnnamed != settings.hideUnnamed { rebuildChannels() }
            if oldValue.standby != settings.standby { tick() }
        }
    }

    let live = LiveStats()
    let keepAlive = KeepAlive()

    private final class Active {
        let recorder: HLSRecorder
        private let lock = NSLock()
        private var _end: Date
        init(_ r: HLSRecorder, _ end: Date) { recorder = r; _end = end }
        var end: Date {
            get { lock.withLock { _end } }
            set { lock.withLock { _end = newValue } }
        }
    }
    private var active: [UUID: Active] = [:]
    private var byPlaylist: [String: [Channel]] = [:]
    private var timer: Timer?

    init() {
        for p in playlists { byPlaylist[p.id] = Store.load("channels-" + p.id, [Channel]()) }
        rebuildChannels()
        guide = Store.load("guide", [:])
        guideUpdated = Store.load("guide-date", nil)
        Notifier.shared.start()
        recover()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        tick()
        Notifier.shared.sync(schedules)
    }

    // MARK: - Playlists

    private func rebuildChannels() {
        var all: [Channel] = []
        for p in playlists {
            let list = byPlaylist[p.id] ?? []
            all += p.isDirectory && settings.hideUnnamed ? list.filter { !$0.isOnUnnamedServer } : list
        }
        channels = all
        groups = Array(Set(all.map(\.group).filter { !$0.isEmpty })).sorted()
    }

    private func store(_ p: Playlist, _ r: M3U.Result) {
        var p = p
        p.count = r.channels.count
        p.updated = Date()
        byPlaylist[p.id] = r.channels
        Store.save("channels-" + p.id, r.channels)
        if let i = playlists.firstIndex(where: { $0.id == p.id }) { playlists[i] = p } else { playlists.append(p) }
        Store.save("playlists", playlists)
        // Some lists name a hundred guides; only take a sensible number
        if r.guides.count <= 3 {
            for g in r.guides where !settings.guides.contains(g) && !p.isDirectory { settings.guides.append(g) }
        }
        rebuildChannels()
        Task { await refreshGuide(force: true) }
    }

    private func download(_ url: URL) async throws -> (String, URL) {
        var r = URLRequest(url: url)
        r.timeoutInterval = 30
        let (d, resp) = try await URLSession.shared.data(for: r)
        if let h = resp as? HTTPURLResponse, !(200..<300).contains(h.statusCode) {
            throw PlaylistError("The server said \(h.statusCode) for that link.")
        }
        return (String(decoding: d, as: UTF8.self), resp.url ?? url)
    }

    /// Returns true if it worked.
    @discardableResult
    func addPlaylist(url: URL, name: String, isDirectory: Bool = false, silent: Bool = false) async -> Bool {
        if !silent { busy = "Loading \(name)…" }
        defer { if !silent { busy = nil } }
        do {
            let (text, base) = try await download(url)
            var p = playlists.first { $0.url == url } ?? Playlist(name: name, url: url)
            p.name = name
            p.isDirectory = isDirectory
            // A single stream keeps the link that was typed, since the one it leads to may expire
            let single = text.contains("#EXT-X-TARGETDURATION") || text.contains("#EXT-X-STREAM-INF")
            store(p, try M3U.parse(text, playlistID: p.id, source: single ? url : base, name: name))
            return true
        } catch {
            // A daily background check that fails isn't worth an alert: it'll try again tomorrow.
            if !silent { self.error = error.localizedDescription }
            return false
        }
    }

    @discardableResult
    func addPlaylist(text: String, name: String) -> Bool {
        do {
            let p = Playlist(name: name)
            store(p, try M3U.parse(text, playlistID: p.id, source: nil, name: name))
            return true
        } catch { self.error = error.localizedDescription; return false }
    }

    @discardableResult
    func addPlaylist(file: URL) -> Bool {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        guard let d = try? Data(contentsOf: file) else { error = "Couldn't open that file."; return false }
        return addPlaylist(text: String(decoding: d, as: UTF8.self), name: file.deletingPathExtension().lastPathComponent)
    }

    func refreshPlaylists() async {
        for p in playlists {
            if let u = p.url { await addPlaylist(url: u, name: p.name, isDirectory: p.isDirectory) }
        }
    }

    /// Catches up any playlist not checked in the last day. Runs quietly: a channel list going stale
    /// shouldn't block the app the way a missing TV guide does.
    func autoRefreshPlaylists() async {
        let stale = playlists.filter { $0.url != nil && Date().timeIntervalSince($0.updated) > 24 * 3600 }
        guard !stale.isEmpty else { return }
        for p in stale {
            guard let u = p.url else { continue }
            await addPlaylist(url: u, name: p.name, isDirectory: p.isDirectory, silent: true)
        }
    }

    func renamePlaylist(_ p: Playlist, _ name: String) {
        guard let i = playlists.firstIndex(of: p), !name.isEmpty else { return }
        playlists[i].name = name
        Store.save("playlists", playlists)
    }

    func deletePlaylist(_ p: Playlist) {
        playlists.removeAll { $0.id == p.id }
        byPlaylist[p.id] = nil
        Store.remove("channels-" + p.id)
        Store.save("playlists", playlists)
        rebuildChannels()
    }

    func toggleFavourite(_ c: Channel) {
        if favourites.remove(c.id) == nil { favourites.insert(c.id) }
        Store.save("favourites", Array(favourites))
    }

    // MARK: - TV guide

    func programmes(_ c: Channel) -> [Programme] {
        for k in Guide.keys(for: c) { if let p = guide[k] { return p } }
        return []
    }
    func nowNext(_ c: Channel, at d: Date = Date()) -> (now: Programme?, next: Programme?) {
        let list = programmes(c)
        return (list.first { $0.isOn(d) }, list.first { $0.start > d })
    }

    func refreshGuide(force: Bool = false) async {
        if !force, let u = guideUpdated, Date().timeIntervalSince(u) < 12 * 3600 { return }
        let wanted = Set(channels.flatMap(Guide.keys(for:)))
        guard !wanted.isEmpty, !settings.guides.isEmpty else { return }
        let links = settings.guides
        busy = "Updating the TV guide…"
        var merged: [String: [Programme]] = [:]
        var problem: String?
        for link in links {
            do {
                let (tmp, resp) = try await URLSession.shared.download(from: link)
                if let h = resp as? HTTPURLResponse, !(200..<300).contains(h.statusCode) { throw PlaylistError("The TV guide's server said \(h.statusCode).") }
                let found = try await Task.detached(priority: .utility) { () -> [String: [Programme]] in
                    let xml = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".xml")
                    defer { try? FileManager.default.removeItem(at: xml); try? FileManager.default.removeItem(at: tmp) }
                    guard snoop_gunzip(tmp.path, xml.path) == 0 else { throw PlaylistError("Couldn't unpack the TV guide.") }
                    return try Guide.parse(file: xml, wanted: wanted, from: Date().addingTimeInterval(-6 * 3600), to: Date().addingTimeInterval(8 * 86400))
                }.value
                for (k, v) in found where merged[k] == nil { merged[k] = v }
            } catch { problem = error.localizedDescription }
        }
        busy = nil
        if !merged.isEmpty {
            guide = merged
            guideUpdated = Date()
            Store.save("guide", merged)
            Store.save("guide-date", guideUpdated)
        } else if force, let problem { error = "TV guide: " + problem }
    }

    // MARK: - Schedules

    private func saveSchedules() {
        Store.save("schedules", schedules)
        Notifier.shared.sync(schedules)
    }

    func save(_ s: Schedule) {
        if let i = schedules.firstIndex(where: { $0.id == s.id }) { schedules[i] = s } else { schedules.append(s) }
        schedules.sort { $0.start < $1.start }
        saveSchedules()
        Notifier.shared.ask()
        tick()
    }
    func delete(_ s: Schedule) {
        schedules.removeAll { $0.id == s.id }
        saveSchedules()
        tick()
    }
    func schedule(for p: Programme, on c: Channel) -> Schedule? {
        schedules.first { $0.channel.id == c.id && $0.start == p.start }
    }
    func newSchedule(_ c: Channel, _ p: Programme? = nil) -> Schedule {
        let next = Calendar.current.nextDate(after: Date(), matching: DateComponents(minute: 0), matchingPolicy: .nextTime) ?? Date()
        return Schedule(channel: c, title: p?.title ?? c.name, start: p?.start ?? next, end: p?.end ?? next.addingTimeInterval(3600),
                        minutesBefore: settings.minutesBefore, minutesAfter: settings.minutesAfter)
    }

    /// The next thing due to record, for the standby message.
    var upcoming: (schedule: Schedule, showing: Schedule.Showing)? {
        let now = Date()
        return schedules.compactMap { s in s.next(from: now).map { (s, $0) } }.min { $0.1.recordFrom < $1.1.recordFrom }
            .map { (schedule: $0.0, showing: $0.1) }
    }

    private func tick() {
        let now = Date()
        var changed = false
        var expired: [UUID] = []
        for i in schedules.indices {
            let s = schedules[i]
            guard let next = s.next(from: now) else {
                if s.repeats == .once && s.enabled {
                    if s.handled == nil {
                        var r = Recording(title: s.title, channel: s.channel, started: s.start, state: .failed)
                        r.message = "Missed: SnoopTV wasn't running."
                        recordings.insert(r, at: 0)
                        saveRecordings()
                    }
                    expired.append(s.id)
                }
                continue
            }
            if next.recordFrom.timeIntervalSince(now) < 150 { Notifier.shared.cancel(s, next) }
            if next.recordFrom <= now {
                schedules[i].handled = next.start
                changed = true
                startRecording(s.channel, title: s.title, until: next.recordUntil)
            }
        }
        if !expired.isEmpty { schedules.removeAll { expired.contains($0.id) }; changed = true }
        if changed { saveSchedules() }
        keepAlive.set(!active.isEmpty || (settings.standby && upcoming != nil))
    }

    // MARK: - Recordings

    private func saveRecordings() { Store.save("recordings", recordings) }
    static func folder(_ id: UUID) -> URL { Store.recordings.appendingPathComponent(id.uuidString) }

    var recordingNow: [Recording] { recordings.filter { $0.state == .recording && !$0.temporary } }
    var library: [Recording] { recordings.filter { $0.state != .recording && !$0.temporary } }
    func activeRecording(_ c: Channel) -> Recording? { recordingNow.first { $0.channel.id == c.id } }

    @discardableResult
    func startRecording(_ c: Channel, title: String? = nil, until: Date? = nil, temporary: Bool = false) -> Recording {
        var r = Recording(title: title ?? nowNext(c).now?.title ?? c.name, channel: c, plannedEnd: until)
        r.temporary = temporary
        recordings.insert(r, at: 0)
        saveRecordings()
        run(r)
        return r
    }

    private func run(_ r: Recording) {
        let rec = HLSRecorder(source: r.channel.url, headers: r.channel.headers, folder: Self.folder(r.id),
                              maxHeight: settings.maxHeight, allowCellular: settings.cellular || r.temporary)
        let job = Active(rec, r.plannedEnd ?? .distantFuture)
        active[r.id] = job
        keepAlive.set(true)
        let id = r.id, before = LocalPlaylist.measure(folder: Self.folder(id))
        rec.onUpdate = { [weak self] s in
            var s = s
            s.seconds += before.seconds
            s.bytes += before.bytes
            Task { @MainActor in if self?.active[id] != nil { self?.live.stats[id] = s } }
        }
        Task.detached(priority: .utility) { [weak self] in
            var problem: Error?
            do { try await rec.run { job.end } } catch { problem = error }
            await self?.finished(id, problem)
        }
    }

    private func finished(_ id: UUID, _ problem: Error?) {
        active[id] = nil
        let missed = live.stats[id]?.missed ?? 0
        live.stats[id] = nil
        defer { tick() }
        guard let i = recordings.firstIndex(where: { $0.id == id }) else {
            try? FileManager.default.removeItem(at: Self.folder(id))   // deleted while recording
            return
        }
        settle(i)
        if let problem { recordings[i].message = problem.localizedDescription }
        else if recordings[i].state == .failed { recordings[i].message = "The channel wasn't available." }
        else if missed > 0 { recordings[i].message = "A few seconds are missing where the signal dropped." }
        saveRecordings()
        let r = recordings[i]
        if !r.temporary {
            Notifier.shared.say(r.state == .done ? "Recorded \(r.title)" : "Couldn't record \(r.title)",
                                r.state == .done ? "\(Format.length(r.seconds)), \(Format.size(r.bytes))" : (r.message ?? ""))
        }
    }

    private func settle(_ i: Int) {
        let f = Self.folder(recordings[i].id)
        for n in ["video", "audio"] { LocalPlaylist.finish(folder: f, name: n) }
        let m = LocalPlaylist.measure(folder: f)
        recordings[i].seconds = m.seconds
        recordings[i].bytes = m.bytes
        recordings[i].state = m.seconds > 0 ? .done : .failed
    }

    /// After a restart: carries on recordings that still have time left and tidies up the rest.
    private func recover() {
        for r in recordings where r.temporary { try? FileManager.default.removeItem(at: Self.folder(r.id)) }
        recordings.removeAll(where: \.temporary)
        for i in recordings.indices where recordings[i].state == .recording {
            if let end = recordings[i].plannedEnd, end > Date() {
                run(recordings[i])
            } else {
                settle(i)
                recordings[i].message = "Cut short: SnoopTV was closed while recording."
            }
        }
        saveRecordings()
    }

    func stop(_ id: UUID) { active[id]?.recorder.stop() }

    func setEnd(_ id: UUID, _ end: Date?) {
        guard let i = recordings.firstIndex(where: { $0.id == id }) else { return }
        recordings[i].plannedEnd = end
        active[id]?.end = end ?? .distantFuture
        saveRecordings()
    }
    func keep(_ id: UUID) {
        guard let i = recordings.firstIndex(where: { $0.id == id }) else { return }
        recordings[i].temporary = false
        saveRecordings()
    }
    func rename(_ id: UUID, _ title: String) {
        guard let i = recordings.firstIndex(where: { $0.id == id }), !title.isEmpty else { return }
        recordings[i].title = title
        saveRecordings()
    }
    func setPosition(_ id: UUID, _ p: Double) {
        guard let i = recordings.firstIndex(where: { $0.id == id }) else { return }
        recordings[i].position = p
        saveRecordings()
    }
    func deleteRecording(_ id: UUID) {
        recordings.removeAll { $0.id == id }
        saveRecordings()
        if let a = active[id] { a.recorder.stop() } else { try? FileManager.default.removeItem(at: Self.folder(id)) }
    }
}
