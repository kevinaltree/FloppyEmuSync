// Floppy Emu Sync · Copyright (c) 2026 Kevin Altree · SPDX-License-Identifier: MIT
// Draws the Floppy Emu Sync app icon (1024×1024 PNG).
// usage: swift make_icon.swift out.png
//
// Platinum, beige-toned "classic Mac" tile; a 3.5" floppy whose label carries
// a 1-bit pixel-art compact Mac; an SD card tucked in front of it.

import AppKit

let S: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(S), pixelsHigh: Int(S),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

func linear(_ path: CGPath, _ top: CGColor, _ bottom: CGColor) {
    ctx.saveGState()
    ctx.addPath(path); ctx.clip()
    let b = path.boundingBox
    let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [top, bottom] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(g, start: CGPoint(x: b.midX, y: b.maxY), end: CGPoint(x: b.midX, y: b.minY), options: [])
    ctx.restoreGState()
}

func fill(_ path: CGPath, _ c: CGColor) { ctx.addPath(path); ctx.setFillColor(c); ctx.fillPath() }

func stroke(_ path: CGPath, _ c: CGColor, _ w: CGFloat) {
    ctx.addPath(path); ctx.setStrokeColor(c); ctx.setLineWidth(w); ctx.strokePath()
}

func rounded(_ r: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

/// Rounded rect with one corner chamfered (top-right), as on floppies and SD cards.
func chamfered(_ r: CGRect, cut: CGFloat, radius: CGFloat) -> CGPath {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: r.minX + radius, y: r.minY))
    p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.maxY), radius: radius)
    p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - cut))
    p.addLine(to: CGPoint(x: r.maxX - cut, y: r.maxY))
    p.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.minY), radius: radius)
    p.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.minY), radius: radius)
    p.closeSubpath()
    return p
}

func shadow(_ blur: CGFloat, _ dy: CGFloat, _ a: CGFloat, _ body: () -> Void) {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -dy), blur: blur, color: rgb(0x000000, a))
    body()
    ctx.restoreGState()
}

// ---------------------------------------------------------------- tile
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = rounded(tile, 185)
shadow(28, 12, 0.35) { fill(tilePath, rgb(0xDDD6C3)) }
linear(tilePath, rgb(0xF1ECDF), rgb(0xCFC6AE))
// faint horizontal "case texture" lines, like a Platinum-era bezel
ctx.saveGState(); ctx.addPath(tilePath); ctx.clip()
for y in stride(from: tile.minY + 40, to: tile.maxY, by: 22) {
    fill(CGPath(rect: CGRect(x: tile.minX, y: y, width: tile.width, height: 2), transform: nil), rgb(0xFFFFFF, 0.10))
}
ctx.restoreGState()
stroke(rounded(tile.insetBy(dx: 2, dy: 2), 183), rgb(0xFFFFFF, 0.55), 4)
stroke(tilePath, rgb(0x8C826B, 0.45), 2)

// ---------------------------------------------------------------- floppy
let fl = CGRect(x: 205, y: 250, width: 520, height: 540)
let flPath = chamfered(fl, cut: 46, radius: 30)
shadow(30, 18, 0.45) { fill(flPath, rgb(0x2B2F38)) }
linear(flPath, rgb(0x474D5A), rgb(0x23262D))
stroke(flPath, rgb(0x15171C), 3)

// metal shutter
let shutter = CGRect(x: fl.minX + 125, y: fl.maxY - 205, width: 250, height: 205)
let shutterPath = rounded(shutter, 8)
linear(shutterPath, rgb(0xE9ECF0), rgb(0xA3A9B2))
stroke(shutterPath, rgb(0x6C727B), 3)
fill(rounded(CGRect(x: shutter.minX + 150, y: shutter.minY + 45, width: 58, height: 128), 6), rgb(0x2B2F38))
// hub-side recess behind shutter edge
fill(CGPath(rect: CGRect(x: shutter.minX + 20, y: shutter.minY + 26, width: 6, height: 150), transform: nil), rgb(0xFFFFFF, 0.5))

// write-protect window, bottom-left
fill(rounded(CGRect(x: fl.minX + 16, y: fl.minY + 26, width: 30, height: 34), 5), rgb(0x0E0F12))

// label
let label = CGRect(x: fl.minX + 60, y: fl.minY + 0, width: 400, height: 280)
let labelPath = CGPath(roundedRect: label, cornerWidth: 14, cornerHeight: 14, transform: nil)
linear(labelPath, rgb(0xFBF8EF), rgb(0xE8E2D1))
// cover the label's bottom corners so it runs off the disk's bottom edge
ctx.saveGState(); ctx.addPath(flPath); ctx.clip()
linear(CGPath(rect: CGRect(x: label.minX, y: fl.minY - 2, width: label.width, height: 20), transform: nil),
       rgb(0xEBE5D5), rgb(0xE8E2D1))
ctx.restoreGState()
// ruled lines on the label
for i in 0..<3 {
    fill(CGPath(rect: CGRect(x: label.minX + 250, y: label.minY + 190 - CGFloat(i) * 30, width: 130, height: 3), transform: nil),
         rgb(0xB9B19C))
}

// 1-bit pixel-art compact Mac on the label (generic, no face)
let art = [
    "..XXXXXXXXXXXX..",
    ".X............X.",
    ".X..XXXXXXXX..X.",
    ".X.X........X.X.",
    ".X.X.XX.....X.X.",
    ".X.X........X.X.",
    ".X.X.XXXX...X.X.",
    ".X.X........X.X.",
    ".X.X.XXX....X.X.",
    ".X..XXXXXXXX..X.",
    ".X............X.",
    ".X............X.",
    ".X.......XXXX.X.",
    ".X............X.",
    ".XXXXXXXXXXXXXX.",
    ".X............X.",
    ".XXXXXXXXXXXXXX.",
]
let px: CGFloat = 13
let artOrigin = CGPoint(x: label.minX + 22, y: label.minY + 30)
for (row, line) in art.enumerated() {
    for (col, ch) in line.enumerated() where ch == "X" {
        fill(CGPath(rect: CGRect(x: artOrigin.x + CGFloat(col) * px,
                                 y: artOrigin.y + CGFloat(art.count - 1 - row) * px,
                                 width: px, height: px), transform: nil), rgb(0x222222))
    }
}

// ---------------------------------------------------------------- SD card
ctx.saveGState()
ctx.translateBy(x: 700, y: 330)
ctx.rotate(by: -0.20)
let sd = CGRect(x: -125, y: -165, width: 250, height: 330)
let sdPath = chamfered(sd, cut: 52, radius: 22)
shadow(26, 16, 0.5) { fill(sdPath, rgb(0x1F4FA8)) }
linear(sdPath, rgb(0x3F7FE6), rgb(0x1C46A0))
stroke(sdPath, rgb(0x0F2A66), 3)
// gold contacts along the top edge
for i in 0..<8 {
    let w: CGFloat = 18, x = sd.minX + 22 + CGFloat(i) * 23
    let h: CGFloat = (x + w > sd.maxX - 52) ? 30 : 46   // shorter under the chamfer
    let r = CGRect(x: x, y: sd.maxY - 14 - h, width: w, height: h)
    linear(rounded(r, 3), rgb(0xFFE08A), rgb(0xC99A2E))
}
// card label
let sdLabel = CGRect(x: sd.minX + 22, y: sd.minY + 22, width: sd.width - 44, height: 170)
linear(rounded(sdLabel, 10), rgb(0xF5F7FB), rgb(0xD9DEE8))
// little "floppy" glyph + stripes on the card label
let g = CGRect(x: sdLabel.minX + 20, y: sdLabel.minY + 50, width: 70, height: 72)
fill(chamfered(g, cut: 10, radius: 6), rgb(0x2B2F38))
fill(CGPath(rect: CGRect(x: g.minX + 18, y: g.maxY - 26, width: 34, height: 26), transform: nil), rgb(0xC4C9D1))
fill(CGPath(rect: CGRect(x: g.minX + 12, y: g.minY, width: 46, height: 30), transform: nil), rgb(0xF5F7FB))
for i in 0..<3 {
    fill(rounded(CGRect(x: sdLabel.minX + 108, y: sdLabel.minY + 112 - CGFloat(i) * 28, width: 70 - CGFloat(i) * 14, height: 10), 5),
         rgb(0x1C46A0, 0.85))
}
// write-lock slider on the left edge
fill(rounded(CGRect(x: sd.minX - 6, y: sd.minY + 150, width: 14, height: 46), 3), rgb(0xE8EBF0))
ctx.restoreGState()

// ---------------------------------------------------------------- write
NSGraphicsContext.current = nil
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
