import AppKit
import SwiftUI

/// SwiftUI wrapper around `NSVisualEffectView`, providing the macOS frosted-glass backdrop shared by
/// the Dynamic Island's collapsed top bar and expanded cards.
///
/// Uses the `.hudWindow` material + `.behindWindow` blendingMode for a dark HUD-style
/// blur, which looks better than `Color.black.opacity(0.85)` on light desktops and keeps macOS system
/// visual consistency. `cornerRadius` changes with state when the outer SwiftUI `.animation` fires.
struct VisualEffectBackground: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode
    let cornerRadius: CGFloat

    init(
        material: NSVisualEffectView.Material = .hudWindow,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow,
        cornerRadius: CGFloat
    ) {
        self.material = material
        self.blendingMode = blendingMode
        self.cornerRadius = cornerRadius
    }

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = blendingMode
        v.state = .active
        v.wantsLayer = true
        v.layer?.cornerRadius = cornerRadius
        v.layer?.masksToBounds = true
        return v
    }

    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        v.material = material
        v.blendingMode = blendingMode
        v.layer?.cornerRadius = cornerRadius
    }
}
