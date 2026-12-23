import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum RecorderError: LocalizedError, Equatable {
    case encrypted, notHLS, diskFull
    var errorDescription: String? {
        switch self {
        case .encrypted: return "This channel is encrypted, so it can only be watched, not recorded."
        case .notHLS: return "This channel doesn't use an HLS (.m3u8) stream, so it can't be recorded."
        case .diskFull: return "Stopped: the iPhone is nearly out of storage."
        }
    }
}

struct RecorderStats: Equatable {
    var seconds = 0.0
    var bytes: Int64 = 0
    var pieces = 0
    /// Pieces that had already gone by the time they could be fetched
    var missed = 0
    var reconnecting = false
}

/// Saves a live HLS stream to a folder exactly as broadcast: the pieces plus a playlist that plays them back.
/// The playlist grows as it records, so a recording can be watched from the start while it's still going.
final class HLSRecorder {
    static let indexName = "index.m3u8"

    private let source: URL
    private let headers: [String: String]
    private let folder: URL
    private let maxHeight: Int
    private let session: URLSession
    private let minimumFree: Int64
    private let lock = NSLock()
    private var stats = RecorderStats()
    private var stopping = false

    /// Called on a background thread after each piece.
    var onUpdate: ((RecorderStats) -> Void)?

    init(source: URL, headers: [String: String], folder: URL, maxHeight: Int = 0,
         allowCellular: Bool = true, minimumFree: Int64 = 400_000_000) {
        self.source = source
        self.headers = headers
        self.folder = folder
        self.maxHeight = maxHeight
        self.minimumFree = minimumFree
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 15
        c.timeoutIntervalForResource = 60
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        #if !os(Linux)
        c.allowsCellularAccess = allowCellular
        c.waitsForConnectivity = false
        #endif
        session = URLSession(configuration: c)
    }

    func stop() { lock.withLock { stopping = true } }
    private var isStopping: Bool { lock.withLock { stopping } }

    private func update(_ change: (inout RecorderStats) -> Void) {
        let s = lock.withLock { () -> RecorderStats in change(&stats); return stats }
        onUpdate?(s)
    }

    /// Records until `until()` passes, `stop()` is called or the stream ends. Lost connections are retried until then.
    @discardableResult
    func run(until: @escaping () -> Date) async throws -> RecorderStats {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { session.finishTasksAndInvalidate() }

        var failures = 0
        while true {
            if isStopping || Date() >= until() { break }
            do {
                let plan = try await makePlan()
                failures = 0
                try writeMaster(plan)
                let ended = try await withThrowingTaskGroup(of: Bool.self) { group -> Bool in
                    group.addTask { try await self.record(plan.video, name: "video", main: true, until: until) }
                    if let a = plan.audio {
                        group.addTask { try await self.record(a, name: "audio", main: false, until: until) }
                    }
                    var ended = true
                    for try await r in group { ended = ended && r }
                    return ended
                }
                if ended { break }
            } catch let e as RecorderError {
                close()
                throw e
            } catch {
                failures += 1
                update { $0.reconnecting = true }
                await pause(min(30, Double(2 * failures)), until: until)
            }
        }
        close()
        return lock.withLock { stats }
    }

    // MARK: - Choosing the stream

    private struct Plan {
        var video: URL
        var audio: URL?
        var attrs: [String: String]
        var audioAttrs: [String: String]
    }

    private func makePlan() async throws -> Plan {
        let (text, base) = try await text(source)
        guard text.contains("#EXTM3U") else { throw RecorderError.notHLS }
        guard HLS.isMaster(text) else { return Plan(video: base, audio: nil, attrs: [:], audioAttrs: [:]) }
        let m = HLS.master(text, base: base)
        if m.encrypted { throw RecorderError.encrypted }
        guard let v = HLS.choose(m.variants, maxHeight: maxHeight) else { throw URLError(.badServerResponse) }
        let renditions = v.attrs["AUDIO"].flatMap { m.audio[$0] } ?? []
        let audio = renditions.first { $0.attrs["DEFAULT"] == "YES" } ?? renditions.first
        // Some streams list the audio inside the video as if it were separate
        let separate = audio.flatMap { $0.url == v.url ? nil : $0 }
        return Plan(video: v.url, audio: separate?.url, attrs: v.attrs, audioAttrs: separate?.attrs ?? [:])
    }

    /// index.m3u8 points at video.m3u8, and audio.m3u8 if the sound is separate.
    private func writeMaster(_ p: Plan) throws {
        let url = folder.appendingPathComponent(Self.indexName)
        if FileManager.default.fileExists(atPath: url.path) { return }
        var s = "#EXTM3U\n#EXT-X-VERSION:6\n"
        if p.audio != nil {
            let name = (p.audioAttrs["NAME"] ?? "Audio").replacingOccurrences(of: "\"", with: "")
            s += "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"aud\",NAME=\"\(name)\",DEFAULT=YES,AUTOSELECT=YES"
            if let l = p.audioAttrs["LANGUAGE"] { s += ",LANGUAGE=\"\(l)\"" }
            s += ",URI=\"audio.m3u8\"\n"
        }
        s += "#EXT-X-STREAM-INF:BANDWIDTH=\(p.attrs["BANDWIDTH"] ?? "5000000")"
        if let c = p.attrs["CODECS"] { s += ",CODECS=\"\(c)\"" }
        if let r = p.attrs["RESOLUTION"] { s += ",RESOLUTION=\(r)" }
        if let f = p.attrs["FRAME-RATE"] { s += ",FRAME-RATE=\(f)" }
        if p.audio != nil { s += ",AUDIO=\"aud\"" }
        s += "\nvideo.m3u8\n"
        try s.write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: - Recording one playlist

    private func record(_ url: URL, name: String, main: Bool, until: @escaping () -> Date) async throws -> Bool {
        let out = try LocalPlaylist(folder: folder, name: name)
        var last: Int?
        var map: HLS.Part?
        var mapFile: String?
        var gap = out.count > 0     // carrying on after a break
        var failures = 0

        while true {
            if isStopping || Date() >= until() { return true }
            let began = Date()
            let list: HLS.Media
            do {
                let (t, base) = try await text(url)
                guard t.contains("#EXTM3U") else { throw URLError(.badServerResponse) }
                list = HLS.media(t, base: base)
                failures = 0
            } catch {
                failures += 1
                if main { update { $0.reconnecting = true } }
                // Links can expire: after a few failures start again from the channel's own link.
                if failures >= 4 { throw error }
                await pause(Double(failures), until: until)
                continue
            }
            if list.encrypted { throw RecorderError.encrypted }

            var fresh: [HLS.Segment]
            if let l = last, let newest = list.segments.last?.sequence, newest >= l {
                fresh = list.segments.filter { $0.sequence > l }
                if let f = fresh.first, f.sequence > l + 1 {
                    gap = true
                    if main { update { $0.missed += f.sequence - l - 1 } }
                }
            } else {
                // First look, or the broadcaster restarted its numbering
                if last != nil && !list.segments.isEmpty { gap = true }
                fresh = list.ended ? list.segments : Array(list.segments.suffix(3))
            }

            for seg in fresh {
                if isStopping || Date() >= until() { return true }
                if let free = freeSpace(), free < minimumFree { throw RecorderError.diskFull }
                if seg.map != map || (seg.map != nil && mapFile == nil) {
                    map = seg.map
                    mapFile = nil
                    if let m = seg.map, let d = try? await fetch(m) {
                        mapFile = try out.save(d, ext: "mp4", prefix: "init")
                    }
                }
                if seg.map != nil && mapFile == nil { gap = true; continue }
                guard let data = try? await fetch(seg.part), !data.isEmpty else {
                    gap = true
                    last = seg.sequence
                    if main { update { $0.missed += 1; $0.reconnecting = true } }
                    continue
                }
                let ext = seg.map != nil ? "m4s" : (Self.looksLikeTS(data) ? "ts" : "aac")
                let file = try out.save(data, ext: ext, prefix: "p")
                try out.append(file: file, duration: seg.duration, target: list.target,
                               discontinuity: (seg.discontinuity || gap) && out.count > 0, map: mapFile, date: seg.date)
                gap = false
                last = seg.sequence
                update {
                    $0.bytes += Int64(data.count)
                    if main { $0.seconds += seg.duration; $0.pieces += 1; $0.reconnecting = false }
                }
            }
            if list.ended { return true }
            let wait = (fresh.isEmpty ? list.target / 2 : list.target) - Date().timeIntervalSince(began)
            await pause(max(0.5, wait), until: until)
        }
    }

    private static func looksLikeTS(_ d: Data) -> Bool {
        d.first == 0x47 && (d.count <= 188 || d[d.startIndex + 188] == 0x47)
    }

    private func close() {
        for n in ["video", "audio"] { LocalPlaylist.finish(folder: folder, name: n) }
    }

    /// Waits, but notices a stop or the end time within a second.
    private func pause(_ seconds: Double, until: () -> Date) async {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end, !isStopping, Date() < until() {
            let left = min(1, end.timeIntervalSinceNow)
            if left > 0 { try? await Task.sleep(nanoseconds: UInt64(left * 1e9)) }
        }
    }

    private func freeSpace() -> Int64? {
        #if os(Linux)
        let a = try? FileManager.default.attributesOfFileSystem(forPath: folder.path)
        return (a?[.systemFreeSize] as? NSNumber)?.int64Value
        #else
        return try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        #endif
    }

    // MARK: - Network

    private func request(_ url: URL) -> URLRequest {
        var r = URLRequest(url: url)
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        return r
    }

    private func text(_ url: URL) async throws -> (String, URL) {
        let (d, resp) = try await session.data(for: request(url))
        guard let h = resp as? HTTPURLResponse, (200..<300).contains(h.statusCode) else { throw URLError(.badServerResponse) }
        return (String(decoding: d.prefix(4_000_000), as: UTF8.self), resp.url ?? url)
    }

    private func fetch(_ p: HLS.Part) async throws -> Data {
        var r = request(p.url)
        if let b = p.range { r.setValue("bytes=\(b.lowerBound)-\(b.upperBound)", forHTTPHeaderField: "Range") }
        var problem: Error = URLError(.unknown)
        for attempt in 0..<3 {
            if isStopping { break }
            do {
                let (d, resp) = try await session.data(for: r)
                guard let h = resp as? HTTPURLResponse, (200..<300).contains(h.statusCode) else { throw URLError(.badServerResponse) }
                if let b = p.range, h.statusCode == 200, Int64(d.count) > b.upperBound {
                    return d.subdata(in: Int(b.lowerBound)..<Int(b.upperBound + 1))   // server ignored the range
                }
                return d
            } catch {
                problem = error
                try? await Task.sleep(nanoseconds: UInt64(attempt + 1) * 500_000_000)
            }
        }
        throw problem
    }
}

/// video.m3u8 / audio.m3u8 in a recording's folder.
final class LocalPlaylist {
    private let folder: URL
    private let name: String
    private let url: URL
    private var target = 0
    private var body = ""
    private var map: String?
    private var files = 0
    private(set) var count = 0

    init(folder: URL, name: String) throws {
        self.folder = folder
        self.name = name
        url = folder.appendingPathComponent(name + ".m3u8")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
        // Carry on an earlier recording in the same folder
        if let old = try? String(contentsOf: url, encoding: .utf8) {
            var keep: [Substring] = []
            for l in old.split(separator: "\n") {
                if l.hasPrefix("#EXT-X-TARGETDURATION:") { target = Int(l.dropFirst(22)) ?? 0 }
                else if ["#EXTM3U", "#EXT-X-VERSION", "#EXT-X-MEDIA-SEQUENCE", "#EXT-X-PLAYLIST-TYPE", "#EXT-X-ENDLIST"].contains(where: { l.hasPrefix($0) }) { continue }
                else { keep.append(l); if !l.hasPrefix("#") { count += 1 } }
            }
            body = keep.isEmpty ? "" : keep.joined(separator: "\n") + "\n"
            files = (try? FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent(name).path).count) ?? count
        }
    }

    func save(_ d: Data, ext: String, prefix: String) throws -> String {
        files += 1
        let rel = name + "/" + prefix + String(format: "%06d", files) + "." + ext
        try d.write(to: folder.appendingPathComponent(rel))
        return rel
    }

    func append(file: String, duration: Double, target t: Double, discontinuity: Bool, map m: String?, date: String?) throws {
        var s = ""
        if discontinuity { s += "#EXT-X-DISCONTINUITY\n" }
        if let m, m != map { s += "#EXT-X-MAP:URI=\"\(m)\"\n"; map = m }
        if let date { s += "#EXT-X-PROGRAM-DATE-TIME:\(date)\n" }
        s += String(format: "#EXTINF:%.5f,\n", duration) + file + "\n"
        body += s
        count += 1
        let need = max(target, Int(t.rounded(.up)), Int(duration.rounded(.up)))
        if need != target || !FileManager.default.fileExists(atPath: url.path) || hasEnd {
            target = need
            hasEnd = false
            try (header + body).write(to: url, atomically: true, encoding: .utf8)
        } else {
            let h = try FileHandle(forWritingTo: url)
            defer { try? h.close() }
            try h.seekToEnd()
            try h.write(contentsOf: Data(s.utf8))
        }
    }
    private var hasEnd = true   // an earlier recording's end mark must be rewritten away

    private var header: String {
        "#EXTM3U\n#EXT-X-VERSION:6\n#EXT-X-TARGETDURATION:\(target)\n#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-PLAYLIST-TYPE:EVENT\n"
    }

    /// Marks a recording as complete, including one cut short because the app was closed.
    static func finish(folder: URL, name: String) {
        let u = folder.appendingPathComponent(name + ".m3u8")
        guard var s = try? String(contentsOf: u, encoding: .utf8), !s.contains("#EXT-X-ENDLIST") else { return }
        if !s.hasSuffix("\n") { s += "\n" }
        try? (s + "#EXT-X-ENDLIST\n").write(to: u, atomically: true, encoding: .utf8)
    }

    /// Length and size of what's in a folder, for recordings recovered after the app was closed.
    static func measure(folder: URL) -> (seconds: Double, bytes: Int64) {
        var seconds = 0.0
        if let s = try? String(contentsOf: folder.appendingPathComponent("video.m3u8"), encoding: .utf8) {
            for l in s.split(separator: "\n") where l.hasPrefix("#EXTINF:") {
                seconds += Double(l.dropFirst(8).split(separator: ",").first ?? "") ?? 0
            }
        }
        var bytes: Int64 = 0
        if let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let f as URL in e { bytes += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
        }
        return (seconds, bytes)
    }
}
