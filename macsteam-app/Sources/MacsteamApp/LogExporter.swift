// Collects macSteam+, Steam and NotProton logs into one .zip for bug reports.
// Read-only with respect to Steam, NotProton and the macSteam+ config.

import Foundation

enum LogExporter {

    /// Every location the exporter reads from. Injectable so tests never touch real folders.
    struct Roots: Sendable {
        var macsteamDir: URL
        var steamLogsDir: URL
        var crashReportsDir: URL
        var notprotonSupportDir: URL
        var notprotonApp: URL
        var steamApp: URL
        /// Where the staging folder and the temporary zip are created.
        var stagingBase: URL
        var now: Date

        static func live(now: Date = Date()) -> Roots {
            let home = FileManager.default.homeDirectoryForCurrentUser
            return Roots(
                macsteamDir: Paths.configDir,
                steamLogsDir: Paths.steamRoot.appendingPathComponent("logs", isDirectory: true),
                crashReportsDir: home.appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true),
                notprotonSupportDir: home.appendingPathComponent("Library/Application Support/notproton",
                                                                 isDirectory: true),
                notprotonApp: URL(fileURLWithPath: "/Applications/NotProton.app", isDirectory: true),
                steamApp: Paths.steamApp,
                stagingBase: FileManager.default.temporaryDirectory,
                now: now)
        }
    }

    struct Limits: Sendable {
        var perFileBytes: Int64 = 50 * 1024 * 1024
        var totalBytes: Int64 = 200 * 1024 * 1024
        var crashReportMaxAge: TimeInterval = 14 * 24 * 60 * 60
    }

    /// Values that come from app state rather than from the folders above.
    struct Facts: Sendable {
        var appVersion: String
        var appBuild: String
        var macOSVersion: String
        var architecture: String
        var steamClientBuild: String?
        var installerStatus: String
        var bundledDylibVersion: String?
        var deployedDylibVersion: String?

        static func live() -> Facts {
            let info = Bundle.main.infoDictionary
            var uts = utsname()
            uname(&uts)
            let arch = withUnsafePointer(to: &uts.machine) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(_SYS_NAMELEN)) { String(cString: $0) }
            }
            return Facts(
                appVersion: info?["CFBundleShortVersionString"] as? String ?? "unknown",
                appBuild: info?["CFBundleVersion"] as? String ?? "unknown",
                macOSVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                architecture: arch,
                steamClientBuild: MacCrab.detectedVersion(),
                installerStatus: describe(SteamInstaller.status()),
                bundledDylibVersion: SteamInstaller.bundledDylibVersion(),
                deployedDylibVersion: SteamInstaller.deployedDylibVersion())
        }

        static func describe(_ status: SteamInstaller.Status) -> String {
            switch status {
            case .notInstalled: return "not installed (pristine Steam.app)"
            case .installed: return "installed"
            case .outdated(let bundled, let deployed): return "outdated (deployed \(deployed), bundled \(bundled))"
            case .steamMissing: return "Steam.app not found"
            case .foreign: return "patched by something else"
            }
        }
    }

    struct Skipped: Equatable, Sendable {
        let path: String
        let reason: String
    }

    struct Report: Sendable {
        var included: [String] = []      // zip-relative paths
        var skipped: [Skipped] = []
        var totalBytes: Int64 = 0
    }

    struct ExportError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static let crashReportPrefixes = ["steam", "Steam"]
    static let crashReportExtensions: Set<String> = ["ips", "crash"]

    // MARK: - Export

    /// Builds the staging folder, zips it to `destination`, and always removes the staging folder.
    @discardableResult
    static func export(to destination: URL,
                       roots: Roots = .live(),
                       facts: Facts = .live(),
                       limits: Limits = Limits()) throws -> Report {
        let fm = FileManager.default
        let workDir = roots.stagingBase.appendingPathComponent("macsteam-logs-\(UUID().uuidString)",
                                                               isDirectory: true)
        defer { try? fm.removeItem(at: workDir) }

        let folderName = destination.deletingPathExtension().lastPathComponent
        let staging = workDir.appendingPathComponent(folderName.isEmpty ? "macSteam+ Logs" : folderName,
                                                     isDirectory: true)
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        } catch {
            throw ExportError(message: "Couldn’t create a temporary folder: \(error.localizedDescription)")
        }

        var report = collect(into: staging, roots: roots, limits: limits)

        let info = systemInfo(roots: roots, facts: facts, report: report)
        do {
            try info.write(to: staging.appendingPathComponent("system-info.txt"),
                           atomically: true, encoding: .utf8)
        } catch {
            throw ExportError(message: "Couldn’t write system-info.txt: \(error.localizedDescription)")
        }
        report.included.append("system-info.txt")

        let tempZip = workDir.appendingPathComponent("logs.zip")
        // Plain files only: no resource forks, extended attributes or ACLs, so the zip
        // has no "._" AppleDouble files when opened on Windows or Linux.
        let result = Subprocess.run("/usr/bin/ditto",
                                    ["-c", "-k", "--norsrc", "--noextattr", "--noacl", "--keepParent",
                                     staging.path, tempZip.path])
        guard result.code == 0, fm.fileExists(atPath: tempZip.path) else {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw ExportError(message: "Couldn’t create the zip" + (detail.isEmpty ? "." : ": \(detail)"))
        }

        do {
            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            try fm.moveItem(at: tempZip, to: destination)
        } catch {
            throw ExportError(message: "Couldn’t save the zip: \(error.localizedDescription)")
        }
        return report
    }

    // MARK: - Collection

    private struct Candidate {
        let url: URL
        let size: Int64
        let modified: Date
    }

    private static func collect(into staging: URL, roots: Roots, limits: Limits) -> Report {
        var report = Report()

        copy(candidates(in: roots.macsteamDir) { name in
                 name == "macsteam.log" || name.hasPrefix("macsteam.log.") || name == "dylib.version"
             },
             to: "macsteam", staging: staging, limits: limits, report: &report)

        copy(candidates(in: roots.steamLogsDir) { $0.hasSuffix(".txt") },
             to: "steam/logs", staging: staging, limits: limits, report: &report)

        let cutoff = roots.now.addingTimeInterval(-limits.crashReportMaxAge)
        let crashes = candidates(in: roots.crashReportsDir) { name in
            crashReportPrefixes.contains { name.hasPrefix($0) }
                && crashReportExtensions.contains((name as NSString).pathExtension.lowercased())
        }
        let recentCrashes = crashes.filter { $0.modified >= cutoff }
        copy(recentCrashes, to: "steam/crash-reports", staging: staging, limits: limits, report: &report)

        // Top-level *.log only; the subfolders hold runtimes and are never entered.
        copy(candidates(in: roots.notprotonSupportDir) { $0.hasSuffix(".log") },
             to: "notproton", staging: staging, limits: limits, report: &report)

        return report
    }

    /// Regular files directly inside `dir` (no recursion, no symlinks) whose names match, newest first.
    private static func candidates(in dir: URL, matching: (String) -> Bool) -> [Candidate] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys,
                                                     options: [.skipsSubdirectoryDescendants]) else {
            return []
        }
        var found: [Candidate] = []
        for url in urls where matching(url.lastPathComponent) {
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else { continue }
            found.append(Candidate(url: url,
                                   size: Int64(values.fileSize ?? 0),
                                   modified: values.contentModificationDate ?? .distantPast))
        }
        return found.sorted {
            $0.modified != $1.modified ? $0.modified > $1.modified
                : $0.url.lastPathComponent < $1.url.lastPathComponent
        }
    }

    private static func copy(_ files: [Candidate], to relativeDir: String, staging: URL,
                             limits: Limits, report: inout Report) {
        guard !files.isEmpty else { return }
        let fm = FileManager.default
        let destDir = staging.appendingPathComponent(relativeDir, isDirectory: true)
        for file in files {
            let rel = relativeDir + "/" + file.url.lastPathComponent
            if file.size > limits.perFileBytes {
                report.skipped.append(Skipped(
                    path: rel,
                    reason: "larger than \(format(limits.perFileBytes)) (\(format(file.size)))"))
                continue
            }
            if report.totalBytes + file.size > limits.totalBytes {
                report.skipped.append(Skipped(
                    path: rel,
                    reason: "total size limit of \(format(limits.totalBytes)) reached (\(format(file.size)))"))
                continue
            }
            do {
                try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
                try fm.copyItem(at: file.url, to: destDir.appendingPathComponent(file.url.lastPathComponent))
                report.included.append(rel)
                report.totalBytes += file.size
            } catch {
                report.skipped.append(Skipped(path: rel, reason: "couldn’t be read: \(error.localizedDescription)"))
            }
        }
    }

    // MARK: - system-info.txt

    static func systemInfo(roots: Roots, facts: Facts, report: Report) -> String {
        let fm = FileManager.default
        var lines: [String] = []
        func add(_ key: String, _ value: String?) { lines.append("\(key): \(value ?? "unknown")") }

        let dateFormatter = ISO8601DateFormatter()
        dateFormatter.formatOptions = [.withInternetDateTime]
        dateFormatter.timeZone = .current

        lines.append("macSteam+ log export")
        add("Export date", dateFormatter.string(from: roots.now))
        add("macSteam+ version", "\(facts.appVersion) (build \(facts.appBuild))")
        add("macOS", facts.macOSVersion)
        add("Architecture", facts.architecture)
        lines.append("")

        let steamInfo = NSDictionary(contentsOf: roots.steamApp.appendingPathComponent("Contents/Info.plist"))
        if fm.fileExists(atPath: roots.steamApp.path) {
            add("Steam.app path", roots.steamApp.path)
            add("Steam.app version", steamInfo?["CFBundleShortVersionString"] as? String)
            add("Steam.app build", steamInfo?["CFBundleVersion"] as? String)
        } else {
            add("Steam.app path", "\(roots.steamApp.path) (not found)")
        }
        add("Steam client build", facts.steamClientBuild)
        add("Installer status", facts.installerStatus)
        add("Bundled dylib version", facts.bundledDylibVersion)
        add("Deployed dylib version", facts.deployedDylibVersion)
        let lsEnv = steamInfo?["LSEnvironment"] as? [String: Any]
        add("DYLD_INSERT_LIBRARIES", (lsEnv?["DYLD_INSERT_LIBRARIES"] as? String) ?? "not set")
        lines.append("")

        let supportExists = fm.fileExists(atPath: roots.notprotonSupportDir.path)
        add("NotProton support folder",
            supportExists ? "present (\(roots.notprotonSupportDir.path))" : "not installed")
        if fm.fileExists(atPath: roots.notprotonApp.path) {
            let info = NSDictionary(contentsOf: roots.notprotonApp.appendingPathComponent("Contents/Info.plist"))
            add("NotProton.app", "present, version \(info?["CFBundleShortVersionString"] as? String ?? "unknown")")
        } else {
            add("NotProton.app", "not installed")
        }
        lines.append("")

        lines.append("Included files (\(report.included.count), \(format(report.totalBytes)) of logs):")
        for path in report.included.sorted() { lines.append("  \(path)") }
        lines.append("  system-info.txt")
        lines.append("")
        lines.append("Skipped files (\(report.skipped.count)):")
        if report.skipped.isEmpty {
            lines.append("  none")
        } else {
            for s in report.skipped { lines.append("  \(s.path): \(s.reason)") }
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    private static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    // MARK: - Naming

    static func defaultFileName(now: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HHmm"
        return "macSteam+ Logs \(f.string(from: now)).zip"
    }
}
