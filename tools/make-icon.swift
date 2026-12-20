// swift tools/make-icon.swift Resources/icon-1024.png — draws the Postix app icon:
// a green squircle with two speech bubbles: the request ({ }) and the answer coming back (200).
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
func poly(_ pts: [(CGFloat, CGFloat)]) -> NSBezierPath {
    let p = NSBezierPath(); p.move(to: NSPoint(x: pts[0].0, y: pts[0].1))
    for q in pts.dropFirst() { p.line(to: NSPoint(x: q.0, y: q.1)) }
    p.close(); return p
}
func rounded(_ size: CGFloat, _ w: NSFont.Weight) -> NSFont {
    let f = NSFont.systemFont(ofSize: size, weight: w)
    return NSFont(descriptor: f.fontDescriptor.withDesign(.rounded) ?? f.fontDescriptor, size: size) ?? f
}
func text(_ s: String, _ font: NSFont, _ color: NSColor, center: NSPoint) {
    let a = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color])
    let sz = a.size()
    a.draw(at: NSPoint(x: center.x - sz.width / 2, y: center.y - sz.height / 2))
}

// Squircle with a soft shadow and a gentle top light, as macOS icons have.
let box = NSRect(x: 100, y: 100, width: 824, height: 824)
let shape = NSBezierPath(roundedRect: box, xRadius: 186, yRadius: 186)
NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = NSColor(white: 0, alpha: 0.30)
shadow.shadowBlurRadius = 30
shadow.shadowOffset = NSSize(width: 0, height: -14)
shadow.set()
rgb(0x13A35A).setFill()
shape.fill()
NSGraphicsContext.restoreGraphicsState()
NSGradient(starting: rgb(0x4BE08A), ending: rgb(0x13A35A))!.draw(in: shape, angle: -90)
NSGraphicsContext.saveGraphicsState()
shape.addClip()
NSGradient(starting: NSColor(white: 1, alpha: 0), ending: NSColor(white: 1, alpha: 0.16))!.draw(in: NSRect(x: 100, y: 440, width: 824, height: 484), angle: 90)
NSGraphicsContext.restoreGraphicsState()
let rim = NSBezierPath(roundedRect: box.insetBy(dx: 2, dy: 2), xRadius: 184, yRadius: 184)
rim.lineWidth = 4
NSColor(white: 1, alpha: 0.12).setStroke()
rim.stroke()

// The request: a pale bubble with { } at the back.
// One layer for body and tail, so the overlap isn't drawn twice (or cut out).
func bubble(_ body: NSBezierPath, _ tail: NSBezierPath, _ color: NSColor, shadowed: Bool) {
    guard let ctx = NSGraphicsContext.current?.cgContext else { return }
    NSGraphicsContext.saveGraphicsState()
    if shadowed {
        let sh = NSShadow(); sh.shadowColor = NSColor(white: 0, alpha: 0.28); sh.shadowBlurRadius = 24; sh.shadowOffset = NSSize(width: 0, height: -16); sh.set()
    }
    ctx.setAlpha(color.alphaComponent)
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    color.withAlphaComponent(1).setFill()
    body.fill(); tail.fill()
    ctx.endTransparencyLayer()
    NSGraphicsContext.restoreGraphicsState()
}
let backTail = poly([(270, 520), (236, 410), (380, 490)])
backTail.lineJoinStyle = .round
bubble(NSBezierPath(roundedRect: NSRect(x: 210, y: 470, width: 400, height: 260), xRadius: 90, yRadius: 90), backTail,
       NSColor(white: 1, alpha: 0.45), shadowed: false)
text("{ }", rounded(150, .heavy), rgb(0x0F7A43), center: NSPoint(x: 410, y: 600))

// The answer: a dark bubble with 200 in front.
bubble(NSBezierPath(roundedRect: NSRect(x: 380, y: 270, width: 440, height: 280), xRadius: 100, yRadius: 100),
       poly([(760, 320), (806, 214), (650, 290)]), rgb(0x16181D), shadowed: true)
text("200", rounded(170, .black), rgb(0x4BE08A), center: NSPoint(x: 600, y: 410))

NSGraphicsContext.restoreGraphicsState()
let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon-1024.png")
try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
try rep.representation(using: .png, properties: [:])!.write(to: out)
print("wrote \(out.path)")
