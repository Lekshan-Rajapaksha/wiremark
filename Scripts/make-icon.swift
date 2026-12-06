import AppKit
import Foundation

let destination = URL(fileURLWithPath: CommandLine.arguments[1])
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func render(size: Int) throws -> Data {
    let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(size) / 1024
    context.scaleBy(x: scale, y: scale)
    let rounded = CGPath(roundedRect: CGRect(x: 83, y: 83, width: 858, height: 858),
                         cornerWidth: 194, cornerHeight: 194, transform: nil)
    context.addPath(rounded)
    context.clip()
    let colors = [
        CGColor(srgbRed: 0.14, green: 0.28, blue: 0.29, alpha: 1),
        CGColor(srgbRed: 0.05, green: 0.09, blue: 0.12, alpha: 1)
    ]
    let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: [0, 1])!
    context.drawLinearGradient(gradient, start: CGPoint(x: 145, y: 940), end: CGPoint(x: 890, y: 83),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])

    context.setLineWidth(4)
    context.setStrokeColor(CGColor(srgbRed: 0.34, green: 0.63, blue: 0.58, alpha: 0.27))
    for line in [340, 450, 560, 670] {
        context.move(to: CGPoint(x: 187, y: line))
        context.addLine(to: CGPoint(x: 837, y: line))
        context.strokePath()
    }

    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.setLineWidth(48)
    context.setStrokeColor(CGColor(srgbRed: 0.45, green: 0.90, blue: 0.71, alpha: 1))
    context.addLines(between: [
        CGPoint(x: 203, y: 418), CGPoint(x: 319, y: 418), CGPoint(x: 410, y: 600),
        CGPoint(x: 514, y: 367), CGPoint(x: 620, y: 676), CGPoint(x: 711, y: 497), CGPoint(x: 815, y: 497)
    ])
    context.strokePath()

    context.setLineWidth(18)
    context.setStrokeColor(CGColor(srgbRed: 0.98, green: 0.74, blue: 0.51, alpha: 0.95))
    context.addLines(between: [
        CGPoint(x: 203, y: 306), CGPoint(x: 312, y: 306), CGPoint(x: 381, y: 349),
        CGPoint(x: 438, y: 299), CGPoint(x: 608, y: 299), CGPoint(x: 693, y: 364), CGPoint(x: 815, y: 364)
    ])
    context.strokePath()

    let representation = NSBitmapImageRep(cgImage: context.makeImage()!)
    return representation.representation(using: .png, properties: [:])!
}

func lengthField(_ byteCount: Int) -> Data {
    var encoded = UInt32(byteCount).bigEndian
    return withUnsafeBytes(of: &encoded) { Data($0) }
}

// ICNS stores each PNG as a typed block with a big-endian length.
let renditions = [("icp4", 16), ("icp5", 32), ("icp6", 64), ("ic07", 128),
                  ("ic08", 256), ("ic09", 512), ("ic10", 1024)]
if destination.pathExtension == "png" {
    try render(size: 256).write(to: destination)
} else {
    var blocks = Data()
    for (type, size) in renditions {
        let png = try render(size: size)
        blocks.append(Data(type.utf8))
        blocks.append(lengthField(png.count + 8))
        blocks.append(png)
    }
    var icon = Data("icns".utf8)
    icon.append(lengthField(blocks.count + 8))
    icon.append(blocks)
    try icon.write(to: destination)
}
