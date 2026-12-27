// Floppy Emu Sync · Copyright (c) 2026 Kevin Altree · SPDX-License-Identifier: MIT
import Foundation

/// Reads a FAT32 partition directly from its raw device and checks that every
/// file occupies one contiguous run of clusters. Must run as root.
/// Hidden (dot) files are skipped: Floppy Emu ignores them.
/// Swift port of the checker in make_floppy_emu_sd.zsh.
struct FATVerifier {
    struct Result {
        var files = 0
        var folders = 0
        var clusterSize = 0
        var bad: [String] = []
        var label = ""
    }

    enum VerifyError: Error, CustomStringConvertible {
        case open(String), read, notFAT32, loop
        var description: String {
            switch self {
            case .open(let m): return "cannot open device: \(m)"
            case .read: return "short read from device"
            case .notFAT32: return "not a FAT32 volume"
            case .loop: return "corrupt FAT (cluster loop)"
            }
        }
    }

    private let fd: Int32
    private let sector = 512
    private var fat: [UInt32] = []
    private var clusterSize = 0
    private var dataOffset = 0
    private var rootLabel: String?
    private let eoc: UInt32 = 0x0FFF_FFF8

    init(device: String) throws {
        fd = open(device, O_RDONLY)
        if fd < 0 { throw VerifyError.open(String(cString: strerror(errno))) }
    }

    func close() { _ = Darwin.close(fd) }

    /// Raw devices only accept sector-aligned reads.
    private func read(_ offset: Int, _ length: Int) throws -> [UInt8] {
        let start = offset - offset % sector
        var end = offset + length
        end += (sector - end % sector) % sector
        var buf = [UInt8](repeating: 0, count: end - start)
        var got = 0
        let total = buf.count
        while got < total {
            let n = buf.withUnsafeMutableBytes { p in
                pread(fd, p.baseAddress! + got, min(1 << 20, total - got), off_t(start + got))
            }
            if n <= 0 { throw VerifyError.read }
            got += n
        }
        return Array(buf[(offset - start)..<(offset - start + length)])
    }

    private func u16(_ b: [UInt8], _ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 }
    private func u32(_ b: [UInt8], _ o: Int) -> Int { u16(b, o) | u16(b, o + 2) << 16 }

    private func chain(_ first: UInt32) throws -> [UInt32] {
        var out: [UInt32] = []
        var c = first
        while c >= 2 && c < eoc && Int(c) < fat.count {
            out.append(c)
            c = fat[Int(c)] & 0x0FFF_FFFF
            if out.count > fat.count { throw VerifyError.loop }
        }
        return out
    }

    private struct Entry { let name: String; let isDir: Bool; let first: UInt32; let size: Int }

    private var rootCluster: UInt32 = 0

    private mutating func readDir(_ dirCluster: UInt32) throws -> [Entry] {
        var data: [UInt8] = []
        for c in try chain(dirCluster) {
            data += try read(dataOffset + (Int(c) - 2) * clusterSize, clusterSize)
        }
        var entries: [Entry] = []
        var lfn: [String] = []
        var i = 0
        while i + 32 <= data.count {
            let e = Array(data[i..<(i + 32)])
            i += 32
            if e[0] == 0x00 { break }
            if e[0] == 0xE5 { lfn = []; continue }
            let attr = e[11]
            if attr == 0x0F {
                let raw = Array(e[1..<11] + e[14..<26] + e[28..<32])
                var units: [UInt16] = []
                for k in stride(from: 0, to: raw.count, by: 2) {
                    let u = UInt16(raw[k]) | UInt16(raw[k + 1]) << 8
                    if u == 0 || u == 0xFFFF { break }
                    units.append(u)
                }
                lfn.insert(String(decoding: units, as: UTF16.self), at: 0)
                continue
            }
            if attr & 0x08 != 0 {   // volume label entry
                if dirCluster == rootCluster { rootLabel = String(decoding: e[0..<11], as: UTF8.self).trimmingCharacters(in: .whitespaces) }
                lfn = []; continue
            }
            var name: String
            if !lfn.isEmpty {
                name = lfn.joined()
            } else {
                var base = String(decoding: e[0..<8], as: UTF8.self).trimmingCharacters(in: .whitespaces)
                var ext = String(decoding: e[8..<11], as: UTF8.self).trimmingCharacters(in: .whitespaces)
                if e[12] & 0x08 != 0 { base = base.lowercased() }
                if e[12] & 0x10 != 0 { ext = ext.lowercased() }
                name = ext.isEmpty ? base : "\(base).\(ext)"
            }
            lfn = []
            if name == "." || name == ".." { continue }
            let first = UInt32(u16(e, 20) << 16 | u16(e, 26))
            entries.append(Entry(name: name, isDir: attr & 0x10 != 0, first: first, size: u32(e, 28)))
        }
        return entries
    }

    mutating func run() throws -> Result {
        let bs = try read(0, 512)
        let bps = u16(bs, 11), spc = Int(bs[13]), rsvd = u16(bs, 14), nfats = Int(bs[16])
        let fatsz = u32(bs, 36), root = UInt32(u32(bs, 44))
        guard Array(bs[82..<90]) == Array("FAT32   ".utf8), fatsz > 0, bps > 0, spc > 0 else {
            throw VerifyError.notFAT32
        }
        clusterSize = bps * spc
        dataOffset = (rsvd + nfats * fatsz) * bps
        let fatBytes = try read(rsvd * bps, fatsz * bps)
        fat = stride(from: 0, to: fatBytes.count - 3, by: 4).map {
            UInt32(fatBytes[$0]) | UInt32(fatBytes[$0 + 1]) << 8 | UInt32(fatBytes[$0 + 2]) << 16 | UInt32(fatBytes[$0 + 3]) << 24
        }
        rootCluster = root
        var result = Result(clusterSize: clusterSize)
        _ = try readDir(root)   // picks up the root volume label entry
        result.label = rootLabel ?? String(decoding: bs[71..<82], as: UTF8.self).trimmingCharacters(in: .whitespaces)
        try walk(root, "", &result)
        return result
    }

    private mutating func walk(_ dir: UInt32, _ path: String, _ r: inout Result) throws {
        for e in try readDir(dir) {
            let p = path + "/" + e.name
            if e.name.hasPrefix(".") { continue }   // hidden macOS housekeeping; Floppy Emu ignores it
            if e.isDir {
                r.folders += 1
                try walk(e.first, p, &r)
                continue
            }
            if e.size == 0 { continue }
            r.files += 1
            let ch = try chain(e.first)
            let need = (e.size + clusterSize - 1) / clusterSize
            var runs = 1
            for k in 1..<max(ch.count, 1) where ch[k] != ch[k - 1] + 1 { runs += 1 }
            if runs > 1 || ch.count != need {
                r.bad.append("\(p): \(runs) fragments, \(ch.count)/\(need) clusters")
            }
        }
    }
}
