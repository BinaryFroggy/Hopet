import SwiftUI

/// Listener settings: one toggle per tool, acting as a soft mute (a compromise approach).
/// Hooks are already written to ~/.claude/settings.json at app launch;
/// these toggles do not touch the hook files themselves. When off, EventRouter silently drops events,
/// and SceneRouter immediately clears that tool's bubbles that have no pending decision; bubbles still holding
/// permission/askUser stay until the user decides. See preferences.md §3 / §6.1 / §11.6.
struct HooksTab: View {
    let installer: HookInstaller
    @ObservedObject var configStore: ConfigStore
    @State private var doctorReport: String = ""

    var body: some View {
        PreferencesPaneScaffold("Listeners") {
            ForEach(AITool.recognized, id: \.self) { tool in
                HookToggleRow(
                    tool: tool,
                    isOn: Binding(
                        get: { configStore.current.listeners[tool] },
                        set: { v in configStore.update { $0.listeners[tool] = v } }
                    )
                )
            }

            if let failure = installer.lastInstallFailure {
                InstallRefusedBlock(reason: failure)
            }

            DoctorBlock(installer: installer, report: $doctorReport)
        }
    }
}

private struct HookToggleRow: View {
    let tool: AITool
    @Binding var isOn: Bool

    var body: some View {
        PixelCard(tool.displayName.uppercased(), accent: PixelPalette.sky, titleTint: PixelPalette.sky) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(isOn ? "Listening on" : "Listening off")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(isOn ? PixelPalette.mint : .secondary)
                    Text(isOn
                         ? "Hopet reacts to this terminal's hooks."
                         : "Hooks remain installed; idle bubbles cleared, pending ones drain.")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                PixelToggle(isOn: $isOn, tint: PixelPalette.mint)
            }
        }
    }
}

/// Shown when the last hook install refused to rewrite the Claude settings file, so hooks are not installed.
private struct InstallRefusedBlock: View {
    let reason: String

    var body: some View {
        PixelCard("HOOKS NOT INSTALLED", accent: PixelPalette.candyPink, titleTint: PixelPalette.candyPink) {
            Text(reason)
                .font(.system(size: 11, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
    }
}

private struct DoctorBlock: View {
    let installer: HookInstaller
    @Binding var report: String

    var body: some View {
        PixelCard("HOOK DOCTOR", titleTint: PixelPalette.lemon) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("socket, settings, and emit binary checks")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Run") {
                        report = HookDoctor.run(installer: installer)
                    }
                    .buttonStyle(PixelButtonStyle(tint: PixelPalette.sky, prominent: false))
                }

                ScrollView {
                    Text(report.isEmpty ? "Doctor output will appear here." : report)
                        .font(.system(size: 11, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(maxHeight: 180)
            }
        }
    }
}
