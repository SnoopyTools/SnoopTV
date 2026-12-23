import Foundation

struct Channel: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var url: URL
    var logo: URL?
    var group: String = ""
    var guideID: String?
    var userAgent: String?
    var referrer: String?
    /// "Geo-blocked", "Not 24/7" and similar notes from the playlist.
    var notes: [String] = []

    var headers: [String: String] {
        var h: [String: String] = [:]
        if let userAgent { h["User-Agent"] = userAgent }
        if let referrer { h["Referer"] = referrer }
        return h
    }

    /// A public server with only a number for an address - usually somebody's re-stream, not the broadcaster.
    var isOnUnnamedServer: Bool {
        guard let host = url.host else { return false }
        let p = host.split(separator: ".").compactMap { Int($0) }
        guard p.count == 4, host.split(separator: ".").count == 4 else { return false }
        let local = p[0] == 10 || p[0] == 127 || (p[0] == 192 && p[1] == 168) || (p[0] == 172 && (16...31).contains(p[1]))
        return !local
    }
}

struct PlaylistError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

/// Channel lists: .m3u and .m3u8 files.
enum M3U {
    struct Result {
        var channels: [Channel] = []
        var guides: [URL] = []
    }

    /// `source` is where the text came from, if it was a web link. `name` is used if the file is itself one stream.
    static func parse(_ raw: String, playlistID: String, source: URL?, name: String) throws -> Result {
        let text = raw.replacingOccurrences(of: "\u{FEFF}", with: "")
        var out = Result()

        // An .m3u8 can also be a single stream rather than a list of channels.
        if text.contains("#EXT-X-TARGETDURATION") || text.contains("#EXT-X-STREAM-INF") {
            guard let source else {
                throw PlaylistError("That file is one stream, not a list of channels. Add its web link instead of the file.")
            }
            out.channels = [Channel(id: playlistID + "|" + source.absoluteString, name: name, url: source)]
            return out
        }

        var info: (attrs: [String: String], title: String)?
        var group: String?
        var agent: String?
        var referrer: String?
        var seen = Set<String>()

        text.enumerateLines { l, _ in
            let line = l.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { return }
            if line.hasPrefix("#EXTM3U") {
                let a = attributes(String(line.dropFirst(7))).attrs
                for u in (a["url-tvg"] ?? a["x-tvg-url"] ?? a["tvg-url"] ?? "").split(separator: ",") {
                    if let url = URL(string: u.trimmingCharacters(in: .whitespaces)), url.scheme != nil { out.guides.append(url) }
                }
            } else if line.hasPrefix("#EXTINF:") {
                info = attributes(String(line.dropFirst(8)))
            } else if line.hasPrefix("#EXTGRP:") {
                group = String(line.dropFirst(8)).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("#EXTVLCOPT:") {
                let opt = String(line.dropFirst(11))
                if let v = value(opt, "http-user-agent=") { agent = v }
                if let v = value(opt, "http-referrer=") { referrer = v }
            } else if !line.hasPrefix("#") {
                defer { info = nil; group = nil; agent = nil; referrer = nil }
                // Some lists put headers after a pipe: http://...|User-Agent=...&Referer=...
                let bits = line.split(separator: "|", maxSplits: 1).map(String.init)
                if bits.count == 2 {
                    for pair in bits[1].split(separator: "&") {
                        let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
                        guard kv.count == 2 else { continue }
                        let v = kv[1].removingPercentEncoding ?? kv[1]
                        if kv[0].lowercased() == "user-agent" { agent = v }
                        if kv[0].lowercased().hasPrefix("refer") { referrer = v }
                    }
                }
                guard let url = URL(string: bits[0], relativeTo: source)?.absoluteURL,
                      let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                      seen.insert(url.absoluteString).inserted else { return }
                let a = info?.attrs ?? [:]
                let (clean, notes) = tidy(info?.title.isEmpty == false ? info!.title : (a["tvg-name"] ?? url.host ?? "Channel"))
                var c = Channel(id: playlistID + "|" + url.absoluteString, name: clean, url: url)
                c.notes = notes
                c.logo = a["tvg-logo"].flatMap { $0.isEmpty ? nil : URL(string: $0) }
                c.group = (a["group-title"] ?? group ?? "").replacingOccurrences(of: ";", with: ", ")
                c.guideID = a["tvg-id"].flatMap { $0.isEmpty ? nil : $0 }
                c.userAgent = a["http-user-agent"] ?? a["user-agent"] ?? agent
                c.referrer = a["http-referrer"] ?? referrer
                out.channels.append(c)
            }
        }
        if out.channels.isEmpty { throw PlaylistError("No channels found in that playlist.") }
        return out
    }

    private static func value(_ s: String, _ prefix: String) -> String? {
        s.lowercased().hasPrefix(prefix) ? String(s.dropFirst(prefix.count)) : nil
    }

    /// `-1 tvg-id="x" group-title="A, B",Channel name`
    static func attributes(_ s: String) -> (attrs: [String: String], title: String) {
        var attrs: [String: String] = [:]
        var word = "", key = "", val = "", quoted = false
        var i = s.startIndex
        while i < s.endIndex {
            let ch = s[i]
            if quoted {
                if ch == "\"" { quoted = false; attrs[key] = val; val = ""; word = "" } else { val.append(ch) }
            } else if ch == "\"" && word.hasSuffix("=") {
                key = word.dropLast().trimmingCharacters(in: .whitespaces).lowercased()
                quoted = true
            } else if ch == "," {
                return (attrs, s[s.index(after: i)...].trimmingCharacters(in: .whitespaces))
            } else if ch == " " {
                word = ""
            } else {
                word.append(ch)
            }
            i = s.index(after: i)
        }
        return (attrs, "")
    }

    /// "BBC News (1080p) [Geo-blocked]" -> "BBC News", ["1080p", "Geo-blocked"]
    static func tidy(_ s: String) -> (String, [String]) {
        var name = s
        var notes: [String] = []
        for (mark, note) in [("Ⓖ", "Geo-blocked"), ("Ⓢ", "SD"), ("Ⓨ", "YouTube")] where name.contains(mark) {
            name = name.replacingOccurrences(of: mark, with: "")
            notes.append(note)
        }
        while true {
            name = name.trimmingCharacters(in: .whitespaces)
            if name.hasSuffix("]"), let o = name.lastIndex(of: "[") {
                notes.insert(String(name[name.index(after: o)...].dropLast()), at: 0)
                name = String(name[..<o])
            } else if name.hasSuffix(")"), let o = name.lastIndex(of: "("),
                      name[o...].range(of: #"^\(\d{3,4}[pi]\)$"#, options: .regularExpression) != nil {
                notes.insert(String(name[name.index(after: o)...].dropLast()), at: 0)
                name = String(name[..<o])
            } else { break }
        }
        return (name.isEmpty ? s : name, notes)
    }
}
