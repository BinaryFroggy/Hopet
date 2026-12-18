import Foundation
import SwiftUI

/// Pet state for a single session or after aggregation. rawValue maps 1:1 to animation keys in manifest.json.
public enum PetState: String, Codable, CaseIterable, Hashable, Sendable {
    case idle
    case thinking
    case responding
    case toolUse          = "tool-use"
    case permissionPrompt = "permission-prompt"
    case askUser          = "ask-user"
    case completed
    case errorInterrupted = "error-interrupted"

    /// Priority number. Lower wins (see hooks-and-priority.md §2).
    public var priority: Int {
        switch self {
        case .askUser:          return 0
        case .permissionPrompt: return 1
        case .errorInterrupted: return 2
        case .toolUse:          return 3
        case .thinking:         return 4
        case .responding:       return 5
        case .completed:        return 6
        case .idle:             return 7
        }
    }

    /// Emoji-free state text (for bubble UI; color is carried by a separate status dot, so no emoji needed).
    public var badgeLabel: String {
        switch self {
        case .idle:             return "Idle"
        case .responding:       return "Responding"
        case .thinking:         return "Thinking"
        case .toolUse:          return "Tool"
        case .permissionPrompt: return "Permission"
        case .askUser:          return "Ask"
        case .completed:        return "Done"
        case .errorInterrupted: return "Error"
        }
    }

    /// Placeholder glyph for the state (used by OverviewTab / ThemePackage fallback).
    public var glyph: String {
        switch self {
        case .idle:             return "💤"
        case .responding:       return "💬"
        case .thinking:         return "🌀"
        case .toolUse:          return "🛠"
        case .permissionPrompt: return "⚠️"
        case .askUser:          return "❓"
        case .completed:        return "✓"
        case .errorInterrupted: return "✗"
        }
    }

    /// v0.1 placeholder text badge (shown in place of the seal when there is no animation).
    public var badgeText: String { "\(glyph) \(badgeLabel)" }

    /// Whether this is an in-progress state "driven by the user/tool". idle / completed / errorInterrupted are terminal/static.
    /// Single source of truth for three uses: EventRouter's auto-sweep of dead sessions, the wording branch of Session.stateDurationPhrase,
    /// and toggling the time-prefix icon in collapsed bubbles.
    public var isRunning: Bool {
        switch self {
        case .thinking, .responding, .toolUse, .askUser, .permissionPrompt: return true
        case .idle, .completed, .errorInterrupted: return false
        }
    }

    /// Notch bar text (feature.md §3.1).
    public var notchCaption: String {
        switch self {
        case .idle:             return "Idle"
        case .responding:       return "Responding…"
        case .thinking:         return "Thinking deeply…"
        case .toolUse:          return "Running tool…"
        case .permissionPrompt: return "⚠️ Permission needed"
        case .askUser:          return "❓ Waiting for your answer"
        case .completed:        return "Done ✓"
        case .errorInterrupted: return "Interrupted"
        }
    }

    /// State color (features.md §3.1 color mapping).
    /// 8-bit pixel style: saturation pushed close to primary colors so the status square at the bubble's top left, the permission shield and button tints
    /// "pop" on the white pixel shell. idle / errorInterrupted stay neutral gray to avoid stealing attention.
    public var accentColor: Color {
        switch self {
        case .idle:             return Color(white: 0.55)
        case .responding:       return Color(red: 0.18, green: 0.55, blue: 0.98) // vivid blue
        case .thinking:         return Color(red: 0.62, green: 0.30, blue: 0.94) // vivid purple
        case .toolUse:          return Color(red: 0.10, green: 0.78, blue: 0.78) // vivid teal
        case .permissionPrompt: return Color(red: 0.97, green: 0.28, blue: 0.32) // vivid red
        case .askUser:          return Color(red: 0.99, green: 0.78, blue: 0.10) // vivid yellow
        case .completed:        return Color(red: 0.20, green: 0.82, blue: 0.42) // vivid green
        case .errorInterrupted: return Color(white: 0.55)
        }
    }
}
