import AppKit
// Jackdaw's icon: a jackdaw's head in profile as a dot matrix. What makes it a jackdaw and
// not a pigeon: a stout straight beak, a flat crown, a black cap over the face, a sharply
// bounded silver-grey nape, and the pale eye.
let size: CGFloat = 1024
let out = CommandLine.arguments[1]
let rounded = CommandLine.arguments.count > 2
let ctx = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.translateBy(x: 0, y: size); ctx.scaleBy(x: 1, y: -1)   // top-left coordinates
if rounded { ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: size, height: size), cornerWidth: 224, cornerHeight: 224, transform: nil)); ctx.clip() }
ctx.setFillColor(CGColor(red: 0.039, green: 0.039, blue: 0.043, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))

let head = CGMutablePath()
head.move(to: CGPoint(x: 110, y: 478))                                           // beak tip
head.addLine(to: CGPoint(x: 360, y: 392))                                        // straight upper mandible
head.addCurve(to: CGPoint(x: 470, y: 322), control1: CGPoint(x: 392, y: 360), control2: CGPoint(x: 420, y: 334))  // steep forehead
head.addCurve(to: CGPoint(x: 700, y: 318), control1: CGPoint(x: 540, y: 306), control2: CGPoint(x: 640, y: 302))  // flat crown
head.addCurve(to: CGPoint(x: 800, y: 440), control1: CGPoint(x: 760, y: 334), control2: CGPoint(x: 796, y: 380))  // back of head
head.addCurve(to: CGPoint(x: 930, y: 780), control1: CGPoint(x: 806, y: 560), control2: CGPoint(x: 850, y: 690))  // nape to shoulder
head.addLine(to: CGPoint(x: 1000, y: 1024))
head.addLine(to: CGPoint(x: 440, y: 1024))
head.addCurve(to: CGPoint(x: 420, y: 640), control1: CGPoint(x: 450, y: 860), control2: CGPoint(x: 446, y: 720)) // breast and throat
head.addCurve(to: CGPoint(x: 360, y: 548), control1: CGPoint(x: 404, y: 594), control2: CGPoint(x: 384, y: 562))
head.addLine(to: CGPoint(x: 110, y: 478))                                        // straight lower mandible
head.closeSubpath()

let eye = CGPoint(x: 470, y: 430)
// Silver hood: behind a line running from the crown down past the eye to the throat.
func inHood(_ p: CGPoint) -> Bool {
    let boundary = 540 + (p.y - 330) * 0.18
    return p.x > boundary
}
let spacing: CGFloat = 23
var row = 0
var y: CGFloat = 100
while y < size + spacing {
    var x: CGFloat = row % 2 == 0 ? 0 : spacing / 2
    while x < size + spacing {
        let p = CGPoint(x: x, y: y)
        defer { x += spacing }
        guard head.contains(p), hypot(p.x - eye.x, p.y - eye.y) > 38 else { continue }
        var grey: CGFloat
        if p.x < 362 {
            grey = 0.19                                                          // beak, dark but visible
        } else if inHood(p) {
            let depth = min(1, (p.x - (540 + (p.y - 330) * 0.18)) / 160)        // brightens into the nape
            // The collar fades into the dark body below the neck.
            let fade = max(0, min(1, (p.y - 680) / 260))
            grey = (0.56 + 0.26 * depth) * (1 - fade) + 0.24 * fade
        } else {
            grey = 0.25                                                          // black cap, face, throat
        }
        ctx.setFillColor(CGColor(red: grey, green: grey, blue: grey * 1.04, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: p.x - 7.5, y: p.y - 7.5, width: 15, height: 15))
    }
    y += spacing * 0.866
    row += 1
}
ctx.setFillColor(CGColor(red: 0.93, green: 0.95, blue: 0.97, alpha: 1))
ctx.fillEllipse(in: CGRect(x: eye.x - 26, y: eye.y - 26, width: 52, height: 52))
ctx.setFillColor(CGColor(red: 0.03, green: 0.03, blue: 0.03, alpha: 1))
ctx.fillEllipse(in: CGRect(x: eye.x - 9, y: eye.y - 9, width: 18, height: 18))
let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
