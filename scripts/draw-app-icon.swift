import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum IconError: Error {
    case invalidArguments, renderFailed, writeFailed
}

func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, alpha: CGFloat = 1) -> CGColor {
    CGColor(red: red, green: green, blue: blue, alpha: alpha)
}

func drawIcon(size: Int) throws -> CGImage {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw IconError.renderFailed
    }
    let scale = CGFloat(size) / 1024
    context.scaleBy(x: scale, y: scale)

    let body = CGPath(roundedRect: CGRect(x: 106, y: 106, width: 812, height: 812),
                      cornerWidth: 176, cornerHeight: 176, transform: nil)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -14), blur: 26, color: color(0.12, 0.16, 0.23, alpha: 0.24))
    context.setFillColor(color(1, 1, 1))
    context.addPath(body)
    context.fillPath()
    context.restoreGState()
    context.setStrokeColor(color(0.85, 0.88, 0.91))
    context.setLineWidth(5)
    context.addPath(body)
    context.strokePath()

    let cat = CGMutablePath()
    cat.move(to: CGPoint(x: 512, y: 357))
    cat.addCurve(to: CGPoint(x: 246, y: 506), control1: CGPoint(x: 337, y: 357), control2: CGPoint(x: 246, y: 400))
    cat.addQuadCurve(to: CGPoint(x: 287, y: 642), control: CGPoint(x: 246, y: 581))
    cat.addLine(to: CGPoint(x: 292, y: 759))
    cat.addQuadCurve(to: CGPoint(x: 330, y: 776), control: CGPoint(x: 295, y: 789))
    cat.addLine(to: CGPoint(x: 422, y: 708))
    cat.addQuadCurve(to: CGPoint(x: 602, y: 708), control: CGPoint(x: 512, y: 730))
    cat.addLine(to: CGPoint(x: 694, y: 776))
    cat.addQuadCurve(to: CGPoint(x: 732, y: 759), control: CGPoint(x: 729, y: 789))
    cat.addLine(to: CGPoint(x: 737, y: 642))
    cat.addQuadCurve(to: CGPoint(x: 778, y: 506), control: CGPoint(x: 778, y: 581))
    cat.addCurve(to: CGPoint(x: 512, y: 357), control1: CGPoint(x: 778, y: 400), control2: CGPoint(x: 687, y: 357))
    cat.closeSubpath()
    context.setFillColor(color(0.15, 0.19, 0.28))
    context.addPath(cat)
    context.fillPath()

    context.setFillColor(color(1, 1, 1))
    for x: CGFloat in [388, 568] {
        context.fillEllipse(in: CGRect(x: x, y: 518, width: 68, height: 82))
    }
    let muzzle = CGMutablePath()
    muzzle.move(to: CGPoint(x: 468, y: 464))
    muzzle.addQuadCurve(to: CGPoint(x: 512, y: 470), control: CGPoint(x: 494, y: 434))
    muzzle.addQuadCurve(to: CGPoint(x: 556, y: 464), control: CGPoint(x: 530, y: 434))
    context.setStrokeColor(color(0.76, 0.81, 0.90))
    context.setLineCap(.round)
    context.setLineWidth(17)
    context.addPath(muzzle)
    context.strokePath()

    let lights: [(CGFloat, CGColor)] = [
        (393, color(0.14, 0.56, 0.93)), (512, color(0.08, 0.67, 0.44)), (631, color(0.96, 0.54, 0.21))
    ]
    for (x, fill) in lights {
        context.setFillColor(fill)
        context.fillEllipse(in: CGRect(x: x - 34, y: 237, width: 68, height: 68))
    }
    guard let image = context.makeImage() else { throw IconError.renderFailed }
    return image
}

guard CommandLine.arguments.count == 2 else { throw IconError.invalidArguments }
let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
for pointSize in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 2 ? "@2x" : ""
        let path = folder.appendingPathComponent("icon_\(pointSize)x\(pointSize)\(suffix).png")
        let image = try drawIcon(size: pointSize * scale)
        guard let destination = CGImageDestinationCreateWithURL(path as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw IconError.writeFailed
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw IconError.writeFailed }
    }
}
