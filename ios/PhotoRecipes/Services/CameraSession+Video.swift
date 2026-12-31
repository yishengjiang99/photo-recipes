import AVFoundation
import Foundation
import UIKit

extension CameraSession {
    /// Switch Photo ↔ Video. Reconfigures the session preset and movie/audio
    /// I/O. No-op while a clip is recording or finishing. Photo capture stays
    /// on the `.photo` preset with the movie output removed.
    func setMediaMode(_ mode: MediaMode) async {
        guard VideoCapturePolicy.canSwitchMediaMode(isRecording: isRecording, isFinishing: isFinishingRecording) else { return }
        guard mode != mediaMode else { return }
        mediaMode = mode
        guard configured else { return }
        let zoom = input.map { Double($0.device.videoZoomFactor) }
        do {
            try await applyMediaModeConfiguration(mode)
            await reapplyLiveSettingsAfterMediaSwitch(zoom: zoom)
            if mode == .video {
                await reclampLockedExposureForVideo()
            }
            invalidateRecipeExposure() // the new format has other shutter limits
        } catch {
            mediaMode = mode == .video ? .photo : .video
            errorMessage = error.localizedDescription
        }
    }

    /// Start recording a movie to a temp file. Requests the mic on first use;
    /// a denied mic still records picture without sound.
    func startRecording() async throws {
        guard mediaMode == .video else { throw CamError.recordingUnavailable }
        guard !isRecording, !isFinishingRecording else { return }
        guard session.isRunning else { throw CamError.captureFailed }
        if movieOutput.connections.isEmpty {
            try await applyMediaModeConfiguration(.video)
        }
        guard !movieOutput.connections.isEmpty else { throw CamError.recordingUnavailable }

        await ensureMicrophoneForVideo()
        await waitForRecipeExposure()
        applyMovieOutputOrientation()

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("protune-\(UUID().uuidString).mov")
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async { [weak self] in
                guard let self else {
                    cont.resume(throwing: CamError.noDevice)
                    return
                }
                guard self.session.isRunning, !self.movieOutput.isRecording else {
                    cont.resume(throwing: CamError.captureFailed)
                    return
                }
                self.movieOutput.startRecording(to: url, recordingDelegate: self)
                cont.resume()
            }
        }
        isRecording = true
        recordingStartedAt = Date()
    }

    /// Stop recording, bake the active look into the file, and return the
    /// movie URL. Caller saves it to the photo library.
    func stopRecording() async throws -> URL {
        if let inFlightStopRecording {
            return try await inFlightStopRecording.value
        }
        guard isRecording || movieOutput.isRecording else { throw CamError.recordingFailed }
        let task = Task<URL, Error> { @MainActor in
            try await self.performStopRecording()
        }
        inFlightStopRecording = task
        defer { inFlightStopRecording = nil }
        return try await task.value
    }

    private func performStopRecording() async throws -> URL {
        isFinishingRecording = true
        defer {
            isFinishingRecording = false
            isRecording = false
            recordingStartedAt = nil
        }
        let recorded: URL = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<URL, Error>) in
            movieContinuation = cont
            queue.async { [weak self] in
                guard let self else {
                    cont.resume(throwing: CamError.noDevice)
                    return
                }
                if self.movieOutput.isRecording {
                    self.movieOutput.stopRecording()
                } else {
                    Task { @MainActor in
                        if self.movieContinuation != nil {
                            self.movieContinuation = nil
                            cont.resume(throwing: CamError.recordingFailed)
                        }
                    }
                }
            }
        }
        let look = activeCreativeLook
        let baked = await VideoLookBaker.bake(source: recorded, look: look)
        if baked != recorded {
            try? FileManager.default.removeItem(at: recorded)
        }
        return baked
    }

    /// Finish an in-flight clip (background / tab switch) and return the file
    /// when one was recording. Nil when idle.
    func finishActiveRecording() async -> URL? {
        if inFlightStopRecording != nil {
            return try? await stopRecording()
        }
        guard isRecording || movieOutput.isRecording else { return nil }
        return try? await stopRecording()
    }

    func applyMediaModeConfiguration(_ mode: MediaMode) async throws {
        let wantMic = mode == .video
        if wantMic { await ensureMicrophoneForVideo() }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async { [weak self] in
                guard let self else {
                    cont.resume(throwing: CamError.noDevice)
                    return
                }
                do {
                    try self.configureSessionForMediaMode(mode)
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
        updateVideoOutputOrientation()
        // No finder frames in this mode: a rendered frame would freeze over the live camera.
        if videoDataOutputRemovedForMovie { livePreview.image = nil }
        if let device = input?.device {
            updateCapabilities(device)
        }
    }

    /// Session-queue: add/remove movie + audio and set the matching preset.
    private func configureSessionForMediaMode(_ mode: MediaMode) throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        if mode == .video {
            if session.canSetSessionPreset(.high) {
                session.sessionPreset = .high
            }
            if !session.outputs.contains(where: { $0 === movieOutput }) {
                if session.canAddOutput(movieOutput) {
                    session.addOutput(movieOutput)
                } else if session.outputs.contains(where: { $0 === videoOutput }) {
                    session.removeOutput(videoOutput)
                    videoDataOutputRemovedForMovie = true
                    guard session.canAddOutput(movieOutput) else {
                        throw CamError.recordingUnavailable
                    }
                    session.addOutput(movieOutput)
                } else {
                    throw CamError.recordingUnavailable
                }
            }
            if audioInput == nil,
               AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
               let mic = AVCaptureDevice.default(for: .audio),
               let input = try? AVCaptureDeviceInput(device: mic),
               session.canAddInput(input) {
                session.addInput(input)
                audioInput = input
            }
            if let connection = movieOutput.connection(with: .video),
               connection.isVideoStabilizationSupported {
                connection.preferredVideoStabilizationMode = .auto
            }
        } else {
            if movieOutput.isRecording {
                movieOutput.stopRecording()
            }
            if session.outputs.contains(where: { $0 === movieOutput }) {
                session.removeOutput(movieOutput)
            }
            if let audioInput {
                session.removeInput(audioInput)
                self.audioInput = nil
            }
            if videoDataOutputRemovedForMovie, session.canAddOutput(videoOutput) {
                session.addOutput(videoOutput)
                videoOutput.alwaysDiscardsLateVideoFrames = true
                videoOutput.videoSettings = [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
                ]
                videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
                videoDataOutputRemovedForMovie = false
            }
            if session.canSetSessionPreset(.photo) {
                session.sessionPreset = .photo
            }
        }
    }

    func applyMovieOutputOrientation() {
        guard mediaMode == .video, let connection = movieOutput.connection(with: .video) else { return }
        let angle = currentCaptureRotationAngle()
        if connection.isVideoRotationAngleSupported(angle) {
            connection.videoRotationAngle = angle
        }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = isFront && mirrorFrontPhotos
        }
    }

    private func ensureMicrophoneForVideo() async {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return
        case .notDetermined:
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        default:
            applyNotes.append("Microphone is off — this clip will have no sound.")
        }
    }

    /// Preset changes drop zoom and custom exposure. Put the live levers back.
    private func reapplyLiveSettingsAfterMediaSwitch(zoom: Double?) async {
        if let zoom {
            setZoomFactor(zoom)
        }
        if exposureLocked {
            _ = await writeShutter(exposureSeconds)
            _ = await writeISO(iso)
        }
        if torchOn { setTorch(true) }
    }

    /// After the preset switches to `.high`, rewrite a locked shutter that is
    /// longer than one frame so the movie stays legal.
    private func reclampLockedExposureForVideo() async {
        guard mediaMode == .video, exposureLocked else { return }
        let clamped = clampShutterForVideoIfNeeded(exposureSeconds)
        guard abs(clamped - exposureSeconds) > 1e-9 else { return }
        _ = await writeShutter(clamped)
    }
}

extension CameraSession: AVCaptureFileOutputRecordingDelegate {
    nonisolated func fileOutput(
        _ output: AVCaptureFileOutput,
        didFinishRecordingTo outputFileURL: URL,
        from connections: [AVCaptureConnection],
        error: Error?
    ) {
        let nsError = error as NSError?
        let usable = error == nil
            || (nsError?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool ?? false)
        Task { @MainActor in
            let cont = movieContinuation
            movieContinuation = nil
            isRecording = false
            recordingStartedAt = nil
            if usable {
                cont?.resume(returning: outputFileURL)
            } else {
                cont?.resume(throwing: error ?? CamError.recordingFailed)
            }
        }
    }
}
