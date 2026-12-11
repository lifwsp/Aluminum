# Aluminum で使う公開部品の調査

- 調査日: 2026-12-11(同日に GitHub API と npm で確かめ直し、改訂した)
- 対象の要件: [REQUIREMENTS.md](REQUIREMENTS.md)
- 確かさ: リポジトリの情報(ライセンス・アーカイブ状態・最終更新)と npm の情報で確かめた。コードの監査はしていない。採用するときに、使う版(コミットまたは npm の版)を固定し、ライセンスを記録する。

## 結論

- **エディタの土台は CodeMirror 6 の公式部品にする。** Markdown の解析、取り消し、検索、IME、表示の仕組み(decoration)をまかなう。
- **ライブプレビューは atomic-editor を npm の部品として試す。** 移植や書き写しはしない。React を使っているのは1ファイルだけで、各機能は単独で使える形で公開されている。
- **ミニマップは `@replit/codemirror-minimap` を、改造する前提で使う。** 保守が止まっているので、手元に取り込んで直すことも考えておく。
- **Aluminum 独自の部分は自分で書く。** コールアウト、プロパティ欄、`[[…]]` のリンク先探し、画像の縮小と読み込み、外部通信の遮断。
- **Markdown を HTML に変える部品(markdown-it など)は使わない。** 要件では、表示は常に CodeMirror のライブプレビューかソースモードで、HTML を作る処理はない。入れると構文の解析が二重になるだけ。

## 採用する部品

| 部品 | 版・ライセンス(2026-12-11 時点) | 使う部分 | 注意 |
|---|---|---|---|
| CodeMirror 6 公式(`@codemirror/view`、`state`、`language`、`commands`、`search`、`lang-markdown`、`@lezer/markdown` など) | view 6.44.3、lang-markdown 6.5.3、language 6.13.1、@lezer/markdown 1.8.3。すべて MIT | エディタの土台。Markdown(GFM)の解析、表示の仕組み、取り消し、検索・置換、IME、折りたたみ | GitHub ではアーカイブ扱いだが、開発の場所を作者のサーバー(code.haverbeke.berlin)へ移しただけ。npm には 2026-11〜12 に新しい版が出ている。問題の報告先も移転先。 |
| [atomic-editor](https://github.com/kenforthewin/atomic-editor)(npm `@atomic-editor/editor`) | 0.6.2、MIT。スター 165、最終更新 2026-07 | `inlinePreview`(Obsidian 風のライブプレビュー)、`tables`(表)、`imageBlocks`(画像)、`wikiLinks`(`[[…]]`)、`readOnlyExtension` など。タスクリストのチェックボックスにも対応している | React を使うのは `src/AtomicCodeMirrorEditor.tsx` だけ。ただし、必須部品(peerDependencies)に React と 13 種類の言語の部品が書かれている(下の「検証」1)。コールアウトとプロパティ欄には対応していない。 |
| [codemirror-minimap](https://github.com/replit/codemirror-minimap)(npm `@replit/codemirror-minimap`) | 0.5.2。npm 上は MIT だが、リポジトリに LICENSE ファイルがない。最後のコミットは 2024-01 | ミニマップ(canvas で描く)。必要な部品は CodeMirror 公式と `crelt` だけ | 保守が止まっている。ライブプレビューの画像や表とずれないかを確かめる(下の「検証」2)。ずれる場合は手元に取り込んで直す。取り込むなら、npm の MIT 表記と作者名を記録しておく。 |
| [yaml](https://github.com/eemeli/yaml)(npm `yaml`) | 2.9.1、ISC | プロパティ欄の YAML を読む。読めない書き方を見つける | 同梱するファイルの大きさを測る。プロパティ欄が「キー: 値」の単純な形しか使わないなら、自分で書いた小さな読み取り処理で済ませることも考える。 |

## 参考にするだけのもの

| リポジトリ | 状態 | 参考にする部分 |
|---|---|---|
| [MarkEdit](https://github.com/MarkEdit-app/MarkEdit) | MIT。スター 6,103、活発に更新されている | Swift(AppKit)と WKWebView と CodeMirror 6 を組み合わせた macOS アプリの作り。Swift と JS のやりとり、部品の同梱とビルドの方法。タブや WebView を1つにする作り、外部通信の遮断は要件と違うので、そのままは使わない。 |
| [markdown-sticky-notes](https://github.com/jaesuny/markdown-sticky-notes) | MIT。スター 74 | Swift と WKWebView と CodeMirror 6 の小さな組み合わせの例。MarkEdit が大きすぎて読みにくいときに見る。 |

## 外した候補と理由

| 候補 | 外した理由 |
|---|---|
| `codemirror/fold` | 0.20 で `@codemirror/language` に統合され、npm では非推奨。折りたたみは `@codemirror/language` を使う。 |
| markdown-it | Markdown を HTML に変える部品。今回の作りには HTML を作る処理がない。 |
| markdown-it-obsidian-callouts | markdown-it 用なので使えない。CodeMirror の表示の仕組みで、コールアウトは自分で書く。 |
| Quartz remark-obsidian | remark(HTML を作る系統)用なので同じ理由。 |
| codemirror-live-markdown | 2026-03 から更新がなく、アーカイブ済み。atomic-editor のほうが機能も保守も上。 |
| CodeMirror-Swift | 古い CodeMirror 5 向け(最終更新 2022-06)。 |
| Folia | スター3の小さなプロジェクト。参考なら MarkEdit で足りる。 |
| NSHipster Image-Resizing-Example | アーカイブ済みで、ライセンスもない iOS 向けの例。縮小は macOS 標準の `CGImageSourceCreateThumbnailAtIndex`(`kCGImageSourceThumbnailMaxPixelSize` を指定)を呼ぶだけで済む。 |

## 自分で書く部分

- **コールアウト(`> [!note] タイトル`)**: `@lezer/markdown` の引用ブロックの構文を見て、1行目が `[!種類]` なら decoration で枠・色・アイコンを付ける。アイコンと CSS はアプリに同梱する。
- **プロパティ欄**: 文書の先頭の `---` から次の `---` までを切り出し、YAML として読む。読めたら2列の表の部品(widget)に置き換える。カーソルが入ったら元の文字に戻す。読めなければ元の文字のまま。
- **`[[…]]` のリンク先探し**: atomic-editor の `wikiLinks` は表示とクリックの受け口として使う。リンク先を決める処理は Swift 側で書く。内容は次のとおり。
  - ボルトの一番上を探す(`.obsidian` があるフォルダー)
  - ファイル名の一覧を作る
  - 同じ名前のノートが複数あるときの優先順位を決める
  - ボルトの外では探さない
- **画像**: `loading="lazy"` だけでは「画面から外れたらメモリから外す」を満たせない。画面に見えているかを JS 側で判定し(IntersectionObserver)、独自の URL スキームで Swift に画像を頼む。Swift 側は ImageIO で本文の幅まで縮めて返す。画面から外れた画像は、表示から外して解放する。atomic-editor の `imageBlocks` がこの読み込み方に合わせられるかは、検証して決める。
- **外部通信の遮断**: WebView の移動の制御(navigation delegate)だけに頼らない。
  - HTML の CSP で、読み込める場所を同梱の部品と独自のスキームだけに絞る
  - 独自のスキームの処理は、許可した場所だけに答える
  - ネット上の画像は「🌐 外部画像」の枠に置き換える
  - 外部への通信が起きないことを、実際の通信を見て確かめる

## 作り始める前の検証

1. **atomic-editor を React なしで使えるか。**
   - React と使わない言語の部品を入れずに、`inlinePreview`、`tables`、`imageBlocks`、`wikiLinks` だけで最小のエディタを動かす。
   - 同梱するファイルの大きさを、圧縮前と後で測る。
   - 言語ごとの部品を、その言語が出てきたときにだけ読み込めるかを確かめる。
2. **ミニマップがライブプレビューとずれないか。**
   - 画像・表・プロパティ欄を部品に置き換えたとき、表示している範囲の枠やクリックした位置がずれないかを確かめる。
   - 画像を空白として描けるかも確かめる。
3. **メモリと速さ。** 空の文書、普通の文書、1MB を超える文書のそれぞれで、ミニマップあり・なしのメモリと反応の速さを比べる。WebKit が別に動かすプロセス(WebContent、GPU、Networking)も合計する。
4. **表示の確認用の文書を作る。** チェックボックス、表、コールアウト、プロパティ欄(読める場合・読めない場合)、`[[…]]`、画像を、ボルトの中と外それぞれで並べた文書を用意する。
5. **ライセンスの記録。** 採用する部品の版を固定し、ライセンス表(`THIRD_PARTY_LICENSES` など)を作る。minimap はリポジトリに LICENSE ファイルがないので、npm の表記を根拠として記録する。
