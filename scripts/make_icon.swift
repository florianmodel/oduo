// Renders the Oduo icon: two facing arcs forming an "O" (cool = sound in / transcription,
// warm = voice out / read aloud) around a short white waveform, on a flat dark tile.
//
//   swift scripts/make_icon.swift <out.png> [size] [--full-bleed]
//
// Default: macOS icon (tile on Apple's 824/1024 grid, soft shadow).
// --full-bleed: the tile fills the canvas (browser extension icons).
import AppKit
import CoreGraphics

let args = CommandLine.arguments
guard args.count >= 2 else { print("usage: make_icon.swift out.png [size] [--full-bleed]"); exit(1) }
let out = args[1]
let size = args.count >= 3 ? (Int(args[2]) ?? 1024) : 1024
let fullBleed = args.contains("--full-bleed")
let small = size <= 32
let S = CGFloat(size)

let cs = CGColorSpace(name: CGColorSpace.displayP3)!
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: cs, components: [r / 255, g / 255, b / 255, a])!
}

let ink = rgb(22, 21, 46)
let cool = rgb(84, 214, 255)
let warm = rgb(255, 122, 107)
let white = rgb(255, 255, 255)

let inset = fullBleed ? 0 : S * 100 / 1024
let tile = CGRect(x: inset, y: inset, width: S - 2 * inset, height: S - 2 * inset)
let radius = tile.width * 0.2245
let tilePath = CGPath(roundedRect: tile, cornerWidth: radius, cornerHeight: radius, transform: nil)

if !fullBleed {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -S * 0.01), blur: S * 0.025, color: rgb(0, 0, 0, 0.3))
    ctx.addPath(tilePath)
    ctx.setFillColor(ink)
    ctx.fillPath()
    ctx.restoreGState()
}
ctx.addPath(tilePath)
ctx.setFillColor(ink)
ctx.fillPath()

let c = CGPoint(x: tile.midX, y: tile.midY)
let u = tile.width   // unit

// Two arcs with rounded ends; the gaps at top and bottom split the "O" into in and out.
let arcR = u * 0.30
let arcW = u * (small ? 0.11 : 0.075)
let gap = CGFloat.pi * (small ? 0.16 : 0.13)   // half-gap angle in radians, at top and bottom
ctx.setLineWidth(arcW)
ctx.setLineCap(.round)
for (startA, color) in [(CGFloat.pi / 2 + gap, cool), (-CGFloat.pi / 2 + gap, warm)] {
    ctx.addArc(center: c, radius: arcR, startAngle: startA, endAngle: startA + .pi - 2 * gap, clockwise: false)
    ctx.setStrokeColor(color)
    ctx.strokePath()
}

// Three white bars in the middle (one at 16 px, where three would blur together).
let tiny = size <= 16
let heights: [CGFloat] = tiny ? [0.30] : small ? [0.14, 0.26, 0.14] : [0.12, 0.24, 0.12]
let barW = u * (tiny ? 0.13 : small ? 0.075 : 0.052)
let barGap = u * (small ? 0.05 : 0.038)
let n = CGFloat(heights.count)
var x = c.x - (n * barW + (n - 1) * barGap) / 2
ctx.setFillColor(white)
for h in heights {
    let r = CGRect(x: x, y: c.y - u * h / 2, width: barW, height: u * h)
    ctx.addPath(CGPath(roundedRect: r, cornerWidth: barW / 2, cornerHeight: barW / 2, transform: nil))
    ctx.fillPath()
    x += barW + barGap
}

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
