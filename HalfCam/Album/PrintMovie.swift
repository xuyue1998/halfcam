import AVFoundation
import CoreImage
import Photos
import UIKit

enum PrintMovie {
    final class Clip: Sendable {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        deinit { try? FileManager.default.removeItem(at: url) }

        func save() async -> PhotoExport.Outcome {
            let auth = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard auth == .authorized || auth == .limited else { return .noPermission }
            do {
                try Task.checkCancellation()
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: self.url, options: nil)
                }
                return .saved(1, [])
            } catch { return .failed }
        }

        func shareCopy() async throws -> ContactItems {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let copy = dir.appendingPathComponent("HALF-CAM.mp4")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
            do {
                try FileManager.default.copyItem(at: url, to: copy)
                return ContactItems(urls: [copy])
            } catch {
                try? FileManager.default.removeItem(at: dir)
                throw error
            }
        }
    }

    static func prepare(urls: [URL], artwork: PrintArtwork, sound: Bool) async throws -> Clip {
        guard !artwork.note.isEmpty, artwork.paper.hasBack,
              let front = await PhotoExport.paperPreview(urls: urls, artwork: artwork, face: .front, limit: 1440)?.cgImage,
              let back = await PhotoExport.paperPreview(urls: urls, artwork: artwork, face: .back, limit: 1440)?.cgImage
        else { throw StereoError.render }
        let clip = Clip()
        try await write(front: front, back: back, to: clip.url, sound: sound)
        return clip
    }

    static func write(front: CGImage, back: CGImage, to url: URL, sound: Bool) async throws {
        let audio = sound ? Bundle.main.url(forResource: "turn", withExtension: "wav") : nil
        let silent = audio == nil ? url : url.deletingPathExtension().appendingPathExtension("silent.mp4")
        defer { if silent != url { try? FileManager.default.removeItem(at: silent) } }
        let portrait = front.width < front.height
        let size = portrait ? CGSize(width: 1080, height: 1440) : CGSize(width: 1440, height: 1080)
        let bounds = CGRect(origin: .zero, size: size)
        let context = CIContext(options: [.cacheIntermediates: false])
        let faces = [CIImage(cgImage: front), CIImage(cgImage: back)]
        let base = CIImage(color: CIColor(red: 0.845, green: 0.825, blue: 0.78)).cropped(to: bounds)
        let fit = min(size.width / CGFloat(front.width), size.height / CGFloat(front.height)) * 0.87
        let hw = CGFloat(front.width) * fit / 2
        let hh = CGFloat(front.height) * fit / 2
        // Hold the front for 1.5 seconds, turn over one second, then hold the message.
        try await StereoMovie.writeFrames(to: silent, width: Int(size.width), height: Int(size.height), count: 120,
                                          indexAt: { min(24, max(0, $0 - 36)) }) { frame in
            let t = CGFloat(frame) / 24
            let angle = CGFloat.pi * t * t * (3 - 2 * t)
            let side: CGFloat = frame <= 12 ? 1 : -1
            func project(_ x: CGFloat, _ y: CGFloat) -> CIVector {
                let factor = 1 / (1 + x * hw * sin(angle) * side / 5800)
                return CIVector(x: bounds.midX + x * hw * max(0.003, abs(cos(angle))) * factor,
                                y: bounds.midY + y * hh * factor + 8 * sin(angle))
            }
            let image = faces[frame <= 12 ? 0 : 1].applyingFilter("CIPerspectiveTransform", parameters: [
                "inputTopLeft": project(-1, 1), "inputTopRight": project(1, 1),
                "inputBottomLeft": project(-1, -1), "inputBottomRight": project(1, -1)
            ])
            let shade = image.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0.27)
            ]).transformed(by: CGAffineTransform(translationX: 4, y: -10 - 18 * sin(angle)))
              .applyingGaussianBlur(sigma: 10 + 9 * Double(sin(angle)))
            let composite = image.composited(over: shade.composited(over: base))
            guard let result = context.createCGImage(composite, from: bounds) else { throw StereoError.render }
            return result
        }
        guard let audio else { return }
        try Task.checkCancellation()
        let composition = AVMutableComposition()
        let clip = AVURLAsset(url: silent)
        let noise = AVURLAsset(url: audio)
        guard let videoTrack = try await clip.loadTracks(withMediaType: .video).first,
              let audioTrack = try await noise.loadTracks(withMediaType: .audio).first,
              let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let turn = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw StereoError.encode }
        try video.insertTimeRange(try await videoTrack.load(.timeRange), of: videoTrack, at: .zero)
        try turn.insertTimeRange(try await audioTrack.load(.timeRange), of: audioTrack, at: CMTime(value: 45, timescale: 24))
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality)
        else { throw StereoError.encode }
        session.outputURL = url
        session.outputFileType = .mp4
        await session.export()
        guard session.status == .completed else { throw StereoError.encode }
    }
}
