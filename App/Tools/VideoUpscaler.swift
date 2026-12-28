import AVFoundation
import SwiftUI
import VideoToolbox

/// Enlarges a music video with Apple's on-device super-resolution model (iOS 26 on supported iPhones).
enum VideoUpscaler {
    enum Problem: LocalizedError {
        case unsupported, size(String), reading
        var errorDescription: String? {
            switch self {
            case .unsupported: return "This iPhone can't upscale video. It needs iOS 26 and a chip that Apple's video AI supports."
            case .size(let text): return text
            case .reading: return "This video could not be read."
            }
        }
    }

    static func upscale(_ url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        #if targetEnvironment(simulator)
        throw Problem.unsupported
        #else
        guard #available(iOS 26.0, *), VTLowLatencySuperResolutionScalerConfiguration.isSupported else { throw Problem.unsupported }
        return try await run(url, progress: progress)
        #endif
    }

    #if !targetEnvironment(simulator)
    @available(iOS 26.0, *)
    private static func run(_ url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Problem.reading }
        let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
        let length = try await asset.load(.duration).seconds
        let width = Int(size.width), height = Int(size.height)
        guard let factor = VTLowLatencySuperResolutionScalerConfiguration.supportedScaleFactors(frameWidth: width, frameHeight: height).max() else {
            throw Problem.size("This video is \(width) by \(height), which the upscaler can't enlarge. It is meant for low-resolution videos.")
        }
        let setup = VTLowLatencySuperResolutionScalerConfiguration(frameWidth: width, frameHeight: height, scaleFactor: factor)
        let processor = VTFrameProcessor()
        try processor.startSession(configuration: setup)
        defer { processor.endSession() }

        let reader = try AVAssetReader(asset: asset)
        let frames = AVAssetReaderTrackOutput(track: track, outputSettings: setup.sourcePixelBufferAttributes)
        frames.alwaysCopiesSampleData = false
        reader.add(frames)

        var attributes: [String: Any] = setup.destinationPixelBufferAttributes
        attributes[kCVPixelBufferWidthKey as String] = Int(Float(width) * factor); attributes[kCVPixelBufferHeightKey as String] = Int(Float(height) * factor)
        var made: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &made)
        guard let pool = made, reader.startReading() else { throw reader.error ?? Problem.reading }

        // The song plays from its own file, so the video is written without sound unless it is used as the source.
        let movie = try MovieWriter(size: CGSize(width: CGFloat(width) * CGFloat(factor), height: CGFloat(height) * CGFloat(factor)), codec: .hevc, transform: transform)
        var count = 0
        while let sample = frames.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let input = CMSampleBufferGetImageBuffer(sample) else { continue }
            let time = CMSampleBufferGetPresentationTimeStamp(sample)
            var output: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &output)
            guard let output, let from = VTFrameProcessorFrame(buffer: input, presentationTimeStamp: time), let to = VTFrameProcessorFrame(buffer: output, presentationTimeStamp: time) else { throw Problem.reading }
            _ = try await processor.process(parameters: VTLowLatencySuperResolutionScalerParameters(sourceFrame: from, destinationFrame: to))
            try await movie.ready()
            guard movie.adaptor.append(output, withPresentationTime: time) else { throw movie.writer.error ?? Problem.reading }
            count += 1
            if count % 15 == 0 { progress(min(1, time.seconds / max(length, 0.1))) }
        }
        if reader.status == .failed { throw reader.error ?? Problem.reading }
        return try await movie.finish()
    }
    #endif
}

struct UpscaleSheet: View {
    let track: Track
    @Environment(LibraryStore.self) private var library
    @Environment(PlaybackEngine.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var part: Double?
    @State private var problem: String?
    @State private var made: URL?
    @State private var job: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let part { ProgressView(value: part) { Text("Upscaling. Keep the app open.") }; Button("Stop", role: .destructive) { job?.cancel() } }
                    else if let made {
                        LoopingArt(url: made).aspectRatio(16 / 9, contentMode: .fit).clipShape(.rect(cornerRadius: 12))
                        Button("Replace the video", systemImage: "checkmark") { if let updated = library.attach(made, as: .video, to: track.id) { player.refresh(updated) }; dismiss() }
                    } else { Button("Upscale video", systemImage: "sparkles") { start() } }
                    if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                } footer: { Text("Uses Apple's video AI on this iPhone. It is meant for low-resolution videos and can take longer than the video itself. The new video has no sound of its own.") }
            }
            .navigationTitle("Upscale video").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Close") { job?.cancel(); dismiss() } }
        }
    }
    private func start() {
        guard let url = MediaFolder.file(track.videoFile) else { return }
        problem = nil; part = 0
        player.pause()
        job = Task {
            do { made = try await VideoUpscaler.upscale(url) { value in Task { @MainActor in if part != nil { part = value } } } }
            catch is CancellationError {} catch { if !Task.isCancelled { problem = error.localizedDescription } }
            part = nil; job = nil
        }
    }
}
