import Foundation

/// The plug-ins used in Pro Tools in the last months ("Most Used" in the scan window): from the sessions
/// (SessionFiles) and from the logs Pro Tools writes each time it runs. Both are only read.
enum UsedPlugins {
    static let logFolder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Avid", isDirectory: true)

    /// From sessions and logs. `reading` as in `SessionFiles.names`. Call off the main thread.
    static func allNames(reading: Bool) -> Set<String> { names().union(SessionFiles.names(reading: reading)) }

    /// The names of all plug-ins that loaded on a track, from the logs.
    static func names(logs: URL = logFolder) -> Set<String> {
        let files = ((try? FileManager.default.contentsOfDirectory(at: logs, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("Pro_Tools_") && $0.pathExtension == "txt" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        return files.prefix(200).reduce(into: []) { result, file in
            guard let saved = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date,
                  saved >= SessionFiles.oldest, let data = try? Data(contentsOf: file) else { return }
            result.formUnion(names(inLog: String(decoding: data, as: UTF8.self)))
        }
    }

    private static let loaded = try! NSRegularExpression(
        pattern: #"InstantiatePlugIn - pluginType: (\w+), name: "([^"\r\n]*)", track "([^"\r\n]*)""#)

    static func names(inLog text: String) -> Set<String> {
        let whole = text as NSString
        var result = Set<String>()
        loaded.enumerateMatches(in: text, range: NSRange(location: 0, length: whole.length)) { match, _, _ in
            guard let match else { return }
            let kind = whole.substring(with: match.range(at: 1))
            let track = whole.substring(with: match.range(at: 3))
            // Elastic Audio, AudioSuite and Pro Tools' own helpers aren't inserts.
            guard kind != "Elastic", kind != "AudioSuite", track != "<No Track>", track != "Audio Audition Track",
                  !track.hasPrefix("AAX Panel ") else { return }
            result.insert(whole.substring(with: match.range(at: 2)))
        }
        return result
    }

    /// The plug-ins of `found` that are in `names`, and the used Waves plug-ins: those are inside a
    /// WaveShell, which the scan leaves out. Plug-ins that aren't installed any more are skipped.
    static func match(_ names: Set<String>, in found: [PluginScanner.Found],
                      cache: URL = PluginType.cacheFolder) -> (used: Set<String>, waves: [PluginScanner.Found]) {
        var keys: [String: String] = [:]
        for plugin in found {
            for name in plugin.menuNames { keys[PluginScanner.key(name)] = PluginScanner.key(plugin.menuPath) }
        }
        for plugin in found { keys[PluginScanner.key(plugin.menuPath)] = PluginScanner.key(plugin.menuPath) }
        var used = Set(names.compactMap { keys[PluginScanner.key($0)] })
        let left = names.filter { keys[PluginScanner.key($0)] == nil }.sorted()
        guard !left.isEmpty else { return (used, []) }
        let shells = ((try? FileManager.default.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("WaveShell") && $0.pathExtension == "txt" }
            .compactMap { try? Data(contentsOf: $0) }.map { String(decoding: $0, as: UTF8.self) }
        var waves: [PluginScanner.Found] = []
        for name in left {
            for shell in shells {
                guard let line = shell.range(of: "\n\t\tname: \(name)\n") else { continue }
                let flags = PluginType.category(in: String(shell[line.upperBound...].prefix(4000)))
                waves.append(.init(name: name, menuPath: name, maker: "waves", type: flags.map(PluginType.name) ?? PluginType.other))
                used.insert(PluginScanner.key(name))
                break
            }
        }
        return (used, waves)
    }
}
