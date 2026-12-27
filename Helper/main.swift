// Floppy Emu Sync · Copyright (c) 2026 Kevin Altree · SPDX-License-Identifier: MIT
import Foundation

// floppyemu-verify: read-only FAT32 fragmentation checker. Runs as root, either
//   floppyemu-verify /dev/rdiskNsM   (via sudo, after Touch ID setup), or
//   floppyemu-verify                 (device paths on stdin, via the admin prompt)
//
// It refuses anything that isn't a removable disk partition holding a FAT32
// volume labelled FLOPPY_EMU, so it can't be used to read other disks.
// Output lines: INFO …, BAD …, ERROR …, then OK or FAIL, then END.

let expectedLabel = "FLOPPY_EMU"
setvbuf(stdout, nil, _IOLBF, 0)

func isRemovable(_ dev: String) -> Bool {
    guard let r = dev.range(of: #"disk[0-9]+"#, options: .regularExpression) else { return false }
    let whole = String(dev[r])
    if whole == "disk0" || whole == "disk1" { return false }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
    p.arguments = ["info", "-plist", "/dev/\(whole)"]
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return false }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    return info?["RemovableMediaOrExternalDevice"] as? Bool == true
}

/// Returns true if the card is clean.
@discardableResult
func check(_ dev: String) -> Bool {
    defer { print("END") }
    guard dev.range(of: #"^/dev/rdisk[0-9]+s[0-9]+$"#, options: .regularExpression) != nil else {
        print("ERROR invalid device"); return false
    }
    guard isRemovable(dev) else { print("ERROR \(dev) is not a removable disk"); return false }
    do {
        var v = try FATVerifier(device: dev)
        defer { v.close() }
        let r = try v.run()
        guard r.label == expectedLabel else {
            print("ERROR volume is labelled \"\(r.label)\", not \(expectedLabel)"); return false
        }
        print("INFO checked \(r.files) files in \(r.folders) folders (cluster size \(r.clusterSize / 1024) KB)")
        for b in r.bad { print("BAD \(b)") }
        print(r.bad.isEmpty ? "OK" : "FAIL")
        return r.bad.isEmpty
    } catch {
        print("ERROR \(error)")
        return false
    }
}

if CommandLine.arguments.count > 1 {
    exit(check(CommandLine.arguments[1]) ? 0 : 2)
}
while let line = readLine() {
    check(line.trimmingCharacters(in: .whitespacesAndNewlines))
}
exit(0)
