// swift scripts/mark_ii_icon.swift [output folder]
// AppIcon.png is the approved master. Derive appearances without redrawing the artwork.
import Foundation
import CoreGraphics
import ImageIO

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let catalog = root.appendingPathComponent("HalfCam/Assets.xcassets/AppIcon.appiconset")
let folder = CommandLine.arguments.dropFirst().first.map { URL(fileURLWithPath: $0) } ?? catalog
let master = catalog.appendingPathComponent("AppIcon.png")
let source = CGImageSourceCreateWithURL(master as CFURL, nil)!
let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
let size = 1024
precondition(image.width == size && image.height == size && [.none, .noneSkipLast, .noneSkipFirst].contains(image.alphaInfo))
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                        bytesPerRow: size * 4, space: space,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
let pixels = context.data!.assumingMemoryBound(to: UInt8.self)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
if folder.standardizedFileURL.path != catalog.standardizedFileURL.path {
    try Data(contentsOf: master).write(to: folder.appendingPathComponent("AppIcon.png"), options: .atomic)
}
for kind in ["Dark", "Tinted"] {
    var data = Data(capacity: size * size * 3)
    for i in stride(from: 0, to: size * size * 4, by: 4) {
        var c = SIMD3(Double(pixels[i]), Double(pixels[i+1]), Double(pixels[i+2]))
        if kind == "Tinted" {
            c = SIMD3(repeating: c.x*0.28 + c.y*0.60 + c.z*0.12)
        } else {
            // Dim neutral metal more than the saturated amber lamp and shutter.
            let chroma = (c.max() - c.min()) / 255
            c *= 0.61 + 0.37 * chroma
        }
        for channel in 0..<3 { data.append(UInt8(clamping: Int(c[channel].rounded()))) }
    }
    let output = CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 24,
                         bytesPerRow: size * 3, space: space, bitmapInfo: CGBitmapInfo(rawValue: 0),
                         provider: CGDataProvider(data: data as CFData)!, decode: nil,
                         shouldInterpolate: true, intent: .defaultIntent)!
    let dst = CGImageDestinationCreateWithURL(folder.appendingPathComponent(kind+".png") as CFURL,
                                              "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dst, output, nil)
    guard CGImageDestinationFinalize(dst) else { fatalError("Cannot write \(kind).png") }
}
