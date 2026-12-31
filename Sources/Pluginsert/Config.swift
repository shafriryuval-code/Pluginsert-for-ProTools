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
    /// True for pads made by Scan Plug-ins (nil in older settings files and for your own pads).
    var fromScan: Bool? = nil
    /// Manufacturer of a scanned pad, as `PluginScanner` calls it.
    var maker: String? = nil
    /// Its type (EQ, Dynamics…), from `PluginType`.
    var type: String? = nil
    /// Kept at the top of its page.
    var pinned: Bool? = nil
    /// On the Starred page: the pad this is a linked copy of.
    var starOf: UUID? = nil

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
/// Pro Tools version labels things differently (see Tools › Save Diagnostics for Support).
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

/// What the colours of the scanned pads mean ("Color code by" in the scan window); pads are grouped the same way.
/// "both" from older settings reads as `maker`, which it was coloured by.
enum ScanLayout: String, Codable, CaseIterable {
    case type
    case maker

    var title: String { self == .type ? "Type" : "Manufacturer" }
    var explanation: String {
        self == .type ? "The colours show the type (EQ, Dynamics…)." : "The colours show the manufacturer."
    }
}

struct AppConfig: Codable {
    /// Every page is this size, on the Mac and the iPad.
    static let columns = 8
    static let rows = 5
    static let padsPerPage = columns * rows
    /// Pro Tools has ten inserts, A–J.
    static let insertCount = 10

    var pages: [[PluginSlot?]]
    /// One name per page; empty means "Page n", counting the pages without a name.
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
    /// How scanned pads are laid out and coloured ("Color code by" in the scan window).
    var scanLayout = ScanLayout.maker
    /// The scanned pads are the Most Used ones: they fill PLUGINS 1, 2…, with an empty page after them.
    var scanMostUsed = false
    /// The colour chosen for the SENDS tab and the send pads; nil is the standard one.
    var sendsColour: RGB? = nil
    /// Pro Tools' purple instead of turquoise, in the window and on the iPad.
    var purpleLook = false

    init(pages: [[PluginSlot?]]) { self.pages = pages }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pages = (try c.decodeIfPresent([[PluginSlot?]].self, forKey: .pages) ?? [])
        if pages.isEmpty { pages = [AppConfig.emptyPage] }
        pages = pages.map { page in
            page.map { pad in
                guard var pad else { return nil }
                pad.type = PluginType.renamed(pad.type)
                if pad.padKind == .send, pad.color == AppConfig.oldSendColour { pad.color = AppConfig.standardSendColour }
                return pad
            }
        }
        pageNames = try c.decodeIfPresent([String].self, forKey: .pageNames) ?? []
        for p in pages.indices.reversed() { putPage(AppConfig.split(pages[p]), at: p) }
        matching = try c.decodeIfPresent(AXMatching.self, forKey: .matching) ?? AXMatching()
        learnedMenuPaths = try c.decodeIfPresent([String: [String]].self, forKey: .learnedMenuPaths) ?? [:]
        closePluginWindow = try c.decodeIfPresent(Bool.self, forKey: .closePluginWindow) ?? false
        preferUADNative = try c.decodeIfPresent(Bool.self, forKey: .preferUADNative) ?? false
        remoteEnabled = try c.decodeIfPresent(Bool.self, forKey: .remoteEnabled) ?? true
        remotePort = try c.decodeIfPresent(Int.self, forKey: .remotePort) ?? 8765
        remoteToken = try c.decodeIfPresent(String.self, forKey: .remoteToken) ?? ""
        sendsSession = try c.decodeIfPresent(String.self, forKey: .sendsSession) ?? ""
        scanLayout = (try? c.decodeIfPresent(ScanLayout.self, forKey: .scanLayout)) ?? .maker
        scanMostUsed = try c.decodeIfPresent(Bool.self, forKey: .scanMostUsed) ?? false
        sendsColour = try? c.decodeIfPresent(RGB.self, forKey: .sendsColour)
        purpleLook = (try? c.decodeIfPresent(Bool.self, forKey: .purpleLook)) ?? false

    }

    static func learnKey(_ plugin: PluginSlot) -> String {
        let path = plugin.menuPath.trimmingCharacters(in: .whitespaces).lowercased()
        return plugin.padKind == .send ? "send:" + path : path
    }

    func pageName(_ index: Int) -> String {
        let name = index < pageNames.count ? pageNames[index].trimmingCharacters(in: .whitespaces) : ""
        guard name.isEmpty else { return name }
        // Counts only pages without a name, so the hidden plug-in pages leave no gap: Page 1, Page 2…
        let before = (0..<index).filter { $0 >= pageNames.count || pageNames[$0].trimmingCharacters(in: .whitespaces).isEmpty }.count
        return "Page \(before + 1)"
    }

    mutating func setPageName(_ name: String, at index: Int) {
        while pageNames.count < pages.count { pageNames.append("") }
        guard pageNames.indices.contains(index) else { return }
        pageNames[index] = name.trimmingCharacters(in: .whitespaces)
    }

    /// Adds an empty page at `index`; the pages after it keep their names.
    mutating func insertPage(named name: String, at index: Int) {
        while pageNames.count < pages.count { pageNames.append("") }
        pages.insert(AppConfig.emptyPage, at: index)
        pageNames.insert(name, at: index)
    }

    /// Pads from when pages were bigger (64), cut into pages of today's size. Gaps close up only if the
    /// pads don't fit as they are. Nothing is lost.
    static func split(_ pads: [PluginSlot?]) -> [[PluginSlot?]] {
        guard pads.dropFirst(padsPerPage).contains(where: { $0 != nil }) else { return [normalized(pads)] }
        let used = pads.filter { $0 != nil }
        return stride(from: 0, to: used.count, by: padsPerPage).map { normalized(Array(used.dropFirst($0))) }
    }

    /// Puts `parts` on the page at `index`, and the rest on new pages after it: "PLUGINS n" pages are
    /// numbered again in order, others get "Name 2".
    mutating func putPage(_ parts: [[PluginSlot?]], at index: Int) {
        guard pages.indices.contains(index), let first = parts.first else { return }
        pages[index] = first
        guard parts.count > 1 else { return }
        while pageNames.count < pages.count { pageNames.append("") }
        func isNumbered(_ name: String) -> Bool { name.uppercased().hasPrefix("PLUGINS ") && Int(name.dropFirst(8)) != nil }
        let name = pageNames[index]
        for (n, part) in parts.enumerated().dropFirst() {
            var number = n + 1
            while pageNames.contains("\(name) \(number)") { number += 1 }
            insertPage(named: name.isEmpty || isNumbered(name) ? name : "\(name) \(number)", at: index + n)
            pages[index + n] = part
        }
        guard isNumbered(name) else { return }
        var number = 0
        for p in pages.indices where isNumbered(pageNames[p]) {
            number += 1
            pageNames[p] = "PLUGINS \(number)"
        }
    }

    static var emptyPage: [PluginSlot?] { Array(repeating: nil, count: padsPerPage) }

    static func normalized(_ page: [PluginSlot?]) -> [PluginSlot?] {
        Array((page + emptyPage).prefix(padsPerPage))
    }

    /// A new install starts empty; the scan window (opened on the first run) fills PLUGINS 1.
    static var `default`: AppConfig {
        var config = AppConfig(pages: [emptyPage])
        config.pageNames = ["PLUGINS 1"]
        return config
    }
}

/// One page of pads saved as a file (same layout as the SENDS page files).
struct PageFile: Codable {
    var name: String
    var pads: [PluginSlot?]

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    /// All pads of a page file (a file from before can have more than a page: `AppConfig.split`), with
    /// new ids so the same page can be loaded twice.
    static func pads(from data: Data) throws -> [PluginSlot?] {
        try JSONDecoder().decode(PageFile.self, from: data).pads.map { pad in
            guard var pad else { return nil }
            pad.id = UUID()
            pad.type = PluginType.renamed(pad.type)
            return pad
        }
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

    /// Where the settings are: the Google Drive copy when available, else this Mac only. Remembered,
    /// because looking for it can hang while Google Drive isn't answering.
    private(set) static var url: URL = localURL

    /// Where saved pages go: next to the settings file, so both Macs see them.
    static var pageBackups: URL {
        url.deletingLastPathComponent().appendingPathComponent("Page backups", isDirectory: true)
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
    static func loadIfValid(_ file: URL) -> AppConfig? {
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

    static func isValid(_ data: Data) -> Bool { (try? JSONDecoder().decode(AppConfig.self, from: data)) != nil }

    /// Keeps settings that are about to be replaced.
    static func keep(_ data: Data, _ why: String) { writeBackup(data, suffix: "-\(why)") }

    private static func writeBackup(_ data: Data, suffix: String = "") {
        let fm = FileManager.default
        try? fm.createDirectory(at: backups, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        try? data.write(to: backups.appendingPathComponent("config-\(f.string(from: Date()))\(suffix).json"), options: .atomic)
        let files = ((try? fm.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
        for old in files.dropFirst(200) { try? fm.removeItem(at: old) }
    }

    /// What Google Drive had when changes were made here that it doesn't have yet (empty: no file).
    /// The file only exists while there are such changes, also when the app was closed before they were sent.
    static var unsentURL: URL { directory.appendingPathComponent("unsent.json") }

    static func markUnsent(_ base: Data??) {
        if let base {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? (base ?? Data()).write(to: unsentURL, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: unsentURL)
        }
    }

    struct Opened {
        var config: AppConfig
        /// What the shared file had, for DriveSync.
        var base: Data?
        /// Pluginsert has never been used here: no settings of any kind, readable or not.
        var firstRun = false
        var note: String?
    }

    /// The settings to start with. Waits at most `patience` seconds for Google Drive.
    static func open(patience: Double = 4) -> Opened {
        let local = try? Data(contentsOf: localURL)
        let marker = try? Data(contentsOf: unsentURL)
        let drive: (url: URL?, data: Data?)?
        do {
            drive = try Bounded.run(patience) {
                guard let url = syncedURL else { return (nil, nil) }
                return (url, try driveFiles.read(url))
            }
        } catch { drive = nil }
        if let found = drive?.url { url = found }

        if let there = drive?.data, let config = decode(there) {
            if let marker, let local, local != there, let ours = decode(local) {
                if marker == there { return Opened(config: ours, base: there) }   // sent now
                keep(local, "replaced")
                return Opened(config: config, base: there,
                              note: "Settings were changed on the other computer. The last changes made here are kept in Backups")
            }
            return Opened(config: config, base: there)
        }
        // No Drive, no answer, or a file that can't be read: this computer's own copy. What it was based on
        // is remembered, so newer settings in Drive are taken and never overwritten.
        var base = marker.map { $0.isEmpty ? nil : $0 } ?? local
        if let there = drive?.data { keep(there, "unreadable"); base = there }
        else if drive != nil, drive?.url != nil { base = nil }
        let note = drive == nil ? "Google Drive isn't answering: using the settings saved on this computer" : nil
        if let config = local.flatMap(decode) ?? latestBackup() { return Opened(config: config, base: base, note: note) }
        let old = try? Data(contentsOf: oldDirectory.appendingPathComponent("config.json"))
        if let config = old.flatMap(decode) { return Opened(config: config, base: base, note: note) }
        if let broken = local ?? old { keep(broken, "unreadable") }
        let nothing = local == nil && old == nil && drive?.data == nil
        return Opened(config: .default, base: base, firstRun: nothing && drive != nil, note: note)
    }

    private static func decode(_ data: Data) -> AppConfig? { try? JSONDecoder().decode(AppConfig.self, from: data) }

    static func encode(_ config: AppConfig) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do { return try encoder.encode(config) } catch {
            NSLog("Pluginsert: could not save config: \(error)")
            return nil
        }
    }

    /// Saves this computer's own copy, plus a backup.
    static func saveLocal(_ data: Data) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let there = try? Data(contentsOf: localURL), there == data { return }
        do { try data.write(to: localURL, options: .atomic) } catch { NSLog("Pluginsert: could not save config: \(error)") }
        writeBackup(data)
    }

    /// The shared file. Only for use off the main thread.
    static let driveFiles = DriveSync.Files(
        locate: {
            guard let found = syncedURL else { return nil }
            DispatchQueue.main.async { if url != found { url = found } }   // Drive wasn't there at the start
            return found
        },
        read: { url in
            do { return try Data(contentsOf: url) } catch CocoaError.fileReadNoSuchFile { return nil }
        },
        write: { data, url in
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        },
        stamp: { url in
            var s = stat()
            guard stat(url.path, &s) == 0 else { return nil }
            return "\(s.st_mtimespec.tv_sec).\(s.st_mtimespec.tv_nsec) \(s.st_size) \(s.st_ino)"
        })
}
