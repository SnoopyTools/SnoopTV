import Foundation

/// Reads live HLS playlists: which qualities exist, and which pieces are available now.
enum HLS {
    struct Variant {
        var url: URL
        var bandwidth = 0
        var height = 0
        var attrs: [String: String]
    }
    struct Master {
        var variants: [Variant] = []
        /// GROUP-ID -> separate audio playlists
        var audio: [String: [(attrs: [String: String], url: URL)]] = [:]
        var encrypted = false
    }
    struct Part: Equatable {
        var url: URL
        var range: ClosedRange<Int64>?
    }
    struct Segment {
        var part: Part
        var sequence: Int
        var duration: Double
        var discontinuity: Bool
        var map: Part?
        var date: String?
    }
    struct Media {
        var segments: [Segment] = []
        var target: Double = 6
        var ended = false
        var encrypted = false
    }

    static func attributes(_ s: Substring) -> [String: String] {
        var out: [String: String] = [:]
        var key = "", value = "", inKey = true, quoted = false
        func flush() {
            let k = key.trimmingCharacters(in: .whitespaces)
            if !k.isEmpty { out[k] = value }
            key = ""; value = ""; inKey = true
        }
        for ch in s {
            if inKey { if ch == "=" { inKey = false } else if ch != "," { key.append(ch) } }
            else if ch == "\"" { quoted.toggle() }
            else if ch == ",", !quoted { flush() }
            else { value.append(ch) }
        }
        flush()
        return out
    }

    private static func lines(_ t: String) -> [String] {
        t.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    private static func resolve(_ s: String, _ base: URL) -> URL? { URL(string: s, relativeTo: base)?.absoluteURL }
    private static func encrypts(_ a: [String: String]) -> Bool { (a["METHOD"] ?? "NONE").uppercased() != "NONE" }

    static func isMaster(_ t: String) -> Bool { t.contains("#EXT-X-STREAM-INF") }

    static func master(_ text: String, base: URL) -> Master {
        var m = Master()
        var pending: [String: String]?
        for line in lines(text) {
            if line.hasPrefix("#EXT-X-STREAM-INF:") {
                pending = attributes(line.dropFirst(18))
            } else if line.hasPrefix("#EXT-X-MEDIA:") {
                let a = attributes(line.dropFirst(13))
                if a["TYPE"]?.uppercased() == "AUDIO", let g = a["GROUP-ID"], let u = a["URI"].flatMap({ resolve($0, base) }) {
                    m.audio[g, default: []].append((a, u))
                }
            } else if line.hasPrefix("#EXT-X-SESSION-KEY:") {
                if encrypts(attributes(line.dropFirst(19))) { m.encrypted = true }
            } else if !line.hasPrefix("#"), let a = pending {
                pending = nil
                guard let u = resolve(line, base) else { continue }
                let h = a["RESOLUTION"]?.lowercased().split(separator: "x").last.flatMap { Int($0) } ?? 0
                m.variants.append(Variant(url: u, bandwidth: Int(a["BANDWIDTH"] ?? "") ?? 0, height: h, attrs: a))
            }
        }
        return m
    }

    /// Best picture no taller than `maxHeight` (0 = no limit); the smallest one if they're all taller.
    static func choose(_ variants: [Variant], maxHeight: Int) -> Variant? {
        let sorted = variants.sorted { ($0.height, $0.bandwidth) < ($1.height, $1.bandwidth) }
        if maxHeight <= 0 { return sorted.last }
        return sorted.last { $0.height <= maxHeight } ?? sorted.first
    }

    static func media(_ text: String, base: URL) -> Media {
        var m = Media()
        var seq = 0, duration = 0.0, disc = false
        var map: Part?, range: (len: Int64, start: Int64?)?, date: String?
        var lastEnd: [URL: Int64] = [:]

        func byteRange(_ s: String) -> (len: Int64, start: Int64?)? {
            let p = s.split(separator: "@")
            guard let len = p.first.flatMap({ Int64($0) }), len > 0 else { return nil }
            return (len, p.count > 1 ? Int64(p[1]) : nil)
        }
        for line in lines(text) {
            if line.hasPrefix("#EXTINF:") {
                duration = Double(line.dropFirst(8).split(separator: ",").first.map(String.init) ?? "") ?? 0
            } else if line.hasPrefix("#EXT-X-TARGETDURATION:") {
                m.target = max(1, Double(line.dropFirst(22)) ?? 6)
            } else if line.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") {
                seq = Int(line.dropFirst(22)) ?? 0
            } else if line == "#EXT-X-DISCONTINUITY" {
                disc = true
            } else if line.hasPrefix("#EXT-X-PROGRAM-DATE-TIME:") {
                date = String(line.dropFirst(25))
            } else if line.hasPrefix("#EXT-X-KEY:") {
                if encrypts(attributes(line.dropFirst(11))) { m.encrypted = true }
            } else if line.hasPrefix("#EXT-X-MAP:") {
                let a = attributes(line.dropFirst(11))
                if let u = a["URI"].flatMap({ resolve($0, base) }) {
                    let r = a["BYTERANGE"].flatMap(byteRange)
                    map = Part(url: u, range: r.map { ($0.start ?? 0)...(($0.start ?? 0) + $0.len - 1) })
                }
            } else if line.hasPrefix("#EXT-X-BYTERANGE:") {
                range = byteRange(String(line.dropFirst(17)))
            } else if line.hasPrefix("#EXT-X-ENDLIST") {
                m.ended = true
            } else if !line.hasPrefix("#"), let u = resolve(line, base) {
                var r: ClosedRange<Int64>?
                if let b = range {
                    let s = b.start ?? lastEnd[u] ?? 0
                    r = s...(s + b.len - 1)
                    lastEnd[u] = s + b.len
                }
                m.segments.append(Segment(part: Part(url: u, range: r), sequence: seq, duration: duration,
                                          discontinuity: disc, map: map, date: date))
                seq += 1; disc = false; range = nil; date = nil
            }
        }
        return m
    }
}
