// Built only into the disposable Debug simulator fixture by check_stereo_build.sh.
#if DEBUG && targetEnvironment(simulator)
import AVFoundation
import Photos
import SwiftUI

struct StereoQA: View {
    @Environment(AppModel.self) var model
    @State private var loaded = false

    // Validate the exact temporary resources before Photos consumes them.
    // The fixture injects this call at build time. No read access to the library.
    static func validate(_ kind: StereoFormat, _ still: URL, _ movie: URL) async throws {
        switch kind {
        case .live:
            let valid: Bool = await withCheckedContinuation { result in
                PHLivePhoto.request(withResourceFileURLs: [still, movie], placeholderImage: nil,
                                    targetSize: .zero, contentMode: .aspectFit) { photo, info in
                    if info[PHLivePhotoInfoIsDegradedKey] as? Bool == true { return }
                    result.resume(returning: photo?.size == CGSize(width: 1710, height: 2700))
                }
            }
            guard valid else { throw StereoError.encode }
        case .video:
            let asset = AVURLAsset(url: movie)
            let duration = try await asset.load(.duration)
            let track = try await asset.loadTracks(withMediaType: .video).first
            guard abs(duration.seconds - 4) < 0.1,
                  try await track?.load(.naturalSize) == CGSize(width: 1620, height: 2160) else { throw StereoError.encode }
        case .gif, .strip:
            guard let source = CGImageSourceCreateWithURL(still as CFURL, nil),
                  CGImageSourceGetCount(source) == (kind == .gif ? 6 : 1),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  image.width == (kind == .gif ? 760 : 6080), image.height == (kind == .gif ? 1200 : 2400)
            else { throw StereoError.encode }
        }
    }

    var body: some View {
        Group {
            if loaded, let roll = model.albumRolls.first, let frame = roll.frames.first {
                StereoPrinter(roll: roll, frame: frame, close: {})
            } else { ProgressView() }
        }.task {
            var log = ""
            let docs = URL.documentsDirectory
            if CommandLine.arguments.contains("--verify-stereo") {
                log = model.stereoPrinted.count == 3 && model.paperLeft == 2 ? "passed" : "bad ledger"
                try? log.write(to: docs.appendingPathComponent("verify.txt"), atomically: true, encoding: .utf8)
                return
            }
            do {
                let roll = model.albumRolls.first!
                let frame = roll.frames[0]
                let source = model.exportJPEGURL(roll: roll, frame: frame)!
                try await StereoModel.compile(docs.appendingPathComponent("model.zip"), to: StereoModel.location)
                log += "compiled\n"
                let depth = try await StereoEngine.shared.prepare(source: source)
                guard depth.baseline > 0 else { throw StereoError.model }
                let images = try await StereoEngine.shared.render(source, depth: depth, focus: CGPoint(x: 0.35, y: 0.55),
                                                                  strength: 1, width: 720)
                guard Set(images.compactMap { UIImage(cgImage: $0).jpegData(compressionQuality: 0.8) }).count == 4
                else { throw StereoError.render }
                log += "four distinct views\n"
                loaded = true
                try await Task.sleep(for: .seconds(3))
                if let window = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow {
                    let preview = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                        window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                    }
                    try preview.jpegData(compressionQuality: 0.93)?.write(to: docs.appendingPathComponent("preview.jpg"))
                }
                for count in 1...2 {
                    let marks = FilmEdgeMarks(roll: roll, frames: Array(roll.frames.prefix(count)))
                    guard let jpeg = await PhotoExport.composePrint(urls: Array(repeating: source, count: count),
                                                                  marks: marks, filmBorder: true)
                    else { throw StereoError.encode }
                    try jpeg.write(to: docs.appendingPathComponent("stereo-standard-\(count).jpg"))
                }
                try await StereoPrinter.captureLayouts(model, roll: roll, frame: frame, images: images)
                func save(_ i: Int, _ format: StereoFormat, _ premium: Bool = false) async throws {
                    var settings = StereoSettings()
                    settings.format = format
                    if format == .gif { settings.border = .negative }
                    if premium { settings.strength = 2; settings.border = .paper; settings.speed = 2 }
                    try await model.printStereo(roll: roll, frame: roll.frames[i], depth: depth, settings: settings)
                }
                func blocked(_ i: Int, _ format: StereoFormat, _ premium: Bool = false) async throws {
                    do { try await save(i, format, premium) }
                    catch StereoError.image { return }
                    throw StereoError.encode
                }
                try await blocked(0, .live)
                try await blocked(0, .video, true)
                precondition(model.paperLeft == 2)
                try await save(0, .video)
                log += "MP4\n"
                try await save(0, .gif)
                precondition(model.paperLeft == 1)
                log += "GIF repeat\n"
                try await save(1, .strip)
                try await blocked(2, .video)
                precondition(model.paperLeft == 0)
                log += "strip and free cap\n"
                model.membership.setDebugTier(.yearly)
                precondition(model.paperLeft == 28)
                try await save(2, .live, true)
                precondition(model.paperLeft == 27)
                log += "Live Photo saved\n"
                model.membership.setDebugTier(.lifetime)
                precondition(model.paperLeft == nil)
                model.loadMonthStamp = "2020-03"
                model.rolloverMonth()
                model.membership.setDebugTier(.free)
                precondition(model.paperLeft == 2)
                try await save(0, .video)
                precondition(model.paperLeft == 2)
                model.flushPersistence()
                log += "passed"
            } catch { log += "failure: \(error)" }
            try? log.write(to: docs.appendingPathComponent("result.txt"), atomically: true, encoding: .utf8)
        }
    }
}

extension StereoPrinter {
    static func captureLayouts(_ model: AppModel, roll: Roll, frame: Frame, images: [CGImage]) async throws {
        let marks = FilmEdgeMarks(roll: roll, frames: [frame])
        let dark = try await StereoEngine.shared.addBorders(images, marks: marks, style: .negative)
        let paper = try await StereoEngine.shared.addBorders(images, marks: marks, style: .paper)
        let blue = try await StereoEngine.shared.addBorders(images, marks: marks, style: .cyanotype)
        let docs = URL.documentsDirectory
        for (name, image) in [("135", dark[0]), ("ivory", paper[2]), ("cyanotype", blue[1])] {
            try UIImage(cgImage: image).jpegData(compressionQuality: 0.96)?.write(to: docs.appendingPathComponent("stereo-" + name + ".jpg"))
        }
        model.membership.setDebugTier(.yearly)
        defer { model.membership.setDebugTier(.free) }
        guard let window = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow else { throw StereoError.render }
        for (name, width, height) in [("small",320,540), ("portrait",390,750), ("wide",1024,710), ("strip",375,610), ("zoom",320,540), ("download",375,610), ("options",320,540)] {
            var view = StereoPrinter(roll: roll, frame: frame, close: {})
            var options = StereoSettings()
            options.border = name == "small" ? .negative : name == "wide" ? .cyanotype : .paper
            if name == "strip" || name == "zoom" { options.format = .strip }
            view._settings = State(initialValue: options)
            view._raw = State(initialValue: images)
            if name == "zoom" { view._zoomSlot = State(initialValue: 1) }
            view._preview = State(initialValue: options.border == .negative || options.format == .strip ? dark : name == "wide" ? blue : paper)
            view._prepared = State(initialValue: true)
            view._start = State(initialValue: false)
            if name == "options" { view._panel = State(initialValue: .options) }
            if name == "download" {
                view._start = State(initialValue: true)
                view._progress = State(initialValue: .downloading(19_321_265))
                view._preview = State(initialValue: [])
            }
            let content = name == "download" ? AnyView(view.stage) : AnyView(view)
            let host = UIHostingController(rootView: content.environment(model).preferredColorScheme(.dark))
            host.safeAreaRegions = []
            host.overrideUserInterfaceStyle = .dark
            host.view.backgroundColor = .black
            let size = CGSize(width: width, height: height)
            host.view.frame = CGRect(origin: .zero, size: size)
            window.addSubview(host.view)
            defer { host.view.removeFromSuperview() }
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(220))
            let image = UIGraphicsImageRenderer(size: size).image { ctx in
                host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
            }
            try image.jpegData(compressionQuality: 0.92)?.write(to: docs.appendingPathComponent("stereo-" + name + ".jpg"))
        }
    }
}
#endif
