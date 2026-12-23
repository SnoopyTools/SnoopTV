import Foundation

/// Lists a recording's pieces for the MP4 maker (see SnoopNative.h).
enum ExportJob {
    /// Files for each unbroken stretch of a playlist, with the header piece first where there is one.
    static func stretches(folder: URL, name: String) -> [[String]] {
        guard let s = try? String(contentsOf: folder.appendingPathComponent(name + ".m3u8"), encoding: .utf8) else { return [] }
        var out: [[String]] = []
        var now: [String] = []
        var map: String?
        for l in s.split(separator: "\n") {
            if l == "#EXT-X-DISCONTINUITY" {
                if !now.isEmpty { out.append(now) }
                now = []
            } else if l.hasPrefix("#EXT-X-MAP:") {
                map = HLS.attributes(l.dropFirst(11))["URI"]
                if !now.isEmpty { out.append(now); now = [] }
            } else if !l.hasPrefix("#") {
                if now.isEmpty, let map { now.append(map) }
                now.append(String(l))
            }
        }
        if !now.isEmpty { out.append(now) }
        return out.map { $0.map { folder.appendingPathComponent($0).path } }
    }

    static func text(folder: URL) -> String {
        let video = stretches(folder: folder, name: "video")
        let audio = stretches(folder: folder, name: "audio")
        var s = ""
        func track(_ files: [String]) { s += "T\n" + files.joined(separator: "\n") + "\n" }
        if audio.isEmpty || audio.count == video.count {
            for (i, v) in video.enumerated() {
                s += "P\n"; track(v)
                if i < audio.count { track(audio[i]) }
            }
        } else {
            // Breaks don't line up between picture and sound: treat it as one stretch
            s += "P\n"; track(video.flatMap { $0 }); track(audio.flatMap { $0 })
        }
        return s
    }
}
