// Draws Air Control Lab's icon. To rebuild Sources/App/AppIcon.icns:
//   swift Tools/make-icon.swift /tmp/icon-1024.png, then sips to the iconset sizes (16 to 512, @1x and @2x)
//   and iconutil -c icns AppIcon.iconset.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Air Control Lab's icon: a phone looking down at a desk, and a fingertip touching it.
let size = 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let c = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
func rgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor { CGColor(colorSpace: space, components: [r, g, b, a])! }

// the plate: macOS's rounded square, 824 of 1024, with a soft shadow
let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
let shape = CGPath(roundedRect: plate, cornerWidth: 185, cornerHeight: 185, transform: nil)
c.saveGState()
c.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: rgb(0, 0, 0, 0.45))
c.addPath(shape); c.setFillColor(rgb(0.05, 0.06, 0.10)); c.fillPath()
c.restoreGState()
c.saveGState()
c.addPath(shape); c.clip()
let gradient = CGGradient(colorsSpace: space, colors: [rgb(0.10, 0.13, 0.24), rgb(0.035, 0.04, 0.07)] as CFArray, locations: [0, 1])!
c.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

// the desk, seen at an angle
let desk = CGMutablePath()
desk.move(to: CGPoint(x: 205, y: 250)); desk.addLine(to: CGPoint(x: 819, y: 250))
desk.addLine(to: CGPoint(x: 690, y: 560)); desk.addLine(to: CGPoint(x: 334, y: 560)); desk.closeSubpath()
c.addPath(desk); c.setFillColor(rgb(0.45, 0.6, 1.0, 0.14)); c.fillPath()
c.addPath(desk); c.setStrokeColor(rgb(0.45, 0.6, 1.0)); c.setLineWidth(14); c.setLineJoin(.round); c.strokePath()

// what the phone sees: two faint lines from its camera to the desk's near corners
let eye = CGPoint(x: 512, y: 700)
c.setStrokeColor(rgb(1, 1, 1, 0.22)); c.setLineWidth(8); c.setLineCap(.round)
for corner in [CGPoint(x: 205, y: 250), CGPoint(x: 819, y: 250)] { c.move(to: eye); c.addLine(to: corner) }
c.strokePath()

// the touch: a fingertip and its rings, flattened onto the desk
let touch = CGPoint(x: 512, y: 385)
c.setStrokeColor(rgb(0.4, 1.0, 0.55, 0.38)); c.setLineWidth(12)
c.strokeEllipse(in: CGRect(x: touch.x - 150, y: touch.y - 68, width: 300, height: 136))
c.setStrokeColor(rgb(0.4, 1.0, 0.55, 0.75)); c.setLineWidth(13)
c.strokeEllipse(in: CGRect(x: touch.x - 92, y: touch.y - 42, width: 184, height: 84))
c.setFillColor(rgb(0.4, 1.0, 0.55))
c.fillEllipse(in: CGRect(x: touch.x - 38, y: touch.y - 22, width: 76, height: 44))

// the phone, on its stand above the desk
let phone = CGRect(x: 452, y: 640, width: 120, height: 200)
c.addPath(CGPath(roundedRect: phone, cornerWidth: 26, cornerHeight: 26, transform: nil))
c.setFillColor(rgb(0.93, 0.95, 1.0)); c.fillPath()
c.setFillColor(rgb(0.06, 0.08, 0.14))
c.fillEllipse(in: CGRect(x: eye.x - 24, y: eye.y - 24, width: 48, height: 48))
c.setFillColor(rgb(0.45, 0.6, 1.0))
c.fillEllipse(in: CGRect(x: eye.x - 10, y: eye.y - 10, width: 20, height: 20))
c.restoreGState()

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, c.makeImage()!, nil)
precondition(CGImageDestinationFinalize(dest))
