// swift tools/make-icon.swift Resources/icon-1024.png — draws the Postix app icon:
// a graphite squircle with two arrows, the request going out (white) and the response coming back (accent blue).
import AppKit

let size = 1024.0
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSGraphicsContext.current?.shouldAntialias = true

func rgb(_ v: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: a)
}

// Squircle with a soft shadow, as macOS icons have.
let box = NSRect(x: 100, y: 100, width: 824, height: 824)
let shape = NSBezierPath(roundedRect: box, xRadius: 186, yRadius: 186)
NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = NSColor(white: 0, alpha: 0.35)
shadow.shadowBlurRadius = 28
shadow.shadowOffset = NSSize(width: 0, height: -12)
shadow.set()
rgb(0x1C1D22).setFill()
shape.fill()
NSGraphicsContext.restoreGraphicsState()
NSGradient(starting: rgb(0x33353E), ending: rgb(0x16171B))!.draw(in: shape, angle: -90)

// A hairline highlight along the edge.
let rim = NSBezierPath(roundedRect: box.insetBy(dx: 2, dy: 2), xRadius: 184, yRadius: 184)
rim.lineWidth = 4
NSColor(white: 1, alpha: 0.07).setStroke()
rim.stroke()

func arrow(from: CGFloat, to: CGFloat, y: CGFloat, color: NSColor) {
    let p = NSBezierPath()
    p.lineWidth = 66
    p.lineCapStyle = .round
    p.lineJoinStyle = .round
    p.move(to: NSPoint(x: from, y: y))
    p.line(to: NSPoint(x: to, y: y))
    let dir: CGFloat = to > from ? -1 : 1   // the head points the way the arrow goes
    p.move(to: NSPoint(x: to + dir * 104, y: y + 104))
    p.line(to: NSPoint(x: to, y: y))
    p.line(to: NSPoint(x: to + dir * 104, y: y - 104))
    color.setStroke()
    p.stroke()
}

// Request: out to the right. Response: back to the left.
arrow(from: 296, to: 712, y: 646, color: rgb(0xF4F5F7))
arrow(from: 728, to: 312, y: 378, color: rgb(0x7B91F5))

NSGraphicsContext.restoreGraphicsState()
let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon-1024.png")
try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
try rep.representation(using: .png, properties: [:])!.write(to: out)
print("wrote \(out.path)")
