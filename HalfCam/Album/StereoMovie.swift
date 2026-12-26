import AVFoundation
import ImageIO
import UniformTypeIdentifiers

enum StereoMovie {
    static let sequence = [0, 1, 2, 3, 2, 1]
    static func fps(_ speed: Int) -> Int { [4, 6, 8][min(2, max(0, speed))] }

    static func image(_ frames: [CGImage], to url: URL, speed: Int, liveID: String? = nil) throws {
        let gif = url.pathExtension == "gif"
        let order = gif ? sequence : [0]
        guard (gif ? frames.count == 4 : !frames.isEmpty), let dst = CGImageDestinationCreateWithURL(
            url as CFURL, (gif ? UTType.gif : UTType.jpeg).identifier as CFString, order.count, nil) else {
            throw StereoError.encode
        }
        if gif {
            CGImageDestinationSetProperties(dst, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        }
        for i in order {
            var options: [CFString: Any] = [:]
            if !gif { options[kCGImageDestinationLossyCompressionQuality] = 0.98 }
            if let liveID { options[kCGImagePropertyMakerAppleDictionary] = ["17": liveID] }
            if gif { options[kCGImagePropertyGIFDictionary] = [kCGImagePropertyGIFDelayTime: 1.0 / Double(fps(speed))] }
            CGImageDestinationAddImage(dst, frames[i], options as CFDictionary)
        }
        guard CGImageDestinationFinalize(dst) else { throw StereoError.encode }
    }

    private static func metadata(_ writer: AVAssetWriter, id: String) throws -> AVAssetWriterInputMetadataAdaptor {
        let identifier = AVMutableMetadataItem()
        identifier.identifier = .quickTimeMetadataContentIdentifier
        identifier.dataType = kCMMetadataBaseDataType_UTF8 as String
        identifier.value = id as NSString
        writer.metadata = [identifier]
        let spec = [kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: "mdta/com.apple.quicktime.still-image-time",
                    kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String: kCMMetadataBaseDataType_SInt8 as String]
        var desc: CMFormatDescription?
        guard CMMetadataFormatDescriptionCreateWithMetadataSpecifications(allocator: kCFAllocatorDefault,
            metadataType: kCMMetadataFormatType_Boxed, metadataSpecifications: [spec] as CFArray,
            formatDescriptionOut: &desc) == noErr, let desc else { throw StereoError.encode }
        let input = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: desc)
        guard writer.canAdd(input) else { throw writer.error ?? StereoError.encode }
        let adapter = AVAssetWriterInputMetadataAdaptor(assetWriterInput: input)
        writer.add(input)
        return adapter
    }

    static func write(_ frames: [CGImage], to url: URL, speed: Int, liveID: String?) async throws {
        guard frames.count == 4, let first = frames.first else { throw StereoError.encode }
        let rate = fps(speed)
        let count = liveID == nil ? 96 : 2 * sequence.count * 24 / rate
        try await writeFrames(to: url, width: first.width, height: first.height, count: count, liveID: liveID,
                              indexAt: { sequence[$0 * rate / 24 % sequence.count] },
                              imageAt: { frames[$0] })
    }

    // Repeated holds share one buffer. A turn streams frames instead of retaining a bitmap per tick.
    static func writeFrames(to url: URL, width: Int, height: Int, count: Int, liveID: String? = nil,
                            indexAt: (Int) -> Int, imageAt: (Int) throws -> CGImage) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: liveID == nil ? .mp4 : .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 20_000_000, AVVideoAllowFrameReorderingKey: false]
        ])
        guard writer.canAdd(input) else { throw writer.error ?? StereoError.encode }
        let adapter = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ])
        writer.add(input)
        let timed = try liveID.map { try metadata(writer, id: $0) }
        guard writer.startWriting() else { throw writer.error ?? StereoError.encode }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        let midpoint = count / 2
        if let timed {
            let marker = AVMutableMetadataItem()
            marker.keySpace = .quickTimeMetadata
            marker.key = "com.apple.quicktime.still-image-time" as NSString
            marker.dataType = kCMMetadataBaseDataType_SInt8 as String
            marker.value = NSNumber(value: Int8(0))
            let range = CMTimeRange(start: CMTime(value: Int64(midpoint), timescale: 24), duration: CMTime(value: 1, timescale: 24))
            guard timed.append(AVTimedMetadataGroup(items: [marker], timeRange: range)) else { throw writer.error ?? StereoError.encode }
            timed.assetWriterInput.markAsFinished()
        }
        guard let pool = adapter.pixelBufferPool else { throw writer.error ?? StereoError.encode }
        var last = -1
        var buffer: CVPixelBuffer?
        for n in 0..<count {
            try Task.checkCancellation()
            let deadline = ContinuousClock.now.advanced(by: .seconds(15))
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, ContinuousClock.now < deadline else { throw writer.error ?? StereoError.encode }
                try await Task.sleep(for: .milliseconds(5))
            }
            let index = indexAt(n)
            if index != last {
                buffer = try autoreleasepool { try pixelBuffer(imageAt(index), pool: pool) }
                last = index
            }
            guard let buffer, adapter.append(buffer, withPresentationTime: CMTime(value: Int64(n), timescale: 24)) else {
                throw writer.error ?? StereoError.encode
            }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: Int64(count), timescale: 24))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? StereoError.encode }
    }

    private static func pixelBuffer(_ image: CGImage, pool: CVPixelBufferPool) throws -> CVPixelBuffer {
        var result: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &result) == kCVReturnSuccess, let result,
              CVPixelBufferLockBaseAddress(result, []) == kCVReturnSuccess else { throw StereoError.encode }
        defer { CVPixelBufferUnlockBaseAddress(result, []) }
        let flags = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let base = CVPixelBufferGetBaseAddress(result),
              let ctx = CGContext(data: base, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(result), space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: flags)
        else { throw StereoError.encode }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return result
    }
}
