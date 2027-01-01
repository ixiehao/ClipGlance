import AppKit
import SwiftUI
import NextFramePlayerKit

enum SettingsSection: String, CaseIterable {
    case components, playback, privacy, window

    var icon: String {
        switch self {
        case .components: return "folder-open"
        case .playback: return "player-play"
        case .privacy: return "info-circle"
        case .window: return "layout-sidebar-right"
        }
    }

    @MainActor func title(_ copy: ComponentSettingsText) -> String {
        switch self {
        case .components: return copy.components
        case .playback: return PlayerText.string("Playback")
        case .privacy: return PlayerText.string("Privacy")
        case .window: return PlayerText.string("Window")
        }
    }
}

struct ComponentSettingsText {
    let components: String
    let introduction: String
    let licenseTitle: String
    let sourceTitle: String
    let sourcePurpose: String
    let oneClick: String
    let getSource: String
    let viewSource: String
    let importLocal: String
    let sourceReady: String
    let sourceMissing: String
    let processing: String
    let failed: String
    let failedStatus: String
    let retry: String
    let offline: String
    let location: String

    @MainActor static func localized(_ language: PlayerLanguage) -> Self {
        let resolved = language == .system ? PlayerText.systemLanguage(preferences: Locale.preferredLanguages) : language
        switch resolved {
        case .simplifiedChinese:
            return Self(components: "播放组件", introduction: "普通方式打开视频，播放器自动选择可用的播放引擎。", licenseTitle: "开源许可证", sourceTitle: "第三方源码", sourcePurpose: "普通用户无需安装，获取源码不会增加可播放格式。提供双架构完整对应源码、许可证和构建说明，供开发者查看、审计或自行重建兼容引擎。", oneClick: "一键安装", getSource: "一键获取源码", viewSource: "查看源码", importLocal: "导入本地附件…", sourceReady: "已获取", sourceMissing: "未获取", processing: "正在验证并准备…", failed: "操作未完成，请重试或导入本地附件。", failedStatus: "需重试", retry: "重试", offline: "已有 ZIP？可直接导入；下载目录内的匹配附件会自动优先使用。", location: "显示文件位置")
        case .traditionalChinese:
            return Self(components: "播放元件", introduction: "以一般方式開啟影片，播放器自動選擇可用的播放引擎。", licenseTitle: "開放原始碼授權", sourceTitle: "第三方原始碼", sourcePurpose: "一般使用者無需安裝，取得原始碼不會增加可播放格式。提供雙架構完整對應原始碼、授權及建置說明，供開發者查看、稽核或自行重建相容引擎。", oneClick: "一鍵安裝", getSource: "一鍵取得原始碼", viewSource: "查看原始碼", importLocal: "匯入本機附件…", sourceReady: "已取得", sourceMissing: "未取得", processing: "正在驗證並準備…", failed: "操作未完成，請重試或匯入本機附件。", failedStatus: "需重試", retry: "重試", offline: "已有 ZIP？可直接匯入；下載資料夾中的相符附件會優先使用。", location: "顯示檔案位置")
        case .japanese:
            return Self(components: "コンポーネント", introduction: "通常どおり動画を開くと、利用できる再生エンジンを自動で選択します。", licenseTitle: "オープンソースライセンス", sourceTitle: "サードパーティ製ソース", sourcePurpose: "通常の利用者はインストール不要です。取得しても再生形式は増えません。両アーキテクチャの完全な対応ソース、ライセンス、ビルド手順を閲覧・監査・再ビルド用に提供します。", oneClick: "ワンクリックでインストール", getSource: "ソースを一括取得", viewSource: "ソースを表示", importLocal: "ローカルファイルを読み込む…", sourceReady: "取得済み", sourceMissing: "未取得", processing: "検証・準備中…", failed: "完了できませんでした。再試行するかローカルファイルを選択してください。", failedStatus: "再試行が必要", retry: "再試行", offline: "ZIP をお持ちの場合は直接読み込めます。ダウンロードフォルダ内の対応ファイルは優先して使用します。", location: "ファイルの場所を表示")
        default:
            return Self(components: "Components", introduction: "Open videos normally. The player selects an available playback engine automatically.", licenseTitle: "Open Source Licenses", sourceTitle: "Third-party source", sourcePurpose: "Ordinary users do not need to install source code. It adds no playback formats. Complete corresponding source, licenses and build instructions for both architectures are provided for inspection, auditing and rebuilding the engine.", oneClick: "Install engine", getSource: "Get source code", viewSource: "View source", importLocal: "Import local ZIP…", sourceReady: "Downloaded", sourceMissing: "Not downloaded", processing: "Verifying and preparing…", failed: "Could not complete. Retry or import a local attachment.", failedStatus: "Needs retry", retry: "Retry", offline: "Already have a ZIP? Import it directly. Matching files in Downloads are used first.", location: "Show location")
        }
    }
}

@MainActor
struct SettingsView: View {
    @ObservedObject var model: PlayerModel

    var body: some View {
        let text = ComponentSettingsText.localized(model.language)
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(SettingsSection.allCases, id: \.self) { section in
                    Button { model.settingsSection = section } label: {
                        HStack(spacing: 10) {
                            PlayerIcon(section.icon, size: 18)
                                .foregroundStyle(model.settingsSection == section ? PlayerPalette.marker : PlayerPalette.secondary)
                            Text(section.title(text))
                                .font(.system(size: 13, weight: model.settingsSection == section ? .semibold : .regular))
                                .foregroundStyle(PlayerPalette.primary)
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 11).padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(model.settingsSection == section ? PlayerPalette.raised : .clear, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(model.settingsSection == section ? .isSelected : [])
                    .accessibilityIdentifier("settings-section-\(section.rawValue)")
                }
                Spacer()
                Button { model.restoreDefaultPreferences() } label: {
                    HStack(spacing: 8) {
                        PlayerIcon("refresh", size: 15)
                        Text(PlayerText.string("Restore Defaults")).font(.system(size: 11))
                    }
                    .foregroundStyle(PlayerPalette.secondary)
                    .padding(10)
                }
                .buttonStyle(.plain)
            }
            .padding(12).frame(width: 172)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(PlayerPalette.chrome)
            Divider().overlay(PlayerPalette.separator)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(model.settingsSection.title(text))
                            .font(.system(size: 23, weight: .semibold))
                            .foregroundStyle(PlayerPalette.primary)
                        if model.settingsSection == .components {
                            Text(text.introduction)
                                .font(.system(size: 12)).foregroundStyle(PlayerPalette.secondary)
                        }
                    }
                    switch model.settingsSection {
                    case .components: components(text)
                    case .playback: playback
                    case .privacy: privacy
                    case .window: window
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
            }
            .background(PlayerPalette.canvas.opacity(0.35))
        }
        .frame(width: 760, height: 560)
        .background(PlayerPalette.panel)
        .environment(\.colorScheme, .dark)
        .environment(\.locale, model.language.locale)
        .environment(\.playerLanguage, model.language)
    }

    private func components(_ text: ComponentSettingsText) -> some View {
        let copy = StandaloneCompatibility.copy(model.language)
        return VStack(alignment: .leading, spacing: 14) {
            ComponentCard(icon: "movie", title: copy.title, purpose: copy.purpose,
                          detail: "libmpv 0.41.0 · FFmpeg 9.1" + sizeLabel(model.compatibilityAsset?.bytes),
                          location: model.compatibilityEngineLocation, status: model.compatibilityEngineStatus,
                          missing: copy.notInstalled, ready: copy.installed,
                          actionTitle: text.oneClick,
                          text: text, progress: model.engineInstallation, busy: model.compatibilityPreparing,
                          primaryEnabled: model.compatibilityAsset != nil,
                          showsPrimary: model.compatibilityEngineStatus != .ready,
                          identifier: "settings-compatibility") {
                model.chooseCompatibilityEngine()
            } localAction: { model.chooseCompatibilityEngine(localOnly: true) }
            Text(text.offline)
                .font(.system(size: 11)).foregroundStyle(PlayerPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func sizeLabel(_ bytes: Int64?) -> String {
        bytes.map { String(format: " · %.1f MB", Double($0) / 1_000_000) } ?? ""
    }

    private var playback: some View {
        standardCard {
            preferenceRow(PlayerText.string("When Opening a File")) {
                Picker(PlayerText.string("When Opening a File"), selection: $model.autoplayOnOpen) {
                    Text(PlayerText.string("Start Paused")).tag(false)
                    Text(PlayerText.string("Play Automatically")).tag(true)
                }.labelsHidden().pickerStyle(.menu).id(model.language)
            }
            Divider()
            preferenceRow(PlayerText.string("Playback Mode")) {
                Picker(PlayerText.string("Playback Mode"), selection: $model.playbackMode) {
                    ForEach(PlaybackMode.allCases, id: \.rawValue) { mode in Text(PlayerText.string(mode.titleKey)).tag(mode) }
                }.labelsHidden().pickerStyle(.menu).id(model.language)
            }
            Divider()
            preferenceRow(PlayerText.string("Time Display")) {
                Picker(PlayerText.string("Time Display"), selection: $model.timeDisplay) {
                    ForEach(TimeDisplayMode.allCases, id: \.rawValue) { mode in Text(PlayerText.string(mode.titleKey)).tag(mode) }
                }.labelsHidden().pickerStyle(.menu).id(model.language)
            }
        }
    }

    private var privacy: some View {
        standardCard {
            Toggle(PlayerText.string("Save History"), isOn: $model.savesHistory)
                .accessibilityIdentifier("settings-save-history")
            Text(PlayerText.string("History is off by default. Turning it on saves history on this Mac. Turning it off immediately clears recent videos and playback positions."))
                .font(.system(size: 12)).foregroundStyle(PlayerPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            Toggle(PlayerText.string("Remember Playback Position"), isOn: Binding(
                get: { model.canRememberPlaybackPosition }, set: { model.remembersPlaybackPosition = $0 }
            )).disabled(!model.savesHistory)
            HStack {
                Spacer(minLength: 0)
                Button(PlayerText.string("Forget Saved Playback Positions")) { model.forgetPlaybackPositions() }
                Button(PlayerText.string("Clear History")) { model.clearHistory() }
            }.disabled(!model.savesHistory)
        }
    }

    private var window: some View {
        standardCard { Toggle(PlayerText.string("Always on Top"), isOn: $model.windowAlwaysOnTop) }
    }

    private func preferenceRow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack {
            Text(title).foregroundStyle(PlayerPalette.primary)
            Spacer(minLength: 12)
            content().frame(width: 220)
        }
    }

    private func standardCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14, content: content)
            .font(.system(size: 13)).foregroundStyle(PlayerPalette.primary)
            .padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(PlayerPalette.panel, in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(PlayerPalette.separator, lineWidth: 1) }
    }
}

@MainActor
struct ComponentCard: View {
    let icon: String
    let title: String
    let purpose: String
    let detail: String
    let location: URL?
    let status: StandaloneCompatibility.EngineStatus
    let missing: String
    let ready: String
    let actionTitle: String
    let text: ComponentSettingsText
    @Environment(\.playerLanguage) private var language
    @ObservedObject var progress: ComponentInstallationProgress
    let busy: Bool
    let primaryEnabled: Bool
    var showsPrimary = true
    let identifier: String
    let primaryAction: () -> Void
    let localAction: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .top, spacing: 12) {
                PlayerIcon(icon, size: 25)
                    .foregroundStyle(PlayerPalette.marker)
                    .frame(width: 46, height: 46)
                    .background(PlayerPalette.marker.opacity(0.11), in: RoundedRectangle(cornerRadius: 11))
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(PlayerPalette.primary)
                    Text(detail).font(.system(size: 11)).foregroundStyle(PlayerPalette.secondary)
                }
                Spacer(minLength: 4)
                HStack(spacing: 5) {
                    Circle().fill(statusColor).frame(width: 7, height: 7)
                    Text(statusText).font(.system(size: 11, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(statusColor)
                .padding(.vertical, 5).padding(.horizontal, 8)
                .background(statusColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
                .accessibilityIdentifier(identifier + "-status")
            }
            Text(purpose).font(.system(size: 12)).foregroundStyle(PlayerPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            progressContent
            if status == .ready, let location {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([location])
                } label: {
                    HStack(spacing: 6) {
                        PlayerIcon("folder", size: 13)
                        Text(text.location).font(.system(size: 11))
                    }.foregroundStyle(PlayerPalette.secondary)
                }
                .buttonStyle(.plain)
                .help(location.path)
                .accessibilityHint(location.path)
            }
            HStack(spacing: 12) {
                if showsPrimary {
                    Button(isFailure && status != .ready ? text.retry : actionTitle, action: primaryAction)
                        .buttonStyle(ComponentPrimaryButtonStyle())
                        .disabled(busy || !primaryEnabled)
                        .accessibilityIdentifier(identifier + "-install")
                }
                Button(text.importLocal, action: localAction)
                    .buttonStyle(ComponentSecondaryButtonStyle())
                    .disabled(busy)
                    .accessibilityIdentifier(identifier + "-offline")
                Spacer(minLength: 0)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PlayerPalette.panel, in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(PlayerPalette.separator, lineWidth: 1) }
    }

    @ViewBuilder private var progressContent: some View {
        switch progress.phase {
        case let .downloading(received, total):
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: Double(min(received,total)), total: Double(max(1,total))).tint(PlayerPalette.marker)
                HStack {
                    Text(String(format: "%.1f / %.1f MB", Double(received) / 1_000_000, Double(total) / 1_000_000))
                        .monospacedDigit().font(.system(size: 11)).foregroundStyle(PlayerPalette.secondary)
                    Spacer()
                    Button(PlayerText.string("Cancel")) { progress.cancel() }.buttonStyle(.plain)
                        .foregroundStyle(PlayerPalette.marker).accessibilityIdentifier(identifier + "-cancel")
                }
            }
        case .installing:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(text.processing).font(.system(size: 11)).foregroundStyle(PlayerPalette.secondary)
            }
        case let .failed(error):
            Text(error.message(language: language) + " " + text.failed)
                .font(.system(size: 11)).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        case .idle: EmptyView()
        }
    }

    private var isFailure: Bool { if case .failed = progress.phase { return true }; return false }
    private var statusText: String {
        if busy { return text.processing }
        if status == .ready { return ready }
        if isFailure || status == .rejected { return text.failedStatus }
        return missing
    }
    private var statusColor: Color {
        if busy { return PlayerPalette.secondary }
        if status == .ready { return Color(red: 0.37, green: 0.79, blue: 0.55) }
        return isFailure || status == .rejected ? .orange : PlayerPalette.secondary
    }
}

private struct ComponentPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color.black.opacity(enabled ? 0.9 : 0.5))
            .padding(.horizontal, 16).padding(.vertical, 9)
            .background(PlayerPalette.marker.opacity(enabled ? (configuration.isPressed ? 0.78 : 1) : 0.42), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct ComponentSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .medium))
            .foregroundStyle(PlayerPalette.primary.opacity(enabled ? 1 : 0.42))
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(PlayerPalette.raised.opacity(configuration.isPressed ? 0.65 : 1), in: RoundedRectangle(cornerRadius: 8))
    }
}
