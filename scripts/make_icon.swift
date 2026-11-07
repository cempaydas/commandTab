// CommandTab ikonunu üretir: swift scripts/make_icon.swift <çıktı.png>
import AppKit

let S: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon_1024.png"

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(S), pixelsHigh: Int(S),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
    NSColor(deviceRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

// --- Arka plan: macOS ikon ızgarası (824px kare, 100px kenar boşluğu)
let bg = NSRect(x: 100, y: 100, width: 824, height: 824)
let bgPath = NSBezierPath(roundedRect: bg, xRadius: 185, yRadius: 185)

ctx.saveGState()
let shadow = NSShadow()
shadow.shadowColor = rgb(0, 0, 0, 0.35)
shadow.shadowOffset = NSSize(width: 0, height: -12)
shadow.shadowBlurRadius = 28
shadow.set()
rgb(30, 27, 75).setFill()
bgPath.fill()
ctx.restoreGState()

ctx.saveGState()
bgPath.addClip()
NSGradient(colors: [rgb(99, 102, 241), rgb(67, 56, 202), rgb(30, 27, 75)],
           atLocations: [0, 0.5, 1], colorSpace: .deviceRGB)!
    .draw(in: bg, angle: -60)
// Üstte hafif parlama
NSGradient(colors: [rgb(255, 255, 255, 0.18), rgb(255, 255, 255, 0)])!
    .draw(in: NSRect(x: bg.minX, y: bg.midY, width: bg.width, height: bg.height / 2), angle: -90)
ctx.restoreGState()

// --- Üst üste pencereler
func window(_ r: NSRect, fill: NSColor, bar: NSColor, alpha: CGFloat, dots: Bool) {
    ctx.saveGState()
    let sh = NSShadow()
    sh.shadowColor = rgb(0, 0, 0, 0.30 * alpha)
    sh.shadowOffset = NSSize(width: 0, height: -10)
    sh.shadowBlurRadius = 24
    sh.set()
    let p = NSBezierPath(roundedRect: r, xRadius: 38, yRadius: 38)
    fill.withAlphaComponent(alpha).setFill()
    p.fill()
    ctx.restoreGState()

    ctx.saveGState()
    p.addClip()
    bar.withAlphaComponent(alpha).setFill()
    NSRect(x: r.minX, y: r.maxY - 70, width: r.width, height: 70).fill()
    if dots {
        let colors = [rgb(255, 95, 87), rgb(254, 188, 46), rgb(40, 200, 64)]
        for (i, c) in colors.enumerated() {
            c.setFill()
            NSBezierPath(ovalIn: NSRect(x: r.minX + 34 + CGFloat(i) * 42, y: r.maxY - 50, width: 28, height: 28)).fill()
        }
    }
    ctx.restoreGState()
}

let w: CGFloat = 470, h: CGFloat = 360
// arka -> ön; her biri sağ-alta kayıyor
window(NSRect(x: 230, y: 480, width: w, height: h), fill: rgb(199, 210, 254), bar: rgb(165, 180, 252), alpha: 0.45, dots: false)
window(NSRect(x: 280, y: 380, width: w, height: h), fill: rgb(224, 231, 255), bar: rgb(199, 210, 254), alpha: 0.72, dots: false)
let front = NSRect(x: 330, y: 190, width: w, height: h + 30)
window(front, fill: .white, bar: rgb(238, 240, 255), alpha: 1, dots: true)

// --- Ön pencerede ⌘⇥
let para = NSMutableParagraphStyle()
para.alignment = .center
let glyph = NSAttributedString(string: "⌘⇥", attributes: [
    .font: NSFont.systemFont(ofSize: 190, weight: .semibold),
    .foregroundColor: rgb(67, 56, 202),
    .paragraphStyle: para,
    .kern: -6,
])
let gSize = glyph.size()
let content = NSRect(x: front.minX, y: front.minY, width: front.width, height: front.height - 70)
glyph.draw(in: NSRect(x: content.minX, y: content.midY - gSize.height / 2 - 6,
                      width: content.width, height: gSize.height))

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("Yazıldı: \(out)")
