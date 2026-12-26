import CoreLocation
import ImageIO
import UIKit

enum FilmRenderer {
    struct Output {
        var positive: Data
        var thumb: Data?
    }

    static func stampExport(_ jpeg: Data, like source: Data) -> Data {
        stamp(jpeg, original: source, frame: nil, recipe: nil)
    }

    static func stampExport(
        _ jpeg: Data, likeURL sourceURL: URL, useOutputDimensions: Bool = false, pairedWith secondURL: URL? = nil
    ) -> Data {
        let captured = metadata(at: sourceURL)
        let includeGPS = secondURL.map { samePlace(captured, metadata(at: $0)) } ?? true
        return writeMetadata(jpeg, captured: captured, frame: nil, recipe: nil,
                             useOutputDimensions: useOutputDimensions, includeGPS: includeGPS)
    }

    // Only carry the first fix when both prints independently identify the same place.
    static func samePlace(_ first: [CFString: Any], _ second: [CFString: Any]) -> Bool {
        func location(_ properties: [CFString: Any]) -> CLLocation? {
            let gps = dict(properties, kCGImagePropertyGPSDictionary)
            guard let lat = gps[kCGImagePropertyGPSLatitude] as? Double, (0...90).contains(lat),
                  let lon = gps[kCGImagePropertyGPSLongitude] as? Double, (0...180).contains(lon),
                  let ns = gps[kCGImagePropertyGPSLatitudeRef] as? String, ns == "N" || ns == "S",
                  let ew = gps[kCGImagePropertyGPSLongitudeRef] as? String, ew == "E" || ew == "W"
            else { return nil }
            return CLLocation(latitude: ns == "S" ? -lat : lat, longitude: ew == "W" ? -lon : lon)
        }
        guard let a = location(first), let b = location(second) else { return false }
        return a.distance(from: b) <= 100
    }

    static func metadata(at url: URL) -> [CFString: Any] {
        guard let source = CGImageSourceCreateWithURL(
            url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary
        ) else { return [:] }
        return (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
    }

    static func containsGPS(_ urls: [URL]) -> Bool {
        urls.contains { metadata(at: $0)[kCGImagePropertyGPSDictionary] != nil }
    }

    // Run after composition so the original-JPEG shortcut is covered too.
    // Never fall back to the tagged bytes if the metadata copy fails.
    static func removingGPS(_ jpeg: Data) -> Data? {
        let output = NSMutableData()
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil) else { return nil }
        var options: [CFString: Any] = [kCGImageMetadataShouldExcludeGPS: true, kCGImageMetadataShouldExcludeXMP: true]
        // Without an explicit metadata source ImageIO can drop the capture date as well.
        options[kCGImageDestinationMetadata] = CGImageSourceCopyMetadataAtIndex(source, 0, nil)
        guard let type = CGImageSourceGetType(source), type as String == "public.jpeg",
              let destination = CGImageDestinationCreateWithData(output, type, 1, nil),
              CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, nil),
              let result = CGImageSourceCreateWithData(output, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(result, 0, nil) as? [CFString: Any],
              properties[kCGImagePropertyGPSDictionary] == nil else { return nil }
        return output as Data
    }

    static func stamp(_ jpeg: Data, original: Data, frame: Frame?, recipe: FilmRecipe?) -> Data {
        let captured = CGImageSourceCreateWithData(original as CFData, nil).flatMap {
            CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any]
        } ?? [:]
        return writeMetadata(jpeg, captured: captured, frame: frame, recipe: recipe)
    }

    private static func writeMetadata(
        _ jpeg: Data, captured: [CFString: Any], frame: Frame?, recipe: FilmRecipe?,
        useOutputDimensions: Bool = false, includeGPS: Bool = true
    ) -> Data {
        guard let src = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let uti = CGImageSourceGetType(src) else { return jpeg }
        var all = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]) ?? [:]
        if let point = frame?.position, (-90...90).contains(point.latitude),
           (-180...180).contains(point.longitude) {
            all[kCGImagePropertyGPSDictionary] = [
                kCGImagePropertyGPSLatitude: abs(point.latitude),
                kCGImagePropertyGPSLatitudeRef: point.latitude < 0 ? "S" : "N",
                kCGImagePropertyGPSLongitude: abs(point.longitude),
                kCGImagePropertyGPSLongitudeRef: point.longitude < 0 ? "W" : "E"
            ] as [CFString: Any]
        } else if includeGPS {
            all[kCGImagePropertyGPSDictionary] = captured[kCGImagePropertyGPSDictionary] ?? kCFNull
        } else {
            all[kCGImagePropertyGPSDictionary] = kCFNull
        }
        merge(&all, captured, kCGImagePropertyMakerAppleDictionary)
        merge(&all, captured, kCGImagePropertyIPTCDictionary)
        merge(&all, captured, kCGImagePropertyExifAuxDictionary)
        var exif = dict(all, kCGImagePropertyExifDictionary)
        merge(&exif, dict(captured, kCGImagePropertyExifDictionary))
        if exif[kCGImagePropertyExifISOSpeedRatings] == nil, let iso = frame?.iso,
           iso.isFinite, iso > 0, iso < Float(Int32.max) {
            exif[kCGImagePropertyExifISOSpeedRatings] = [Int(iso.rounded())]
        }
        if exif[kCGImagePropertyExifExposureTime] == nil, let shutter = frame?.shutter,
           shutter.isFinite, shutter > 0 {
            exif[kCGImagePropertyExifExposureTime] = shutter
        }
        // Frame.lens is normalized focus position, not an f-number. Preserve the
        // captured aperture metadata; do not invent an aperture when it is absent.
        if let shotAt = frame?.shotAt {
            let shot = stampDate.string(from: shotAt)
            if exif[kCGImagePropertyExifDateTimeOriginal] == nil {
                exif[kCGImagePropertyExifDateTimeOriginal] = shot
            }
            if exif[kCGImagePropertyExifDateTimeDigitized] == nil {
                exif[kCGImagePropertyExifDateTimeDigitized] = shot
            }
        }
        if let recipe {
            exif[kCGImagePropertyExifUserComment] = recipe.name
        }
        if useOutputDimensions {
            exif[kCGImagePropertyExifPixelXDimension] = all[kCGImagePropertyPixelWidth]
            exif[kCGImagePropertyExifPixelYDimension] = all[kCGImagePropertyPixelHeight]
        }
        all[kCGImagePropertyExifDictionary] = exif
        var tiff = dict(all, kCGImagePropertyTIFFDictionary)
        merge(&tiff, dict(captured, kCGImagePropertyTIFFDictionary))
        tiff[kCGImagePropertyTIFFSoftware] = "HALF CAM"
        if let recipe {
            tiff[kCGImagePropertyTIFFImageDescription] = recipe.name
        }
        if tiff[kCGImagePropertyTIFFDateTime] == nil, let shotAt = frame?.shotAt {
            tiff[kCGImagePropertyTIFFDateTime] = stampDate.string(from: shotAt)
        }
        if useOutputDimensions {
            tiff[kCGImagePropertyTIFFOrientation] = 1
        }
        all[kCGImagePropertyTIFFDictionary] = tiff
        all[kCGImagePropertyOrientation] = 1
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, uti, 1, nil) else { return jpeg }
        CGImageDestinationAddImageFromSource(dest, src, 0, all as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return jpeg }
        return out as Data
    }

    private static let stampDate: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy:MM:dd HH:mm:ss"
        fmt.locale = Locale(identifier: "en_US_POSIX")
        return fmt
    }()

    private static func dict(_ props: [CFString: Any], _ key: CFString) -> [CFString: Any] {
        props[key] as? [CFString: Any] ?? [:]
    }

    private static func merge(_ dest: inout [CFString: Any], _ src: [CFString: Any]) {
        for (key, value) in src where dest[key] == nil {
            dest[key] = value
        }
    }

    private static func merge(_ dest: inout [CFString: Any], _ src: [CFString: Any], _ key: CFString) {
        let extra = dict(src, key)
        guard !extra.isEmpty else { return }
        var current = dict(dest, key)
        merge(&current, extra)
        dest[key] = current
    }
}
