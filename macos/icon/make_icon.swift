import AppKit

func sparkle(center c: CGPoint, radius r: CGFloat, waist w: CGFloat) -> NSBezierPath {
    let p = NSBezierPath()
    let pts: [(CGFloat, CGFloat)] = [(0, r), (w, w), (r, 0), (w, -w), (0, -r), (-w, -w), (-r, 0), (-w, w)]
    for (i, pt) in pts.enumerated() {
        let point = CGPoint(x: c.x + pt.0, y: c.y + pt.1)
        if i == 0 { p.move(to: point) } else if i % 2 == 0 { p.line(to: point) } else {
            p.curve(to: point, controlPoint1: point, controlPoint2: point)
        }
    }
    p.close()
    return p
}

func draw(size: Int) -> Data {
    let s = CGFloat(size)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let k = s / 1024

    let shape = NSRect(x: 100 * k, y: 100 * k, width: 824 * k, height: 824 * k)
    let body = NSBezierPath(roundedRect: shape, xRadius: 185 * k, yRadius: 185 * k)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowOffset = NSSize(width: 0, height: -12 * k)
    shadow.shadowBlurRadius = 28 * k
    shadow.set()
    NSColor.black.setFill()
    body.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.saveGraphicsState()
    body.addClip()
    NSGradient(colors: [NSColor(red: 0.16, green: 0.15, blue: 0.20, alpha: 1),
                        NSColor(red: 0.07, green: 0.07, blue: 0.10, alpha: 1)])!.draw(in: shape, angle: -90)
    NSGradient(colors: [NSColor(red: 0.95, green: 0.55, blue: 0.35, alpha: 0.22), .clear])!
        .draw(fromCenter: CGPoint(x: 512 * k, y: 512 * k), radius: 0,
              toCenter: CGPoint(x: 512 * k, y: 512 * k), radius: 420 * k, options: [])
    NSGraphicsContext.restoreGraphicsState()

    let center = CGPoint(x: 512 * k, y: 512 * k)
    let ringR = 290 * k
    let lw = 54 * k
    let track = NSBezierPath()
    track.appendArc(withCenter: center, radius: ringR, startAngle: 0, endAngle: 360)
    track.lineWidth = lw
    NSColor.white.withAlphaComponent(0.09).setStroke()
    track.stroke()

    NSGraphicsContext.saveGraphicsState()
    let arc = NSBezierPath()
    arc.appendArc(withCenter: center, radius: ringR, startAngle: 90, endAngle: 90 - 250, clockwise: true)
    arc.lineWidth = lw
    arc.lineCapStyle = .round
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.addPath(arc.cgPath)
    ctx.setLineWidth(lw)
    ctx.setLineCap(.round)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    NSGradient(colors: [NSColor(red: 1.0, green: 0.72, blue: 0.42, alpha: 1),
                        NSColor(red: 0.93, green: 0.40, blue: 0.32, alpha: 1)])!
        .draw(in: NSRect(x: 180 * k, y: 180 * k, width: 664 * k, height: 664 * k), angle: -45)
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.saveGraphicsState()
    let glow = NSShadow()
    glow.shadowColor = NSColor(red: 1, green: 0.75, blue: 0.55, alpha: 0.7)
    glow.shadowBlurRadius = 40 * k
    glow.set()
    NSColor.white.setFill()
    sparkle(center: center, radius: 170 * k, waist: 26 * k).fill()
    NSGraphicsContext.restoreGraphicsState()
    NSColor.white.withAlphaComponent(0.85).setFill()
    sparkle(center: CGPoint(x: 640 * k, y: 640 * k), radius: 52 * k, waist: 9 * k).fill()

    let dotR = 34 * k
    let dot = NSBezierPath(ovalIn: NSRect(x: 760 * k - dotR, y: 760 * k - dotR, width: dotR * 2, height: dotR * 2))
    NSGraphicsContext.saveGraphicsState()
    let dotGlow = NSShadow()
    dotGlow.shadowColor = NSColor(red: 0.2, green: 0.85, blue: 0.4, alpha: 0.8)
    dotGlow.shadowBlurRadius = 24 * k
    dotGlow.set()
    NSColor(red: 0.2, green: 0.8, blue: 0.4, alpha: 1).setFill()
    dot.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let iconset = out.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try draw(size: base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try draw(size: base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
try draw(size: 1024).write(to: out.appendingPathComponent("icon.png"))
