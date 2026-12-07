import AppKit
// Jackdaw's icon: a jackdaw's head in profile, drawn as a dot matrix. Dark head, silver
// nape, short beak, and the pale eye as the brightest point.
let size: CGFloat = 1024
let out = CommandLine.arguments[1]
let rounded = CommandLine.arguments.count > 2
let ctx = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
// Work in top-left coordinates.
ctx.translateBy(x: 0, y: size); ctx.scaleBy(x: 1, y: -1)
if rounded { ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: size, height: size), cornerWidth: 224, cornerHeight: 224, transform: nil)); ctx.clip() }
ctx.setFillColor(CGColor(red: 0.039, green: 0.039, blue: 0.043, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))

// Head silhouette facing left, neck running off the bottom right.
let head = CGMutablePath()
head.move(to: CGPoint(x: 196, y: 488))                                     // beak tip
head.addCurve(to: CGPoint(x: 372, y: 400), control1: CGPoint(x: 262, y: 452), control2: CGPoint(x: 318, y: 412))
head.addCurve(to: CGPoint(x: 600, y: 286), control1: CGPoint(x: 420, y: 330), control2: CGPoint(x: 500, y: 286))
head.addCurve(to: CGPoint(x: 790, y: 420), control1: CGPoint(x: 700, y: 286), control2: CGPoint(x: 770, y: 340))
head.addCurve(to: CGPoint(x: 846, y: 760), control1: CGPoint(x: 818, y: 520), control2: CGPoint(x: 826, y: 640))
head.addLine(to: CGPoint(x: 900, y: 1024))
head.addLine(to: CGPoint(x: 470, y: 1024))
head.addCurve(to: CGPoint(x: 420, y: 640), control1: CGPoint(x: 476, y: 860), control2: CGPoint(x: 440, y: 720))
head.addCurve(to: CGPoint(x: 352, y: 540), control1: CGPoint(x: 400, y: 584), control2: CGPoint(x: 380, y: 556))
head.addCurve(to: CGPoint(x: 196, y: 488), control1: CGPoint(x: 290, y: 520), control2: CGPoint(x: 230, y: 506))
head.closeSubpath()

let eye = CGPoint(x: 452, y: 448)
let spacing: CGFloat = 24
var row = 0
var y: CGFloat = 120
while y < size + spacing {
    let offset = row % 2 == 0 ? 0 : spacing / 2
    var x: CGFloat = offset
    while x < size + spacing {
        let p = CGPoint(x: x, y: y)
        if head.contains(p) {
            let distEye = hypot(p.x - eye.x, p.y - eye.y)
            var grey: CGFloat
            let r: CGFloat = 7.5
            if distEye < 40 {
                x += spacing; continue                                        // eye drawn below
            } else if p.x < 372 && p.y > 430 && p.y < 545 {
                grey = 0.20                                                   // beak: darkest
            } else {
                // Silver nape: lighter toward the back of the head and neck.
                let t = max(0, min(1, (p.x - 560) / 240)) * max(0, min(1, (760 - p.y) / 260 + 0.35))
                grey = 0.32 + 0.50 * t
            }
            ctx.setFillColor(CGColor(red: grey, green: grey, blue: grey * 1.03, alpha: 1))
            ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
        }
        x += spacing
    }
    y += spacing * 0.866
    row += 1
}
// The eye: one pale disc with a black pupil, the brightest thing on the icon.
ctx.setFillColor(CGColor(red: 0.93, green: 0.95, blue: 0.97, alpha: 1))
ctx.fillEllipse(in: CGRect(x: eye.x - 27, y: eye.y - 27, width: 54, height: 54))
ctx.setFillColor(CGColor(red: 0.03, green: 0.03, blue: 0.03, alpha: 1))
ctx.fillEllipse(in: CGRect(x: eye.x - 10, y: eye.y - 10, width: 20, height: 20))
let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
