import CryptoKit
import Foundation

// Steamless works on Windows PE files. Mono runs its CLI on macOS without
// changing the NotProton/CrossOver prefix used to launch the game.
enum SteamlessService {
    struct Result: Sendable {
        let backup: URL
    }

    // Steamless is pinned to one release and its SHA-256, so a changed or
    // tampered download is never run. GitHub publishes no digest for this
    // release. To update, change all three values together.
    private static let pinnedVersion = "v3.1.0.5"
    private static let pinnedURL = URL(string: "https://github.com/atom0s/Steamless/releases/download/v3.1.0.5/Steamless.v3.1.0.5.-.by.atom0s.zip")!
    private static let pinnedSHA256 = "e3e2d22e098ff3fb359b2876aa2bed9596f0501e6ff588cbffae90a76d2dc4f5"

    // A Steamless run takes seconds. Past this it is treated as hung and stopped.
    private static let runTimeout: TimeInterval = 300

    private static var cacheRoot: URL {
        Paths.configDir.appendingPathComponent("tools/steamless", isDirectory: true)
    }

    static func monoURL() -> URL? {
        let pathEntries = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":").map(String.init)
        for directory in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"] + pathEntries {
            let url = URL(fileURLWithPath: directory).appendingPathComponent("mono")
            if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }
        return nil
    }

    static func removeSteamStub(from executable: URL,
                                progress: @escaping @Sendable (String) -> Void) async throws -> Result {
        guard executable.pathExtension.lowercased() == "exe", isPE(executable) else {
            throw StepFailure(step: "Select executable", detail: "Choose a Windows PE .exe file.")
        }
        guard let mono = monoURL() else {
            throw StepFailure(step: "Run Steamless", detail: "Mono is required. Install it with `brew install mono`, then try again.")
        }
        let output = URL(fileURLWithPath: executable.path + ".unpacked.exe")
        let backup = URL(fileURLWithPath: executable.path + ".steamless.bak")
        guard !FileManager.default.fileExists(atPath: output.path) else {
            throw StepFailure(step: "Run Steamless", detail: "An .unpacked.exe file already exists next to this game. Move or remove it first.")
        }
        guard !FileManager.default.fileExists(atPath: backup.path) else {
            throw StepFailure(step: "Back up executable", detail: "A .steamless.bak file already exists. Move it before patching again.")
        }

        progress("Getting Steamless…")
        let cli = try await toolURL()
        progress("Removing SteamStub…")

        let process = Process()
        process.executableURL = mono
        process.arguments = [cli.path, executable.path]
        process.currentDirectoryURL = cli.deletingLastPathComponent()
        process.environment = ProcessInfo.processInfo.environment.merging([
            "MONO_PATH": cli.deletingLastPathComponent().appendingPathComponent("Plugins").path
        ]) { _, new in new }
        let stdout = Pipe(), stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        let watchdog = Watchdog(process: process, timeout: runTimeout)
        let (out, err) = Subprocess.drainPipes(out: stdout, err: stderr)
        process.waitUntilExit()
        if watchdog.finish() {
            try? FileManager.default.removeItem(at: output)
            throw StepFailure(step: "Steamless failed",
                              detail: "Steamless did not finish within \(Int(runTimeout / 60)) minutes and was stopped.")
        }
        guard process.terminationStatus == 0, FileManager.default.fileExists(atPath: output.path) else {
            try? FileManager.default.removeItem(at: output)
            let detail = String(data: err.isEmpty ? out : err, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw StepFailure(step: "Steamless failed", detail: detail.isEmpty ? "No unpacked executable was produced." : detail)
        }
        guard isPE(output) else {
            try? FileManager.default.removeItem(at: output)
            throw StepFailure(step: "Steamless failed", detail: "The output is not a valid Windows PE executable.")
        }

        let fm = FileManager.default
        progress("Backing up and replacing executable…")
        let attributes = try fm.attributesOfItem(atPath: executable.path)
        if let permissions = attributes[.posixPermissions] {
            try fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: output.path)
        }
        try fm.copyItem(at: executable, to: backup)
        guard rename(output.path, executable.path) == 0 else {
            throw StepFailure(step: "Replace executable", detail: String(cString: strerror(errno)))
        }
        return Result(backup: backup)
    }

    private static func toolURL() async throws -> URL {
        // Only a verified extraction is ever moved into this folder, and the
        // name includes the hash, so a copy found here is safe to run.
        // Older unverified copies elsewhere under cacheRoot are ignored.
        let directory = cacheRoot.appendingPathComponent(
            "\(pinnedVersion)-\(pinnedSHA256.prefix(16))", isDirectory: true)
        if let cli = findCLI(in: directory) { return cli }

        var request = URLRequest(url: pinnedURL)
        request.setValue("macSteam+", forHTTPHeaderField: "User-Agent")
        let (download, response) = try await URLSession.shared.download(for: request)
        defer { try? FileManager.default.removeItem(at: download) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw StepFailure(step: "Fetch Steamless", detail: "The Steamless \(pinnedVersion) download failed.")
        }
        let actual = SHA256.hash(data: try Data(contentsOf: download))
            .map { String(format: "%02x", $0) }.joined()
        guard actual == pinnedSHA256 else {
            throw StepFailure(step: "Verify Steamless",
                              detail: "The Steamless download did not match its expected SHA-256, so it was not run.")
        }
        try Paths.ensureDir(cacheRoot)
        let staging = cacheRoot.appendingPathComponent("staging-\(UUID().uuidString)", isDirectory: true)
        try Paths.ensureDir(staging)
        defer { try? FileManager.default.removeItem(at: staging) }
        let extraction = Subprocess.run("/usr/bin/ditto", ["-x", "-k", download.path, staging.path])
        guard extraction.code == 0, let cli = findCLI(in: staging) else {
            throw StepFailure(step: "Extract Steamless", detail: "The release ZIP has no usable Steamless.CLI.exe.")
        }
        let relative = cli.path.replacingOccurrences(of: staging.path + "/", with: "")
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
        try FileManager.default.moveItem(at: staging, to: directory)
        return directory.appendingPathComponent(relative)
    }

    // Stops a hung Steamless run: SIGTERM at the deadline, SIGKILL 5 s later.
    private final class Watchdog: @unchecked Sendable {
        private let lock = NSLock()
        private let process: Process
        private var finished = false
        private var fired = false

        init(process: Process, timeout: TimeInterval) {
            self.process = process
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [self] in
                lock.lock(); defer { lock.unlock() }
                guard !finished, process.isRunning else { return }
                fired = true
                process.terminate()
                DispatchQueue.global().asyncAfter(deadline: .now() + 5) { [self] in
                    lock.lock(); defer { lock.unlock() }
                    if !finished, process.isRunning { kill(process.processIdentifier, SIGKILL) }
                }
            }
        }

        /// Call after the process exits. Returns true if the watchdog stopped it.
        func finish() -> Bool {
            lock.lock(); defer { lock.unlock() }
            finished = true
            return fired
        }
    }

    private static func findCLI(in directory: URL) -> URL? {
        guard let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else { return nil }
        for case let file as URL in files where file.lastPathComponent == "Steamless.CLI.exe" {
            return file
        }
        return nil
    }

    private static func isPE(_ file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 64), header.count == 64,
              header[0] == 0x4D, header[1] == 0x5A else { return false }
        let offset = Int(header[0x3C]) | Int(header[0x3D]) << 8 | Int(header[0x3E]) << 16 | Int(header[0x3F]) << 24
        guard offset >= 64, offset < 1_048_576 else { return false }
        do {
            try handle.seek(toOffset: UInt64(offset))
            return try handle.read(upToCount: 4) == Data([0x50, 0x45, 0, 0])
        } catch { return false }
    }
}
