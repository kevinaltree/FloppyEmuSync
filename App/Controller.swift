// Floppy Emu Sync · Copyright (c) 2026 Kevin Altree · SPDX-License-Identifier: MIT
import AppKit
import Combine
import UserNotifications

let volumeName = "FLOPPY_EMU"
let cardPath = "/Volumes/\(volumeName)"

enum Phase { case idle, approval, working, success, failure, cancelled }

/// All app state and the sync / import workflows. Published properties are
/// only changed on the main thread; the workflows run on a background queue.
final class Controller: ObservableObject {
    @Published var phase: Phase = .idle
    @Published var title = "Waiting for \(volumeName)"
    @Published var subtitle: String? = "Insert the SD card to sync it."
    @Published var showsProgress = false
    @Published var fraction: Double?
    @Published var currentFile: String?
    @Published var report: [String] = []
    /// Set when the fragmentation check fails, to offer Retry Sync in the menu.
    @Published var canRetry = false


    @Published var cardMounted = false
    @Published var cardDetail: String?
    @Published var libraryPath: String?
    @Published var libraryUsable = false
    @Published var touchID: TouchIDState = .checking
    @Published var launchAtLogin = false

    var busy: Bool { phase == .approval || phase == .working }
    var canStart: Bool { cardMounted && !busy }

    /// Set once the inserted card has been handled (or the user declined);
    /// cleared when it's removed, so only a fresh insert starts a sync.
    private var ignoreUntilUnmount = false
    private let queue = DispatchQueue(label: "floppyemu.sync")

    private let defaults = UserDefaults.standard
    private let libraryKey = "diskLibraryPath"
    private let logURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/FloppyEmuSync.log")
    private let bundledHelper = Bundle.main.path(forAuxiliaryExecutable: "floppyemu-verify") ?? ""
    private let script = Bundle.main.path(forResource: "make_floppy_emu_sd", ofType: "zsh") ?? ""

    // MARK: - Startup

    func start() {
        libraryPath = defaults.string(forKey: libraryKey)
        refreshLibrary()
        refreshTouchID()
        LoginItem.refreshPathIfNeeded()
        launchAtLogin = LoginItem.isEnabled

        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] n in
            self?.volumeChanged(n, mounted: true)
        }
        nc.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] n in
            self?.volumeChanged(n, mounted: false)
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }

        refreshCard()
        if cardMounted {
            // Already inserted at launch: don't erase it unprompted.
            ignoreUntilUnmount = true
            setIdleText()
        }
    }

    // MARK: - Card detection

    private func volumeChanged(_ note: Notification, mounted: Bool) {
        guard (note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL)?.path == cardPath else { return }
        refreshCard()
        if busy { return }
        if mounted {
            guard !ignoreUntilUnmount else { return }
            begin()
        } else {
            ignoreUntilUnmount = false
            if phase != .failure && phase != .success { setIdleText() }
        }
    }

    private func refreshCard() {
        cardMounted = Self.isCardMounted()
        cardDetail = nil
        guard cardMounted else { return }
        queue.async {
            guard let info = diskInfo(cardPath), let whole = info["ParentWholeDisk"] as? String else { return }
            let size = (diskInfo("/dev/\(whole)")?["TotalSize"] as? Int) ?? 0
            let text = "\(whole) · \(Self.gb(size))"
            DispatchQueue.main.async { self.cardDetail = text }
        }
    }

    static func isCardMounted() -> Bool {
        (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil) ?? []).contains { $0.path == cardPath }
    }

    // MARK: - Actions

    /// Card inserted or "Sync Card Now": import if there's no usable Disk
    /// Library yet, otherwise erase the card and copy the library onto it.
    func begin() {
        guard canStart else { return }
        refreshLibrary()
        if libraryUsable { startSync() } else { startImport() }
    }

    /// Retry Sync after a failed fragmentation check: erase and copy again
    /// from scratch, since a fresh erase is what gives contiguous files.
    func retry() {
        guard canRetry, canStart else { return }
        refreshLibrary()
        guard libraryUsable else {
            return alert("Can't retry", "Your Disk Library is empty or missing. Choose one, then use Sync Card Now.")
        }
        log("Retrying after a failed fragmentation check\n")
        startSync()
    }

    func chooseLibrary() {
        let panel = NSOpenPanel()
        panel.title = "Choose Disk Library"
        panel.message = "Choose the folder whose contents are copied to \(volumeName)."
        panel.prompt = "Use Folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        if let s = libraryPath { panel.directoryURL = URL(fileURLWithPath: s) }
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setLibrary(url.path)
    }

    /// Eject the card from the menu (not during a sync or import).
    func eject() {
        guard canStart else { return }
        queue.async {
            let whole = diskInfo(cardPath)?["ParentWholeDisk"] as? String
            let (rc, out) = runTool("/usr/sbin/diskutil", ["eject", whole.map { "/dev/\($0)" } ?? cardPath])
            self.log("Eject \(volumeName): \(out.trimmingCharacters(in: .whitespacesAndNewlines))\n")
            DispatchQueue.main.async {
                self.refreshCard()
                if rc == 0 {
                    if self.phase != .failure && self.phase != .success { self.setIdleText() }
                } else {
                    self.alert("Couldn't eject \(volumeName)", "Something is still using the card. Close any Finder windows or files on it and try again.\n\n\(out)")
                }
            }
        }
    }

    func revealLibrary() {
        guard let s = libraryPath else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: s)])
    }

    private let aboutWindow = AboutWindowController()

    func showAbout() {
        aboutWindow.show(volumeName: volumeName)
    }

    func showLog() {
        if !FileManager.default.fileExists(atPath: logURL.path) { try? Data().write(to: logURL) }
        NSWorkspace.shared.open(logURL)
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try LoginItem.enable() } else { try LoginItem.disable() }
            log("Launch at Login \(on ? "on" : "off")\n")
        } catch {
            log("Launch at Login: \(error)\n")
            alert("Couldn't change Launch at Login", error.localizedDescription)
        }
        launchAtLogin = LoginItem.isEnabled
    }

    func enableTouchID() {
        let helper = bundledHelper
        queue.async {
            do {
                try TouchID.install(bundledHelper: helper)
                self.log("Touch ID setup installed.\n")
            } catch AdminError.cancelled {
                return
            } catch {
                self.log("Touch ID setup failed: \(error)\n")
                DispatchQueue.main.async { self.alert("Touch ID setup failed", "\(error)") }
            }
            self.refreshTouchID()
        }
    }

    func disableTouchID() {
        queue.async {
            do { try TouchID.uninstall() } catch AdminError.cancelled { return } catch {
                DispatchQueue.main.async { self.alert("Couldn't remove Touch ID setup", "\(error)") }
            }
            self.refreshTouchID()
        }
    }

    private func refreshTouchID() {
        let helper = bundledHelper
        queue.async {
            let s = TouchID.state(bundledHelper: helper)
            DispatchQueue.main.async { self.touchID = s }
        }
    }

    // MARK: - Sync (erase card, copy Disk Library, verify, eject)

    private func startSync() {
        guard let library = libraryPath else { return }
        let useTouchID = touchID == .ready
        set(.approval, useTouchID ? "Waiting for Touch ID…" : "Waiting for your password…",
            "Approve to erase \(volumeName) and copy your Disk Library to it.")
        report = []
        canRetry = false
        queue.async { self.runSync(library: library, useTouchID: useTouchID) }
    }

    private func runSync(library: String, useTouchID: Bool) {
        startLog("Sync")
        guard let info = diskInfo(cardPath), let whole = info["ParentWholeDisk"] as? String else {
            return finish(.failure, "Couldn't identify \(volumeName)", "The card may have been removed.")
        }
        let size = (diskInfo("/dev/\(whole)")?["TotalSize"] as? Int) ?? 0
        log("Card: /dev/\(whole) (\(Self.gb(size)))\nDisk Library: \(library)\n")

        // Approval. Touch ID (after setup) or the admin password prompt; either
        // way the same approval covers the root fragmentation check at the end.
        let reason = "erase the SD card \(volumeName) (\(whole), \(Self.gb(size))) and copy your Disk Library to it"
        let verifier: CardVerifier
        if useTouchID {
            guard TouchID.confirm(reason: reason) else {
                return finish(.cancelled, "Sync cancelled", "\(volumeName) was not changed.")
            }
            verifier = SudoVerifier()
        } else {
            do {
                verifier = try PromptVerifier(prompt: "Floppy Emu Sync wants to \(reason).", helper: bundledHelper)
            } catch AdminError.cancelled {
                return finish(.cancelled, "Sync cancelled", "\(volumeName) was not changed.")
            } catch {
                return finish(.failure, "Authorization failed", "\(error)")
            }
        }
        defer { verifier.stop() }

        // Format + copy: the shell script, run as you (not root).
        set(.working, "Formatting \(volumeName)…", nil, progress: true)
        let rc = runScript(["--yes", "--no-verify", "--no-eject", "--keep-appledouble", "--library", library])
        guard rc == 0 else {
            return finish(.failure, "Sync failed", "The copy script stopped with code \(rc). See the log for details.")
        }

        // Fragmentation check as root. If a background write by macOS split a
        // file mid-copy, recopy just that file into the free space at the end
        // (the script's --repair) and check again. The "._" files are deleted
        // only after that, since deleting them leaves holes a repair could
        // fall into; then one last check proves the finished card.
        let part = "\(whole)s1"
        set(.working, "Checking for fragmentation…", "Reading the card's file table directly.", progress: true)
        var repaired: [String] = []
        var (ok, lines) = check(part, verifier)
        var round = 0
        while !ok, round < 2 {
            let split = lines.compactMap(Self.fragmentedPath)
            guard !split.isEmpty else { break }    // an error, not a split file
            round += 1
            log("Repair round \(round): \(split.joined(separator: ", "))\n")
            set(.working, "Repairing split files…",
                split.count == 1 ? "Recopying 1 file that macOS split during the copy." : "Recopying \(split.count) files that macOS split during the copy.",
                progress: true)
            runTool("/usr/sbin/diskutil", ["mount", "/dev/\(part)"])
            guard runScript(split.flatMap { ["--repair", $0] }) == 0 else { break }
            repaired += split.filter { !repaired.contains($0) }
            (ok, lines) = check(part, verifier)
        }
        if ok {
            set(.working, "Finishing up…", "Removing the hidden \"._\" files macOS added.", progress: true)
            runTool("/usr/sbin/diskutil", ["mount", "/dev/\(part)"])
            if runScript(["--cleanup"]) == 0 { (ok, lines) = check(part, verifier) } else { ok = false }
        }
        DispatchQueue.main.async { self.report = lines.filter { !$0.hasPrefix("checked ") } }
        let summary = lines.first { $0.hasPrefix("checked ") } ?? ""
        if ok {
            let fixed = repaired.isEmpty ? "" : "; recopied \(repaired.count) split file\(repaired.count == 1 ? "" : "s")"
            set(.working, "Ejecting \(volumeName)…", nil, progress: true)
            runTool("/usr/sbin/diskutil", ["eject", "/dev/\(whole)"])
            finish(.success, "\(volumeName) is ready", (summary.isEmpty ? "All files are contiguous" : "All files are contiguous: \(summary)") + "\(fixed). The card has been ejected.")
        } else {
            runTool("/usr/sbin/diskutil", ["mount", "/dev/\(part)"])
            DispatchQueue.main.async { self.canRetry = true }
            finish(.failure, "Fragmentation check failed", summary.isEmpty ? "See the details below." : summary)
        }
    }

    /// Unmount the card and run the root fragmentation check on it.
    private func check(_ part: String, _ verifier: CardVerifier) -> (Bool, [String]) {
        runTool("/usr/sbin/diskutil", ["unmount", "/dev/\(part)"])
        let (ok, lines) = verifier.verify(partition: part)
        lines.forEach { log("    \($0)\n") }
        return (ok, lines)
    }

    /// "Fragmented: /Utilities/A.dsk: 2 fragments, 90/90 clusters" → "/Utilities/A.dsk"
    private static func fragmentedPath(_ line: String) -> String? {
        guard line.hasPrefix("Fragmented: "), let r = line.range(of: ": ", options: .backwards) else { return nil }
        let path = String(line[line.index(line.startIndex, offsetBy: 12)..<r.lowerBound])
        return path.hasPrefix("/") ? path : nil
    }

    private let progressRegex = try! Regex(#"^\s*\[(\d+)/(\d+)\] (.*)$"#,
                                           as: (Substring, Substring, Substring, Substring).self)

    private func runScript(_ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = [script] + args
        p.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory(), "LANG": "en_US.UTF-8"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice
        var pending = Data()
        out.fileHandleForReading.readabilityHandler = { h in
            pending.append(h.availableData)
            while let nl = pending.firstIndex(of: 0x0A) {
                let line = String(decoding: pending[..<nl], as: UTF8.self)
                pending.removeSubrange(...nl)
                self.scriptLine(line)
            }
        }
        do { try p.run() } catch {
            log("Couldn't start the script: \(error)\n")
            return -1
        }
        p.waitUntilExit()
        out.fileHandleForReading.readabilityHandler = nil
        return p.terminationStatus
    }

    private func scriptLine(_ line: String) {
        log(line + "\n")
        DispatchQueue.main.async {
            if let m = try? self.progressRegex.wholeMatch(in: line)?.output, let n = Double(m.1), let total = Double(m.2) {
                self.title = "Copying files…"
                self.subtitle = "\(m.1) of \(m.2)"
                self.fraction = total > 0 ? n / total : nil
                self.currentFile = String(m.3)
            } else if line.hasPrefix("==> ") {
                let msg = String(line.dropFirst(4))
                self.subtitle = msg
                if msg.hasPrefix("Creating folders") {
                    self.title = "Copying files…"
                }
                if msg.hasPrefix("Copy complete") {
                    self.fraction = nil
                    self.currentFile = nil
                }
            } else if line.hasPrefix("ERROR:") {
                self.report = [String(line.dropFirst(7))]
            }
        }
    }

    // MARK: - Import (card → new Disk Library)

    private func startImport() {
        set(.approval, "No Disk Library yet",
            libraryPath == nil ? "Choose where to create one; the card's contents will be copied into it."
                               : "Your Disk Library is empty or missing. Choose where to create one.")
        report = []

        let panel = NSSavePanel()
        panel.title = "Create Disk Library"
        panel.message = "Choose where to create your Disk Library. The contents of \(volumeName) will be copied into it, and it will be used for future syncs."
        panel.prompt = "Create & Import"
        panel.nameFieldLabel = "Folder name:"
        panel.canCreateDirectories = true
        if let s = libraryPath {
            let u = URL(fileURLWithPath: s)
            panel.directoryURL = u.deletingLastPathComponent()
            panel.nameFieldStringValue = u.lastPathComponent
        } else {
            panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
            panel.nameFieldStringValue = "Floppy Emu Disk Library"
        }
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let dest = panel.url else {
            ignoreUntilUnmount = true
            return finish(.cancelled, "Import cancelled", "No Disk Library was set. Insert the card again, or use Choose Disk Library… in the menu.")
        }
        set(.working, "Importing from \(volumeName)…", "Counting files…", progress: true)
        queue.async { self.runImport(to: dest) }
    }

    private func runImport(to dest: URL) {
        startLog("Import")
        let fm = FileManager.default
        if fm.fileExists(atPath: dest.path) {
            guard !Self.hasFiles(dest.path) else {
                return finish(.failure, "Folder isn't empty",
                              "“\(dest.lastPathComponent)” already contains files. Choose a new or empty folder.")
            }
        }
        do { try fm.createDirectory(at: dest, withIntermediateDirectories: true) } catch {
            return finish(.failure, "Couldn't create the folder", error.localizedDescription)
        }

        // Everything visible on the card (dot files and Windows' system folder skipped).
        let src = URL(fileURLWithPath: cardPath)
        var dirs: [String] = [], files: [(String, Int)] = []
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .fileSizeKey]
        let e = fm.enumerator(at: src, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        while let u = e?.nextObject() as? URL {
            let rel = String(u.standardizedFileURL.path.dropFirst(src.path.count + 1))
            if rel == "System Volume Information" { e?.skipDescendants(); continue }
            let v = try? u.resourceValues(forKeys: Set(keys))
            if v?.isDirectory == true { dirs.append(rel) }
            else if v?.isRegularFile == true { files.append((rel, v?.fileSize ?? 0)) }
        }
        let need = files.reduce(0) { $0 + $1.1 }
        if let free = try? dest.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, Int64(need) > free {
            return finish(.failure, "Not enough space", "The card holds \(Self.gb(need)); only \(Self.gb(Int(free))) is free.")
        }
        log("Importing \(files.count) files (\(Self.gb(need))) into \(dest.path)\n")

        do {
            for d in dirs { try fm.createDirectory(at: dest.appendingPathComponent(d), withIntermediateDirectories: true) }
            for (i, f) in files.enumerated() {
                DispatchQueue.main.async {
                    self.subtitle = "\(i + 1) of \(files.count)"
                    self.fraction = Double(i + 1) / Double(max(files.count, 1))
                    self.currentFile = f.0
                }
                log("  [\(i + 1)/\(files.count)] \(f.0)\n")
                try fm.copyItem(at: src.appendingPathComponent(f.0), to: dest.appendingPathComponent(f.0))
            }
        } catch {
            return finish(.failure, "Import failed", error.localizedDescription)
        }

        DispatchQueue.main.async { self.setLibrary(dest.path) }

        // Eject the card (unchanged). Reinserting it starts a normal sync,
        // which rewrites it unfragmented from the new Disk Library.
        set(.working, "Ejecting \(volumeName)…", nil, progress: true)
        let whole = diskInfo(cardPath)?["ParentWholeDisk"] as? String
        let ejected = whole.map { runTool("/usr/sbin/diskutil", ["eject", "/dev/\($0)"]).0 == 0 } ?? false
        log(ejected ? "Ejected /dev/\(whole!)\n" : "Couldn't eject the card\n")
        finish(.success, "Imported \(files.count) files",
               "“\(dest.lastPathComponent)” is now your Disk Library. The card wasn't changed" +
               (ejected ? " and has been ejected. Reinsert it to sync it unfragmented."
                        : ", but it couldn't be ejected (something may be using it). Eject it in Finder, or use Sync Card Now to rewrite it unfragmented."))
    }

    // MARK: - State helpers

    private func setLibrary(_ path: String) {
        defaults.set(path, forKey: libraryKey)
        libraryPath = path
        refreshLibrary()
    }

    private func refreshLibrary() {
        libraryUsable = libraryPath.map(Self.hasFiles) ?? false
    }

    private func setIdleText() {
        phase = .idle
        canRetry = false
        showsProgress = false
        fraction = nil
        currentFile = nil
        report = []
        if cardMounted {
            title = "\(volumeName) inserted"
            subtitle = libraryUsable ? "Use Sync Card Now to erase it and copy your Disk Library."
                                     : "Use Import Card to create a Disk Library from it."
        } else {
            title = "Waiting for \(volumeName)"
            subtitle = "Insert the SD card to sync it."
        }
    }

    private func set(_ p: Phase, _ t: String, _ s: String?, progress: Bool = false) {
        let apply = {
            self.phase = p
            self.title = t
            self.subtitle = s
            self.showsProgress = progress
            self.fraction = nil
            self.currentFile = nil
        }
        Thread.isMainThread ? apply() : DispatchQueue.main.async(execute: apply)
    }

    private func finish(_ p: Phase, _ t: String, _ s: String) {
        log("\(t): \(s)\n")
        DispatchQueue.main.async {
            self.refreshCard()
            self.ignoreUntilUnmount = self.cardMounted
            self.phase = p
            self.title = t
            self.subtitle = s
            self.showsProgress = false
            self.fraction = nil
            self.currentFile = nil
            if p != .cancelled { self.notify(t, s) }
        }
    }

    private func notify(_ title: String, _ body: String) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    private func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = title
        a.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }

    private func startLog(_ what: String) {
        log("\n===== \(what) \(Date().formatted(date: .abbreviated, time: .standard)) =====\n")
    }

    private func log(_ s: String) {
        let url = logURL
        DispatchQueue.main.async {
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(Data(s.utf8)); try? h.close()
            } else {
                try? Data(s.utf8).write(to: url)
            }
        }
    }

    static func hasFiles(_ path: String) -> Bool {
        let e = FileManager.default.enumerator(at: URL(fileURLWithPath: path),
                                               includingPropertiesForKeys: [.isRegularFileKey],
                                               options: [.skipsHiddenFiles])
        while let u = e?.nextObject() as? URL {
            if (try? u.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true { return true }
        }
        return false
    }

    static func gb(_ bytes: Int) -> String {
        bytes >= 1_000_000_000 ? String(format: "%.0f GB", Double(bytes) / 1e9)
                               : String(format: "%.0f MB", Double(bytes) / 1e6)
    }
}

func diskInfo(_ target: String) -> [String: Any]? {
    let (rc, out) = runTool("/usr/sbin/diskutil", ["info", "-plist", target])
    guard rc == 0 else { return nil }
    return (try? PropertyListSerialization.propertyList(from: Data(out.utf8), format: nil)) as? [String: Any]
}
