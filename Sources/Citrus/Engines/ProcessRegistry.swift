import Foundation

/// Tracks child processes and half-written outputs so that quitting leaves neither behind.
final class ProcessRegistry: @unchecked Sendable {
    static let shared = ProcessRegistry()

    private let lock = NSLock()
    private var processes: [ObjectIdentifier: Process] = [:]
    private var partials: Set<URL> = []
    private var placeholders: Set<URL> = []
    private var isShuttingDown = false

    func launch(_ process: Process) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !isShuttingDown else { throw ConversionError.processFailed("Citrus is quitting") }
        try process.run()
        processes[ObjectIdentifier(process)] = process
    }

    func finished(_ process: Process) {
        lock.lock(); processes[ObjectIdentifier(process)] = nil; lock.unlock()
    }

    func addPartial(_ url: URL) { lock.lock(); partials.insert(url); lock.unlock() }
    func removePartial(_ url: URL) { lock.lock(); partials.remove(url); lock.unlock() }
    /// Reserved output names. Only ones still empty at quit are removed.
    func addPlaceholder(_ url: URL) { lock.lock(); placeholders.insert(url); lock.unlock() }

    func shutdown() {
        lock.lock()
        isShuttingDown = true
        let running = Array(processes.values)
        let leftovers = partials
        let reserved = placeholders
        lock.unlock()

        running.forEach { if $0.isRunning { $0.terminate() } }
        let deadline = Date().addingTimeInterval(1.0)
        while running.contains(where: \.isRunning) && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        running.forEach { if $0.isRunning { kill($0.processIdentifier, SIGKILL) } }

        let fm = FileManager.default
        leftovers.forEach { try? fm.removeItem(at: $0) }
        for url in reserved where (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int == 0 {
            try? fm.removeItem(at: url)
        }
    }

    /// Runs a short query tool and returns its stdout, or nil if it failed or hung.
    func capture(executable: String, arguments: [String], timeout: TimeInterval = 30) -> Data? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.standardInput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        let out = Pipe()
        proc.standardOutput = out
        guard (try? launch(proc)) != nil else { return nil }
        defer { finished(proc) }
        let watchdog = Watchdog(process: proc, limit: timeout)
        defer { watchdog.cancel() }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return proc.terminationStatus == 0 ? data : nil
    }
}

/// Stops a process that goes `limit` seconds without a `poke()`.
final class Watchdog: @unchecked Sendable {
    private let lock = NSLock()
    private let timer: DispatchSourceTimer
    private var lastPoke = Date()
    private var fired = false

    init(process: Process, limit: TimeInterval) {
        timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        let interval = max(0.1, min(1.0, limit / 4))
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let expired = !self.fired && Date().timeIntervalSince(self.lastPoke) >= limit
            if expired { self.fired = true }
            self.lock.unlock()
            guard expired, process.isRunning else { return }
            process.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
        timer.resume()
    }

    var didFire: Bool { lock.lock(); defer { lock.unlock() }; return fired }
    func poke() { lock.lock(); lastPoke = Date(); lock.unlock() }
    func cancel() { timer.cancel() }
}
