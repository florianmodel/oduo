// Renders the Oduo app icon: a deep indigo tile with a symmetric waveform. The cool left half is
// sound coming in (transcription), the warm right half is voice going out (read aloud).
//
//   swift scripts/make_icon.swift <out.png> [size] [--full-bleed]
//
// Default: 1024 px macOS icon (tile inset on Apple's icon grid, with shadow).
// --full-bleed: the tile fills the canvas (browser extension icons).
import AppKit
import CoreGraphics

let args = CommandLine.arguments
guard args.count >= 2 else { print("usage: make_icon.swift out.png [size] [--full-bleed]"); exit(1) }
let out = args[1]
let size = args.count >= 3 ? (Int(args[2]) ?? 1024) : 1024
let fullBleed = args.contains("--full-bleed")
let S = CGFloat(size)

let cs = CGColorSpace(name: CGColorSpace.displayP3)!
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: cs, components: [r / 255, g / 255, b / 255, a])!
}

// Tile geometry: Apple's macOS grid puts an 824 pt squircle in a 1024 canvas.
let inset = fullBleed ? 0 : S * 100 / 1024
let tile = CGRect(x: inset, y: inset, width: S - 2 * inset, height: S - 2 * inset)
let radius = tile.width * (fullBleed ? 0.22 : 0.2245)
let tilePath = CGPath(roundedRect: tile, cornerWidth: radius, cornerHeight: radius, transform: nil)

// Shadow under the tile (macOS icons only).
if !fullBleed {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -S * 0.012), blur: S * 0.03, color: rgb(0, 0, 0, 0.35))
    ctx.addPath(tilePath)
    ctx.setFillColor(rgb(20, 18, 48))
    ctx.fillPath()
    ctx.restoreGState()
}

// Background: diagonal indigo gradient.
ctx.saveGState()
ctx.addPath(tilePath)
ctx.clip()
let bg = CGGradient(colorsSpace: cs, colors: [rgb(44, 36, 112), rgb(18, 16, 44)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: tile.minX, y: tile.maxY), end: CGPoint(x: tile.maxX, y: tile.minY), options: [])

// Soft glow behind the centre.
let glow = CGGradient(colorsSpace: cs, colors: [rgb(120, 110, 255, 0.35), rgb(120, 110, 255, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: tile.midX, y: tile.midY), startRadius: 0,
                       endCenter: CGPoint(x: tile.midX, y: tile.midY), endRadius: tile.width * 0.55, options: [])

// Waveform: 7 rounded bars, mirrored heights. Fewer, bolder bars at small sizes.
let heights: [CGFloat] = size <= 32 ? [0.36, 0.72, 0.36] : [0.16, 0.32, 0.50, 0.24, 0.50, 0.32, 0.16]
let n = CGFloat(heights.count)
let barW = tile.width * (size <= 32 ? 0.13 : 0.056)
let gap = tile.width * (size <= 32 ? 0.09 : 0.036)

// The "O": a ring, cool on the left half and warm on the right, joined at top and bottom.
if size > 32 {
    let ringR = tile.width * 0.355
    let ringW = tile.width * 0.034
    let c = CGPoint(x: tile.midX, y: tile.midY)
    for (half, colors) in [(0, [rgb(94, 234, 255), rgb(64, 156, 255)]), (1, [rgb(255, 196, 120), rgb(255, 94, 140)])] {
        ctx.saveGState()
        let arc = CGMutablePath()
        // left half: 90°..270°, right half: -90°..90°
        let start: CGFloat = half == 0 ? .pi / 2 : -.pi / 2
        arc.addArc(center: c, radius: ringR, startAngle: start, endAngle: start + .pi, clockwise: false)
        ctx.addPath(arc.copy(strokingWithWidth: ringW, lineCap: .butt, lineJoin: .round, miterLimit: 1))
        ctx.clip()
        let g = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(g, start: CGPoint(x: c.x, y: c.y + ringR), end: CGPoint(x: c.x, y: c.y - ringR), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()
    }
}
let total = n * barW + (n - 1) * gap
var x = tile.midX - total / 2
let cool = [rgb(94, 234, 255), rgb(64, 156, 255)]     // in: listening
let warm = [rgb(255, 196, 120), rgb(255, 94, 140)]    // out: speaking
let mid = Int(n) / 2
for (i, h) in heights.enumerated() {
    let barH = tile.height * h
    let r = CGRect(x: x, y: tile.midY - barH / 2, width: barW, height: barH)
    let p = CGPath(roundedRect: r, cornerWidth: barW / 2, cornerHeight: barW / 2, transform: nil)
    ctx.saveGState()
    ctx.addPath(p)
    ctx.clip()
    let colors: [CGColor]
    if i < mid { colors = cool }
    else if i > mid { colors = warm }
    else { colors = [rgb(255, 255, 255), rgb(214, 206, 255)] }   // the centre bar: where both meet
    let g = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(g, start: CGPoint(x: r.midX, y: r.maxY), end: CGPoint(x: r.midX, y: r.minY), options: [])
    ctx.restoreGState()
    x += barW + gap
}

// Subtle top highlight and edge.
let shine = CGGradient(colorsSpace: cs, colors: [rgb(255, 255, 255, 0.10), rgb(255, 255, 255, 0)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(shine, start: CGPoint(x: tile.midX, y: tile.maxY), end: CGPoint(x: tile.midX, y: tile.midY), options: [])
ctx.restoreGState()
if size > 32 {
    ctx.addPath(tilePath)
    ctx.setStrokeColor(rgb(255, 255, 255, 0.10))
    ctx.setLineWidth(max(1, S * 0.003))
    ctx.strokePath()
}

let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
