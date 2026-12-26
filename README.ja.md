# NextFramePlayer

**速く見て、フレーム単位で正確に。** AVFoundation を使った macOS ネイティブの動画プレーヤーです。タイムラインの下には実際にデコードしたフィルムストリップが並び、トラックパッドの操作に追従し、クリックしたコマでそのまま停止します。同じプレーヤーは Swift パッケージ **NextFramePlayerKit** として、自分の Mac アプリに組み込めます。

[ウェブサイト（日本語）](https://ixiehao.github.io/NextFramePlayer/ja/) · [English](README.en.md) · [简体中文](README.md) · [ソースコード](https://github.com/ixiehao/NextFramePlayer) · [問題を報告](https://github.com/ixiehao/NextFramePlayer/issues/new/choose)

<img src="website/assets/player-full.webp" width="880" alt="NextFramePlayer のメインウインドウ。一時停止した映像の下に 10 コマのフィルムストリップ、左にプレイリストと音量">

## ダウンロード

パブリックベータ **0.1.0 (15)**。macOS 13.0 以降が必要です。お使いの Mac に合うディスクイメージを選び、開いてアプリを「アプリケーション」へドラッグしてください。

| チップ | パッケージ | サイズ | 署名 | 検証状況 |
| --- | --- | --- | --- | --- |
| Apple シリコン（arm64） | [NextFramePlayer-0.1.0-Mac-AppleSilicon.dmg](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.1.0-beta.1/NextFramePlayer-0.1.0-Mac-AppleSilicon.dmg) · [SHA-256](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.1.0-beta.1/NextFramePlayer-0.1.0-Mac-AppleSilicon.dmg.sha256) | 1.1 MB | ad-hoc、公証なし | この DMG から実際にインストールし、起動・再生まで確認済み |
| Intel（x86_64） | [NextFramePlayer-0.1.0-Mac-Intel.dmg](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.1.0-beta.1/NextFramePlayer-0.1.0-Mac-Intel.dmg) · [SHA-256](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.1.0-beta.1/NextFramePlayer-0.1.0-Mac-Intel.dmg.sha256) | 1.2 MB | ad-hoc、公証なし | **クロスコンパイル・署名・パッケージ構造の検証のみ。Intel 実機では未実行** |

以前の ZIP と `SHA256SUMS.txt` は [v0.1.0-beta.1 リリースページ](https://github.com/ixiehao/NextFramePlayer/releases/tag/v0.1.0-beta.1) に残しています。

### インストール

1. ダウンロードした DMG を開き、**NextFramePlayer** を「アプリケーション」フォルダのショートカットへドラッグします。
2. 「アプリケーション」から起動します。ad-hoc 署名で公証がないため、初回起動が macOS に止められる場合があります。
3. 止められた場合は「システム設定 → プライバシーとセキュリティ」で「このまま開く」を選び、確認します。
4. ⌘O で動画を開くか、ウインドウへドロップします。タイムラインの下にフィルムストリップが現れます。

ダウンロードの検証（任意）：

```sh
shasum -a 256 NextFramePlayer-0.1.0-Mac-AppleSilicon.dmg   # .dmg.sha256 の内容と一致すること
```

## 機能

**フィルムストリップとシーク**
- タイムライン下には実際にデコードしたフィルムストリップが並び、コマ数はウインドウ幅に応じて 6 コマから 16 コマまで変わります（おおむね 82 ポイントごとに 1 コマ）。クリップ全体・10 秒・30 秒の 3 つの範囲に対応し、再生ヘッド付近から先に、残りはまとめて補充します。
- ホバーで独立プレビュー、クリックでそのコマの実際のサンプル時刻へ、ドラッグで連続閲覧。Option で微調整し、慣性の尾を抑えます。
- 一時停止して 20 秒操作がないと、画面に出ていないサムネイルだけを解放します。表示中の帯はそのまま残り、空白のコマも再デコードのちらつきもありません。アプリを隠すかプレーヤーを閉じるとデコード中の処理を中止してキャッシュを空にし、空きページを返します。再表示すると同じ帯を再構築します。

**位置指定と再生**
- ⌘J でジャンプ欄。`6.5`、`00:00:06.500`、中国語 IME の全角数字を受け付けます。J / L で 5 秒、左右の矢印キーで 1 コマ（⇧ で 5 コマ、⌥ で先頭・末尾へ）、上下の矢印キーで音量を 5% 刻みで調整。
- トラックパッドとホイールの操作感は `TimelineWheelTuning` に集約：映像は入力に 16 ms で追従し、指を離してから 80 ms 以内にシークを確定して慣性の尾を残します。軸ロックは 3 ポイント以上の移動を要求するので、斜めの操作が先に来た軸に奪われません。
- 再生終了時の動作は 4 種類：停止、順に再生、1 本ループ、リストループ。実際の再生終了だけが次へ進み、末尾へドラッグしたり最終コマまで送ったりしても進みません。

**字幕・音声・映像**
- 埋め込み字幕トラック、または SRT・WebVTT・ASS/SSA の外部字幕を ±0.1 秒の同期調整付きで読み込み。動画と同じ場所の同名字幕は自動で関連付けます。
- 「オーディオ」メニューで原生の音声トラックを切り替え。システムのピクチャ・イン・ピクチャはメインウインドウと同じ再生セッションを共有します。
- 左右 90° 回転で、映像・ウインドウの収まり・サムネイル・ホバープレビューが同期して回転します。元ファイルは変更しません。
- 確認したコマをフル解像度 PNG として保存またはコピー。表示上の回転を適用し、字幕やウインドウ部品は含みません。

**A–B 区間ループ**
- タイムラインに A と B を置いて同じ瞬間を見返せます。区間外へ移動するとループは止まりますがマークは残り、解除すると通常の終了動作に戻ります。実メディアでの検証結果は [TESTING](docs/TESTING.md) にあります。

**ウインドウ・情報・プライバシー**
- 通常ウインドウは映像の表示比率に合わせ、縦位置・回転情報付きの動画へ切り替えても自動で収まります。ウインドウを最前面に固定、実際のサイズ、50%、画面に合わせるを「表示」メニューから選べます。
- ⌘I で映像情報パネル：コンテナ、長さ、ファイルサイズ、符号化解像度と表示解像度、アスペクト比、フレームレート、音声の詳細をテキストとしてコピーできます。
- 履歴は既定でオフ。オフにすると最近の動画と再生位置はその場で消去されます。アカウントなし、計測なし、ネットワーク通信なし。

## NextFramePlayerKit：自分のアプリにプレーヤーを組み込む

このアプリのプレーヤーは、別に用意された SDK ではなく `NextFramePlayerKit` パッケージそのものです。依存を 1 つ加えるだけで、映像面、フィルムストリップ、ジェスチャ、字幕、音声トラック、ピクチャ・イン・ピクチャが手に入ります。メニュー、キュー、データモデルは自分のままです。

- **1 つの製品、外部依存なし。** FFmpeg も補助プロセスも実行時のダウンロードもありません。同梱依存はリポジトリ内の MediaPlayback ソーススナップショットのみ、アイコンは Tabler Icons のサブセット。いずれも MIT。
- **小さいフットプリント。** サムネイル生成器は最大 2 つ、キャッシュ上限 24 MiB、3 段階の待機解放。プレーヤーを隠すかウインドウを閉じるとデコードを中止し、キャッシュを空にして空きページをシステムへ返します。
- **制御はホスト側に。** ウインドウ、メニュー、ショートカット、言語、保存はホストのもの。Kit はセッション、マーカー、書き出し、A–B 区間を安定した API で公開します。
- **バージョン固定。** 組み込む側は特定のコミットを固定するので、Kit を更新しても組み込み済みのアプリが黙って変わることはありません。

```swift
// Package.swift
.package(url: "https://github.com/ixiehao/NextFramePlayer.git",
         revision: "9ab121ebb17436205b4ce6faa9e184a7dc0e9654")

// ホスト target の依存
.product(name: "NextFramePlayerKit", package: "NextFramePlayer")
```

```swift
// SwiftUI ホスト
PlayerView(session: session, markers: markers, language: .system)
    .task(id: video) { session.open(video, at: startTime) }
    .onDisappear { session.close() }
```

固定している `9ab121e` はタグ **Kit-v0.2.1** のコミットです。組み込み手順、ホストのライフサイクル、更新フローは [プレーヤーコンポーネントと統合](docs/README.md) と [Kit 統合・更新ルール](docs/Kit接入与更新规范.md) にあります。`bash Scripts/kit-status.sh` でソースと各ホストのロックを照合できます。

### これまでに組み込んだアプリ（統合ブランチで検証済み、公開版には未収録）

ShotMap、VideoLocator、MP4Flow はそれぞれの統合ブランチ（`codex/nextframeplayer-integration`）で同じプレーヤーを組み込み、実際の業務フローで受け入れを通過しています。**現在の公開リリース（ShotMap v0.2.27、MP4Flow v1.6.1、VideoLocator v0.4.0）にはまだ NextFramePlayerKit が含まれておらず**、今後のリリースで各ホストとともに公開されます。下のスクリーンショットは統合ブランチのビルドから取得したものです：

| | ShotMap | Video Locator | MP4Flow |
| --- | --- | --- | --- |
| 画面 | <img src="website/assets/hosts/shotmap-en.webp" width="230" alt="ShotMap のワークスペース。動画の絵コンテグリッド"> | <img src="website/assets/hosts/videolocator.webp" width="230" alt="Video Locator のライブラリウインドウ。ローカルの動画ファイル一覧"> | <img src="website/assets/hosts/mp4flow.webp" width="230" alt="MP4Flow の変換キューとトリミングプレビュー"> |
| 用途 | 動画の絵コンテとフレームシート。プレーヤーはレビュー用ワークスペースの中に | 説明文でローカル素材を検索し、結果を同じフィルムストリップで開いてタグを書き戻す | MP4 変換と軽い編集。トリミングのプレビューとフレーム確認にプレーヤーを使用 |
| リンク | [github.com/ixiehao/ShotMap](https://github.com/ixiehao/ShotMap) | [github.com/ixiehao/VideoLocator](https://github.com/ixiehao/VideoLocator) | [github.com/ixiehao/MP4Flow](https://github.com/ixiehao/MP4Flow) |

## 主なショートカット

| 操作 | ショートカット |
| --- | --- |
| 動画を開く | ⌘O |
| 再生 / 一時停止 | Space |
| 1 コマ戻る / 進む | ← / → |
| 5 コマ戻る / 進む | ⇧← / ⇧→ |
| 5 秒戻る / 進む | J / L |
| 先頭 / 末尾へ | ⌥← / ⌥→ |
| 時間へジャンプ | ⌘J |
| 前 / 次の動画 | ⌘[ / ⌘] |
| コマを保存 / コピー | ⇧⌘S / ⌥⌘C |
| 時計回り / 反時計回りに回転 | ⌥⌘R / ⇧⌥⌘R |
| サイドバー / フィルムストリップ / プレイリスト | ⌥⌘S / ⌥⌘F / ⌥⌘L |
| 映像情報 | ⌘I |
| 音量 ±5% / ミュート | ↑ / ↓ · M |
| 全画面 | ⌃⌘F |
| 実際のサイズ / 50% / 画面に合わせる | ⌘1 / ⌘2 / ⌘3 |
| 設定 | ⌘, |

## 動作環境と既知の制限

- **システム**：macOS 13.0 以降、Apple シリコンまたは Intel。
- **形式**：AVFoundation がデコードできる形式。H.264、HEVC、可変フレームレート、長い GOP、4K H.264 の合成素材で検証済み。詳細は[互換性一覧](docs/TESTING.md)。
- **アプリの表示言語**：英語と簡体字中国語。実行中に切り替え可能。ウェブサイトには日本語ページもあります。
- **署名**：ad-hoc（`codesign --sign -`）。Apple の公証がないため、初回起動時に Gatekeeper の確認が 1 回必要です。
- **Intel**：`x86_64` パッケージはクロスコンパイル、署名、構造検証まで行っていますが、Intel 実機では一度も実行していません。デコード、ウインドウの収まり、トラックパッドの操作感は未確認です。
- **未検証**：HDR、10-bit、Dolby Vision の素材。複雑な ASS/SSA の組版は文字ごとの位置指定を行わず、スタイル付きテキストとして再生します。
- **書き込み範囲**：アプリバンドルの外に書き込むのは、このアプリの環境設定と、履歴を有効にした場合の最近の動画・再生位置だけです。現在のフレームを明示的に保存（⇧⌘S）すると、保存パネルで選択した場所に PNG が書き込まれます。元の動画は上書きされません。

## フィードバック

フレームの挙動がおかしい場合は、macOS のバージョン、Mac の機種、ファイルの種類を添えて [Issues](https://github.com/ixiehao/NextFramePlayer/issues/new/choose) で報告してください。テスト記録と互換性の一覧は [TESTING](docs/TESTING.md) にあります。

## ソースからビルド

検証済みのツールチェーンは Xcode 27.2、Swift 6.4.2。マニフェストは Swift tools 5.9。外部 SwiftPM 依存はありません。

```sh
bash Scripts/build-app.sh arm64     # ローカル原型 .app を dist/arm64/ に生成
bash Scripts/package-dmg.sh         # ドラッグ導入できる DMG を dist/ に生成
swift test --disable-sandbox        # 先に Scripts/make-fixtures.sh で合成素材を作成
```

パッケージ手順、フィクスチャ、検証コマンドの一覧は[開発ドキュメント](docs/README.md)、DMG のパッケージ手順と再現できる範囲（アプリバンドルはバイト単位で一致、イメージのハッシュはビルド時刻で変わる）は[インストーラのビルド](docs/INSTALLER-BUILD.md) にあります。

## ライセンス

[MIT](LICENSE)。第三者コンポーネントとアイコンのライセンスは [NOTICE](NOTICE.md) に記載しています：MediaPlayback（MIT）、Tabler Icons Outline v3.57.0（MIT）。3 つのライセンス全文はアプリバンドルに同梱され、「NextFramePlayer について → ライセンス」からオフラインで読めます。
