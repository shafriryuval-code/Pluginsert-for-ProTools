import Foundation

/// Runs file work that may never answer (Google Drive can hang a read for good) on a thread of its own.
enum Bounded {
    struct NoAnswer: LocalizedError {
        var errorDescription: String? { "Google Drive isn't answering. Try again in a minute." }
    }

    private final class Box<T>: @unchecked Sendable { var result: Result<T, Error>? }

    /// The work's result, or NoAnswer after `seconds`. A stuck thread is left behind; it can't be stopped.
    static func run<T>(_ seconds: Double, _ work: @escaping () throws -> T) throws -> T {
        let box = Box<T>(), done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            box.result = Result { try work() }
            done.signal()
        }
        guard done.wait(timeout: .now() + seconds) == .success, let result = box.result else { throw NoAnswer() }
        return try result.get()
    }
}

/// Keeps the settings here and the shared settings file in Google Drive the same, without the app ever
/// waiting for Google Drive. Everything here is called on the main thread; only `exchange` runs elsewhere.
final class DriveSync {
    /// The file work, replaceable in tests.
    struct Files {
        /// Where the shared file is; nil when Google Drive isn't there.
        var locate: () -> URL?
        /// Its contents; nil when there is no file. Throws when it can't be read right now.
        var read: (URL) throws -> Data?
        var write: (Data, URL) throws -> Void
        /// Changes whenever the file does.
        var stamp: (URL) -> String?
    }

    enum Outcome {
        case same(stamp: String?)            // Drive has what we have
        case remote(Data, stamp: String?)    // another computer changed the file
        case failed                          // not there, or not readable now: try again later
    }

    private final class Job: @unchecked Sendable {
        let want: Data, started = Date(), done = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var result: Outcome?, dropped = false
        init(want: Data) { self.want = want }
        var outcome: Outcome? { lock.lock(); defer { lock.unlock() }; return result }
        var isDropped: Bool { lock.lock(); defer { lock.unlock() }; return dropped }
        func finish(_ o: Outcome) { lock.lock(); result = o; lock.unlock(); done.signal() }
        func drop() { lock.lock(); dropped = true; lock.unlock() }
    }

    private let files: Files
    private let isValid: (Data) -> Bool
    /// Another computer's settings, and whether changes made here had to give way to them.
    var onRemote: (Data, _ lostOurs: Bool) -> Void = { _, _ in }
    var onStuck: (Bool) -> Void = { _ in }
    /// Called with what Drive last had, when there are changes it doesn't have yet; nil when it has them all.
    var onUnsent: (Data??) -> Void = { _ in }

    /// What Drive had last time, as far as we know (nil: no file).
    private(set) var base: Data?
    private(set) var current: Data
    private var stamp: String?
    private var job: Job?
    /// Writes given up on, which may still land later.
    private var late: [Data] = []
    private var stuckJobs = 0
    private var retryAt = Date.distantPast
    private var failures = 0
    private(set) var isStuck = false
    var patience = 15.0

    init(files: Files, base: Data?, current: Data, isValid: @escaping (Data) -> Bool) {
        self.files = files; self.base = base; self.current = current; self.isValid = isValid
    }

    var unsent: Bool { current != base }

    /// The settings changed here.
    func changed(to data: Data) {
        guard data != current else { return }
        current = data
        onUnsent(unsent ? .some(base) : nil)
        start()
    }

    /// Every few seconds: looks for changes made on the other computer, and gives up on a stuck look.
    func tick() {
        if let job {
            guard Date().timeIntervalSince(job.started) > patience else { return }
            job.drop()
            if job.want != base { late.append(job.want) }
            self.job = nil
            stuckJobs += 1
            failures += 1
            // Each try can cost a stuck thread, so they get rarer: at most every 5 minutes, and 300 in all (a day).
            retryAt = Date().addingTimeInterval(min(300, patience * pow(2, Double(failures - 1))))
            if !isStuck { isStuck = true; onStuck(true) }
        }
        start()
    }

    private func start() {
        guard job == nil, Date() >= retryAt, stuckJobs < 300 else { return }
        let job = Job(want: current)
        self.job = job
        let files = files, base = base, late = late, isValid = isValid
        let seen = unsent || !late.isEmpty ? nil : stamp
        Thread.detachNewThread { [weak self] in
            let outcome = Self.exchange(want: job.want, base: base, late: late, seen: seen, files: files,
                                        isValid: isValid, dropped: { job.isDropped })
            job.finish(outcome)
            DispatchQueue.main.async { self?.finished(job) }
        }
    }

    private static func exchange(want: Data, base: Data?, late: [Data], seen: String?, files: Files,
                                 isValid: (Data) -> Bool, dropped: () -> Bool) -> Outcome {
        guard let url = files.locate() else { return .failed }
        let stamp = files.stamp(url)
        if let seen, seen == stamp { return .same(stamp: stamp) }
        do {
            let there = try files.read(url)
            if there == want { return .same(stamp: stamp) }
            if let there, there != base, !late.contains(there) {
                if isValid(there) { return .remote(there, stamp: stamp) }
                // Not readable as settings: Drive may still be writing it. Only replaced if we have changes.
                if want == base { return .failed }
                ConfigStore.keep(there, "unreadable")
            }
            if there == nil && want == base { return .same(stamp: nil) }
            if dropped() { return .failed }
            try files.write(want, url)
            return .same(stamp: files.stamp(url))
        } catch { return .failed }
    }

    private func finished(_ finished: Job) {
        guard let outcome = finished.outcome else { return }
        if finished.isDropped {   // it answered after all, too late to be used: look again
            stuckJobs -= 1
            retryAt = .distantPast
            stamp = nil
            start()
            return
        }
        guard job === finished else { return }   // already dealt with by flush
        job = nil
        failures = 0
        retryAt = .distantPast
        if isStuck { isStuck = false; onStuck(false) }
        switch outcome {
        case .failed: return   // the next tick tries again
        case .same(let new):
            base = finished.want
            stamp = new
            if stuckJobs == 0 { late = [] }
            onUnsent(unsent ? .some(base) : nil)
            if unsent { start() }
        case .remote(let data, let new):
            let ours = unsent ? current : nil
            if let ours { ConfigStore.keep(ours, "replaced") }
            base = data
            current = data
            stamp = new
            onUnsent(nil)
            onRemote(data, ours != nil)
        }
    }

    /// Before quitting: waits a moment for changes to reach Drive. What doesn't is sent at the next start.
    func flush(_ seconds: Double) {
        let end = Date().addingTimeInterval(seconds)
        while unsent, Date() < end {
            if job == nil { start() }
            guard let running = job, running.done.wait(timeout: .now() + max(0, end.timeIntervalSinceNow)) == .success
            else { return }
            finished(running)
            if case .failed? = running.outcome { return }
        }
    }
}
