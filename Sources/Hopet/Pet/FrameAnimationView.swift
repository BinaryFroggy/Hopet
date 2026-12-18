import AppKit
import SwiftUI

/// Frame animation dispatcher: routes by `FrameAnimation` kind to the Bundle PNG, GIF or Codex atlas renderer.
/// The API shape for callers (e.g. PetStageView) stays unchanged.
/// See preferences.md §6.2.
struct FrameAnimationView: View {
    let animation: FrameAnimation

    var body: some View {
        switch animation {
        case let .bundlePNG(directory, fps):
            BundleFrameRenderer(directory: directory, fps: fps)
        case let .gifFile(url):
            GIFAnimationView(url: url)
        case let .codexPetSpriteSheet(url, row, layout, fps):
            CodexPetSpriteSheetView(url: url, row: row, layout: layout, fps: fps)
        }
    }
}

/// Atlas renderer for Codex pets. Reads consecutive visible frames and keeps v2's per-frame durations; it doesn't transcode to GIF at import,
/// which preserves the original alpha channel and avoids an extra copy on disk.
private struct CodexPetSpriteSheetView: View {
    let url: URL
    let row: CodexPetAnimation
    let layout: CodexPetSpriteLayout
    let fps: Double

    var body: some View {
        TimelineView(.animation(minimumInterval: timelineInterval)) { context in
            let frames = CodexPetSpriteSheetCache.frames(at: url, row: row, layout: layout)
            if frames.images.isEmpty {
                Color.clear
            } else {
                let elapsed = context.date.timeIntervalSinceReferenceDate
                let phase = elapsed.truncatingRemainder(dividingBy: max(frames.totalDuration, 0.001))
                Image(nsImage: frames.images[frames.index(forElapsed: phase)])
                    .resizable()
                    .interpolation(.none)
                    .antialiased(false)
                    .scaledToFit()
            }
        }
    }

    private var timelineInterval: TimeInterval {
        layout.spriteVersionNumber == 2 ? 1.0 / 60.0 : 1 / max(fps, 1)
    }
}

/// For built-in themes: loads a PNG frame sequence from a Bundle.module subdirectory, ordered by file name.
private struct BundleFrameRenderer: View {
    let directory: String
    let fps: Double

    var body: some View {
        TimelineView(.animation(minimumInterval: frameDuration)) { context in
            let frames = FrameImageCache.frames(in: directory)
            if frames.isEmpty {
                Color.clear
            } else {
                let elapsed = context.date.timeIntervalSinceReferenceDate
                let index = Int((elapsed / frameDuration).rounded(.down)) % frames.count
                Image(nsImage: frames[index])
                    .resizable()
                    .interpolation(.none)
                    .antialiased(false)
                    .scaledToFit()
            }
        }
    }

    private var frameDuration: TimeInterval {
        // fps=0 or negative would make TimelineView loop forever; clamp to 1.
        1 / max(fps, 1)
    }
}

private enum FrameImageCache {
    private static var cache: [String: [NSImage]] = [:]

    static func frames(in directory: String) -> [NSImage] {
        if let cached = cache[directory] { return cached }
        let resourceDirectory = Bundle.main.resourceURL?
            .appendingPathComponent("Hopet_Hopet.bundle", isDirectory: true)
            .appendingPathComponent(directory, isDirectory: true)
        let urls = (resourceDirectory.flatMap {
            try? FileManager.default.contentsOfDirectory(
                at: $0,
                includingPropertiesForKeys: nil
            )
        } ?? [])
            .filter { $0.pathExtension == "png" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let images = urls.compactMap { NSImage(contentsOf: $0) }
        cache[directory] = images
        return images
    }
}
