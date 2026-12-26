import MetalKit
import SwiftUI

/// Only the camera is rendered in Metal. All copy and actions remain native.
struct MembershipAssembly: UIViewRepresentable {
    let renderer: AssemblyRenderer
    let finished: Bool
    var fullCanvas = false
    let failed: () -> Void

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: renderer.device)
        view.framebufferOnly = false
        view.autoResizeDrawable = false
        if fullCanvas { view.contentMode = .redraw }
        view.isUserInteractionEnabled = false
        view.backgroundColor = UIColor(white: 0.055, alpha: 1)
        view.preferredFramesPerSecond = renderer.lowPower ? 30 : 60
        view.delegate = renderer
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {
        renderer.failed = failed
        renderer.finished = finished
        renderer.fullCanvas = fullCanvas
        view.isPaused = finished
        view.enableSetNeedsDisplay = finished
        if finished { view.setNeedsDisplay() }
    }

    static func dismantleUIView(_ view: MTKView, coordinator: ()) {
        view.isPaused = true
        (view.delegate as? AssemblyRenderer)?.failed = nil
        view.delegate = nil
    }
}

final class AssemblyRenderer: NSObject, MTKViewDelegate {
    let device: MTLDevice
    let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    private let pipeline: MTLComputePipelineState
    private let queue: MTLCommandQueue
    private let textures: [MTLTexture]
    private let brass: Bool
    private let inFlight = DispatchSemaphore(value: 2)
    let start: CFTimeInterval
    var finished = false
    var fullCanvas = false
    var failed: (() -> Void)?

    // Compile off the UI thread. There is no GPU or shader setup on normal launches.
    static func prepare(tier: MembershipTier, serial: String) async throws -> AssemblyRenderer {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let url = Bundle.main.url(forResource: "MembershipAssembly", withExtension: "metal",
                                        subdirectory: "MarkII") else { throw Failure.unavailable }
        let source = try String(contentsOf: url, encoding: .utf8)
        let library = try await device.makeLibrary(source: source, options: nil)
        guard let function = library.makeFunction(name: "membershipAssembly") else { throw Failure.unavailable }
        let pipeline = try await device.makeComputePipelineState(function: function)
        try Task.checkCancellation()
        let textures = try makeTextures(device, serial: serial)
        return AssemblyRenderer(queue, pipeline, textures, brass: tier == .yearly)
    }

    private enum Failure: Error { case unavailable }

    private init(_ queue: MTLCommandQueue, _ pipeline: MTLComputePipelineState, _ textures: [MTLTexture],
                 brass: Bool) {
        self.queue = queue
        self.device = queue.device
        self.pipeline = pipeline
        self.textures = textures
        self.brass = brass
        start = CACurrentMediaTime()
    }

    private static func makeTextures(_ device: MTLDevice, serial: String) throws -> [MTLTexture] {
        func bitmap(_ width: Int, _ height: Int) throws -> CGContext {
            guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { throw Failure.unavailable }
            return ctx
        }
        func texture(_ ctx: CGContext) throws -> MTLTexture {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: ctx.width,
                                                               height: ctx.height, mipmapped: false)
            desc.usage = .shaderRead
            desc.storageMode = .shared
            guard let tex = device.makeTexture(descriptor: desc), let data = ctx.data else { throw Failure.unavailable }
            tex.replace(region: MTLRegionMake2D(0, 0, ctx.width, ctx.height), mipmapLevel: 0,
                        withBytes: data, bytesPerRow: ctx.bytesPerRow)
            return tex
        }

        // Grayscale mask in plate coordinates. No serial is stored with the artwork.
        let ctx = try bitmap(2048, 512)
        ctx.translateBy(x: 0, y: 512)
        ctx.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(ctx)
        defer { UIGraphicsPopContext() }
        func engrave(_ text: String, _ face: String, _ size: CGFloat, _ spacing: CGFloat,
                     x: CGFloat, y: CGFloat) {
            let font = UIFont(name: face, size: size) ?? .boldSystemFont(ofSize: size)
            let line = NSAttributedString(string: text, attributes: [
                .font: font, .kern: spacing, .foregroundColor: UIColor.white
            ])
            let bounds = line.size()
            line.draw(at: CGPoint(x: x - bounds.width / 2, y: y - bounds.height / 2))
        }
        engrave("HALF CAM", "AvenirNext-Heavy", 147, 13, x: 739, y: 170)
        engrave("Mark II", "Georgia-Italic", 149, 0, x: 1510, y: 167)
        engrave(serial, "CourierNewPS-BoldMT", 94, 10, x: 1024, y: 350)
        var result = [try texture(ctx)]
        for image in [MarkII.leather, MarkII.brush] {
            guard let cg = image.cgImage else { throw Failure.unavailable }
            let map = try bitmap(cg.width, cg.height)
            map.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            result.append(try texture(map))
        }
        return result
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard view.bounds.width > 0, view.bounds.height > 0, view.window != nil,
              inFlight.wait(timeout: .now()) == .success else { return }
        // Bound the moving pass, then draw one sharp frame and stop the display link.
        let screen = view.window?.screen.scale ?? 2
        let width = min(view.bounds.width * screen, finished ? 1296 : (lowPower ? 480 : 720))
        let size = CGSize(width: width.rounded(), height: (width * view.bounds.height / view.bounds.width).rounded())
        if view.drawableSize != size { view.drawableSize = size }
        guard let drawable = view.currentDrawable, let command = queue.makeCommandBuffer(),
              let encoder = command.makeComputeCommandEncoder() else {
            inFlight.signal()
            reportFailure()
            return
        }
        var params = SIMD4<Float>(finished ? 6 : Float(CACurrentMediaTime() - start),
                                  brass ? 1 : 0, fullCanvas ? 1 : 0, 0)
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(drawable.texture, index: 0)
        for (index, texture) in textures.enumerated() { encoder.setTexture(texture, index: index + 1) }
        encoder.setBytes(&params, length: MemoryLayout.size(ofValue: params), index: 0)
        encoder.dispatchThreads(MTLSize(width: drawable.texture.width, height: drawable.texture.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 16, height: 8, depth: 1))
        encoder.endEncoding()
        command.present(drawable)
        command.addCompletedHandler { [weak self, inFlight] buffer in
            inFlight.signal()
            if buffer.status == .error { self?.reportFailure() }
        }
        command.commit()
    }

    private func reportFailure() {
        DispatchQueue.main.async { [weak self] in self?.failed?() }
    }
}
