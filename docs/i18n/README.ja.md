# ClipGlance

> 以前のインストーラーやスクリーンショットには旧名称 NextFramePlayer が表示されることがあります。プロジェクトとダウンロードはこのサイトで引き続き提供します。

**速く見て、フレーム単位で正確に。** AVFoundation を使った軽量な macOS ネイティブ動画プレーヤーです。タイムラインの下には実際にデコードしたフィルムストリップが並び、トラックパッドの操作に追従し、クリックしたコマでそのまま停止します。同じプレーヤーは Swift パッケージ **ClipGlanceKit** として、自分の Mac アプリに組み込めます。

[ウェブサイト（日本語）](https://ixiehao.github.io/ClipGlance/ja/) · [English](../../README.md) · [简体中文](README.zh-Hans.md) · [ソースコード](https://github.com/ixiehao/ClipGlance) · [問題を報告](https://github.com/ixiehao/ClipGlance/issues/new/choose)

<img src="../../website/assets/player-full.webp" width="880" alt="ClipGlance のメインウインドウ。一時停止した Tears of Steel の映像の下に 8 コマのフィルムストリップ、右にプレイリストと音量">

> **デモ映像のクレジット：** *Tears of Steel*（2012）© Blender Foundation / Blender Institute、[CC BY 3.0](https://creativecommons.org/licenses/by/3.0/) ライセンス。上のスクリーンショット、ウェブサイトの画像、共有カードにはこの映像を使用しています。

## ダウンロード

**ClipGlance 0.2.0 · Kit 0.3.1 · macOS 13+**

- [Apple シリコン ZIP](https://github.com/ixiehao/ClipGlance/releases/download/v0.2.0/NextFramePlayer-0.2.0-Mac-AppleSilicon.zip) · [SHA-256](https://github.com/ixiehao/ClipGlance/releases/download/v0.2.0/NextFramePlayer-0.2.0-Mac-AppleSilicon.zip.sha256)
- [Intel ZIP](https://github.com/ixiehao/ClipGlance/releases/download/v0.2.0/NextFramePlayer-0.2.0-Mac-Intel.zip) · [SHA-256](https://github.com/ixiehao/ClipGlance/releases/download/v0.2.0/NextFramePlayer-0.2.0-Mac-Intel.zip.sha256)
- [SHA-256 チェックサム](https://github.com/ixiehao/ClipGlance/releases/download/v0.2.0/SHA256SUMS.txt)

Mac のチップに合う ZIP を展開し、アプリを「アプリケーション」に移動してください。両版とも Developer ID 署名・Apple 公証済みです。Intel 版は Rosetta で検証済みですが、Intel 実機と旧対応 macOS は未検証です。

オプションの互換バックエンドには LGPL 2.1 以降の FFmpeg と libmpv を使用しています。対応するソース、ライセンス、パッチ、ローカル置換手順を各アプリに同梱しています。 [対応するソースとランタイム (arm64)](https://github.com/ixiehao/ClipGlance/releases/download/v0.2.0/NextFramePlayer-CompatibilityRuntime-0.3.0-arm64-macOS13.zip) · [x86_64](https://github.com/ixiehao/ClipGlance/releases/download/v0.2.0/NextFramePlayer-CompatibilityRuntime-0.3.1-x86_64-macOS13.zip) · [ビルドツール](https://github.com/ixiehao/ClipGlance/releases/download/v0.2.0/NextFramePlayer-CompatibilityRuntime-build-tools.zip) · [LGPL の配布通知](https://github.com/ixiehao/ClipGlance/releases/download/v0.2.0/LGPL-NOTICE.txt).

## 機能

- **フィルムストリップ。** タイムライン下に実際にデコードしたサムネイルを並べます。高さは最大 62pt で、動画の表示アスペクト比に合わせてコマ数と寸法を調整し、すべてのコマを帯の端まで完全に表示します。クリップ全体・10 秒・30 秒の 3 範囲に対応。ホバーでプレビュー、白いガイドをクリックしてシーク、ドラッグで連続閲覧。待機時も表示中のサムネイルを保持します。
- **コマ単位の移動。** ← / → で 1 コマ（⇧ で 5 コマ、⌥ で先頭・末尾へ）。⌘J でタイムコードへジャンプ（`6.5`、`00:00:06.500`、全角数字も可）。J / L で 5 秒移動。
- **再生。** ↑ / ↓ で音量を 5% 刻み、M でミュート。終了時の動作は 4 種類：停止、順に再生、1 本ループ、リストループ。
- **字幕と音声。** 埋め込み字幕トラック、または SRT / WebVTT / ASS / SSA の外部字幕を ±0.1 秒の同期調整付きで。音声トラックの切り替え、システムのピクチャ・イン・ピクチャ。
- **映像。** 左右 90° 回転。⇧⌘S で確認したコマをフル解像度 PNG として保存、⌥⌘C でコピー。元の動画は書き換えません。
- **A–B ループ。** タイムラインに区間を置いて繰り返し再生。
- **情報とウインドウ。** ⌘I でコンテナ、コーデック、符号化・表示解像度、フレームレート、音声トラックを表示。通常ウインドウは映像の比率に合わせます。最前面固定、実際のサイズ、50%、画面に合わせる。 小さいウインドウでは自動的にプログレスバーだけを表示します。
- **既定でプライベート。** 履歴はオフ、アカウントなし、計測なし。アプリが GitHub に接続するのは、より新しい正式版があるかを確認するとき（起動時と「ヘルプ → アップデートを確認…」）だけで、開くかどうかもあなたが選びます。インストーラを自動でダウンロードすることはありません。
- **表示言語。** 英語、简体中文、繁體中文、日本語。システムに従うか、実行中に切り替え。
- **開いたら自動再生。** ファイルを開いたときに再生するか一時停止のままにするかを設定で選べます。初期設定は一時停止です。

## ClipGlanceKit：自分のアプリにプレーヤーを組み込む

このアプリのプレーヤーは `ClipGlanceKit` パッケージそのものです。依存を 1 つ加えるだけで、映像面、フィルムストリップ、ジェスチャ、字幕、音声トラック、ピクチャ・イン・ピクチャが手に入ります。メニュー、キュー、データモデルは自分のままです。

- 標準は AVFoundation です。追加のコンテナやコーデックはオプションの互換再生を利用できます。 オプションの互換バックエンドには LGPL 2.1 以降の FFmpeg と libmpv を使用しています。対応するソース、ライセンス、パッチ、ローカル置換手順を各アプリに同梱しています。
- **小さいフットプリント。** サムネイル生成器は最大 2 つ、キャッシュ上限 24 MiB、3 段階の待機解放。
- **制御はホスト側に。** ウインドウ、メニュー、ショートカット、言語、保存はホストのもの。Kit はセッション、マーカー、書き出し、A–B 区間を安定した API で公開します。
- **バージョン固定。** 組み込む側は特定のコミットを固定するので、Kit を更新しても組み込み済みのアプリが黙って変わることはありません。

```swift
// Package.swift
.package(url: "https://github.com/ixiehao/ClipGlance.git",
         revision: "92baea2e2f44f698a836cbd85bd1483eeab93bb3")

// ホスト target の依存
.product(name: "ClipGlanceKit", package: "ClipGlance")
```

```swift
// SwiftUI ホスト
PlayerView(session: session, markers: markers, language: .japanese)
    .task(id: video) { session.open(video, at: startTime) }
    .onDisappear { session.close() }
```

上の例は **Native ClipGlanceKit 1.0.0**（[Kit-v1.0.0](https://github.com/ixiehao/ClipGlance/tree/Kit-v1.0.0)）を固定します。AVFoundation を使用するネイティブ再生版で、オプションの互換ランタイムは含みません。独立した Latest チャネルの公開版は **Kit-v0.3.1**（`1951fbc`）で、従来の `NextFramePlayerKit` product を提供します。既存のネイティブホストは更新と回帰検証が完了するまで、登録済みの 0.x 固定バージョンを維持します。組み込み手順、ホストのライフサイクル、更新フローは [プレーヤーコンポーネントと統合](../README.md) と [Kit 統合・更新ルール](../Kit接入与更新规范.md) にあります。`bash Scripts/kit-status.sh` でソースと各ホストのロックを照合できます。

### 組み込み済みのアプリ

| | ClipArray | ClipLocate | MP4Flow |
| --- | --- | --- | --- |
| 画面 | <img src="../../website/assets/hosts/shotmap-en.webp" width="230" alt="ClipArray のワークスペース。動画の絵コンテグリッド"> | <img src="../../website/assets/hosts/videolocator.webp" width="230" alt="ClipLocate のライブラリウインドウ。ローカルの動画ファイル一覧"> | <img src="../../website/assets/hosts/mp4flow.webp" width="230" alt="MP4Flow の変換キューとトリミングプレビュー"> |
| 用途 | 動画の絵コンテとフレームシート。プレーヤーはレビュー用ワークスペースの中に | 説明文でローカル素材を検索し、結果を同じフィルムストリップで開いてタグを書き戻す | MP4 変換と軽い編集。トリミングのプレビューとフレーム確認にプレーヤーを使用 |
| リンク | [github.com/ixiehao/ShotMap](https://github.com/ixiehao/ClipArray) | [github.com/ixiehao/VideoLocator](https://github.com/ixiehao/ClipLocate) | [github.com/ixiehao/MP4Flow](https://github.com/ixiehao/MP4Flow) |

## 主なショートカット

| 操作 | ショートカット |
| --- | --- |
| 動画を開く | ⌘O |
| 再生 / 一時停止 | Space |
| 1 コマ戻る / 進む | ← / → |
| 5 コマ戻る / 進む | ⇧← / ⇧→ |
| 5 秒戻る / 進む | J / L |
| 時間へジャンプ | ⌘J |
| 前 / 次の動画 | ⌘[ / ⌘] |
| コマを保存 / コピー | ⇧⌘S / ⌥⌘C |
| 音量 ±5% / ミュート | ↑ / ↓ · M |
| 設定 | ⌘, |

その他（回転、パネル、全画面、実際のサイズ、映像情報）は「ヘルプ → ClipGlance ヘルプ」にあります。

## 動作環境と既知の制限

- **システム**：macOS 13.0 以降、Apple シリコンまたは Intel。
- **形式**：AVFoundation がデコードできる形式。H.264、`hvc1` タグの HEVC、ProRes、MPEG-2 は再生可能。MKV、WebM、AVI、WMV、FLV、`hev1` タグの HEVC は再生できません。実測表は[ウェブサイト](https://ixiehao.github.io/ClipGlance/ja/#formats)と [TESTING](../TESTING.md) にあります。
- Developer ID 署名・Apple 公証済み.
- Intel 版は Rosetta で実際の操作を検証済みです。Intel 実機と旧対応 macOS は未検証です。
- **未検証**：HDR10 / 10-bit の色の正確さ、Dolby Vision。複雑な ASS/SSA の組版はスタイル付きテキストとして再生します。
- **書き込み範囲**：このアプリの環境設定と、履歴を有効にした場合の最近の動画・再生位置だけ。⇧⌘S は選んだ場所に PNG を書くだけです。

## フィードバックとソース

問題があれば macOS のバージョン、Mac の機種、ファイルの種類を添えて [Issues](https://github.com/ixiehao/ClipGlance/issues/new/choose) で報告してください。テスト記録と互換性の一覧は [TESTING](../TESTING.md) にあります。

検証済みのツールチェーンは Xcode 27.2、Swift 6.4.2（Swift tools 5.9）。外部 SwiftPM 依存はありません。

```sh
bash Scripts/build-app.sh arm64     # ローカルの .app を dist/arm64/ に生成
bash Scripts/package-dmg.sh         # DMG を dist/ に生成
swift test --disable-sandbox        # 先に Scripts/make-fixtures.sh を実行
```

パッケージの詳細は[開発ドキュメント](../README.md)、再現できる範囲（アプリバンドルはバイト単位で一致、イメージのハッシュはビルド時刻で変わる）は[インストーラのビルド](../INSTALLER-BUILD.md) にあります。

## ライセンス

[MIT](../../LICENSE)。第三者コンポーネントとアイコンは [NOTICE](../NOTICE.md) に記載：MediaPlayback（MIT）、Tabler Icons Outline v3.57.0（MIT）。3 つのライセンス全文はアプリバンドルに同梱され、「ClipGlance について → ライセンス」からオフラインで読めます。

- ウェブサイトと README のデモ画像および共有カードの映像は *Tears of Steel*（2012）© Blender Foundation / Blender Institute、[CC BY 3.0](https://creativecommons.org/licenses/by/3.0/) ライセンス（[プロジェクトページ](https://mango.blender.org/)）です。この動画はアプリに同梱されていません。
