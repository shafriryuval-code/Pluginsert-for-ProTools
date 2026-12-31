import Foundation

/// The plug-ins in the Pro Tools sessions saved in the last months. A session file (.ptx) has a list of
/// its plug-ins; the files are only read, never changed.
enum SessionFiles {
    static let months = 6
    static var oldest: Date { Calendar.current.date(byAdding: .month, value: -months, to: Date()) ?? .distantPast }

    /// What was read before, so that a session is only opened again after it was saved. Sessions on a disk
    /// that isn't connected now still count.
    struct Known: Codable {
        var saved: Date
        var plugins: [String]
    }
    static let cacheFile = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Pluginsert/session-plugins.json")

    /// The names in all sessions saved since `oldest`. With `reading` false only what is known already
    /// (opening files can make macOS ask for permission). Call off the main thread.
    static func names(reading: Bool, files: [String]? = nil, cache: URL = cacheFile) -> Set<String> {
        let since = oldest
        let before = (try? JSONDecoder().decode([String: Known].self, from: Data(contentsOf: cache))) ?? [:]
        var known = before.filter { $0.value.saved >= since }
        if reading {
            for path in files ?? find() where counts(path) {
                var info = stat()
                guard stat(path, &info) == 0, info.st_size > 20, info.st_size < 300_000_000,
                      info.st_flags & 0x4000_0000 == 0 else { continue }   // not downloaded from the cloud
                let saved = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))
                guard saved >= since, known[path]?.saved != saved,
                      let data = try? Data(contentsOf: URL(fileURLWithPath: path)), let plugins = plugins(in: data) else { continue }
                known[path] = Known(saved: saved, plugins: plugins.sorted())
            }
            if let data = try? JSONEncoder().encode(known) {
                try? FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: cache, options: .atomic)
            }
        }
        return Set(known.values.flatMap(\.plugins))
    }

    /// Not Pro Tools' own demos, and not the automatic backups.
    static func counts(_ path: String) -> Bool {
        path.hasSuffix(".ptx") && !["/Session File Backups/", "/Demo Sessions/", "/Tutorials/", "/.Trash/", "/.Trashes/"].contains { path.contains($0) }
            && !path.hasPrefix("/usr/")
    }

    /// Asks Spotlight, on all disks.
    private static func find() -> [String] {
        let search = Process()
        search.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        search.arguments = ["kMDItemFSName == \"*.ptx\" && kMDItemFSContentChangeDate >= $time.today(-\(months * 31))"]
        let pipe = Pipe()
        search.standardOutput = pipe
        search.standardError = FileHandle.nullDevice
        guard (try? search.run()) != nil else { return [] }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15) { if search.isRunning { search.terminate() } }
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        search.waitUntilExit()
        return String(decoding: output, as: UTF8.self).components(separatedBy: "\n").filter { !$0.isEmpty }
    }

    /// The names in the session's plug-in list; nil if this isn't a session file.
    static func plugins(in data: Data) -> Set<String>? {
        var bytes = [UInt8](data)
        guard bytes.count > 0x14, bytes[0] == 3, bytes[1..<17].allSatisfy({ $0 == 0x30 || $0 == 0x31 }) else { return nil }
        // The file is scrambled with a simple repeating pattern that its header gives.
        let kind = bytes[0x12], value = Int(bytes[0x13])
        guard kind == 1 || kind == 5, let step = (0..<256).first(where: { ($0 * (kind == 1 ? 53 : 11)) & 255 == value }) else { return nil }
        let delta = kind == 1 ? step : 256 - step
        let key = (0..<256).map { UInt8(($0 * delta) & 255) }
        for i in 0x14..<bytes.count { bytes[i] ^= key[(kind == 1 ? i : i >> 12) & 255] }
        // Each entry: 17 10 03, the length of the name (4 bytes), the name.
        var result = Set<String>()
        var i = 0x14
        while i + 7 < bytes.count {
            if bytes[i] == 0x17, bytes[i + 1] == 0x10, bytes[i + 2] == 0x03, bytes[i + 4] == 0, bytes[i + 5] == 0, bytes[i + 6] == 0 {
                let end = i + 7 + Int(bytes[i + 3])
                if bytes[i + 3] > 0, bytes[i + 3] < 128, end <= bytes.count, let name = String(bytes: bytes[(i + 7)..<end], encoding: .utf8) {
                    result.insert(name)
                }
            }
            i += 1
        }
        return result
    }
}
