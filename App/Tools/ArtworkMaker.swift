import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit
import LyricsKit

/// Two ways to make a cover move: free on the phone, or a paid AI video through the user's own fal.ai key.
enum ArtworkMaker {
    enum Problem: LocalizedError {
        case noCover, service(String), writing
        var errorDescription: String? {
            switch self {
            case .noCover: return "This song has no cover to animate."
            case .service(let why): return "fal.ai could not make the video. \(why)"
            case .writing: return "The video could not be saved."
            }
        }
    }

    static func cover(of track: Track) async throws -> UIImage {
        if let url = MediaFolder.file(track.coverFile), let image = UIImage(contentsOfFile: url.path) { return image }
        if let url = track.artworkURL, let (data, _) = try? await URLSession.shared.data(from: url), let image = UIImage(data: data) { return image }
        throw Problem.noCover
    }

    /// Slow drift, a gentle swirl and moving light. Every motion completes a full circle, so the loop has no seam.
    static func onDevice(_ image: UIImage, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        guard let source = CIImage(image: image) else { throw Problem.noCover }
        let side: CGFloat = 720, frames = 180
        let context = CIContext()
        let fit = max(side / source.extent.width, side / source.extent.height)
        let base = source.transformed(by: CGAffineTransform(translationX: -source.extent.midX, y: -source.extent.midY).concatenating(CGAffineTransform(scaleX: fit, y: fit)))
        let movie = try MovieWriter(size: CGSize(width: side, height: side))
        for i in 0..<frames {
            try Task.checkCancellation()
            let t = Double(i) / Double(frames) * 2 * .pi
            let zoom = 1.13 + 0.03 * CGFloat(sin(t))
            let moved = base.transformed(by: CGAffineTransform(scaleX: zoom, y: zoom).concatenating(CGAffineTransform(rotationAngle: 0.012 * CGFloat(sin(t))))
                .concatenating(CGAffineTransform(translationX: side / 2 + 14 * CGFloat(cos(t)), y: side / 2 + 14 * CGFloat(sin(t))))).clampedToExtent()
            let swirl = CIFilter.twirlDistortion()
            swirl.inputImage = moved; swirl.radius = Float(side * 0.55); swirl.angle = 0.10 * Float(sin(t))
            swirl.center = CGPoint(x: side * (0.5 + 0.16 * cos(t)), y: side * (0.5 + 0.16 * sin(t)))
            let light = CIFilter.radialGradient()
            light.center = CGPoint(x: side * (0.5 + 0.55 * cos(t)), y: side * (0.62 + 0.4 * sin(t)))
            light.radius0 = 0; light.radius1 = Float(side * 0.7)
            light.color0 = CIColor(red: 1, green: 0.93, blue: 0.82, alpha: 0.26); light.color1 = CIColor(red: 1, green: 0.9, blue: 0.8, alpha: 0)
            let blend = CIFilter.screenBlendMode()
            blend.inputImage = light.outputImage; blend.backgroundImage = swirl.outputImage
            guard let frame = blend.outputImage?.cropped(to: CGRect(x: 0, y: 0, width: side, height: side)) else { throw Problem.writing }
            try await movie.add(frame, at: CMTime(value: CMTimeValue(i), timescale: 30), context: context)
            if i % 6 == 0 { progress(Double(i) / Double(frames)) }
        }
        return try await movie.finish()
    }

    /// Wan 2.2 Turbo at 480p. The cover is both the first and the last frame, so the clip loops.
    static func withAI(_ image: UIImage, prompt: String, key: String, status: @escaping @Sendable (String) -> Void) async throws -> URL {
        let side: CGFloat = 720
        let small = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }()).image { _ in
            let fit = max(side / image.size.width, side / image.size.height), size = CGSize(width: image.size.width * fit, height: image.size.height * fit)
            image.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
        }
        guard let jpeg = small.jpegData(compressionQuality: 0.9) else { throw Problem.noCover }
        let picture = "data:image/jpeg;base64," + jpeg.base64EncodedString()
        let body: [String: Any] = ["image_url": picture, "end_image_url": picture, "prompt": prompt, "resolution": "480p", "aspect_ratio": "1:1"]
        func call(_ address: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
            // The key is only sent to fal.ai's own queue.
            guard let url = URL(string: address), url.scheme == "https", url.host() == "queue.fal.run" else { throw Problem.service("The answer named an unknown address.") }
            var request = URLRequest(url: url, timeoutInterval: 60)
            request.setValue("Key \(key)", forHTTPHeaderField: "Authorization")
            if let body { request.httpMethod = "POST"; request.setValue("application/json", forHTTPHeaderField: "Content-Type"); request.httpBody = try JSONSerialization.data(withJSONObject: body) }
            let (data, response) = try await URLSession.shared.data(for: request)
            let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code) else { throw Problem.service(code == 401 ? "The key was not accepted." : answer?["detail"] as? String ?? "Error \(code).") }
            return answer ?? [:]
        }
        status("Sending the cover")
        let sent = try await call("https://queue.fal.run/fal-ai/wan/v2.2-a14b/image-to-video/turbo", body)
        guard let watch = sent["status_url"] as? String, let fetch = sent["response_url"] as? String else { throw Problem.service("The answer was not understood.") }
        for _ in 0..<200 {
            try await Task.sleep(for: .seconds(3))
            let state = try await call(watch)["status"] as? String
            if state == "COMPLETED" { break }
            status(state == "IN_QUEUE" ? "Waiting in line" : "Making the video")
        }
        guard let video = try await call(fetch)["video"] as? [String: Any], let address = (video["url"] as? String).flatMap(URL.init), address.scheme == "https" else { throw Problem.service("No video came back.") }
        status("Downloading")
        let (file, _) = try await URLSession.shared.download(from: address)
        let target = URL.temporaryDirectory.appending(path: UUID().uuidString + ".mp4")
        try FileManager.default.moveItem(at: file, to: target)
        return target
    }
}

/// Writes frames to an H.264 or HEVC movie.
final class MovieWriter {
    let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".mp4")
    let writer: AVAssetWriter
    let input: AVAssetWriterInput
    let adaptor: AVAssetWriterInputPixelBufferAdaptor

    init(size: CGSize, codec: AVVideoCodecType = .h264, transform: CGAffineTransform = .identity, extra: [AVAssetWriterInput] = []) throws {
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: codec, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height)])
        input.expectsMediaDataInRealTime = false
        input.transform = transform
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height),
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: String]()])
        writer.add(input)
        extra.forEach(writer.add)
        guard writer.startWriting() else { throw writer.error ?? ArtworkMaker.Problem.writing }
        writer.startSession(atSourceTime: .zero)
    }
    func add(_ image: CIImage, at time: CMTime, context: CIContext) async throws {
        try await ready()
        var buffer: CVPixelBuffer?
        guard let pool = adaptor.pixelBufferPool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else { throw ArtworkMaker.Problem.writing }
        context.render(image, to: buffer)
        guard adaptor.append(buffer, withPresentationTime: time) else { throw writer.error ?? ArtworkMaker.Problem.writing }
    }
    func ready() async throws { while !input.isReadyForMoreMediaData { if writer.status == .failed { throw writer.error ?? ArtworkMaker.Problem.writing }; try await Task.sleep(for: .milliseconds(5)) } }
    func finish() async throws -> URL {
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? ArtworkMaker.Problem.writing }
        return url
    }
}

struct ArtworkSheet: View {
    let track: Track
    @Environment(LibraryStore.self) private var library
    @Environment(PlaybackEngine.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var prompt = "The scene comes gently alive with subtle natural movement, drifting light and slow camera motion. Seamless loop. No new objects or text."
    @State private var status: String?
    @State private var problem: String?
    @State private var made: URL?
    @State private var job: Task<Void, Never>?
    @State private var confirm = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Group { if let made { LoopingArt(url: made) } else { CoverArt(track: track) } }.frame(width: 240, height: 240).clipShape(.rect(cornerRadius: 16)).frame(maxWidth: .infinity)
                    if let status { HStack { ProgressView(); Text(status) }; Button("Stop", role: .destructive) { job?.cancel() } }
                    if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                    if let made { Button("Use this artwork", systemImage: "checkmark") { if let updated = library.attach(made, as: .loop, to: track.id) { player.refresh(updated) }; dismiss() } }
                }
                Section { Button("Make it move", systemImage: "wand.and.rays") { start { image in try await ArtworkMaker.onDevice(image) { part in Task { @MainActor in status = "Drawing, \(Int(part * 100))%" } } } } }
                    header: { Text("Free, on this iPhone") } footer: { Text("Adds slow drift, a gentle swirl and moving light. No AI, nothing leaves the phone.") }
                Section {
                    TextField("What should move", text: $prompt, axis: .vertical)
                    Button("Generate with AI", systemImage: "sparkles") { confirm = true }.disabled(Secrets.fal.value == nil)
                        .confirmationDialog("fal.ai charges your account about $0.05 for this video. The cover is sent to fal.ai.", isPresented: $confirm, titleVisibility: .visible) {
                            Button("Generate") { start { image in try await ArtworkMaker.withAI(image, prompt: prompt, key: Secrets.fal.value ?? "") { text in Task { @MainActor in status = text } } } }
                        }
                } header: { Text("AI video, paid") } footer: { Text(Secrets.fal.value == nil ? "Add a fal.ai key in Settings to use this." : "Uses Wan 2.2 Turbo at 480p.") }
            }
            .disabled(status != nil && job == nil)
            .navigationTitle("Animated art").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Close") { job?.cancel(); dismiss() } }
        }
    }
    private func start(_ make: @escaping (UIImage) async throws -> URL) {
        guard job == nil else { return }
        problem = nil; status = "Starting"
        job = Task {
            do { made = try await make(try await ArtworkMaker.cover(of: track)) }
            catch is CancellationError {} catch { if !Task.isCancelled { problem = error.localizedDescription } }
            status = nil; job = nil
        }
    }
}
