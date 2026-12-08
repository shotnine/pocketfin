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

    private static func writeJPEG(_ img: CGImage, to url: URL, quality: Double) -> Bool {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(dest)
    }
}

private final class ResultBox<T>: @unchecked Sendable { var value: T? }
