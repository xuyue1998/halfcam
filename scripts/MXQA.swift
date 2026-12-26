// Compiled only in a separate Debug build. Drive the same handlers as the camera.
#if DEBUG && targetEnvironment(simulator)
extension CameraView {
    @MainActor
    func exerciseMX() async {
        let docs = URL.documentsDirectory
        func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
        func snapshot(_ name: String) {
            guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first?.keyWindow else { return }
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            try? image.pngData()?.write(to: docs.appendingPathComponent(name + ".png"), options: .atomic)
        }
        func shoot() async {
            pressShutter(trace: PerformanceTrace.makeID())
            for _ in 0..<100 where model.isCapturing { await pause(100) }
            await pause(500)
        }
        await pause(2000)
        if mxPending {
            precondition(model.currentRoll?.shotCount == 0 && !needsWind)
            toggleExposureMode()
            await pause(600)
            precondition(manual && mxPending)
            snapshot("manual")
            if ProcessInfo.processInfo.arguments.contains("--mx-duo") {
                let original = model.currentRoll?.pendingExposure?.id
                // Exercise a live SwiftUI resize without simulating a physical hinge event.
                for (name, width, height) in [("desk-size", 626, 842), ("spread-size", 890, 580)] {
                    mxTestSize = CGSize(width: width, height: height)
                    await pause(700)
                    snapshot(name)
                    model.setManualMode(false)
                    await pause(450)
                    snapshot(name + "-auto")
                    model.setManualMode(true)
                    await pause(450)
                    precondition(model.currentRoll?.pendingExposure?.id == original && mxPending)
                }
                mxTestSize = nil
                await pause(750)
                snapshot("returned")
                precondition(model.currentRoll?.pendingExposure?.id == original && mxPending && needsShoot)
            }
            // Simulate a temporarily unavailable original. Neither operation may
            // consume the frame, even on the final slot of a roll.
            guard let roll = model.currentRoll, let first = roll.pendingExposure else { return }
            let url = model.originalURL(rollId: roll.id, fileName: first.fileName)
            let hidden = url.appendingPathExtension("hidden")
            do {
                try FileManager.default.moveItem(at: url, to: hidden)
                let accepted = await model.keepFirstExposure(first.id)
                precondition(!accepted && mxPending)
                await shoot()
                precondition(captureFailed && mxPending && model.currentRoll?.shotCount == 0)
                precondition(captureFailureMessage?.contains(L("本格未消耗，仍在等待第二次曝光。")) == true)
                snapshot("mx-failure")
                dismissCaptureFailure()
                await pause(300)
                precondition(!model.isCapturing && mxPending && model.currentRoll?.shotCount == 0)
                try FileManager.default.moveItem(at: hidden, to: url)
            } catch { preconditionFailure(String(describing: error)) }
            await shoot()
            precondition(model.currentRoll?.frames.first?.secondExposure != nil && needsWind)
            model.wind()
            toggleMX()
            await shoot()
            toggleMX()
            await pause(500)
            snapshot("confirm")
            guard let id = keepExposureID else { return }
            await finishSingleExposure(id)
            precondition(needsRewind && !mxPending && note == frameStatus)
            await pause(400)
            snapshot("finished")
        } else {
            toggleMX()
            precondition(!mxActive && needsWind)
            model.wind()
            toggleMX()
            precondition(mxActive)
            toggleMX()
            precondition(!mxActive && needsShoot)
            toggleMX()
            await pause(2000)
            toggleExposureMode()
            await pause(450)
            precondition(manual && mxActive)
            toggleExposureMode()
            await pause(450)
            precondition(!manual && mxActive)
            snapshot("automatic")
            await shoot()
            precondition(mxPending && !needsWind && needsShoot)
            model.wind()
            model.forceUnload()
            precondition(mxPending && model.counterText == "01" && !needsWind)
            snapshot("pending")
        }
    }
}
#endif
