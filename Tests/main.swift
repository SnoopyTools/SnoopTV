// Engine tests, run on Linux: Tests/run.sh
import Foundation

var failed = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "  ok   \(what)" : "  FAIL \(what)"); if !ok { failed += 1 } }
let dir = URL(fileURLWithPath: CommandLine.arguments[1])
let base = CommandLine.arguments[2]

func job(_ folder: URL) throws -> URL {
    let u = folder.appendingPathComponent("job.txt")
    try ExportJob.text(folder: folder).write(to: u, atomically: true, encoding: .utf8)
    return u
}
func export(_ folder: URL, _ name: String) throws -> (Int32, String?) {
    var n: Int32 = 0, cancel: Int32 = 0
    let e = snoop_export(try job(folder).path, dir.appendingPathComponent(name).path, &n, nil, nil, &cancel)
    defer { snoop_free(e) }
    return (n, e.map { String(cString: $0) })
}

print("Playlists")
let sample = """
#EXTM3U x-tvg-url="https://a.test/g.xml.gz, https://b.test/h.xml"
#EXTINF:-1 tvg-id="BBCNews.uk@SD" tvg-logo="https://x.test/l.png" group-title="News, UK",BBC News, Live (1080p) [Geo-blocked]
#EXTVLCOPT:http-user-agent=Test Agent/1.0
https://one.test/a.m3u8
#EXTINF:-1,Second
https://two.test/b.m3u8|User-Agent=Pipe%20Agent&Referer=https://r.test/
#EXTINF:-1,Repeat
https://one.test/a.m3u8
#EXTINF:-1,Numbered
http://45.1.2.3/x/index.m3u8
"""
let r = try M3U.parse(sample, playlistID: "p", source: nil, name: "n")
check(r.channels.count == 3, "three channels, repeat dropped")
check(r.guides.count == 2, "guide links found")
check(r.channels[0].name == "BBC News, Live" && r.channels[0].notes == ["1080p", "Geo-blocked"], "name tidied: \(r.channels[0].name) \(r.channels[0].notes)")
check(r.channels[0].group == "News, UK" && r.channels[0].userAgent == "Test Agent/1.0", "group with a comma, user agent")
check(r.channels[1].userAgent == "Pipe Agent" && r.channels[1].referrer == "https://r.test/", "pipe headers")
check(r.channels[2].isOnUnnamedServer && !r.channels[0].isOnUnnamedServer, "bare-number server spotted")
let one = try M3U.parse("#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6,\na.ts", playlistID: "p", source: URL(string: "https://c.test/live.m3u8"), name: "Mine")
check(one.channels.count == 1 && one.channels[0].name == "Mine", "a single stream link becomes one channel")
check((try? M3U.parse("<html>", playlistID: "p", source: nil, name: "")) == nil, "web page refused")
var real: [Channel] = []
for f in ["uk.m3u", "playlist.m3u8"] {
    if let t = try? String(contentsOf: dir.appendingPathComponent("../samples/\(f)"), encoding: .utf8) {
        let p = try M3U.parse(t, playlistID: f, source: nil, name: f)
        real += p.channels
        print("       \(f): \(p.channels.count) channels")
    }
}

print("Schedules")
var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Europe/London")!
func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ mi: Int = 0) -> Date { cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: mi))! }
let ch = r.channels[0]
var s = Schedule(channel: ch, title: "News", start: at(2027, 3, 26, 21), end: at(2027, 3, 26, 22))
check(s.next(from: at(2027, 3, 26, 21, 30), calendar: cal)?.start == s.start, "already on: still picked up")
check(s.next(from: at(2027, 3, 26, 22, 4), calendar: cal) != nil && s.next(from: at(2027, 3, 26, 22, 6), calendar: cal) == nil, "extra minutes at the end")
s.repeats = .daily; s.handled = s.start
check(s.next(from: at(2027, 3, 26, 21, 30), calendar: cal)?.start == at(2027, 3, 27, 21), "handled showing isn't restarted")
check(s.next(from: at(2027, 3, 28, 12), calendar: cal)?.start == at(2027, 3, 28, 21), "clocks go forward: still 9pm")
s.repeats = .weekdays
check(s.next(from: at(2027, 3, 26, 23), calendar: cal)?.start == at(2027, 3, 29, 21), "weekdays skips the weekend")
s.repeats = .weekly
check(s.next(from: at(2027, 3, 26, 23), calendar: cal)?.start == at(2027, 4, 2, 21), "weekly")
var late = Schedule(channel: ch, title: "Film", start: at(2027, 1, 1, 23, 30), end: at(2027, 1, 2, 1, 30)); late.repeats = .daily
check(late.next(from: at(2027, 1, 5, 0, 45), calendar: cal)?.start == at(2027, 1, 4, 23, 30), "programme running past midnight")
s.enabled = false
check(s.next(from: at(2027, 3, 26, 21), calendar: cal) == nil, "switched off")

print("Guide")
check(Guide.date("20261223003000 +0100") == ISO8601DateFormatter().date(from: "2026-12-22T23:30:00Z"), "time zones")
check(Guide.key(id: "BBCNews.uk@SD") == Guide.key(id: "BBC.News.HD.uk"), "same channel spelt two ways")
let gz = dir.appendingPathComponent("../samples/epg.gz")
if FileManager.default.fileExists(atPath: gz.path) {
    let xml = dir.appendingPathComponent("epg.xml")
    check(snoop_gunzip(gz.path, xml.path) == 0, "unpacked")
    let t0 = Date()
    let g = try Guide.parse(file: xml, wanted: Set(real.flatMap(Guide.keys(for:))), from: Date().addingTimeInterval(-86400), to: Date().addingTimeInterval(8 * 86400))
    let matched = Set(real.filter { c in Guide.keys(for: c).contains { g[$0] != nil } }.map(\.name))
    print("       \(matched.count) channels matched in \(String(format: "%.1f", Date().timeIntervalSince(t0)))s: \(matched.sorted().prefix(40).joined(separator: ", "))")
    check(matched.count > 10, "real UK guide matches real channels")
}

print("Recording")
func record(_ path: String, _ name: String, _ secs: Double, height: Int = 0) async throws -> (RecorderStats, URL) {
    let folder = dir.appendingPathComponent(name)
    let rec = HLSRecorder(source: URL(string: base + path)!, headers: ["User-Agent": "SnoopTest"], folder: folder, maxHeight: height, minimumFree: 1000)
    let end = Date().addingTimeInterval(secs)
    return (try await rec.run { end }, folder)
}
async let a = record("/live/index.m3u8", "ts", 32)
async let b = record("/split/master.m3u8", "split", 14)
do { _ = try await record("/enc.m3u8", "enc", 5); check(false, "encrypted refused") }
catch { check(error as? RecorderError == .encrypted, "encrypted refused") }
do { _ = try await record("/page.html", "page", 5); check(false, "non-HLS refused") }
catch { check(error as? RecorderError == .notHLS, "non-HLS refused") }
let t1 = Date()
_ = try? await record("/nothing.m3u8", "none", 4)
check(abs(Date().timeIntervalSince(t1) - 4) < 2, "dead channel keeps trying until the end time, then stops")

let (bs, bf) = try await b
check(bs.seconds > 6, "separate audio: \(bs)")
var e = try export(bf, "split-out"); check(e.0 == 1 && e.1 == nil, "separate audio joined into MP4 \(e.1 ?? "")")
let (st, f) = try await a
check(st.seconds > 18, "recorded through an outage: \(st)")
let pl = try String(contentsOf: f.appendingPathComponent("video.m3u8"), encoding: .utf8)
check(pl.hasSuffix("#EXT-X-ENDLIST\n"), "playlist finished")
e = try export(f, "ts-out"); check(e.0 == 1 && e.1 == nil, "MP4 made \(e.1 ?? "")")
// Carry on in the same folder, now with a different picture size
let before = LocalPlaylist.measure(folder: f).seconds
_ = try await record("/other/index.m3u8", "ts", 10)
let m = LocalPlaylist.measure(folder: f)
check(m.seconds > before + 4, "carried on after a restart: \(before) -> \(m.seconds)")
let pl2 = try String(contentsOf: f.appendingPathComponent("video.m3u8"), encoding: .utf8)
check(pl2.components(separatedBy: "#EXT-X-ENDLIST").count == 2 && pl2.contains("#EXT-X-DISCONTINUITY"), "one end mark, break marked")
e = try export(f, "two-out"); check(e.0 == 2 && e.1 == nil, "format change starts a second MP4 \(e.1 ?? "")")
print(failed == 0 ? "ALL PASSED" : "\(failed) FAILED")
exit(failed == 0 ? 0 : 1)
