import Compression
import CoreML
import CryptoKit
import ImageIO
import Metal
import Vision

enum StereoError: Error { case download, model, image, render, encode, permission }

enum StereoProgress: Equatable, Sendable {
    case downloading(Int64), verifying, compiling, rendering
}

private final class StereoDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let receive: @Sendable (Int64) -> Void
    private let destination: URL
    // Delegate callbacks run on the session's serial queue.
    private var failure: Error?
    private let completion: AsyncThrowingStream<Void, Error>.Continuation

    init(destination: URL, completion: AsyncThrowingStream<Void, Error>.Continuation,
         receive: @escaping @Sendable (Int64) -> Void) {
        self.destination = destination
        self.completion = completion
        self.receive = receive
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > StereoModel.archiveSize { downloadTask.cancel(); return }
        // Limit UI work to one update per tenth of a megabyte.
        if totalBytesWritten / 100_000 != (totalBytesWritten - bytesWritten) / 100_000 {
            receive(totalBytesWritten)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        do {
            guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200,
                  try location.resourceValues(forKeys: [.fileSizeKey]).fileSize == Int(StereoModel.archiveSize)
            else { throw StereoError.download }
            try FileManager.default.moveItem(at: location, to: destination)
            receive(StereoModel.archiveSize)
        } catch { failure = error }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = failure ?? error { completion.finish(throwing: error) }
        else { completion.finish() }
    }
}

/// Apple's pinned FP16 package. Never parse paths or lengths from untrusted ZIP headers.
enum StereoModel {
    static var location: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Stereo-v1/Depth.mlmodelc")
    }
    static var installed: Bool { FileManager.default.fileExists(atPath: location.path) }

    static let archiveSize: Int64 = 45_828_566
    typealias Report = @Sendable (StereoProgress) -> Void

    static func install(report: @escaping Report) async throws {
        guard !installed else { return }
        guard let url = URL(string: "https://ml-assets.apple.com/coreml/models/Image/DepthEstimation/DepthAnything/DepthAnythingV2SmallF16.mlpackage.zip") else { throw StereoError.download }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 300
        let zip = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".zip")
        defer { try? FileManager.default.removeItem(at: zip) }
        report(.downloading(0))
        let (finished, completion) = AsyncThrowingStream<Void, Error>.makeStream()
        let delegate = StereoDownload(destination: zip, completion: completion) { report(.downloading($0)) }
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: url)
        // Wait for the last delegate callback even on cancellation. Otherwise
        // the temporary file could arrive after the defer above removes it.
        let completionTask = Task {
            for try await _ in finished {}
        }
        task.resume()
        try await withTaskCancellationHandler {
            try await completionTask.value
        } onCancel: { task.cancel() }
        try Task.checkCancellation()
        try await compile(zip, to: location, report: report)
    }

    static func compile(_ zip: URL, to destination: URL, report: Report = { _ in }) async throws {
        let fm = FileManager.default
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mlpackage")
        defer { try? fm.removeItem(at: folder) }
        try Task.checkCancellation()
        report(.verifying)
        try unpack(zip, to: folder)
        try Task.checkCancellation()
        report(.compiling)
        let compiled = try await MLModel.compileModel(at: folder)
        defer { try? fm.removeItem(at: compiled) }
        try Task.checkCancellation()
        var root = destination.deletingLastPathComponent()
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        if !fm.fileExists(atPath: destination.path) { try fm.moveItem(at: compiled, to: destination) }
    }

    private static func unpack(_ zip: URL, to folder: URL) throws {
        guard try zip.resourceValues(forKeys: [.fileSizeKey]).fileSize == Int(archiveSize) else { throw StereoError.download }
        let bytes = try Data(contentsOf: zip, options: .mappedIfSafe)
        guard bytes.count == Int(archiveSize),
              SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() ==
                "8e875979ec82fa46f292468a7567a520b2aa07c41008c32141f3396da05a4067" else { throw StereoError.download }
        // Deflate payload ranges correspond only to the digest above.
        for (path, start, length, size) in [
            ("Manifest.json", 499, 254, 617),
            ("Data/com.apple.CoreML/model.mlmodel", 2196, 39370, 399433),
            ("Data/com.apple.CoreML/weights/weight.bin", 41974, 45784362, 49419072)
        ] {
            try Task.checkCancellation()
            let url = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var data = Data(count: size)
            let count = data.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
                bytes.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
                    compression_decode_buffer(dst.baseAddress!.assumingMemoryBound(to: UInt8.self), size,
                        src.baseAddress!.advanced(by: start).assumingMemoryBound(to: UInt8.self), length, nil, COMPRESSION_ZLIB)
                }
            }
            guard count == size else { throw StereoError.download }
            try data.write(to: url)
        }
    }
}

struct StereoDepth: Sendable {
    let width: Int
    let height: Int
    let pixels: [Float]
    let baseline: Float

    // Use the same cropped coordinates in preview and every export size.
    // A small median rejects isolated bad estimates without averaging across a silhouette.
    func motion(focus: CGPoint, strength: Int) -> (pivot: Float, span: Float, curve: Float) {
        let x = Int((0.05 + 0.9 * min(1, max(0, focus.x))) * CGFloat(width))
        let y = Int((0.05 + 0.9 * min(1, max(0, focus.y))) * CGFloat(height))
        var patch = [Float]()
        for row in max(0, y - 2)...min(height - 1, y + 2) {
            for col in max(0, x - 2)...min(width - 1, x + 2) {
                patch.append(pixels[row * width + col])
            }
        }
        patch.sort()
        let center = pixels[y * width + x]
        let layer = patch.filter { abs($0 - center) <= 0.055 }
        let pivot = layer.count >= 5 ? layer[layer.count / 2] : patch[patch.count / 2]

        // Limit the travel of most of the frame, ignoring tiny depth outliers.
        var distances = [Float]()
        for row in stride(from: height / 20, to: height - height / 20, by: 6) {
            for col in stride(from: width / 20, to: width - width / 20, by: 6) {
                distances.append(abs(pixels[row * width + col] - pivot))
            }
        }
        distances.sort()
        let extent = distances[distances.count * 9 / 10]
        // A monotone shoulder preserves subtle relief near focus while bounding
        // distant layers. At standard strength the 90th percentile travels
        // at most 15.36 px at 432 px width. Stay inside the 5% crop at all strengths.
        let scale = [Float(0.58), 1, 1.35][max(0, min(2, strength))]
        let span = min(0.049, min(0.043, baseline * 1.14) * scale)
        let curve = max(0, span / (0.016 * scale) - 1 / max(0.01, extent))
        return (pivot, span, curve)
    }

    // Keep a soft, narrow focus band. A broad lock flattens subtle depth
    // on the subject, especially on small objects in front of distant scenery.
    static func disparity(_ z: Float, pivot: Float, curve: Float) -> Float {
        let delta = z - pivot
        let t = min(1, abs(delta) / 0.04)
        let gain = 0.62 + 0.38 * t * t * (3 - 2 * t)
        return pivot + gain * delta / (1 + curve * abs(delta))
    }

    // Refine discontinuities once, guided by the source at depth-map resolution.
    // Do not imprint image texture onto smooth surfaces.
    static func refine(_ values: [Float], width w: Int, height h: Int, image: CGImage) throws -> [Float] {
        guard w > 6, h > 6,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return values }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        defer { withExtendedLifetime(ctx) {} }
        var result = values
        for y in 3..<(h - 3) {
            try Task.checkCancellation()
            for x in 3..<(w - 3) {
                let i = y * w + x
                let contrast = max(abs(values[i-3] - values[i+3]), abs(values[i-3*w] - values[i+3*w]))
                guard contrast > 0.08 else { continue }
                var sum: Float = 0, weight: Float = 0
                for dy in -2...2 {
                    for dx in -2...2 {
                        let j = i + dy * w + dx
                        let r = Float(bytes[i*4]) - Float(bytes[j*4])
                        let g = Float(bytes[i*4+1]) - Float(bytes[j*4+1])
                        let b = Float(bytes[i*4+2]) - Float(bytes[j*4+2])
                        let color = (r*r + g*g + b*b) / 1200
                        let k = 1 / (1 + color*color + Float(dx*dx + dy*dy) * 0.12)
                        sum += k * values[j]
                        weight += k
                    }
                }
                let blend = min(1, (contrast - 0.08) * 4)
                result[i] += (sum / weight - values[i]) * blend
            }
        }
        return result
    }

    static func estimate(_ image: CGImage, using url: URL = StereoModel.location) throws -> StereoDepth {
        let config = MLModelConfiguration()
        #if targetEnvironment(simulator)
        config.computeUnits = .cpuOnly
        #endif
        guard let model = try? MLModel(contentsOf: url, configuration: config),
              let constraint = model.modelDescription.inputDescriptionsByName["image"]?.imageConstraint else {
            throw StereoError.model
        }
        let input = try MLFeatureValue(cgImage: image, constraint: constraint, options: [.cropAndScale: VNImageCropAndScaleOption.scaleFill.rawValue])
        let result = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": input]))
        guard let buffer = result.featureValue(for: "depth")?.imageBufferValue,
              CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_OneComponent16Half,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { throw StereoError.model }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        guard let base = CVPixelBufferGetBaseAddress(buffer), w > 0, h > 0 else { throw StereoError.model }
        var values = [Float]()
        values.reserveCapacity(w * h)
        for y in 0..<h {
            let row = base.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer)).assumingMemoryBound(to: Float16.self)
            for x in 0..<w { values.append(row[x].isFinite ? Float(row[x]) : 0) }
        }
        let sorted = values.sorted()
        let near = sorted[values.count * 99 / 100], far = sorted[values.count / 100]
        let range = max(near - far, 0.001)
        var edges = 0
        for i in values.indices {
            values[i] = min(1, max(0, (values[i] - far) / range))
            if i % w > 0 && abs(values[i] - values[i-1]) > 0.09 { edges += 1 }
        }
        // Reduce travel on flat scenes and finely interrupted silhouettes.
        let spread = min(1, range / max(0.01, abs(near) * 0.5))
        let travel = 0.0432 * spread / (1 + 28 * Float(edges) / Float(values.count))
        return StereoDepth(width: w, height: h, pixels: try refine(values, width: w, height: h, image: image),
                           baseline: travel)
    }
}

/// Serialize depth inference and GPU submissions. Keep just one depth map per open frame.
actor StereoEngine {
    static let shared = StereoEngine()
    private var pipeline: MTLComputePipelineState?

    func prepare(source: URL) throws -> StereoDepth {
        try autoreleasepool { try StereoDepth.estimate(read(source, maxSide: 960)) }
    }

    private func read(_ url: URL, maxSide: Int) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetStatus(source) == .statusComplete,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxSide
              ] as CFDictionary) else { throw StereoError.image }
        return image
    }

    func render(_ source: URL, depth: StereoDepth, focus: CGPoint, strength: Int, width: Int) throws -> [CGImage] {
        try Task.checkCancellation()
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw StereoError.render }
        if pipeline == nil {
            let library = try device.makeLibrary(source: Self.shader, options: nil)
            guard let fn = library.makeFunction(name: "stereo") else { throw StereoError.render }
            pipeline = try device.makeComputePipelineState(function: fn)
        }
        guard let pipeline else { throw StereoError.render }
        let h = width * 4 / 3
        let image = try read(source, maxSide: h)
        let color = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let flags = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(data: nil, width: width, height: h, bitsPerComponent: 8,
                                  bytesPerRow: width * 4, space: color, bitmapInfo: flags),
              let bytes = ctx.data else { throw StereoError.render }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: h))
        func texture(_ format: MTLPixelFormat, _ w: Int, _ h: Int, write: Bool = false) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
            d.storageMode = .shared
            d.usage = write ? .shaderWrite : .shaderRead
            guard let texture = device.makeTexture(descriptor: d) else { throw StereoError.render }
            return texture
        }
        let src = try texture(.rgba8Unorm, width, h)
        let dst = try texture(.rgba8Unorm, width, h, write: true)
        let map = try texture(.r32Float, depth.width, depth.height)
        let region = MTLRegionMake2D(0, 0, width, h)
        src.replace(region: region, mipmapLevel: 0, withBytes: bytes, bytesPerRow: width * 4)
        let (pivot, span, curve) = depth.motion(focus: focus, strength: strength)
        let disparity = depth.pixels.map { StereoDepth.disparity($0, pivot: pivot, curve: curve) }
        disparity.withUnsafeBytes {
            map.replace(region: MTLRegionMake2D(0, 0, depth.width, depth.height), mipmapLevel: 0,
                        withBytes: $0.baseAddress!, bytesPerRow: depth.width * 4)
        }
        // Slightly shorter steps at the reversals; keep all four distinct views.
        let offsets: [Float] = [-1, -0.40, 0.40, 1]
        return try (0..<4).map { i in
            try Task.checkCancellation()
            guard let cmd = queue.makeCommandBuffer(), let enc = cmd.makeComputeCommandEncoder() else { throw StereoError.render }
            enc.setComputePipelineState(pipeline)
            enc.setTexture(src, index: 0)
            enc.setTexture(map, index: 1)
            enc.setTexture(dst, index: 2)
            var params = SIMD2<Float>(pivot, span * offsets[i])
            enc.setBytes(&params, length: MemoryLayout.size(ofValue: params), index: 0)
            enc.dispatchThreadgroups(MTLSize(width: (width+7)/8, height: (h+7)/8, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
            enc.endEncoding()
            cmd.commit()
            cmd.waitUntilCompleted()
            guard cmd.status == .completed else { throw StereoError.render }
            dst.getBytes(bytes, bytesPerRow: width * 4, from: region, mipmapLevel: 0)
            guard let frame = ctx.makeImage() else { throw StereoError.render }
            return frame
        }
    }

    // Trace near to far so foreground wins at occlusions. For disoccluded
    // pixels extend the farther surface rather than smearing the subject.
    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    kernel void stereo(texture2d<float> photo [[texture(0)]], texture2d<float> depth [[texture(1)]],
                       texture2d<float, access::write> out [[texture(2)]],
                       constant float2 &p [[buffer(0)]], uint2 id [[thread_position_in_grid]]) {
        if (id.x >= out.get_width() || id.y >= out.get_height()) return;
        constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 uv = 0.05f + 0.9f * (float2(id)+0.5f) / float2(out.get_width(),out.get_height());
        float z = 1.0f, prev = 1.0f;
        for(int k=0;k<=32;k++){
            float t = 1.0f - float(k)/32.0f;
            float d = depth.sample(s,uv+float2((p.x-t)*p.y,0)).r;
            if(d >= t){
                float a = t, b = prev;
                for(int j=0;j<5;j++){
                    float mid = (a+b)*0.5f;
                    if(depth.sample(s,uv+float2((p.x-mid)*p.y,0)).r >= mid) a=mid;
                    else b=mid;
                }
                z=a; break;
            }
            prev=t;
        }
        float2 hit = uv + float2((p.x-z)*p.y,0);
        // A depth ramp projecting into a wide gap stretches a few edge texels
        // across the newly visible background. Look on the receding side only.
        float dir = sign(p.y);
        float2 offset = float2(dir * 3.0f / depth.get_width(), 0);
        float farZ = depth.sample(s, hit-offset).r;
        float nearZ = depth.sample(s, hit+offset).r;
        float gap = (nearZ-farZ)*abs(p.y);
        float4 color = photo.sample(s, hit);
        if (gap > abs(offset.x) && z > farZ && z < nearZ) {
            // Reflect a short strip of the far surface. Reject another foreground
            // object if it intrudes into that strip.
            float2 back = hit - offset;
            float2 fill = back - float2(dir * min((z-farZ)*abs(p.y), 0.012f),0);
            if (depth.sample(s, fill).r > farZ + 0.08f) fill = back;
            float t = (z-farZ)/(nearZ-farZ);
            float mask = smoothstep(0.03f,0.24f,t) * (1.0f-smoothstep(0.56f,0.85f,t));
            color = mix(color, photo.sample(s, fill), mask * smoothstep(1.0f,2.0f,gap/abs(offset.x)));
        }
        out.write(color,id);
    }
    """
}
