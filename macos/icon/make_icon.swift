import AppKit

// Usage: swift make_icon.swift <dir with logo.png> <path of the Windows .ico>
// Writes icon.png, AppIcon.icns (through iconutil) and the .ico from the square artwork logo.png.

let dir = URL(fileURLWithPath: CommandLine.arguments[1])
let logo = NSImage(contentsOf: dir.appendingPathComponent("logo.png"))!

func draw(size: Int, margin: CGFloat, shadow withShadow: Bool) -> Data {
    let s = CGFloat(size)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current!.imageInterpolation = .high
    let k = s / 1024
    let side = 1024 - 2 * margin
    let shape = NSRect(x: margin * k, y: margin * k, width: side * k, height: side * k)
    let body = NSBezierPath(roundedRect: shape, xRadius: side * 0.225 * k, yRadius: side * 0.225 * k)

    if withShadow {
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.shadowOffset = NSSize(width: 0, height: -12 * k)
        shadow.shadowBlurRadius = 28 * k
        shadow.set()
        NSColor.black.setFill()
        body.fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    NSGraphicsContext.saveGraphicsState()
    body.addClip()
    logo.draw(in: shape, from: .zero, operation: .sourceOver, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let iconset = dir.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try draw(size: base, margin: 100, shadow: true).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try draw(size: base * 2, margin: 100, shadow: true).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
try draw(size: 1024, margin: 100, shadow: true).write(to: dir.appendingPathComponent("icon.png"))

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", dir.appendingPathComponent("AppIcon.icns").path]
try iconutil.run()
iconutil.waitUntilExit()
try FileManager.default.removeItem(at: iconset)

// Tray icons are tiny: fill the whole square instead of keeping the macOS margin.
let sizes = [16, 32, 48]
let pngs = sizes.map { draw(size: $0, margin: 0, shadow: false) }
var ico = Data()
func le16(_ v: Int) { ico.append(contentsOf: [UInt8(v & 0xff), UInt8(v >> 8 & 0xff)]) }
func le32(_ v: Int) { le16(v & 0xffff); le16(v >> 16) }
le16(0); le16(1); le16(sizes.count)
var offset = 6 + 16 * sizes.count
for (size, png) in zip(sizes, pngs) {
    ico.append(contentsOf: [UInt8(size), UInt8(size), 0, 0])
    le16(1); le16(32); le32(png.count); le32(offset)
    offset += png.count
}
pngs.forEach { ico.append($0) }
try ico.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
