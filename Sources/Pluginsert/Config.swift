import AppKit
import Foundation

/// Pad colour, each channel 0–127 (kept from the original Launchpad format).
struct RGB: Codable, Hashable {
    var r: Int
    var g: Int
    var b: Int

    var isLight: Bool { (0.299 * Double(r) + 0.587 * Double(g) + 0.114 * Double(b)) / 127 > 0.6 }

    /// "#RRGGBB" for the tablet page.
    var hex: String {
        func scale(_ v: Int) -> Int { min(255, max(0, v * 255 / 127)) }
        return String(format: "#%02X%02X%02X", scale(r), scale(g), scale(b))
    }
}

/// What a pad does: put a plug-in on an insert, or route a send to a bus.
enum PadKind: String, Codable, CaseIterable {
    case plugin
    case send
}

/// One pad: a plug-in (or send destination) and how to reach it in the Pro Tools menu.
struct PluginSlot: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    /// nil means a plug-in pad (older settings files don't have this).
    var kind: PadKind? = nil
    /// Menu items separated by ">", e.g. "plug-in > EQ > EQ3 7-Band".
    /// A single name (no ">") searches the plug-in submenus for it.
    var menuPath: String
    var color: RGB

    var padKind: PadKind { kind ?? .plugin }

    var pathComponents: [String] {
        menuPath.split(separator: ">")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}

enum InsertSlot {
    static func letter(_ index: Int) -> String {
        guard (0..<26).contains(index) else { return "?" }
        return String(UnicodeScalar(UInt8(65 + index)))
    }
}

/// How Pro Tools' accessibility tree is matched. Adjust in config.json if your
/// Pro Tools version labels things differently (use "Dump Pro Tools UI tree…").
struct AXMatching: Codable, Hashable {
    var mixWindowPrefix = "Mix:"
    var editWindowPrefix = "Edit:"
    var stripTitleSuffixes = [
        "Audio Track", "Aux Track", "Instrument Track", "Master Track",
        "MIDI Track", "Routing Folder Track", "VCA Track", "Video Track",
    ]
    var insertSelectorKeyword = "insert selector"
    var insertAssignmentKeyword = "insert assignment"
    var emptyInsertValues = ["", "unassigned", "no insert"]
    var pluginRootMenus = ["plug-in", "multichannel plug-in", "multi-mono plug-in"]
    var sendSelectorKeyword = "send selector"
    var sendAssignmentKeyword = "send assignment"
    var sendRootMenus = ["bus", "track", "output"]
    var menuTimeout: Double = 1.5
    var searchDepth = 3
    /// Hue range (degrees) counted as purple when making the Sends page from aux tracks.
    var sendTrackHueMin: Double = 262
    var sendTrackHueMax: Double = 305

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AXMatching()
        mixWindowPrefix = try c.decodeIfPresent(String.self, forKey: .mixWindowPrefix) ?? d.mixWindowPrefix
        editWindowPrefix = try c.decodeIfPresent(String.self, forKey: .editWindowPrefix) ?? d.editWindowPrefix
        sendSelectorKeyword = try c.decodeIfPresent(String.self, forKey: .sendSelectorKeyword) ?? d.sendSelectorKeyword
        sendAssignmentKeyword = try c.decodeIfPresent(String.self, forKey: .sendAssignmentKeyword) ?? d.sendAssignmentKeyword
        sendRootMenus = try c.decodeIfPresent([String].self, forKey: .sendRootMenus) ?? d.sendRootMenus
        stripTitleSuffixes = try c.decodeIfPresent([String].self, forKey: .stripTitleSuffixes) ?? d.stripTitleSuffixes
        insertSelectorKeyword = try c.decodeIfPresent(String.self, forKey: .insertSelectorKeyword) ?? d.insertSelectorKeyword
        insertAssignmentKeyword = try c.decodeIfPresent(String.self, forKey: .insertAssignmentKeyword) ?? d.insertAssignmentKeyword
        emptyInsertValues = try c.decodeIfPresent([String].self, forKey: .emptyInsertValues) ?? d.emptyInsertValues
        pluginRootMenus = try c.decodeIfPresent([String].self, forKey: .pluginRootMenus) ?? d.pluginRootMenus
        menuTimeout = try c.decodeIfPresent(Double.self, forKey: .menuTimeout) ?? d.menuTimeout
        searchDepth = try c.decodeIfPresent(Int.self, forKey: .searchDepth) ?? d.searchDepth
        sendTrackHueMin = try c.decodeIfPresent(Double.self, forKey: .sendTrackHueMin) ?? d.sendTrackHueMin
        sendTrackHueMax = try c.decodeIfPresent(Double.self, forKey: .sendTrackHueMax) ?? d.sendTrackHueMax
    }
}

struct AppConfig: Codable {
    static let padsPerPage = 64
    /// Pro Tools has ten inserts, A–J.
    static let insertCount = 10

    var pages: [[PluginSlot?]]
    /// One name per page; empty means "Page n".
    var pageNames: [String] = []
    var matching = AXMatching()
    /// Where each plug-in was found in the insert menu last time, keyed by its menu path.
    var learnedMenuPaths: [String: [String]] = [:]
    /// Pro Tools opens the plug-in window on insert; close it again automatically.
    var closePluginWindow = false
    /// UAD pads use the native (UADx) version of the plug-in when there is one.
    var preferUADNative = false
    /// Web page for a tablet on the same network.
    var remoteEnabled = true
    var remotePort = 8765
    var remoteToken = ""
    /// The Pro Tools session the SENDS page was made for; another session starts it empty.
    var sendsSession = ""

    init(pages: [[PluginSlot?]]) { self.pages = pages }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pages = (try c.decodeIfPresent([[PluginSlot?]].self, forKey: .pages) ?? [])
            .map { AppConfig.normalized($0) }
        if pages.isEmpty { pages = [AppConfig.emptyPage] }
        pageNames = try c.decodeIfPresent([String].self, forKey: .pageNames) ?? []
        matching = try c.decodeIfPresent(AXMatching.self, forKey: .matching) ?? AXMatching()
        learnedMenuPaths = try c.decodeIfPresent([String: [String]].self, forKey: .learnedMenuPaths) ?? [:]
        closePluginWindow = try c.decodeIfPresent(Bool.self, forKey: .closePluginWindow) ?? false
        preferUADNative = try c.decodeIfPresent(Bool.self, forKey: .preferUADNative) ?? false
        remoteEnabled = try c.decodeIfPresent(Bool.self, forKey: .remoteEnabled) ?? true
        remotePort = try c.decodeIfPresent(Int.self, forKey: .remotePort) ?? 8765
        remoteToken = try c.decodeIfPresent(String.self, forKey: .remoteToken) ?? ""
        sendsSession = try c.decodeIfPresent(String.self, forKey: .sendsSession) ?? ""

    }

    static func learnKey(_ plugin: PluginSlot) -> String {
        let path = plugin.menuPath.trimmingCharacters(in: .whitespaces).lowercased()
        return plugin.padKind == .send ? "send:" + path : path
    }

    func pageName(_ index: Int) -> String {
        let name = index < pageNames.count ? pageNames[index].trimmingCharacters(in: .whitespaces) : ""
        return name.isEmpty ? "Page \(index + 1)" : name
    }

    mutating func setPageName(_ name: String, at index: Int) {
        while pageNames.count < pages.count { pageNames.append("") }
        guard pageNames.indices.contains(index) else { return }
        pageNames[index] = name.trimmingCharacters(in: .whitespaces)
    }

    static var emptyPage: [PluginSlot?] { Array(repeating: nil, count: padsPerPage) }

    static func normalized(_ page: [PluginSlot?]) -> [PluginSlot?] {
        Array((page + emptyPage).prefix(padsPerPage))
    }

    /// Starter layout using Avid stock plug-ins. Single names are searched for
    /// in the plug-in submenus, so they work with any menu organisation.
    static var `default`: AppConfig {
        let rows: [(RGB, [String])] = [
            (RGB(r: 0, g: 70, b: 127), ["EQ3 7-Band", "EQ3 1-Band", "Channel Strip", "Pro Compressor",
                                        "Dyn3 Compressor/Limiter", "Pro Limiter", "Pro Expander", "Dyn3 De-Esser"]),
            (RGB(r: 90, g: 0, b: 127), ["D-Verb", "Studio Reverb", "Mod Delay III", "Time Adjuster",
                                        "BF-76", "Lo-Fi", "SansAmp PSA-1", "Trim"]),
        ]
        var page = emptyPage
        for (row, (color, names)) in rows.enumerated() {
            for (col, name) in names.enumerated() {
                page[row * 8 + col] = PluginSlot(name: name, menuPath: name, color: color)
            }
        }
        return AppConfig(pages: [page, emptyPage])
    }
}

enum ConfigStore {
    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Pluginsert", isDirectory: true)
    }

    /// Where the app kept its settings when it was called PadInsert.
    private static var oldDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PadInsert", isDirectory: true)
    }

    static var localURL: URL { directory.appendingPathComponent("config.json") }

    /// The settings file shared by every Mac through Google Drive:
    /// My Drive/CLAUDE/Pluginsert/Settings/config.json (nil if Google Drive isn't there).
    static var syncedURL: URL? {
        let fm = FileManager.default
        let cloud = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/CloudStorage", isDirectory: true)
        let drives = ((try? fm.contentsOfDirectory(atPath: cloud.path)) ?? [])
            .filter { $0.hasPrefix("GoogleDrive-") }.sorted()
        for drive in drives {
            let project = cloud.appendingPathComponent(drive).appendingPathComponent("My Drive/CLAUDE/Pluginsert", isDirectory: true)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: project.path, isDirectory: &isDir), isDir.boolValue {
                return project.appendingPathComponent("Settings/config.json")
            }
        }
        return nil
    }

    /// Where settings are read and written: the Google Drive copy when available, else this Mac only.
    static var url: URL { syncedURL ?? localURL }

    /// Modification date of the settings file (to notice changes made on the other Mac).
    static func modificationDate() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    /// Where diagnostic dumps go (no special macOS permission needed, unlike the Desktop).
    static var diagnostics: URL {
        let folder = directory.appendingPathComponent("Diagnostics", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Saves a diagnostic file without showing it.
    static func saveDiagnosticQuietly(_ text: String, name: String) {
        try? text.write(to: diagnostics.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    /// Saves a diagnostic file and shows it in Finder. Returns the file's path.
    @discardableResult
    static func saveDiagnostic(_ text: String, name: String) -> String {
        let url = diagnostics.appendingPathComponent(name)
        try? text.write(to: url, atomically: true, encoding: .utf8)
        DispatchQueue.main.async { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        return url.path
    }

    /// Every saved version is also kept here (this Mac only, newest 200), so a bad sync can't lose pads.
    static var backups: URL { directory.appendingPathComponent("Backups", isDirectory: true) }

    /// The settings on disk, or nil if the file is missing or can't be read right now
    /// (e.g. Google Drive is still writing it). Never falls back to defaults.
    static func loadIfValid(_ file: URL = url) -> AppConfig? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(AppConfig.self, from: data)
    }

    /// Newest readable backup.
    static func latestBackup() -> AppConfig? {
        let files = ((try? FileManager.default.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        for f in files { if let c = loadIfValid(f) { return c } }
        return nil
    }

    private static func writeBackup(_ data: Data) {
        let fm = FileManager.default
        try? fm.createDirectory(at: backups, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        try? data.write(to: backups.appendingPathComponent("config-\(f.string(from: Date())).json"), options: .atomic)
        let files = ((try? fm.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
        for old in files.dropFirst(200) { try? fm.removeItem(at: old) }
    }

    static func load() -> AppConfig {
        // Settings that can be read win; an unreadable file never turns into the default pads.
        if let c = loadIfValid(url) ?? loadIfValid(localURL) ?? latestBackup() { return c }
        let oldURL = oldDirectory.appendingPathComponent("config.json")
        // First run with Google Drive: fall back to this Mac's own settings (saved to Drive next save).
        guard let data = (try? Data(contentsOf: url)) ?? (try? Data(contentsOf: localURL))
                ?? (try? Data(contentsOf: oldURL)) else { return .default }
        do {
            return try JSONDecoder().decode(AppConfig.self, from: data)
        } catch {
            // Keep the unreadable file so the user's work isn't silently lost.
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let backup = directory.appendingPathComponent("config.broken-\(Int(Date().timeIntervalSince1970)).json")
            try? data.write(to: backup)
            NSLog("Pluginsert: could not read config (\(error)); backed up to \(backup.path)")
            return .default
        }
    }

    static func save(_ config: AppConfig) {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(config)
            // Unchanged settings aren't rewritten, so a reload from the other Mac doesn't bounce back.
            if let current = try? Data(contentsOf: url), current == data { return }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            writeBackup(data)
            // Keep this Mac's own copy too, as a backup if Google Drive is unavailable.
            if url != localURL {
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try? data.write(to: localURL, options: .atomic)
            }
        } catch {
            NSLog("Pluginsert: could not save config: \(error)")
        }
    }
}
