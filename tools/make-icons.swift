// Renders the main-menu icon and the top-shelf banner:  swift tools/make-icons.swift Resources
// An original mark (sound waves leaving a dot), not the Sendspin logo.
import AppKit

func render(_ w: Int, _ h: Int, _ path: String, _ draw: (CGContext, CGFloat, CGFloat) -> Void) {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let g = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = g
    draw(g.cgContext, CGFloat(w), CGFloat(h))
    g.flushGraphics()
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

let deep = CGColor(red: 0.05, green: 0.27, blue: 0.33, alpha: 1)
let green = CGColor(red: 0.17, green: 0.71, blue: 0.45, alpha: 1)

func mark(_ c: CGContext, _ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) {
    c.setFillColor(.white)
    c.fillEllipse(in: CGRect(x: cx - r * 0.2, y: cy - r * 0.2, width: r * 0.4, height: r * 0.4))
    c.setStrokeColor(.white)
    c.setLineCap(.round)
    for (i, k) in [0.5, 0.8, 1.1].enumerated() {
        c.setLineWidth(r * 0.12)
        c.setAlpha(1 - CGFloat(i) * 0.22)
        for side in [0.0, CGFloat.pi] {
            c.addArc(center: CGPoint(x: cx, y: cy), radius: r * CGFloat(k), startAngle: side - 0.75, endAngle: side + 0.75, clockwise: false)
            c.strokePath()
        }
    }
    c.setAlpha(1)
}

func text(_ s: String, _ size: CGFloat, _ x: CGFloat, _ y: CGFloat, centeredIn w: CGFloat? = nil) {
    let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: .light), .foregroundColor: NSColor.white]
    let str = NSAttributedString(string: s, attributes: attrs)
    let sz = str.size()
    str.draw(at: CGPoint(x: w != nil ? x + (w! - sz.width) / 2 : x, y: y))
}

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources"

render(640, 360, out + "/AppIcon.png") { c, w, h in
    let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [deep, green] as CFArray, locations: [0, 1])!
    c.drawLinearGradient(grad, start: CGPoint(x: 0, y: h), end: CGPoint(x: w, y: 0), options: [])
    mark(c, w / 2, h / 2 + 36, 78)
    text("Sendspin", 54, 0, 34, centeredIn: w)
}

render(1280, 360, out + "/TopShelf.png") { c, w, h in
    mark(c, w / 2 - 230, h / 2, 72)
    text("Sendspin", 110, w / 2 - 130, h / 2 - 68)
}
