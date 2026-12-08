import AVFoundation
import Foundation
import ImageIO
import PocketfinCore
import UniformTypeIdentifiers

/// AVFoundation / ImageIO implementations of the server's platform hooks.
struct IOSMediaPlatform: MediaPlatform {

    /// AVFoundation's async loaders, bridged for the scanner's background queue.
    private func wait<T>(_ op: @escaping @Sendable () async throws -> T) -> T? where T: Sendable {
        let sem = DispatchSemaphore(value: 0)
        let box = ResultBox<T>()
        Task.detached {
            box.value = try? await op()
            sem.signal()
        }
        return sem.wait(timeout: .now() + 20) == .timedOut ? nil : box.value
    }

    func audioInfo(_ url: URL) -> ProbeResult? {
        let asset = AVURLAsset(url: url)
        return wait {
            var r = ProbeResult()
            let dur = try await asset.load(.duration)
            if dur.isNumeric { r.duration = dur.seconds }
            var items = try await asset.load(.commonMetadata)
            for format in try await asset.load(.availableMetadataFormats) {
                items += try await asset.loadMetadata(for: format)
            }
            for item in items {
                let key = (item.commonKey?.rawValue ?? (item.key as? String) ?? "").lowercased()
                let id = item.identifier?.rawValue ?? ""
                let str = try? await item.load(.stringValue)
                let num = try? await item.load(.numberValue)
                switch key {
                case "title" where r.title == nil: r.title = str
                case "artist" where r.artist == nil: r.artist = str
                case "albumname" where r.album == nil: r.album = str
                case "type" where r.genre == nil: r.genre = str
                case "creationdate" where r.year == nil: r.year = str.flatMap { Int($0.prefix(4)) }
                default: break
                }
                // Album artist and track/disc numbers aren't common keys.
                if id.hasSuffix("TPE2") || id.hasSuffix("aART") || id.lowercased().hasSuffix("albumartist") {
                    r.albumArtist = r.albumArtist ?? str
                }
                if id.hasSuffix("TRCK") || id.hasSuffix("trkn") || id.lowercased().hasSuffix("tracknumber") {
                    r.track = r.track ?? str.flatMap { Int($0.split(separator: "/").first ?? "") } ?? num?.intValue ?? Self.packedNumber(item)
                }
                if id.hasSuffix("TPOS") || id.hasSuffix("disk") || id.lowercased().hasSuffix("discnumber") {
                    r.disc = r.disc ?? str.flatMap { Int($0.split(separator: "/").first ?? "") } ?? num?.intValue ?? Self.packedNumber(item)
                }
                if r.year == nil, id.hasSuffix("TYER") || id.hasSuffix("TDRC") || id.hasSuffix("©day") || id.lowercased().hasSuffix("date") {
                    r.year = str.flatMap { Int($0.prefix(4)) }
                }
                if r.genre == nil, id.hasSuffix("TCON") || id.hasSuffix("©gen") || id.lowercased().hasSuffix("genre") { r.genre = str }
            }
            return r
        }
    }

    /// iTunes trkn/disk atoms are binary: 2 pad bytes then a big-endian UInt16.
    private static func packedNumber(_ item: AVMetadataItem) -> Int? {
        guard let d = item.dataValue, d.count >= 4 else { return nil }
        let n = Int(d[d.startIndex + 2]) << 8 | Int(d[d.startIndex + 3])
        return n > 0 ? n : nil
    }

    func videoInfo(_ url: URL) -> ProbeResult? {
        let asset = AVURLAsset(url: url)
        return wait {
            guard try await asset.load(.isPlayable) else { return ProbeResult() }
            var r = ProbeResult()
            let dur = try await asset.load(.duration)
            if dur.isNumeric { r.duration = dur.seconds }
            for track in try await asset.load(.tracks) {
                let kind: StreamInfo.Kind
                switch track.mediaType {
                case .video: kind = .video
                case .audio: kind = .audio
                case .subtitle, .closedCaption, .text: kind = .subtitle
                default: continue
                }
                var codec = "unknown"
                if let fd = try await track.load(.formatDescriptions).first {
                    codec = Self.codecName(CMFormatDescriptionGetMediaSubType(fd))
                }
                var s = StreamInfo(kind: kind, codec: codec)
                if kind == .video {
                    let size = try await track.load(.naturalSize)
                    s.width = Int(abs(size.width)); s.height = Int(abs(size.height))
                    let t = try await track.load(.preferredTransform)
                    let deg = Int((atan2(Double(t.b), Double(t.a)) * 180 / .pi).rounded())
                    if deg != 0 { s.rotation = deg }
                }
                s.language = try? await track.load(.languageCode)
                r.streams.append(s)
            }
            return r
        }
    }

    private static func codecName(_ code: FourCharCode) -> String {
        let chars = [24, 16, 8, 0].map { Character(UnicodeScalar(UInt8((code >> $0) & 0xFF))) }
        let f = String(chars)
        switch f {
        case "avc1", "avc3": return "h264"
        case "hvc1", "hev1": return "hevc"
        case "aac ", "mp4a": return "aac"
        case "ac-3": return "ac3"
        case "ec-3": return "eac3"
        case ".mp3": return "mp3"
        default: return f.trimmingCharacters(in: .whitespaces).lowercased()
        }
    }

    func makeThumbnail(video: URL, to dest: URL) -> Bool {
        let asset = AVURLAsset(url: video)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 960, height: 960)
        let image: CGImage? = wait {
            let dur = try await asset.load(.duration)
            let at = dur.isNumeric && dur.seconds > 30 ? CMTime(seconds: min(dur.seconds * 0.1, 300), preferredTimescale: 600) : .zero
            return try await gen.image(at: at).image
        }
        guard let img = image else { return false }
        return Self.writeJPEG(img, to: dest, quality: 0.8)
    }

    func extractArtwork(audio: URL, to dest: URL) -> Bool {
        let asset = AVURLAsset(url: audio)
        let data: Data? = wait { () async throws -> Data in
            for item in try await asset.load(.commonMetadata) where item.commonKey == .commonKeyArtwork {
                if let d = try await item.load(.dataValue) { return d }
            }
            return Data()
        }
        guard let d = data, !d.isEmpty else { return false }
        return (try? d.write(to: dest, options: .atomic)) != nil
    }

    func resizeImage(_ url: URL, maxWidth: Int?, maxHeight: Int?, quality: Int?) -> Data? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { return nil }
        var scale = 1.0
        if let mw = maxWidth { scale = min(scale, Double(mw) / Double(w)) }
        if let mh = maxHeight { scale = min(scale, Double(mh) / Double(h)) }
        guard scale < 0.95 else { return nil } // already small enough: serve the original
        let maxPixel = Int(Double(max(w, h)) * scale)
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, thumb, [kCGImageDestinationLossyCompressionQuality: Double(quality ?? 85) / 100] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    /// Renders the video upright, scaled into a 16:9 frame with black bars, as H.264/AAC MP4.
    func makeTVVersion(video: URL, to dest: URL) -> Bool {
        let asset = AVURLAsset(url: video)
        guard let (track, natural, transform, duration) = wait({ () async throws -> (AVAssetTrack, CGSize, CGAffineTransform, CMTime)? in
            guard let t = try await asset.loadTracks(withMediaType: .video).first else { return nil }
            return (t, try await t.load(.naturalSize), try await t.load(.preferredTransform), try await asset.load(.duration))
        }) ?? nil else { return false }

        // Upright size of the picture, then fit it into a 16:9 canvas.
        let upright = CGRect(origin: .zero, size: natural).applying(transform)
        let outH = min(1080, max(360, Int(abs(upright.height)) / 2 * 2))
        let outW = outH * 16 / 9 / 2 * 2
        let scale = min(CGFloat(outW) / abs(upright.width), CGFloat(outH) / abs(upright.height))
        var t = transform.concatenating(CGAffineTransform(translationX: -upright.minX, y: -upright.minY))
        t = t.concatenating(CGAffineTransform(scaleX: scale, y: scale))
        t = t.concatenating(CGAffineTransform(translationX: (CGFloat(outW) - abs(upright.width) * scale) / 2,
                                              y: (CGFloat(outH) - abs(upright.height) * scale) / 2))

        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
        layer.setTransform(t, at: .zero)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: duration)
        instruction.layerInstructions = [layer]
        instruction.backgroundColor = CGColor(red: 0, green: 0, blue: 0, alpha: 1)
        let composition = AVMutableVideoComposition()
        composition.renderSize = CGSize(width: outW, height: outH)
        let fps = wait { try await track.load(.nominalFrameRate) } ?? 30
        composition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, min(60, fps.rounded()))))
        composition.instructions = [instruction]

        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else { return false }
        export.videoComposition = composition
        export.outputURL = dest
        export.outputFileType = .mp4
        export.shouldOptimizeForNetworkUse = true
        let sem = DispatchSemaphore(value: 0)
        export.exportAsynchronously { sem.signal() }
        sem.wait()
        if export.status != .completed { NSLog("TV version failed: \(String(describing: export.error))") }
        return export.status == .completed
    }

    private static func writeJPEG(_ img: CGImage, to url: URL, quality: Double) -> Bool {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(dest)
    }
}

private final class ResultBox<T>: @unchecked Sendable { var value: T? }
