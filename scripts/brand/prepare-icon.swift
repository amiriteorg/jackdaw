import AppKit

// Jackdaw's icon: a frosted-glass jackdaw on black, from the artwork in
// assets/brand/icon-source.png (2000 px, transparent ground, the glass itself partly
// transparent). Writes the App Store icon and the iOS 18 dark and tinted variants:
//
//   swift scripts/brand/prepare-icon.swift assets/brand/icon-source.png App/Assets.xcassets/AppIcon.appiconset assets/icon.png
//
// - icon-1024.png: the glass on a dark charcoal gradient, lighter at the top, fully opaque (the
//   App Store refuses an icon with transparency).
// - icon-1024-dark.png: the glass alone on a transparent ground, for the system's dark
//   backdrop.
// - icon-1024-tinted.png: the glass's luminance in grey on black, which the system tints.
// - the README image: 512 px with the home-screen corner rounding.
//
// The artwork's ground carries faint residue from its cut-out (alpha below 8 of 255); it is
// cleared so it can't show as specks on the dark backdrop.

let args = CommandLine.arguments
guard args.count == 4 else {
    print("usage: prepare-icon.swift <source.png> <appiconset dir> <readme png>")
    exit(2)
}
let source = URL(fileURLWithPath: args[1])
let iconSet = URL(fileURLWithPath: args[2])
let readme = URL(fileURLWithPath: args[3])

guard let src = CGImageSourceCreateWithURL(source as CFURL, nil),
      let art = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
    print("can't read \(source.path)")
    exit(1)
}

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
/// The background: cool charcoal at the top fading to near-black at the bottom.
let ground = CGGradient(colorsSpace: sRGB, colors: [
    CGColor(srgbRed: 52 / 255, green: 55 / 255, blue: 60 / 255, alpha: 1),
    CGColor(srgbRed: 26 / 255, green: 28 / 255, blue: 32 / 255, alpha: 1),
    CGColor(srgbRed: 11 / 255, green: 12 / 255, blue: 15 / 255, alpha: 1),
] as CFArray, locations: [0, 0.5, 1])!

/// The artwork scaled to `size`, premultiplied RGBA, with the cut-out residue cleared.
func cleanArt(size: Int) -> [UInt8] {
    var px = [UInt8](repeating: 0, count: size * size * 4)
    let ctx = CGContext(data: &px, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                        space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.draw(art, in: CGRect(x: 0, y: 0, width: size, height: size))
    for i in stride(from: 0, to: px.count, by: 4) where px[i + 3] < 8 {
        px[i] = 0; px[i + 1] = 0; px[i + 2] = 0; px[i + 3] = 0
    }
    return px
}

func write(_ image: CGImage, to url: URL) {
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .png, properties: [:]) else { fatalError("PNG encoding failed") }
    try! data.write(to: url)
    print("wrote \(url.path) (\(image.width) px, alpha: \(image.alphaInfo != .none && image.alphaInfo != .noneSkipLast))")
}

/// The clean artwork as an image.
func artImage(size: Int) -> CGImage {
    var px = cleanArt(size: size)
    let ctx = CGContext(data: &px, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                        space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    return ctx.makeImage()!
}

/// The artwork on the gradient, with no alpha channel.
func opaque(size: Int, clip: CGPath? = nil) -> CGImage {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: sRGB, bitmapInfo: clip == nil ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue)!
    if let clip { ctx.addPath(clip); ctx.clip() }
    // Core Graphics' origin is bottom left: start the light end at the top.
    ctx.drawLinearGradient(ground, start: CGPoint(x: 0, y: size), end: .zero, options: [])
    ctx.interpolationQuality = .high
    ctx.draw(artImage(size: size), in: CGRect(x: 0, y: 0, width: size, height: size))
    return ctx.makeImage()!
}

/// Grey from the composited luminance, on black, no alpha.
func tinted(size: Int) -> CGImage {
    let px = cleanArt(size: size)
    var grey = [UInt8](repeating: 0, count: size * size)
    for i in 0..<(size * size) {
        // Premultiplied over black: the stored channels are already the composite.
        let r = Double(px[i * 4]), g = Double(px[i * 4 + 1]), b = Double(px[i * 4 + 2])
        grey[i] = UInt8(max(0, min(255, (0.2126 * r + 0.7152 * g + 0.0722 * b).rounded())))
    }
    let ctx = CGContext(data: &grey, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size,
                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
    return ctx.makeImage()!
}

write(opaque(size: 1024), to: iconSet.appendingPathComponent("icon-1024.png"))
write(artImage(size: 1024), to: iconSet.appendingPathComponent("icon-1024-dark.png"))
write(tinted(size: 1024), to: iconSet.appendingPathComponent("icon-1024-tinted.png"))
let corner = CGPath(roundedRect: CGRect(x: 0, y: 0, width: 512, height: 512), cornerWidth: 112, cornerHeight: 112, transform: nil)
write(opaque(size: 512, clip: corner), to: readme)
