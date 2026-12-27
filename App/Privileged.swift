// Floppy Emu Sync · Copyright (c) 2026 Kevin Altree · SPDX-License-Identifier: MIT
import Foundation
import LocalAuthentication
import Security

let installedHelperPath = "/Library/PrivilegedHelperTools/local.floppyemu.verify"
let sudoersRulePath = "/private/etc/sudoers.d/local-floppyemu-sync"

/// Parses the checker's output protocol (INFO/BAD/ERROR, OK/FAIL, END).
func parseVerifyOutput(_ lines: [String]) -> (ok: Bool, report: [String]) {
    var ok = false
    var report: [String] = []
    for line in lines {
        if line == "OK" { ok = true }
        else if line.hasPrefix("INFO ") { report.append(String(line.dropFirst(5))) }
        else if line.hasPrefix("BAD ") { report.append("Fragmented: " + line.dropFirst(4)) }
        else if line.hasPrefix("ERROR ") { report.append("Error: " + line.dropFirst(6)) }
    }
    return (ok, report)
}

// MARK: - Admin authorization (password prompt)

enum AdminError: Error, CustomStringConvertible {
    case cancelled, failed(OSStatus), unavailable, script(String)
    var description: String {
        switch self {
        case .cancelled: return "Cancelled"
        case .failed(let s): return "Authorization failed (\(s))"
        case .unavailable: return "Privileged launch API unavailable"
        case .script(let out): return out.isEmpty ? "Setup failed" : out
        }
    }
}

/// One macOS admin authorization; can launch tools as root with it.
final class AdminSession {
    private var ref: AuthorizationRef?

    func authorize(prompt: String) throws {
        var r: AuthorizationRef?
        var status = AuthorizationCreate(nil, nil, [], &r)
        guard status == errAuthorizationSuccess, let r else { throw AdminError.failed(status) }
        status = kAuthorizationRightExecute.withCString { rightName in
            kAuthorizationEnvironmentPrompt.withCString { envName in
                prompt.withCString { promptPtr in
                    var item = AuthorizationItem(name: rightName, valueLength: 0, value: nil, flags: 0)
                    var envItem = AuthorizationItem(name: envName, valueLength: strlen(promptPtr),
                                                    value: UnsafeMutableRawPointer(mutating: promptPtr), flags: 0)
                    return withUnsafeMutablePointer(to: &item) { itemPtr in
                        withUnsafeMutablePointer(to: &envItem) { envPtr in
                            var rights = AuthorizationRights(count: 1, items: itemPtr)
                            var env = AuthorizationEnvironment(count: 1, items: envPtr)
                            return AuthorizationCopyRights(r, &rights, &env,
                                                           [.interactionAllowed, .extendRights, .preAuthorize], nil)
                        }
                    }
                }
            }
        }
        if status == errAuthorizationCanceled { AuthorizationFree(r, []); throw AdminError.cancelled }
        guard status == errAuthorizationSuccess else { AuthorizationFree(r, []); throw AdminError.failed(status) }
        ref = r
    }

    /// Starts `tool` as root. Returns a two-way pipe to its stdin/stdout.
    /// (AuthorizationExecuteWithPrivileges is deprecated and hidden from Swift,
    /// but still the only way to use one authorization without a signed daemon.)
    func launch(_ tool: String, _ args: [String]) throws -> UnsafeMutablePointer<FILE> {
        typealias AEWP = @convention(c) (AuthorizationRef, UnsafePointer<CChar>, AuthorizationFlags,
                                         UnsafePointer<UnsafeMutablePointer<CChar>?>,
                                         UnsafeMutablePointer<UnsafeMutablePointer<FILE>?>?) -> OSStatus
        guard let ref,
              let h = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_NOW),
              let sym = dlsym(h, "AuthorizationExecuteWithPrivileges") else { throw AdminError.unavailable }
        let aewp = unsafeBitCast(sym, to: AEWP.self)
        let cargs: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) } + [nil]
        defer { cargs.forEach { free($0) } }
        var fp: UnsafeMutablePointer<FILE>?
        let status = cargs.withUnsafeBufferPointer { aewp(ref, tool, [], $0.baseAddress!, &fp) }
        guard status == errAuthorizationSuccess, let fp else { throw AdminError.failed(status) }
        return fp
    }

    func end() {
        if let ref { AuthorizationFree(ref, [.destroyRights]) }
        ref = nil
    }

    deinit { end() }
}

func readLine(_ fp: UnsafeMutablePointer<FILE>) -> String? {
    var buf = [CChar](repeating: 0, count: 4096)
    guard fgets(&buf, Int32(buf.count), fp) != nil else { return nil }
    return String(cString: buf).trimmingCharacters(in: .newlines)
}

// MARK: - Verifying

protocol CardVerifier {
    func verify(partition: String) -> (ok: Bool, report: [String])
    func stop()
}

/// Fallback without Touch ID setup: the checker is started as root from the
/// admin prompt and kept running until the sync finishes.
final class PromptVerifier: CardVerifier {
    private let session = AdminSession()
    private var pipe: UnsafeMutablePointer<FILE>?

    init(prompt: String, helper: String) throws {
        try session.authorize(prompt: prompt)
        pipe = try session.launch(helper, [])
    }

    func verify(partition: String) -> (ok: Bool, report: [String]) {
        guard let pipe else { return (false, ["Error: checker not running"]) }
        fputs("/dev/r\(partition)\n", pipe)
        fflush(pipe)
        var lines: [String] = []
        while let line = readLine(pipe) {
            if line == "END" { return parseVerifyOutput(lines) }
            lines.append(line)
        }
        return (false, parseVerifyOutput(lines).report + ["Error: checker exited unexpectedly"])
    }

    func stop() {
        if let pipe { fclose(pipe) }   // checker sees EOF and exits
        pipe = nil
        session.end()
    }
}

/// With Touch ID setup: Touch ID has already confirmed the sync; the
/// installed checker runs as root through a password-less sudo rule.
final class SudoVerifier: CardVerifier {
    func verify(partition: String) -> (ok: Bool, report: [String]) {
        let (_, out) = runTool("/usr/bin/sudo", ["-n", installedHelperPath, "/dev/r\(partition)"])
        return parseVerifyOutput(out.components(separatedBy: "\n"))
    }
    func stop() {}
}

// MARK: - Touch ID

enum TouchIDState { case checking, notInstalled, needsUpdate, ready }

enum TouchID {
    /// System Touch ID sheet ("Floppy Emu Sync is trying to <reason>.").
    /// Falls back to the login password if Touch ID isn't available. Blocks.
    static func confirm(reason: String) -> Bool {
        let ctx = LAContext()
        var ok = false
        let done = DispatchSemaphore(value: 0)
        ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, _ in
            ok = success
            done.signal()
        }
        done.wait()
        return ok
    }

    static var hasBiometrics: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }

    static func state(bundledHelper: String) -> TouchIDState {
        let fm = FileManager.default
        guard fm.fileExists(atPath: installedHelperPath) else { return .notInstalled }
        guard runTool("/usr/bin/sudo", ["-n", "-l", installedHelperPath]).0 == 0 else { return .notInstalled }
        return fm.contentsEqual(atPath: installedHelperPath, andPath: bundledHelper) ? .ready : .needsUpdate
    }

    /// One-time setup (admin password): installs the checker as a root-owned
    /// tool and a sudoers rule letting this user run only that tool.
    static func install(bundledHelper: String) throws {
        let user = NSUserName()
        guard user.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil else {
            throw AdminError.script("Unsupported user name")
        }
        let script = """
        exec 2>&1
        set -e
        src="$1"; user="$2"; dst="\(installedHelperPath)"; rule="\(sudoersRulePath)"
        grep -Eq '^[#@]includedir[[:space:]]+/private/etc/sudoers\\.d' /private/etc/sudoers \
          || { echo "This Mac's sudoers file doesn't include /etc/sudoers.d"; exit 1; }
        mkdir -p /Library/PrivilegedHelperTools /private/etc/sudoers.d
        install -o root -g wheel -m 755 "$src" "$dst.new"
        mv -f "$dst.new" "$dst"
        tmp=$(mktemp /private/etc/sudoers.d/.fes.XXXXXX)
        printf '%s ALL=(root) NOPASSWD: %s\\n' "$user" "$dst" > "$tmp"
        chown root:wheel "$tmp"; chmod 440 "$tmp"
        if visudo -c -q -f "$tmp"; then mv -f "$tmp" "$rule"; else rm -f "$tmp"; echo "visudo rejected the rule"; exit 1; fi
        echo FES_OK
        """
        try runAsRoot(script: script, args: [bundledHelper, user],
                      prompt: "Set up Touch ID for Floppy Emu Sync. This installs a small read-only SD card checker that can run without a password.")
    }

    static func uninstall() throws {
        try runAsRoot(script: "exec 2>&1\nrm -f \"\(sudoersRulePath)\" \"\(installedHelperPath)\"\necho FES_OK",
                      args: [], prompt: "Remove Touch ID setup for Floppy Emu Sync.")
    }

    private static func runAsRoot(script: String, args: [String], prompt: String) throws {
        let s = AdminSession()
        defer { s.end() }
        try s.authorize(prompt: prompt)
        let fp = try s.launch("/bin/sh", ["-c", script, "sh"] + args)
        var out: [String] = []
        while let line = readLine(fp) { out.append(line) }
        fclose(fp)
        guard out.contains("FES_OK") else { throw AdminError.script(out.joined(separator: "\n")) }
    }
}

// MARK: - Process helper

@discardableResult
func runTool(_ tool: String, _ args: [String]) -> (Int32, String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: tool)
    p.arguments = args
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    p.standardInput = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return (-1, "") }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
}
