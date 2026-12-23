import Foundation

/// Turns recordings into ordinary video files.
@MainActor
final class Exporter: ObservableObject {
    struct Finished: Identifiable { let id = UUID(); let files: [URL] }
    @Published var progress: [UUID: Double] = [:]
    @Published var finished: Finished?
    @Published var error: String?
    private var cancels: [UUID: Cancel] = [:]

    private final class Cancel {
        let flag = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
        init() { flag.initialize(to: 0) }
        deinit { flag.deallocate() }
    }
    private final class Report {
        let send: (Double) -> Void
        init(_ s: @escaping (Double) -> Void) { send = s }
    }

    func cancel(_ id: UUID) { cancels[id]?.flag.pointee = 1 }

    func export(_ r: Recording, asTS: Bool) {
        guard progress[r.id] == nil else { return }
        progress[r.id] = 0
        let cancel = Cancel()
        cancels[r.id] = cancel
        let folder = Store.recordings.appendingPathComponent(r.id.uuidString)
        let total = max(1, r.seconds)
        let stamp = r.started.formatted(.iso8601.year().month().day())
        let name = Format.fileName("\(r.title) \(stamp)")
        let report = Report { [weak self] f in
            Task { @MainActor in if self?.progress[r.id] != nil { self?.progress[r.id] = f } }
        }
        Task.detached(priority: .userInitiated) {
            let result = Result { try asTS ? Self.ts(folder, name, cancel, report) : Self.mp4(folder, name, total, cancel, report) }
            await MainActor.run {
                self.progress[r.id] = nil
                self.cancels[r.id] = nil
                switch result {
                case .success(let files): self.finished = Finished(files: files)
                case .failure(let e): if cancel.flag.pointee == 0 { self.error = e.localizedDescription }
                }
            }
        }
    }

    /// Documents shows up in the Files app. Each export gets a name that isn't taken.
    nonisolated private static func place(_ name: String, _ ext: String) -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        var n = name, i = 1
        while FileManager.default.fileExists(atPath: docs.appendingPathComponent(n + "." + ext).path) { i += 1; n = "\(name) (\(i))" }
        return docs.appendingPathComponent(n)
    }

    nonisolated private static func mp4(_ folder: URL, _ name: String, _ total: Double, _ cancel: Cancel, _ report: Report) throws -> [URL] {
        let job = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try ExportJob.text(folder: folder).write(to: job, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: job) }
        let base = place(name, "mp4")
        final class Box { let total: Double; let report: Report; init(_ t: Double, _ r: Report) { total = t; report = r } }
        let box = Box(total, report)
        var count: Int32 = 0
        let e = withExtendedLifetime(box) {
            snoop_export(job.path, base.path, &count, { ctx, done in
                let b = Unmanaged<Box>.fromOpaque(ctx!).takeUnretainedValue()
                b.report.send(min(1, done / b.total))
            }, Unmanaged.passUnretained(box).toOpaque(), cancel.flag)
        }
        let files = count > 0 ? (1...Int(count)).map { i in
            base.deletingLastPathComponent().appendingPathComponent(base.lastPathComponent + (i == 1 ? "" : " \(i)") + ".mp4")
        } : []
        if let e {
            let m = String(cString: e)
            snoop_free(e)
            for f in files { try? FileManager.default.removeItem(at: f) }
            throw PlaylistError(m)
        }
        return files
    }

    /// The broadcast exactly as it arrived, in one file.
    nonisolated private static func ts(_ folder: URL, _ name: String, _ cancel: Cancel, _ report: Report) throws -> [URL] {
        let pieces = ExportJob.stretches(folder: folder, name: "video").flatMap { $0 }
        let u = place(name, "ts").appendingPathExtension("ts")
        FileManager.default.createFile(atPath: u.path, contents: nil)
        do {
            let h = try FileHandle(forWritingTo: u)
            defer { try? h.close() }
            for (i, p) in pieces.enumerated() {
                if cancel.flag.pointee != 0 { throw CancellationError() }
                try autoreleasepool { try h.write(contentsOf: Data(contentsOf: URL(fileURLWithPath: p))) }
                if i % 20 == 0 { report.send(Double(i) / Double(max(1, pieces.count))) }
            }
        } catch {
            try? FileManager.default.removeItem(at: u)
            throw error
        }
        return [u]
    }

    /// TS only makes sense when picture and sound came together as TS pieces.
    nonisolated static func canTS(_ r: Recording) -> Bool {
        let f = Store.recordings.appendingPathComponent(r.id.uuidString)
        guard !FileManager.default.fileExists(atPath: f.appendingPathComponent("audio.m3u8").path) else { return false }
        return ExportJob.stretches(folder: f, name: "video").first?.first?.hasSuffix(".ts") == true
    }
}
