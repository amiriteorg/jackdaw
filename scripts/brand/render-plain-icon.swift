import AppKit
// The "Plain" alternate icon: an unremarkable utility glyph that says nothing about the app.
let out = CommandLine.arguments[1]
let ctx = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
let colors = [CGColor(red: 0.90, green: 0.90, blue: 0.92, alpha: 1), CGColor(red: 0.78, green: 0.78, blue: 0.80, alpha: 1)] as CFArray
let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 1024), end: CGPoint(x: 0, y: 0), options: [])
ctx.setStrokeColor(CGColor(red: 0.30, green: 0.30, blue: 0.32, alpha: 1))
ctx.setLineWidth(56)
ctx.strokeEllipse(in: CGRect(x: 292, y: 292, width: 440, height: 440))
ctx.setFillColor(CGColor(red: 0.30, green: 0.30, blue: 0.32, alpha: 1))
ctx.fillEllipse(in: CGRect(x: 452, y: 452, width: 120, height: 120))
let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
