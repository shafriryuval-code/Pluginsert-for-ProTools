import SwiftUI

/// The logo: a connected plug, after Phosphor's "plugs-connected" icon (MIT, see README).
enum Logo {
    static let turquoise = CGColor(srgbRed: 0x2f / 255, green: 0xd9 / 255, blue: 0xc4 / 255, alpha: 1)
    static let purple = CGColor(srgbRed: 0x78 / 255, green: 0x25 / 255, blue: 0xe4 / 255, alpha: 1)
    static let white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    static let ink = CGColor(srgbRed: 0x1b / 255, green: 0x1c / 255, blue: 0x20 / 255, alpha: 1)
    /// Width of the lines on the plug's 256-point grid.
    static let line: CGFloat = 24

    static let plug: CGPath = {
        let p = CGMutablePath()
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        p.move(to: at(232, 24)); p.addLine(to: at(182.5, 73.5))      // the two cables
        p.move(to: at(24, 232)); p.addLine(to: at(73.5, 182.5))
        p.move(to: at(88, 88)); p.addLine(to: at(168, 168))          // where they meet
        p.move(to: at(108.5, 91.5))                                  // the two halves
        p.addArc(tangent1End: at(146, 54), tangent2End: at(202, 110), radius: 24)
        p.addArc(tangent1End: at(202, 110), tangent2End: at(164.5, 147.5), radius: 24)
        p.addLine(to: at(164.5, 147.5))
        p.move(to: at(91.5, 108.5))
        p.addArc(tangent1End: at(54, 146), tangent2End: at(110, 202), radius: 24)
        p.addArc(tangent1End: at(110, 202), tangent2End: at(147.5, 164.5), radius: 24)
        p.addLine(to: at(147.5, 164.5))
        return p
    }()

    /// The turquoise (or purple) tile with the plug, in a square of `size` with `margin` around it.
    static func draw(in context: CGContext, size: CGFloat, margin: CGFloat = 0, corner: CGFloat, inPurple: Bool = false) {
        let tile = CGRect(x: margin, y: margin, width: size - 2 * margin, height: size - 2 * margin)
        context.addPath(CGPath(roundedRect: tile, cornerWidth: corner, cornerHeight: corner, transform: nil))
        context.setFillColor(inPurple ? purple : turquoise)
        context.fillPath()
        let scale = tile.width * 0.72 / 256
        context.saveGState()
        context.translateBy(x: tile.midX - 128 * scale, y: tile.midY - 128 * scale)
        context.scaleBy(x: scale, y: scale)
        context.addPath(plug)
        context.setLineWidth(line)
        context.setLineCap(.round)
        context.setStrokeColor(inPurple ? white : ink)
        context.strokePath()
        context.restoreGState()
    }

    static func png(_ size: Int, margin: CGFloat = 0, corner: CGFloat, inPurple: Bool = false) -> Data {
        guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return Data() }
        context.translateBy(x: 0, y: CGFloat(size))   // the plug is drawn from the top down
        context.scaleBy(x: 1, y: -1)
        draw(in: context, size: CGFloat(size), margin: margin, corner: corner, inPurple: inPurple)
        guard let image = context.makeImage() else { return Data() }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) ?? Data()
    }
}

struct LogoView: View {
    var body: some View {
        HStack(spacing: 8) {
            Canvas { canvas, size in
                canvas.withCGContext { Logo.draw(in: $0, size: size.width, corner: size.width * 0.24, inPurple: Look.purple) }
            }
            .frame(width: 32, height: 32)
            (Text("Plug").foregroundColor(Look.text) + Text("insert").foregroundColor(slotAccent))
                .font(.system(size: 21, weight: .heavy, design: .rounded))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pluginsert")
    }
}
