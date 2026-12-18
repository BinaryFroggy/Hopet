import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// User theme animation renderer: decodes the `.gif` file directly, keeping the GIF's embedded variable delays.
/// See preferences.md §6.2.
struct GIFAnimationView: View {
    let url: URL

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
            let frames = GIFFrameCache.frames(at: url)
            if frames.images.isEmpty {
                Color.clear
            } else {
                let elapsed = context.date.timeIntervalSinceReferenceDate
                let phase = elapsed.truncatingRemainder(dividingBy: max(frames.totalDuration, 0.001))
                let index = frames.index(forElapsed: phase)
                Image(nsImage: frames.images[index])
                    .resizable()
                    .interpolation(.none)
                    .antialiased(false)
                    .scaledToFit()
            }
        }
    }
}

/// Decoded GIF frame sequence with per-frame durations (seconds). All durations are clamped to a lower bound
/// so zero / tiny values don't diverge in the accumulated phase computation.
struct GIFFrames {
    let images: [NSImage]
    let durations: [TimeInterval]
    let totalDuration: TimeInterval

    /// Locates the current frame index from the elapsed phase ([0, totalDuration)).
    /// Accumulates durations until exceeding elapsed; O(n) is fine for GIFs with dozens of frames.
    func index(forElapsed elapsed: TimeInterval) -> Int {
        var acc: TimeInterval = 0
        for (i, d) in durations.enumerated() {
            acc += d
            if elapsed < acc { return i }
        }
        return durations.count - 1
    }
}

/// Global GIF frame cache. Keyed by url.path + mtime, so it invalidates automatically when the file is replaced (re-import).
/// See preferences.md §6.2.
enum GIFFrameCache {
    private static var cache: [String: GIFFrames] = [:]
    private static let empty = GIFFrames(images: [], durations: [], totalDuration: 0)

    static func frames(at url: URL) -> GIFFrames {
        let key = cacheKey(for: url)
        if let hit = cache[key] { return hit }
        let decoded = decode(url)
        cache[key] = decoded
        return decoded
    }

    private static func cacheKey(for url: URL) -> String {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(url.path)|\(mtime)"
    }

    private static func decode(_ url: URL) -> GIFFrames {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return empty }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return empty }

        var images: [NSImage] = []
        var durations: [TimeInterval] = []
        for i in 0..<count {
            guard let cg = CGImageSourceCreateImageAtIndex(source, i, nil) else { continue }
            let size = NSSize(width: CGFloat(cg.width), height: CGFloat(cg.height))
            images.append(NSImage(cgImage: cg, size: size))
            durations.append(frameDuration(source: source, at: i))
        }
        let total = durations.reduce(0, +)
        return GIFFrames(images: images, durations: durations, totalDuration: total)
    }

    private static func frameDuration(source: CGImageSource, at i: Int) -> TimeInterval {
        guard
            let props = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any],
            let gif = props[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        else {
            return 0.1
        }
        if let d = gif[kCGImagePropertyGIFUnclampedDelayTime] as? TimeInterval, d > 0 {
            return max(d, 0.02)
        }
        if let d = gif[kCGImagePropertyGIFDelayTime] as? TimeInterval, d > 0 {
            return max(d, 0.02)
        }
        return 0.1
    }
}
