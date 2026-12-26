import AppKit
import SwiftUI
import NextFramePlayerKit

/// Compact preferences page opened from the application menu (⌘,). Every
/// change applies immediately and is stored by `PlayerModel`.
@MainActor
struct SettingsView: View {
    @ObservedObject var model: PlayerModel

    var body: some View {
        // Reading `language` re-evaluates the page when the menu language changes.
        let _ = model.language
        VStack(alignment: .leading, spacing: 14) {
            section(PlayerText.string("Playback")) {
                HStack {
                    Text(PlayerText.string("When Opening a File"))
                        .font(.system(size: 12))
                        .foregroundStyle(PlayerPalette.primary)
                    Spacer(minLength: 12)
                    Picker(PlayerText.string("When Opening a File"), selection: $model.autoplayOnOpen) {
                        Text(PlayerText.string("Start Paused")).tag(false)
                        Text(PlayerText.string("Play Automatically")).tag(true)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 190)
                }
                HStack {
                    Text(PlayerText.string("Playback Mode"))
                        .font(.system(size: 12))
                        .foregroundStyle(PlayerPalette.primary)
                    Spacer(minLength: 12)
                    Picker(PlayerText.string("Playback Mode"), selection: $model.playbackMode) {
                        ForEach(PlaybackMode.allCases, id: \.rawValue) { mode in
                            Text(PlayerText.string(mode.titleKey)).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 190)
                }
                HStack {
                    Text(PlayerText.string("Time Display"))
                        .font(.system(size: 12))
                        .foregroundStyle(PlayerPalette.primary)
                    Spacer(minLength: 12)
                    Picker(PlayerText.string("Time Display"), selection: $model.timeDisplay) {
                        ForEach(TimeDisplayMode.allCases, id: \.rawValue) { mode in
                            Text(PlayerText.string(mode.titleKey)).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 190)
                }
            }
            section(PlayerText.string("Privacy")) {
                Toggle(PlayerText.string("Save History"), isOn: $model.savesHistory)
                    .font(.system(size: 12))
                    .foregroundStyle(PlayerPalette.primary)
                    .accessibilityIdentifier("settings-save-history")
                Text(PlayerText.string("History is off by default. Turning it on saves history on this Mac. Turning it off immediately clears recent videos and playback positions."))
                    .font(.system(size: 11))
                    .foregroundStyle(PlayerPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Toggle(PlayerText.string("Remember Playback Position"), isOn: Binding(
                    get: { model.canRememberPlaybackPosition },
                    set: { model.remembersPlaybackPosition = $0 }
                ))
                .font(.system(size: 12))
                .foregroundStyle(PlayerPalette.primary)
                .disabled(!model.savesHistory)
                HStack {
                    Spacer(minLength: 0)
                    Button(PlayerText.string("Forget Saved Playback Positions")) {
                        model.forgetPlaybackPositions()
                    }
                    .disabled(!model.savesHistory)
                    Button(PlayerText.string("Clear History")) {
                        model.clearHistory()
                    }
                    .disabled(!model.savesHistory)
                }
                .font(.system(size: 12))
            }
            section(PlayerText.string("Window")) {
                Toggle(PlayerText.string("Always on Top"), isOn: $model.windowAlwaysOnTop)
                    .font(.system(size: 12))
                    .foregroundStyle(PlayerPalette.primary)
            }
            HStack {
                Spacer(minLength: 0)
                Button(PlayerText.string("Restore Defaults")) {
                    model.restoreDefaultPreferences()
                }
                .font(.system(size: 12))
            }
        }
        .padding(18)
        .frame(width: 420)
        .background(PlayerPalette.chrome)
        .environment(\.colorScheme, .dark)
        .environment(\.locale, model.language.locale)
        .environment(\.playerLanguage, model.language)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(PlayerPalette.secondary)
            VStack(alignment: .leading, spacing: 10, content: content)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(PlayerPalette.raised.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}
