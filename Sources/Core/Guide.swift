import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

struct Programme: Codable, Hashable, Identifiable {
    var title: String
    var subtitle: String?
    var about: String?
    var start: Date
    var end: Date
    var id: String { "\(start.timeIntervalSince1970)-\(title)" }
    func isOn(_ d: Date) -> Bool { start <= d && end > d }
}

/// TV listings in XMLTV format (.xml or .xml.gz).
enum Guide {
    /// Names channels are matched by. Lists and guides spell the same channel differently
    /// ("BBCNews.uk@SD", "BBC.News.uk", "BBC News HD"), so punctuation and HD/SD are ignored.
    static func key(id: String) -> String {
        var s = id.split(separator: "@").first.map(String.init) ?? id
        var country = ""
        if let dot = s.lastIndex(of: "."), s.distance(from: dot, to: s.endIndex) == 3 {
            country = String(s[dot...]).lowercased()
            s = String(s[..<dot])
        }
        return key(name: s) + country
    }

    static func key(name: String) -> String {
        var s = name.lowercased().replacingOccurrences(of: "+", with: "plus")
        s = String(s.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
        for tail in ["fhd", "uhd", "hd", "sd"] where s.hasSuffix(tail) && s.count > tail.count + 1 {
            s = String(s.dropLast(tail.count)); break
        }
        return aliases[s] ?? s
    }

    /// UK guides list BBC One by region and use U&Dave's full name.
    private static let aliases = ["bbconelon": "bbcone", "bbconelondon": "bbcone", "uanddave": "dave", "udave": "dave",
                                  "itv1london": "itv1", "itv": "itv1", "five": "channel5", "5": "channel5"]

    static func keys(for c: Channel) -> [String] {
        var k: [String] = []
        if let g = c.guideID { k.append(key(id: g)) }
        k.append(key(name: c.name))
        return k
    }

    /// Reads only the channels asked for. Returns listings under each matching key.
    static func parse(file: URL, wanted: Set<String>, from: Date, to: Date) throws -> [String: [Programme]] {
        guard let stream = InputStream(url: file) else { throw PlaylistError("Couldn't open the TV guide.") }
        let reader = Reader(wanted: wanted, from: from, to: to)
        let p = XMLParser(stream: stream)
        p.delegate = reader
        let ok = p.parse()
        if !ok && reader.found.isEmpty && !reader.sawGuide { throw PlaylistError("That link isn't a TV guide in XMLTV format.") }
        return reader.found.mapValues { $0.sorted { $0.start < $1.start } }
    }

    /// "20261223003000 +0000"
    static func date(_ s: String) -> Date? {
        let d = s.utf8.prefix(14).compactMap { $0 >= 48 && $0 <= 57 ? Int($0) - 48 : nil }
        guard d.count >= 12 else { return nil }
        func n(_ a: Int, _ c: Int) -> Int { d[a..<(a + c)].reduce(0) { $0 * 10 + $1 } }
        // Days since 1970 (civil calendar), quicker than a date formatter for a big guide
        let m = n(4, 2), day = n(6, 2)
        let y = n(0, 4) - (m <= 2 ? 1 : 0)
        let era = y / 400, yoe = y - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let days = era * 146097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719468
        var t = days * 86400 + n(8, 2) * 3600 + n(10, 2) * 60 + (d.count >= 14 ? n(12, 2) : 0)
        if let z = s.split(separator: " ").dropFirst().first, z.count == 5, let v = Int(z.dropFirst()) {
            let off = (v / 100) * 3600 + (v % 100) * 60
            t -= z.hasPrefix("-") ? -off : off
        }
        return Date(timeIntervalSince1970: Double(t))
    }

    private final class Reader: NSObject, XMLParserDelegate {
        let wanted: Set<String>, from: Date, to: Date
        var found: [String: [Programme]] = [:]
        var sawGuide = false
        private var channels: [String: [String]] = [:]   // guide channel id -> wanted keys
        private var channelID: String?
        private var current: (keys: [String], p: Programme)?
        private var text = ""
        private var capture = false

        init(wanted: Set<String>, from: Date, to: Date) { self.wanted = wanted; self.from = from; self.to = to }

        private func match(_ key: String, _ id: String) {
            if wanted.contains(key), !(channels[id] ?? []).contains(key) { channels[id, default: []].append(key) }
        }

        func parser(_ parser: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
            switch e {
            case "tv": sawGuide = true
            case "channel":
                channelID = a["id"]
                if let id = channelID { match(Guide.key(id: id), id) }
            case "programme":
                current = nil
                let id = a["channel"] ?? ""
                guard let keys = channels[id], let s = Guide.date(a["start"] ?? ""), let end = Guide.date(a["stop"] ?? ""),
                      end > from, s < to, end > s else { return }
                current = (keys, Programme(title: "", start: s, end: end))
            case "display-name": capture = channelID != nil; text = ""
            case "title", "sub-title", "desc": capture = current != nil; text = ""
            default: break
            }
        }
        func parser(_ parser: XMLParser, foundCharacters s: String) { if capture { text += s } }
        func parser(_ parser: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch e {
            case "display-name": if let id = channelID, capture { match(Guide.key(name: t), id) }; capture = false
            case "title": if capture, current?.p.title.isEmpty == true { current?.p.title = t }; capture = false
            case "sub-title": if capture, !t.isEmpty { current?.p.subtitle = t }; capture = false
            case "desc": if capture, !t.isEmpty { current?.p.about = String(t.prefix(600)) }; capture = false
            case "channel": channelID = nil
            case "programme":
                if let c = current { for k in c.keys { found[k, default: []].append(c.p) } }
                current = nil
            default: break
            }
        }
    }
}
