# Aluminum

Swift/AppKit と WKWebView で動く、macOS 用の Markdown エディタです。Node.js はビルドにのみ必要です。

## ビルド・インストール

macOS 14 以降、Xcode のコマンドラインツール、Node.js が必要です。作業フォルダーで実行します。

```sh
npm ci
Scripts/build.sh
/usr/bin/ditto .build/release/Aluminum.app /Applications/Aluminum.app
/usr/bin/open -a /Applications/Aluminum.app
/usr/bin/swift Scripts/markdown-default.swift /Applications/Aluminum.app
/usr/bin/swift Scripts/markdown-default.swift /Applications/Aluminum.app Fixtures/OutsideVault/表示確認.md
```

## 操作と確認用文書

- ⌘O または Finder からファイルを開きます。クリックで原文の編集、⌘クリックでリンクの移動、⌘E でタブごとにソース表示へ切り替えます。保存は ⌘S か、閉じる際の明示的な「保存」だけです。
- [ボルト内の表示確認](<Fixtures/InVault/Notes/表示確認.md>)では編集行、GFM、プロパティ、コールアウト、Wiki・相対・外部リンク、通常画像、リンクで囲まれた Wiki 画像を確認できます。[Wiki リンクの優先順位](<Fixtures/InVault/Start/リンク起点.md>)では最短パスを確認できます。
- [ボルト外の表示確認](<Fixtures/OutsideVault/表示確認.md>)では標準 Markdown、通常画像、ボルト外の Wiki リンクを比較できます。[不正な YAML](<Fixtures/OutsideVault/壊れたプロパティ.md>)は原文で表示されます。
- メモリ測定用の記事の複製(`Fixtures/LocalBenchmark/Clippings/` に置く)は Git に含めていません。測定の再実行には、その記事と相対位置にある画像、および親ディレクトリの `.obsidian` が必要です。
- 保存、外部変更、タブを閉じる動作の確認は、ボルトではなく確認用文書の**コピー**に対して行ってください。⌘⇧N で別ウィンドウを開けます。

## テスト

```sh
Scripts/test-webkit.sh
Scripts/measure.sh /Applications/Aluminum.app
```

ライセンスは MIT です([LICENSE](<LICENSE>))。同梱している部品のライセンスは [THIRD_PARTY_LICENSES.md](<THIRD_PARTY_LICENSES.md>) にまとめています。

部品選定の実測は [PREFLIGHT.md](<PREFLIGHT.md>)、主な選択は [DECISIONS.md](<DECISIONS.md>)、インストール済みアプリの実測と確認結果は [VALIDATION.md](<VALIDATION.md>) を参照してください。
