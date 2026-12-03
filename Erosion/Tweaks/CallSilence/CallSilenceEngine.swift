//
//  CallSilenceEngine.swift
//  Erosion
//
//  AirliftSilence x Erosion fusion.
//  Replaces the two CallServices disclosure audio files with the silent
//  stand-ins shipped by AirliftSilence, entirely on-device through worse_query.
//  The AirTraffic path that Apple patched in iOS 27.2 (CVE-2026-112612) is not used.
//

import Foundation

final class CallSilenceEngine {
    static let shared = CallSilenceEngine()
    private init() {}

    private let opLock = NSRecursiveLock()
    private let manifestLock = NSLock()
    private var manifest = CallSilenceManifest()
    private var resolvedPaths: [String: String] = [:]

    private var manifestURL: URL { CallSilenceFS.manifestFile }

    // MARK: - logging

    private func log(_ msg: String) {
        NSLog("%@", msg)
        DispatchQueue.main.async {
            ErosionManager.shared.logOutput += msg + "\n"
        }
    }

    // MARK: - manifest

    func loadManifest() -> CallSilenceManifest {
        manifestLock.lock()
        defer { manifestLock.unlock() }
        if let data = try? Data(contentsOf: manifestURL),
           let decoded = try? JSONDecoder().decode(CallSilenceManifest.self, from: data) {
            manifest = decoded
        } else if manifest.backups.isEmpty {
            manifest = CallSilenceManifest()
        }
        return manifest
    }

    private func saveManifest() {
        manifestLock.lock()
        defer { manifestLock.unlock() }
        do {
            try fm.createDirectoryIfNeeded(at: CallSilenceFS.backupRoot)
            let data = try JSONEncoder().encode(manifest)
            try data.write(to: manifestURL, options: .atomic)
        } catch {
            log("(cs) manifest write failed: \(error.localizedDescription)")
        }
    }

    private func backupRecord(_ fileName: String) -> CallSilenceBackupRecord? {
        manifest.backups[fileName]
    }

    private func setBackupRecord(_ rec: CallSilenceBackupRecord) {
        manifest.backups[rec.fileName] = rec
    }

    // MARK: - sandbox access

    /// Opens a short-lived sandbox extension, runs `body`, and always releases it.
    func withAccess<T>(_ path: String, _ body: () throws -> T) rethrows -> T {
        let res = wq.grantAccess(path: path)
        defer { wq.releaseHandle(res.1) }
        if !res.0 {
            log("(cs) warning: extension for \(path) failed (\(res.1): \(res.2))")
        }
        return try body()
    }

    // MARK: - device paths

    /// Uses the canonical AirliftSilence path, then falls back to a scan of
    /// /var/mobile/Library/CallServices so a locale/OS layout change does not
    /// silently break the swap. The result is cached per target.
    private func devicePath(for target: CallSilenceTarget) -> String {
        opLock.lock()
        defer { opLock.unlock() }
        if let cached = resolvedPaths[target.fileName] { return cached }
        if fm.fileExists(atPath: target.devicePath) {
            resolvedPaths[target.fileName] = target.devicePath
            return target.devicePath
        }
        if let found = findLeaf(target.fileName) {
            resolvedPaths[target.fileName] = found.path
            log("(cs) resolved \(target.fileName) at \(found.path)")
            return found.path
        }
        return target.devicePath
    }

    private func findLeaf(_ name: String) -> URL? {
        let root = URL(fileURLWithPath: CallSilenceFS.accessRoot)
        guard fm.fileExists(atPath: root.path),
              let e = fm.enumerator(at: root, includingPropertiesForKeys: nil) else { return nil }
        for case let u as URL in e where u.lastPathComponent == name { return u }
        return nil
    }

    // MARK: - status

    func status() -> [String: CallSilenceStatus] {
        opLock.lock()
        defer { opLock.unlock() }
        loadManifest()

        let ext = wq.grantAccess(path: CallSilenceFS.accessRoot)
        defer { wq.releaseHandle(ext.1) }
        if !ext.0 {
            log("(cs) no sandbox extension for \(CallSilenceFS.accessRoot) (\(ext.1): \(ext.2))")
        }

        var out: [String: CallSilenceStatus] = [:]
        for target in CallSilenceCatalog.targets {
            var st = inspect(target)
            st.accessible = ext.0
            if !ext.0 {
                st.exists = false
                st.state = .unknown
            }
            out[target.fileName] = st
        }
        return out
    }

    private func inspect(_ target: CallSilenceTarget) -> CallSilenceStatus {
        let path = devicePath(for: target)
        var s = CallSilenceStatus()
        s.devicePath = path
        s.exists = fm.fileExists(atPath: path)

        if let rec = backupRecord(target.fileName) {
            s.backedUp = true
            s.backupURL = rec.backupFileName
            s.lastApplied = rec.lastApplied
            s.lastRestored = rec.lastRestored
            let b = CallSilenceFS.originalDir.appendingPathComponent(rec.backupFileName)
            if let stored = try? Data(contentsOf: b),
               stored.count == rec.originalSize,
               CallSilenceHash.sha256(stored) == rec.originalSHA256 {
                s.backupValid = true
                s.backupSize = stored.count
            }
        }

        guard s.exists, let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            s.state = .unknown
            return s
        }
        s.size = data.count
        s.sha256 = CallSilenceHash.sha256(data)

        if s.sha256 == target.expectedSHA256, data.count == target.expectedSize {
            s.state = .silenced
        } else if let rec = backupRecord(target.fileName),
                  rec.originalSHA256 == s.sha256, rec.originalSize == data.count {
            s.state = .original
        } else if s.backedUp {
            s.state = .modified
        } else {
            s.state = .unknown
        }
        return s
    }

    // MARK: - backup

    /// Copies the current originals to Documents/CallSilenceBackup/original.
    /// The first genuine original is kept; a silent stand-in is never accepted
    /// as the original (that would turn restore into a no-op).
    @discardableResult
    func prepareBackup() -> Bool {
        opLock.lock()
        defer { opLock.unlock() }
        loadManifest()

        do {
            try fm.createDirectoryIfNeeded(at: CallSilenceFS.originalDir)
            try fm.createDirectoryIfNeeded(at: CallSilenceFS.snapshotsDir)
        } catch {
            log("(cs) cannot create backup dirs: \(error.localizedDescription)")
            return false
        }

        withAccess(CallSilenceFS.accessRoot) {
            for target in CallSilenceCatalog.targets {
                backUp(target)
            }
        }
        saveManifest()
        return CallSilenceCatalog.targets.allSatisfy { target in
            guard let rec = backupRecord(target.fileName) else { return false }
            let u = CallSilenceFS.originalDir.appendingPathComponent(rec.backupFileName)
            guard let d = try? Data(contentsOf: u) else { return false }
            return d.count == rec.originalSize && CallSilenceHash.sha256(d) == rec.originalSHA256
        }
    }

    private func backUp(_ target: CallSilenceTarget) {
        let path = devicePath(for: target)
        guard fm.fileExists(atPath: path) else {
            log("(cs) missing on device: \(path)")
            return
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            log("(cs) cannot read \(path)")
            return
        }

        let hash = CallSilenceHash.sha256(data)
        let existing = backupRecord(target.fileName)
        let dest = CallSilenceFS.originalDir.appendingPathComponent(target.fileName)

        if let rec = existing, fm.fileExists(atPath: dest.path),
           let stored = try? Data(contentsOf: dest),
           stored.count == rec.originalSize,
           CallSilenceHash.sha256(stored) == rec.originalSHA256 {
            log("(cs) original backup already present for \(target.fileName)")
            return
        }
        if hash == target.expectedSHA256 {
            log("(cs) \(target.fileName) is already the silent file; refusing to treat it as the original. "
                + "Import a true original from a full backup / IPSW first.")
            return
        }

        do {
            try data.write(to: dest, options: .atomic)
            var rec = existing ?? CallSilenceBackupRecord(fileName: target.fileName)
            rec.originalSize = data.count
            rec.originalSHA256 = hash
            rec.backupFileName = target.fileName
            rec.backedUpAt = rec.backedUpAt ?? Date()
            setBackupRecord(rec)
            log("(cs) backed up \(target.fileName) (\(data.count) B, \(hash.prefix(12))...)")
        } catch {
            log("(cs) backup write failed for \(target.fileName): \(error.localizedDescription)")
        }
    }

    // MARK: - apply / restore

    enum SwapError: LocalizedError {
        case missingResource(String)
        case resourceMismatch(String)
        case missingBackup(String)
        case targetMissing(String)
        case writeFailed(String, String)
        case verifyFailed(String, String)

        var errorDescription: String? {
            switch self {
            case .missingResource(let s): return "bundle 中缺少静音文件: \(s)"
            case .resourceMismatch(let s): return "静音文件校验失败: \(s)"
            case .missingBackup(let s): return "缺少 \(s) 的原始备份，请先备份或导入原版"
            case .targetMissing(let s): return "设备上不存在: \(s)"
            case .writeFailed(let p, let e): return "写入失败 \(p): \(e)"
            case .verifyFailed(let p, let e): return "回读校验失败 \(p): \(e)"
            }
        }
    }

    /// Reads a device file, taking its own short-lived sandbox extension.
    private func readDeviceFile(_ target: CallSilenceTarget) -> Data? {
        var data: Data?
        withAccess(CallSilenceFS.accessRoot) {
            data = try? Data(contentsOf: URL(fileURLWithPath: devicePath(for: target)))
        }
        return data
    }

    private func bundledURL(for name: String) -> URL? {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        let candidates: [URL?] = [
            Bundle.main.url(forResource: name, withExtension: nil),
            Bundle.main.url(forResource: base, withExtension: ext, subdirectory: "CallSilence"),
            Bundle.main.url(forResource: base, withExtension: ext),
            Bundle.main.resourceURL?.appendingPathComponent("CallSilence").appendingPathComponent(name),
            Bundle.main.resourceURL?.appendingPathComponent("Resources")
                .appendingPathComponent("CallSilence").appendingPathComponent(name),
        ]
        for c in candidates {
            if let c, fm.fileExists(atPath: c.path) { return c }
        }
        // Xcode may flatten a folder reference; search the bundle as a last resort.
        if let root = Bundle.main.resourceURL,
           let e = fm.enumerator(at: root, includingPropertiesForKeys: nil) {
            for case let u as URL in e where u.lastPathComponent == name {
                return u
            }
        }
        return nil
    }

    private func plantedData(for target: CallSilenceTarget) throws -> Data {
        guard let url = bundledURL(for: target.fileName) else {
            throw SwapError.missingResource(target.fileName)
        }
        guard let data = try? Data(contentsOf: url), data.count == target.expectedSize else {
            throw SwapError.resourceMismatch(target.fileName)
        }
        guard CallSilenceHash.sha256(data) == target.expectedSHA256 else {
            throw SwapError.resourceMismatch(target.fileName)
        }
        return data
    }

    /// Overwrites one device file in place and verifies it by reading back.
    /// Prefers the in-place writer (same inode, keeps owner/mode, rolls back on
    /// error); falls back to replaceItemAt when O_RDWR is not permitted.
    private func write(_ data: Data, to path: String) throws {
        let given = URL(fileURLWithPath: path)
        // If CallServices ever exposes these as symlinks, write through to the real
        // file instead of replacing the link with a regular file.
        let url = given.resolvingSymlinksInPath()

        var res = writeFileAtomically(data, to: url)
        if !res.0 {
            res = writeFileTemp(data, to: url)
        }
        guard res.0 else { throw SwapError.writeFailed(url.path, res.1) }

        let back = try Data(contentsOf: url)
        guard back == data else {
            throw SwapError.verifyFailed(url.path, "size \(back.count) != \(data.count)")
        }
    }

    /// Silences both targets. Each target needs a verified original backup,
    /// except when it is already the silent payload (nothing to change).
    @discardableResult
    func silenceAll() -> (Bool, [String]) {
        opLock.lock()
        defer { opLock.unlock() }
        loadManifest()

        do {
            try fm.createDirectoryIfNeeded(at: CallSilenceFS.originalDir)
            try fm.createDirectoryIfNeeded(at: CallSilenceFS.snapshotsDir)
        } catch {
            return (false, ["无法创建备份目录: \(error.localizedDescription)"])
        }

        var messages: [String] = []

        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let snapDir = CallSilenceFS.snapshotsDir.appendingPathComponent("pre-silence-\(stamp)", isDirectory: true)

        var allOK = true
        for target in CallSilenceCatalog.targets {
            do {
                let payload = try plantedData(for: target)

                // Already silent: nothing to write, and no original is needed.
                if let cur = readDeviceFile(target), CallSilenceHash.sha256(cur) == target.expectedSHA256 {
                    log("(cs) \(target.fileName) is already silent")
                    messages.append("\(target.displayName)：已是静音，跳过")
                    continue
                }

                // Otherwise require a verified original before touching the file.
                withAccess(CallSilenceFS.accessRoot) { backUp(target) }
                saveManifest()
                guard let rec = backupRecord(target.fileName),
                      let stored = try? Data(contentsOf: CallSilenceFS.originalDir.appendingPathComponent(rec.backupFileName)),
                      stored.count == rec.originalSize,
                      CallSilenceHash.sha256(stored) == rec.originalSHA256 else {
                    throw SwapError.missingBackup(target.fileName)
                }

                var finalPath = target.devicePath
                try withAccess(CallSilenceFS.accessRoot) {
                    let path = devicePath(for: target)
                    finalPath = path
                    guard fm.fileExists(atPath: path) else {
                        throw SwapError.targetMissing(path)
                    }
                    // Keep a byte-exact snapshot immediately before the swap.
                    let current = try Data(contentsOf: URL(fileURLWithPath: path))
                    try fm.createDirectoryIfNeeded(at: snapDir)
                    try current.write(to: snapDir.appendingPathComponent(target.fileName), options: .atomic)

                    try write(payload, to: path)
                }
                if var rec = backupRecord(target.fileName) {
                    rec.lastApplied = Date()
                    setBackupRecord(rec)
                }
                log("(cs) silenced \(target.fileName) at \(finalPath)")
                messages.append("\(target.displayName)：已静音")
            } catch {
                log("(cs) failed \(target.fileName): \(error.localizedDescription)")
                messages.append("\(target.displayName)：失败 — \(error.localizedDescription)")
                allOK = false
            }
        }
        saveManifest()
        return (allOK, messages)
    }

    /// Restores both targets from the verified local originals.
    @discardableResult
    func restoreAll() -> (Bool, [String]) {
        opLock.lock()
        defer { opLock.unlock() }
        loadManifest()

        var messages: [String] = []
        var allOK = true

        for target in CallSilenceCatalog.targets {
            guard let rec = backupRecord(target.fileName) else {
                messages.append("\(target.displayName)：没有备份")
                allOK = false
                continue
            }
            let u = CallSilenceFS.originalDir.appendingPathComponent(rec.backupFileName)
            guard let data = try? Data(contentsOf: u),
                  data.count == rec.originalSize,
                  CallSilenceHash.sha256(data) == rec.originalSHA256 else {
                messages.append("\(target.displayName)：备份缺失或损坏")
                allOK = false
                continue
            }
            do {
                var finalPath = target.devicePath
                try withAccess(CallSilenceFS.accessRoot) {
                    let path = devicePath(for: target)
                    finalPath = path
                    try write(data, to: path)
                }
                if var r = backupRecord(target.fileName) {
                    r.lastRestored = Date()
                    setBackupRecord(r)
                }
                log("(cs) restored \(target.fileName) at \(finalPath)")
                messages.append("\(target.displayName)：已恢复原版")
            } catch {
                log("(cs) restore failed \(target.fileName): \(error.localizedDescription)")
                messages.append("\(target.displayName)：恢复失败 — \(error.localizedDescription)")
                allOK = false
            }
        }
        saveManifest()
        return (allOK, messages)
    }

    /// Installs a user-supplied original (from a full backup / extracted IPSW)
    /// as the restore source for one target.
    @discardableResult
    func importOriginal(fileName: String, from url: URL) -> (Bool, String) {
        opLock.lock()
        defer { opLock.unlock() }
        guard let target = CallSilenceCatalog.targets.first(where: { $0.fileName == fileName }) else {
            return (false, "未知文件: \(fileName)")
        }
        let stop = url.startAccessingSecurityScopedResource()
        defer { if stop { url.stopAccessingSecurityScopedResource() } }

        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            return (false, "无法读取 \(url.lastPathComponent)")
        }
        let hash = CallSilenceHash.sha256(data)
        if hash == target.expectedSHA256 {
            return (false, "这是静音文件，不是原版提示音。")
        }
        if data.count > 8 * 1024 * 1024 {
            return (false, "文件过大，疑似不是提示音。")
        }

        do {
            try fm.createDirectoryIfNeeded(at: CallSilenceFS.originalDir)
            loadManifest()
            let dest = CallSilenceFS.originalDir.appendingPathComponent(target.fileName)
            try data.write(to: dest, options: .atomic)
            var rec = backupRecord(target.fileName) ?? CallSilenceBackupRecord(fileName: target.fileName)
            rec.originalSize = data.count
            rec.originalSHA256 = hash
            rec.backupFileName = target.fileName
            rec.backedUpAt = rec.backedUpAt ?? Date()
            setBackupRecord(rec)
            saveManifest()
            log("(cs) imported original for \(target.fileName) (\(data.count) B, \(hash.prefix(12))...)")
            return (true, "\(target.displayName)：已导入原版备份 (\(data.count) B)")
        } catch {
            return (false, "写入备份失败: \(error.localizedDescription)")
        }
    }

    /// Pulls the current device copies into Documents and zips them.
    @discardableResult
    func exportCurrent() -> URL? {
        opLock.lock()
        defer { opLock.unlock() }

        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let dir = CallSilenceFS.snapshotsDir.appendingPathComponent("export-\(stamp)", isDirectory: true)
        do {
            try fm.createDirectoryIfNeeded(at: dir)
        } catch {
            log("(cs) export dir failed: \(error.localizedDescription)")
            return nil
        }

        var any = false
        withAccess(CallSilenceFS.accessRoot) {
            for target in CallSilenceCatalog.targets {
                let path = devicePath(for: target)
                guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { continue }
                try? data.write(to: dir.appendingPathComponent(target.fileName), options: .atomic)
                any = true
            }
        }
        guard any else { return nil }

        let zip = CallSilenceFS.snapshotsDir.appendingPathComponent("CallSilence-\(stamp).zip")
        do {
            try Compression.shared.compress(paths: [dir], outputPath: zip, format: .zip)
            try? fm.removeItem(at: dir)
            return zip
        } catch {
            log("(cs) zip failed: \(error.localizedDescription)")
            return dir
        }
    }
}

struct CallSilenceStatus {
    var accessible = true
    var devicePath = ""
    var exists = false
    var size = 0
    var sha256 = ""
    var state: CallSilenceFileState = .unknown
    var backedUp = false
    var backupValid = false
    var backupSize = 0
    var backupURL: String?
    var sizeText: String { exists ? "\(size) B" : "文件缺失" }
    var lastApplied: Date?
    var lastRestored: Date?
}

struct CallSilenceManifest: Codable {
    var backups: [String: CallSilenceBackupRecord] = [:]
}

struct CallSilenceBackupRecord: Codable {
    var fileName: String
    var originalSize: Int = 0
    var originalSHA256: String = ""
    var backupFileName: String = ""
    var backedUpAt: Date?
    var lastApplied: Date?
    var lastRestored: Date?
}
