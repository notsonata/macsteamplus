#!/usr/bin/env swift
// Generates AppIcon.icns from AppIcon.svg (the "Piston Plus" mark): renders the
// SVG at each iconset size, then packs it with `iconutil`.
//
// Run from macsteam-app/: swift make_icon.swift
// Needs macOS 14 or later, where NSImage reads SVG. AppIcon.icns is committed,
// so builds don't run this unless AppIcon.icns is missing.
import AppKit

let svgPath    = "AppIcon.svg"
let outIconset = "AppIcon.iconset"
let outIcns    = "AppIcon.icns"

guard let source = NSImage(contentsOfFile: svgPath) else {
    FileHandle.standardError.write("error: can't read \(svgPath)\n".data(using: .utf8)!)
    exit(1)
}

func writePNG(pixels: Int, to path: String) {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .calibratedRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: pixels, height: pixels)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    // Drawing the vector source at the target size keeps every size sharp.
    source.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels),
                from: .zero, operation: .sourceOver, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

let fm = FileManager.default
try? fm.removeItem(atPath: outIconset)
try! fm.createDirectory(atPath: outIconset, withIntermediateDirectories: true)

for base in [16, 32, 128, 256, 512] {
    writePNG(pixels: base, to: "\(outIconset)/icon_\(base)x\(base).png")
    writePNG(pixels: base * 2, to: "\(outIconset)/icon_\(base)x\(base)@2x.png")
}

let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", outIconset, "-o", outIcns]
try! task.run()
task.waitUntilExit()
try? fm.removeItem(atPath: outIconset)
print(task.terminationStatus == 0 ? "Built \(outIcns)" : "iconutil failed (\(task.terminationStatus))")
