import Foundation
import Network

/// Serves recordings to the iPhone's own video player, which can only play this kind of video from a web address.
/// Listens on 127.0.0.1 only, so nothing else on the network can reach it.
final class LocalServer {
    static let shared = LocalServer(root: Store.recordings)
    private let root: URL
    private let queue = DispatchQueue(label: "snooptv.server")
    private var listener: NWListener?

    init(root: URL) { self.root = root }

    func url(for id: UUID) async -> URL? {
        guard let port = await port() else { return nil }
        return URL(string: "http://127.0.0.1:\(port)/\(id.uuidString)/\(HLSRecorder.indexName)")
    }

    private func port() async -> UInt16? {
        await withCheckedContinuation { (c: CheckedContinuation<UInt16?, Never>) in
            queue.async {
                if let l = self.listener, case .ready = l.state, let p = l.port { c.resume(returning: p.rawValue); return }
                self.listener?.cancel()
                let params = NWParameters.tcp
                params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
                guard let l = try? NWListener(using: params) else { c.resume(returning: nil); return }
                var waiting: CheckedContinuation<UInt16?, Never>? = c
                l.newConnectionHandler = { [weak self] conn in
                    guard let self else { return }
                    conn.start(queue: self.queue)
                    self.read(conn, Data())
                }
                l.stateUpdateHandler = { state in
                    switch state {
                    case .ready: waiting?.resume(returning: l.port?.rawValue); waiting = nil
                    case .failed, .cancelled: waiting?.resume(returning: nil); waiting = nil
                    default: break
                    }
                }
                self.listener = l
                l.start(queue: self.queue)
            }
        }
    }

    private func read(_ conn: NWConnection, _ sofar: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, done, error in
            guard let self else { conn.cancel(); return }
            var buffer = sofar
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                self.answer(conn, String(decoding: buffer[..<end.lowerBound], as: UTF8.self))
            } else if done || error != nil || buffer.count > 65536 {
                conn.cancel()
            } else {
                self.read(conn, buffer)
            }
        }
    }

    private func answer(_ conn: NWConnection, _ request: String) {
        let lines = request.components(separatedBy: "\r\n")
        let first = (lines.first ?? "").split(separator: " ")
        guard first.count >= 2 else { conn.cancel(); return }
        let headOnly = first[0] == "HEAD"
        let raw = first[1].split(separator: "?").first.map(String.init) ?? "/"
        let path = raw.removingPercentEncoding ?? raw
        guard !path.contains(".."), let file = try? Data(contentsOf: root.appendingPathComponent(path), options: .mappedIfSafe) else {
            send(conn, "404 Not Found", [:], Data(), headOnly)
            return
        }
        var headers = ["Accept-Ranges": "bytes", "Cache-Control": "no-cache", "Content-Type": Self.type(path)]
        if let line = lines.first(where: { $0.lowercased().hasPrefix("range:") }), let eq = line.range(of: "bytes=") {
            let p = line[eq.upperBound...].split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            var from = 0, to = file.count - 1
            if p.count == 2 {
                if p[0].isEmpty { from = max(0, file.count - (Int(p[1]) ?? 0)) }
                else { from = Int(p[0]) ?? 0; to = min(to, Int(p[1]) ?? to) }
            }
            guard from >= 0, from <= to else {
                send(conn, "416 Range Not Satisfiable", ["Content-Range": "bytes */\(file.count)"], Data(), headOnly)
                return
            }
            headers["Content-Range"] = "bytes \(from)-\(to)/\(file.count)"
            send(conn, "206 Partial Content", headers, file.subdata(in: from..<(to + 1)), headOnly)
        } else {
            send(conn, "200 OK", headers, file, headOnly)
        }
    }

    private func send(_ conn: NWConnection, _ status: String, _ headers: [String: String], _ body: Data, _ headOnly: Bool) {
        var h = "HTTP/1.1 \(status)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
        for (k, v) in headers { h += "\(k): \(v)\r\n" }
        var out = Data((h + "\r\n").utf8)
        if !headOnly { out.append(body) }
        conn.send(content: out, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in conn.cancel() })
    }

    private static func type(_ path: String) -> String {
        switch (path as NSString).pathExtension {
        case "m3u8": return "application/vnd.apple.mpegurl"
        case "ts": return "video/mp2t"
        case "aac": return "audio/aac"
        default: return "video/mp4"
        }
    }
}
