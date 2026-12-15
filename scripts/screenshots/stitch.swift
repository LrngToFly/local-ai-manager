// Joins two captures of one window, scrolled to the top and to the bottom, into one tall image.
// Used for the README's app page, which is taller than the window.
//
//   swiftc -O scripts/screenshots/stitch.swift -o /tmp/stitch && /tmp/stitch top.png bottom.png out.png [contentTop] [contentLeft]
//
// contentTop: the pixel row where the scrolling content starts (below the page's fixed header).
// contentLeft: the pixel column where the sidebar ends. The sidebar doesn't scroll: its top part is kept at
// the top and its last rows (the buttons at its foot) at the bottom, with its background in between.
import AppKit

let args = CommandLine.arguments
guard args.count >= 4 else { print("usage: stitch.swift top.png bottom.png out.png [contentTop] [contentLeft]"); exit(1) }
let contentTop = args.count > 4 ? Int(args[4])! : 224
let contentLeft = args.count > 5 ? Int(args[5])! : 462
let footRows = 140      // the sidebar's buttons at the foot of the window
let scrollerWidth = 34  // the scroll bar along the right edge, painted over with the page's background

struct Pixels {
    var w: Int, h: Int, data: [UInt8]
    init(_ path: String) {
        let image = NSImage(contentsOfFile: path)!.cgImage(forProposedRect: nil, context: nil, hints: nil)!
        w = image.width; h = image.height
        data = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    func row(_ y: Int, from x0: Int, to x1: Int) -> ArraySlice<UInt8> { data[(y * w + x0) * 4 ..< (y * w + x1) * 4] }
}

let top = Pixels(args[1]), bottom = Pixels(args[2])
precondition(top.w == bottom.w && top.h == bottom.h, "the two captures must be the same size")
let w = top.w, h = top.h
let x1 = w - scrollerWidth

// How far the page scrolled: the shift that best lines up a band of the bottom capture with the top one.
func difference(_ shift: Int) -> Int {
    var total = 0
    for y in stride(from: contentTop, to: h - shift - 20, by: 6) {
        let a = ((y + shift) * w) * 4, b = (y * w) * 4
        for x in stride(from: contentLeft, to: x1, by: 3) {
            total += abs(Int(top.data[a + x * 4]) - Int(bottom.data[b + x * 4]))
        }
    }
    return total
}
let shift = (40 ..< (h - contentTop - 200)).map { ($0, difference($0)) }.min { $0.1 < $1.1 }!.0
let outH = h + shift
print("scrolled \(shift) px; output \(w)×\(outH)")

var out = [UInt8](repeating: 0, count: w * outH * 4)
func copy(_ src: Pixels, rows: Range<Int>, cols: Range<Int>, to dy: Int) {
    for y in rows {
        let s = (y * src.w + cols.lowerBound) * 4, d = ((y + dy) * w + cols.lowerBound) * 4
        out.replaceSubrange(d ..< d + cols.count * 4, with: src.data[s ..< s + cols.count * 4])
    }
}
// The page: the top capture, then what only the bottom capture shows.
copy(top, rows: 0 ..< h, cols: contentLeft ..< w, to: 0)
// (from a little higher, so the top capture's rounded bottom corner doesn't stay in the middle)
copy(bottom, rows: (h - shift - 30) ..< h, cols: contentLeft ..< w, to: shift)
// Paint over the scroll bar with the page's background from just left of it.
// Pixels that aren't fully opaque are the window's rounded corner and its edge: they're kept.
for y in contentTop ..< outH {
    let i = (y * w + x1 - 8) * 4
    let bg = Array(out[i ..< i + 4])
    for x in x1 ..< w - 2 where out[(y * w + x) * 4 + 3] == 255 {
        out.replaceSubrange((y * w + x) * 4 ..< (y * w + x) * 4 + 4, with: bg)
    }
}
// The sidebar: its top, its background, its foot.
copy(top, rows: 0 ..< (h - footRows), cols: 0 ..< contentLeft, to: 0)
for y in (h - footRows) ..< (outH - footRows) {
    let s = ((h - footRows - 1) * w) * 4, d = (y * w) * 4
    out.replaceSubrange(d ..< d + contentLeft * 4, with: top.data[s ..< s + contentLeft * 4])
}
copy(top, rows: (h - footRows) ..< h, cols: 0 ..< contentLeft, to: shift)

let ctx = CGContext(data: &out, width: w, height: outH, bitsPerComponent: 8, bytesPerRow: w * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[3]))
