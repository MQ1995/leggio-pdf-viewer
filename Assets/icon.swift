import AppKit

// Draws the app icon. Usage: swift Assets/icon.swift <output folder.iconset>
// Then: iconutil -c icns <folder.iconset> -o Assets/Leggio.icns

let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [
        CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255, CGFloat(hex & 0xFF) / 255, alpha,
    ])!
}

func gradient(_ context: CGContext, _ colors: [CGColor], from: CGPoint, to: CGPoint) {
    let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
    context.drawLinearGradient(gradient, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func fill(_ context: CGContext, _ path: CGPath, _ colors: [CGColor], from: CGPoint, to: CGPoint) {
    context.saveGState()
    context.addPath(path)
    context.clip()
    gradient(context, colors, from: from, to: to)
    context.restoreGState()
}

/// Draws on a 1024-point canvas, y pointing up. `detailed` is false for the smallest sizes.
func draw(_ context: CGContext, detailed: Bool) {
    // Background, on Apple's icon grid.
    let body = rounded(CGRect(x: 100, y: 100, width: 824, height: 824), 186)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10), blur: 20, color: color(0x000000, 0.35))
    context.addPath(body)
    context.setFillColor(color(0x1D4A3D))
    context.fillPath()
    context.restoreGState()
    fill(context, body, [color(0x4B9A80), color(0x17433A)], from: CGPoint(x: 512, y: 924), to: CGPoint(x: 512, y: 100))

    context.saveGState()
    context.addPath(body)
    context.clip()

    // Stand: post and foot.
    let wood = [color(0xE9B872), color(0xB97A3C)]
    let post = CGMutablePath()
    post.addLines(between: [CGPoint(x: 482, y: 390), CGPoint(x: 542, y: 390), CGPoint(x: 552, y: 215), CGPoint(x: 472, y: 215)])
    post.closeSubpath()
    fill(context, post, [color(0xC98B4A), color(0x8F5A2A)], from: CGPoint(x: 512, y: 390), to: CGPoint(x: 512, y: 215))
    fill(context, rounded(CGRect(x: 352, y: 184, width: 320, height: 52), 26), wood,
         from: CGPoint(x: 512, y: 236), to: CGPoint(x: 512, y: 184))

    // Book. The right half mirrors the left one.
    func half(_ mirrored: Bool, _ path: (CGMutablePath, (CGFloat, CGFloat) -> CGPoint) -> Void) -> CGPath {
        let result = CGMutablePath()
        path(result) { x, y in CGPoint(x: mirrored ? 1024 - x : x, y: y) }
        return result
    }
    func page(_ mirrored: Bool, grow: CGFloat) -> CGPath {
        half(mirrored) { path, p in
            path.move(to: p(512, 418 - grow))
            path.addCurve(to: p(212 - grow, 446 - grow), control1: p(430, 470 - grow), control2: p(310, 470 - grow))
            path.addLine(to: p(212 - grow, 786 + grow))
            path.addCurve(to: p(512, 758 + grow), control1: p(310, 812 + grow), control2: p(430, 812 + grow))
            path.closeSubpath()
        }
    }
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: color(0x000000, 0.4))
    context.beginTransparencyLayer(auxiliaryInfo: nil)
    for mirrored in [false, true] {
        context.addPath(page(mirrored, grow: 18))
        context.setFillColor(color(0x8E2F2B))
        context.fillPath()
    }
    context.endTransparencyLayer()
    context.restoreGState()
    for mirrored in [false, true] {
        let outer: CGFloat = mirrored ? 812 : 212
        fill(context, page(mirrored, grow: 0), [color(0xFFFBF0), color(0xFBF2DE), color(0xD9C7A2)],
             from: CGPoint(x: outer, y: 600), to: CGPoint(x: 512, y: 600))
    }

    // Lines of text.
    if detailed {
        context.setStrokeColor(color(0x5B6B64, 0.75))
        context.setLineWidth(17)
        context.setLineCap(.round)
        for mirrored in [false, true] {
            for row in 0..<4 {
                // Lines on the right page stop before the bookmark. The last row is shorter.
                let y = 712 - CGFloat(row) * 66
                context.addPath(half(mirrored) { path, p in
                    if mirrored {
                        path.move(to: p(row == 3 ? 386 : 350, row == 3 ? y + 13 : y + 16))
                        path.addQuadCurve(to: p(458, y - 2), control: p(row == 3 ? 425 : 410, row == 3 ? y + 10 : y + 14))
                    } else if row == 3 {
                        path.move(to: p(262, y + 6))
                        path.addQuadCurve(to: p(370, y + 14), control: p(316, y + 14))
                    } else {
                        path.move(to: p(262, y + 6))
                        path.addQuadCurve(to: p(458, y - 2), control: p(370, y + 24))
                    }
                })
            }
        }
        context.strokePath()
    }

    // Bookmark.
    let ribbon = CGMutablePath()
    let left: CGFloat = detailed ? 704 : 676
    let right: CGFloat = detailed ? 766 : 776
    let middle = (left + right) / 2
    ribbon.addLines(between: [
        CGPoint(x: left, y: 822), CGPoint(x: right, y: 816), CGPoint(x: right, y: 540),
        CGPoint(x: middle, y: 582), CGPoint(x: left, y: 540),
    ])
    ribbon.closeSubpath()
    fill(context, ribbon, [color(0xF0584C), color(0xC9342C)], from: CGPoint(x: middle, y: 820), to: CGPoint(x: middle, y: 540))

    // Ledge holding the book.
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -8), blur: 16, color: color(0x000000, 0.35))
    context.addPath(rounded(CGRect(x: 188, y: 366, width: 648, height: 66), 33))
    context.setFillColor(wood[1])
    context.fillPath()
    context.restoreGState()
    fill(context, rounded(CGRect(x: 188, y: 366, width: 648, height: 66), 33), wood,
         from: CGPoint(x: 512, y: 432), to: CGPoint(x: 512, y: 366))

    context.restoreGState()
}

guard CommandLine.arguments.count == 2 else {
    print("Usage: swift Assets/icon.swift <output folder.iconset>")
    exit(1)
}
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.interpolationQuality = .high
        context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
        draw(context, detailed: pixels > 32)
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        let data = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
        try data.write(to: folder.appendingPathComponent(name))
    }
}
print("Wrote \(folder.path)")
