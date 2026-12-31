# NextFramePlayer — フレーム単位で正確な macOS 動画プレーヤー

> 軽量・無料（MIT）の macOS 動画プレーヤー。フィルムストリップ、⌘J のタイムコード移動、コマ送り、PNG 書き出し、更新確認付き。組み込み用 Swift Kit 付き。

<https://ixiehao.github.io/NextFramePlayer/ja/>

NextFramePlayer は MIT ライセンスの無料 macOS 動画プレーヤーで、1 コマを確かめて止まるために作られています。タイムライン下のフィルムストリップ、追従のよいコマ送り、⌘J のタイムコード移動、A–B ループ、確認したコマの PNG 書き出しを備えています。同じプレーヤーが NextFramePlayerKit として Swift パッケージでも提供され、ほかの Mac アプリに組み込めます。

## 機能

- **フィルムストリップ**：各コマは動画のアスペクト比のまま全画面を表示し、高さは最大 62 ポイント。狭いウィンドウで 6 コマ、広いウィンドウで最大 16 コマ。範囲はクリップ全体・10 秒・30 秒から選べ、コマをクリックするとそのフレームへ移動、ドラッグでスクラブできます。
- **タイムコードとコマ送り**：⌘J の移動欄は `6.5`、`00:00:06.500`、全角数字を受け付けます。J / L で 5 秒、左右の矢印キーで 1 コマ（Shift で 5 コマ、Option で先頭または末尾へ）、上下の矢印キーで音量を 5% ずつ変更します。
- **字幕と音声トラック**：内蔵トラックを選ぶか、SRT・WebVTT・ASS/SSA を同期オフセット付きで読み込みます。動画の隣に同名の字幕ファイルがあれば自動で読み込みます。
- **ピクチャ・イン・ピクチャとフルスクリーン**：システムのピクチャ・イン・ピクチャはメインウィンドウと 1 つの再生セッションを共有します。
- **A–B ループ**：タイムラインに A と B を打って同じ箇所を繰り返し再生します。
- **コマの保存**：⇧⌘S で確認したコマを元の解像度の PNG として保存先に書き出します（回転を反映、字幕とコントロールは含みません）。⌥⌘C でコピー。元の動画は変更しません。
- **既定でプライベート**：履歴は既定でオフで、無効にすると最近の動画と再生位置を消去します。動画は既定で一時停止して開きます。アカウント、テレメトリはありません。更新確認のほか、再生エンジンやソースは選択したときだけダウンロードします。

## 対応形式

以下は必要な再生コンポーネントをそろえた NextFramePlayer 0.2.0 の実測結果です。同じ拡張子でもコーデックや音声トラックが異なる場合があります。

### 対応形式

| 形式 / コーデック | 対応状況 |
| --- | --- |
| MP4 · H.264 (8/10-bit), HEVC (hvc1 / hev1), MPEG-4 Part 2, AV1 | 対応 |
| M4V · H.264, MPEG-4 Part 2 | 対応 |
| MOV · H.264, HEVC (hvc1), ProRes 422 HQ, MJPEG, DV | 対応 |
| MKV · H.264, HEVC, AV1 | 対応 |
| WebM · VP8, VP9 | 対応 |
| AVI · MJPEG + PCM | 対応 |
| FLV · H.264, H.263 | 対応 |
| TS · H.264, MPEG-2 | 対応 |
| M2TS · H.264 | 対応 |
| MPG · MPEG-1, MPEG-2 | 対応 |
| OGV · VP8 | 対応 |
| HEVC HDR10 (10-bit) | 対応 |

### 現時点で非対応の形式

| 形式 / コーデック | 対応状況 |
| --- | --- |
| AVI · H.264 + MP3 | 現時点で非対応 |
| AVI · MPEG-4 Part 2 + MP3 | 現時点で非対応 |
| AVI · MJPEG + MP3 / DV | 現時点で非対応 |
| WMV · WMV2 + WMA | 現時点で非対応 |
| MP4 · VP9 | 現時点で非対応 |
| TS / M2TS · HEVC | 現時点で非対応 |
| Dolby Vision | 現時点で非対応 |

AVI/H.264/MP3 のサンプルは末尾のタイムスタンプに問題がありました。WMV2 は映像をデコードできますが WMA 音声は利用できませんでした。HDR10 はデコード可能で、HDR/SDR の色の正しさは未検証です。再生全体の動作を確認できていない組み合わせも非対応欄に含みます。

音声と字幕：AAC、AC-3、E-AC-3、ALAC、FLAC、PCM、DTS の検証済みの組み合わせ、内蔵 mov_text、外部 SRT、WebVTT、ASS/SSA に対応します。ファイルやトラックによって対応状況が異なります。

合成サンプルによる検証です。デコード・シークの 24 組中 23 組は動画全体に成功しました。Intel 実機と旧 macOS は未検証です。

開けない場合は「設定 → 互換再生エンジン」または「ヘルプ → 依存ツールを確認…」でエンジンを導入し、「ファイル → 互換バックエンドで開く…」をお試しください。それでも開けない場合は MP4Flow で対応 MP4 に変換できます。

[MP4Flow](https://github.com/ixiehao/MP4Flow) · [#formats](https://ixiehao.github.io/NextFramePlayer/ja/#formats)

## Kit

- [NextFramePlayerKit](https://github.com/ixiehao/NextFramePlayer/blob/main/docs/README.md) はアプリ本体が使っているのと同じプレーヤーを Swift パッケージにしたものです。バージョン 0.3.1（タグ `Kit-v0.3.1`）。ShotMap、VideoLocator、MP4Flow が組み込んでいます。

## ダウンロード

**NextFramePlayer 0.2.0 (21) · Kit 0.3.1 · macOS 13+**

- [Apple シリコン搭載 Mac DMG · 1.38 MB](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.2.0/NextFramePlayer-0.2.0-Mac-AppleSilicon.dmg) · [オプションの再生エンジン ZIP · 13.12 MB](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.2.0/NextFramePlayer-0.2.0-Mac-AppleSilicon-CompatibilityEngine.zip)
- [Intel Mac DMG · 1.46 MB](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.2.0/NextFramePlayer-0.2.0-Mac-Intel.dmg) · [オプションの再生エンジン ZIP · 14.18 MB](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.2.0/NextFramePlayer-0.2.0-Mac-Intel-CompatibilityEngine.zip)
- [SHA-256 チェックサム](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.2.0/SHA256SUMS.txt)

Mac のチップに合う DMG を開き、NextFramePlayer を「アプリケーション」にドラッグしてください。両方の DMG とアプリは Developer ID 署名・Apple 公証済みです。Intel 版は Rosetta で検証済みですが、Intel 実機と旧 macOS は未検証です。

1. DMG を開き、NextFramePlayer を「アプリケーション」にドラッグして起動します。
2. 追加の形式には「設定 → 互換再生エンジン」または「ヘルプ → 依存ツールを確認…」からエンジンをダウンロード・インストールします。
3. オフラインでインストールするには、Mac に合うエンジン ZIP をダウンロードしてローカルから選択します。サードパーティのソースも別途入手できます。

オプションの再生エンジンには LGPL 2.1 以降の FFmpeg と libmpv を使用します。対応ソースの別添 ZIP には両アーキテクチャのソース、ライセンス、パッチ、ビルドツール、置換手順が含まれます。再生のためにソースをインストールする必要はありません。 [サードパーティの対応ソース ZIP · 68.23 MB](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.2.0/NextFramePlayer-0.2.0-CompatibilitySource.zip).

## ソース

- [GitHub](https://github.com/ixiehao/NextFramePlayer) · [MIT ライセンス](https://github.com/ixiehao/NextFramePlayer/blob/main/LICENSE) · [サードパーティ通知](https://github.com/ixiehao/NextFramePlayer/blob/main/NOTICE.md)
- [v0.2.0 リリース](https://github.com/ixiehao/NextFramePlayer/releases/tag/v0.2.0)

## デモ映像

- ウェブサイトのスクリーンショットと共有画像には *Tears of Steel*（2012）© Blender Foundation / Blender Institute を使用しています。[CC BY 3.0](https://creativecommons.org/licenses/by/3.0/) ライセンス（[プロジェクトページ](https://mango.blender.org/)）。この映像はアプリに同梱されていません。

## ほかの言語

- [English](https://ixiehao.github.io/NextFramePlayer/index.md)
- [简体中文](https://ixiehao.github.io/NextFramePlayer/zh/index.md)

MIT ライセンスのインターフェースアイコンを提供する Paweł Kuna と Tabler Icons の貢献者に感謝します。 [Tabler Icons](https://github.com/tabler/tabler-icons) · [MIT](../assets/tabler-icons-LICENSE.txt).
