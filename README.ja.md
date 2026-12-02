<div align="center">

# junban

**いま、誰の番？**<br>
Claude Code・Codex CLI・Gemini CLI などのコーディングエージェントを何本も動かすときに、どれが返事を待っているかをタブに出す tmux プラグイン。

[English](README.md) · [日本語](README.ja.md) · [▶ 25秒のデモ](https://junban.namelessjp.com/)

<a href="https://junban.namelessjp.com/"><img src="docs/hero-ja.svg" alt="junban の画面。tmux で Claude Code を6本動かしていて、ステータスバーに赤い表示で「返事待ちが2件」と出ている。Alt+a で次に見るべきウィンドウへ移動し、Alt+f で全エージェントをプレビュー付きで一覧表示する" width="100%"></a>

</div>

複数の AI エージェントを動かしていると、1本が20分も `psql` の実行許可を待っていた、ということが起きます。ウィンドウを1つずつ開いて確かめないと気づけません。

**junban（順番）** は、各エージェントの状態を tmux のタブに印で示し、次に押すキーをステータスバーに出します。

- **✋ 赤**：あなたの返事待ち（許可・質問）
- **✓ 緑**：作業が終わり、まだ見ていない
- **● 黄**：作業中

**Alt+a** を押すと、次に見るべきウィンドウへ移動します（返事待ちが先、次に完了。それぞれ待たせた時間が長い順）。

## 導入

ターミナルで1行実行します。

```sh
curl -fsSL https://raw.githubusercontent.com/Nameless-LLC/junban/main/install.sh | bash
```

このコマンドは junban を `~/.tmux/plugins/junban` に置き、tmux.conf に1行追記します。Claude Code が入っていれば、連携も設定します。

<details>
<summary>tmux のプラグイン管理ツール（TPM）で入れる場合</summary>

次の1行を `~/.tmux.conf` に追記し、`prefix I` を押します。

```tmux
set -g @plugin 'Nameless-LLC/junban'
```

続けて Claude Code と連携します。

```sh
claude plugin marketplace add Nameless-LLC/junban && claude plugin install junban@junban
```

</details>

Codex CLI や Gemini CLI で使う場合は、`~/.tmux/plugins/junban/scripts/setup.sh codex`（または `gemini`）を実行します。Codex の場合は、そのあと Codex で `/hooks` を開いて一度だけ承認します。詳しくは[Claude Code 以外のエージェント](#claude-code-以外のエージェント)を見てください。

tmux 3.2 以上、bash、git が必要です。python3 があれば、次の機能が使えます。

- Esc で止めたときの印の自動修正
- ウィンドウ名の自動設定
- 1行要約と変更内容の表示
- 再起動後のウィンドウの復元
- タイムライン
- 放置したウィンドウに付く `z`
- 動きのないエージェントに付くオレンジの ●
- Alt+n で起動する Claude Code を別の worktree に分ける機能
- 更新のあと、開いている Claude Code のセッションを新しい版に切り替える機能

Codex CLI と Gemini CLI の設定（setup.sh）にも python3 が要ります。fzf があれば、Alt+f の一覧が返事待ち・完了の順に並び、文字を打って絞り込めます（なければ tmux 標準のウィンドウ一覧になります）。

### アップデート

junban は自動で更新されます。1日に1回、新しいリリース（Linux と macOS のテストを通った版）が出ていれば更新して junban を読み込み直し、Claude Code のプラグインも更新します。Claude Code では、更新のあとに起動したセッションは最初からその版で動きます。すでに開いているセッションは、エージェントの作業が終わってその結果を見たあと、入力欄が空で、そのウィンドウが画面に出ていないときに、junban が `/reload-plugins` を入力して新しい版に切り替えます。junban のフォルダ内のファイルを手元で変更している場合や、版を固定している場合は、junban 自体を更新しません。すぐ更新したいときは、Alt+, →「今すぐアップデート」を選びます。Alt+, →「アップデート」で、main のすべての変更を追うか、更新しないかを選べます（`@junban-update stable | main | off`）。0.7.0 より前の版は、一度だけ手で更新してください。

```sh
git -C ~/.tmux/plugins/junban pull && claude plugin update junban@junban
```

### うまく動かないとき

`~/.tmux/plugins/junban/scripts/doctor.sh` を実行してください（Claude Code なら `/junban:doctor`）。よくある問題なら直し方まで表示します。直らなければ、その出力を[バグ報告](https://github.com/Nameless-LLC/junban/issues/new?template=bug.yml)に貼ってください。ウィンドウの名前や依頼の内容は出力に含まれません。質問は [Discussions](https://github.com/Nameless-LLC/junban/discussions) へ。セキュリティの問題は公開せずに報告してください（[SECURITY.md](SECURITY.md)）。

## 覚えるキーは1つだけ

**Alt+a** です。標準では、ステータスバーの一番下の行によく使うキーが出ます。返事待ちや未確認の完了があると、その上の行に「Alt+a で移動」「Alt+a で確認」と出ます。

| キー | 動作 |
|---|---|
| **Alt+a** | 次に見るべきウィンドウへ移動。返事待ちが先、次に完了。それぞれ待たせた時間が長い順 |
| **Alt+f** | 全エージェントの一覧（並び順は Alt+a と同じ）。文字を打つと絞り込める。画面のプレビュー付き |
| **Alt+n** | 今のディレクトリで新しいエージェントを起動（同じ作業ツリーでほかのエージェントのウィンドウが開いていれば、Claude Code は別の worktree で起動） |
| **Alt+,** | 設定。Alt+n で起動するもの・言語・ステータス行の数など。`~/.config/junban/settings.conf` に保存 |
| **Alt+/** | キーの一覧。今日のタイムラインと待ち時間の集計も出る |
| `prefix T` | 今日のタイムライン。ウィンドウごとに、作業中・返事待ち・完了の時間帯を1行で表示 |
| Alt+1…9 · Alt+[ ] · Alt+Tab · Alt+z · Alt+w | その番号のウィンドウへ · 前／次 · 直前 · 最大化 · 閉じる（確認あり） |

端末が Alt キーを tmux に送らない場合は、prefix の後に `a`（Alt+a）、`f`（Alt+f）、`C`（Alt+n）、`/`（Alt+/）を押します。`prefix g` で作業用のシェルを開けます。

すべての設定項目は[マニュアル](https://junban.namelessjp.com/manual/)にあります。

## 主な機能

タブに印を出すプラグインは[多く](#先行事例)あり、待たせた順に移動するもの（[tmux-agent-status (gs)](https://github.com/gs/tmux-agent-status)）や待ち時間を測るもの（[muxa](https://github.com/Open330/muxa)）もあります（[比較表](https://junban.namelessjp.com/#compare)）。junban は、印・待たせた順の移動・待ち時間の計測を、常駐プロセスなしの tmux プラグイン1つにまとめました。ステータスバーに次に押すキーを出す機能と、放置したウィンドウを一覧の下に移す機能は、どちらもほかのツールには見つかりませんでした。

**「作業中」のまま残りません。** 途中で Esc を押すと Claude Code は終了を知らせないため、フックだけで状態を見るツールでは「作業中」のまま残ります。junban は Claude Code のセッション記録（`~/.claude/sessions`）を見て、正しい印に直します。プロセスの親子関係もたどって、そのウィンドウのエージェントかどうかを確かめます。

**ウィンドウ名は作業内容から自動で付きます。** 標準では、最新の依頼の1行目が名前になります。`@junban-rename llm` と LLM の接続先を設定すると（[設定](#設定)の例を参照）、直近の依頼をまとめた名前にします（ローカルの小さいモデルで十分です）。「OK」「進めて」のような短い返事では変わらず、自分で付けた名前（`prefix ,`）も上書きしません。

**Alt+n で開いたウィンドウは、起動中だとひと目で分かります。** エージェントが何か表示するまではステータスバーにスピナーが回り、起動が終わるまではタブに薄い ◌ が付きます。

**VS Code では、そのエージェントを表示しているウィンドウが前に出ます。** VS Code のウィンドウごとに別々の tmux セッションを開いている場合、Alt+a や Alt+f で別のセッションのエージェントへ移動すると、junban は今のターミナルの表示を変えずに、そのエージェントを表示している VS Code のウィンドウを前面に出します（そのウィンドウがなければ、そのプロジェクトのフォルダを開きます）。使えるのは、tmux が Linux で動いていて、VS Code がリモート接続（SSH・Dev Containers・WSL など）を使っているときです。今のターミナルで切り替えたいときは `set -g @junban-vscode-raise off` を書きます。

**再起動しても、ウィンドウが戻ります。** tmux を起動し直したとき（tmux が落ちたあと、マシンを再起動したあと、`tmux kill-server` のあと）、Claude Code のウィンドウを、元の tmux セッション・フォルダ・ウィンドウ名のまま `claude --resume` で開き直します。自動で開くのは、再起動の前に返事待ち・作業中だったもの、完了してまだ見ていなかったもの、直近1日に動いていたものです（`z` が付いたものは除きます）。エージェントを一度に何本も起動してメモリを使い切らないよう、返事待ちのものから順に最大6件までを、2秒ずつ間を空けて開きます。残りは Alt+, →「ウィンドウを復元」から開けます。自動で開かないようにするときは `set -g @junban-restore off` を書きます（Alt+, からは開けます）。

**閉じたウィンドウも戻せます。** Alt+w で閉じたあとで続きをしたくなったら、Alt+, →「ウィンドウを復元」を開きます。1週間以内に閉じた Claude Code のウィンドウが、最後に閉じたものから順に最大9件並びます。選ぶと、元のフォルダ（worktree で動いていたならその worktree）で会話を続けられます。なお、Claude Code の `/resume` で探す場合、一覧には最初は今の worktree の会話だけが出ます。そのため、Alt+n で開いた新しい worktree のウィンドウでは、一覧が空に見えます。一覧で Ctrl+W を押すと、ほかの worktree の会話も出ます。

**放置したウィンドウは下へ移ります。** エージェントとのやり取りが1日以上ないウィンドウには `z` が付き、Alt+f の一覧の下に移ります。放置したウィンドウが多くても、返事を待っているものを見失いません。

**固まっているかもしれないエージェントは、● がオレンジになります。** エージェントが終わらないコマンドや応答が返ってこない通信で止まっても、タブは ● のままで、まだ動いているものと見分けがつきません。作業中のまま、ツールの実行が15分間一度も終わらないエージェントは、● がオレンジになり、横に経過時間が出ます（`● 23分`）。経過時間は、作業中になったとき、またはそのあと最後にツールの実行が終わったときから数えます。次にツールの実行が終わると ● は黄に戻り、返事待ちや完了になれば ✋ や ✓ に変わります。ステータスバーには、● がオレンジのエージェントの数が出ます。Alt+f の一覧では、作業中のエージェントのうち、● がオレンジのものが先頭に並びます。`@junban-notify-cmd` で通知を設定していれば、● がオレンジになったときに1回通知します。固まっていなくても、時間のかかるビルドやテスト、ツールを使わない長い応答では ● がオレンジになります。エージェントを止める前に、そのウィンドウの様子を確かめてください。オレンジにするまでの時間（15分・30分・60分）とオフは、Alt+, →「動きのないエージェントに印」で選べます（`@junban-quiet-minutes`、0 でオフ）。

**何を求めているか、何が終わったかを1行で出します。** エージェントが質問・許可を求めたときや作業を終えたときに、その内容を1行でステータスバーと Alt+f の一覧に出します（例：「テスト成功、PR #12 を作成」）。作業を終えたときの1行は、LLM を設定していれば LLM がまとめ、なければエージェントの最後の発言から最初の1文を使います。質問や許可を求めたときは、その内容をそのまま出します。`@junban-notify-cmd` で通知を設定していれば、完了の通知にも同じ1行が入ります。ntfy.sh などを使えばスマホにも送れます（ntfy.sh の公開トピックは、名前を知っている人なら誰でも読めます）。1行要約を出さないときは `set -g @junban-recap off` を書きます。

作業を終えたときは、ステータスバーと Alt+f の一覧に変更内容（`3ファイル +41 −88 · 2コミット · PR #12`）も出ます。Alt+f の一覧では、プレビューの先頭に変更したファイルの一覧が出て、Ctrl+o で PR を開けます。

**完了の知らせはまとめて受け取れます。** `set -g @junban-done-batch 30` にすると、完了（✓）の知らせを毎時0分と30分にまとめます。それまでは「Alt+a で確認」の行も通知も出ず、「完了2件は 10:30 にまとめて表示」と出ます（タブの ✓ はすぐ付きます）。`@junban-notify-cmd` で通知を設定していれば、通知も1通にまとめて届きます。返事待ち（✋）の表示と通知は、まとめずにすぐ出ます。

**待ち時間を測ります。** ステータスバーに、今日エージェントを待たせた合計と、返答の中央値が出ます（`今日の待ち時間 42分 · 返答の中央値 3分10秒`）。Alt+/ では、直近7日の棒グラフ、先週との比較、自己ベスト（返答の中央値が最も短かった日）、返答の中央値が目標以内だった日の連続記録（目標は `@junban-goal`、標準5分）、今日のウィンドウ別の待ち時間（長い順）が見られます。`scripts/stats.sh 30` で直近30日分を表示します。待ち時間は ✋ や ✓ が付いてから、返事をするかウィンドウを開くまでです。見ている最中に終わった分は数えず、1回あたり最大1時間で打ち切ります。記録は tmux を動かしているマシンの TSV ファイルにだけ残ります。

**1日のタイムラインが見られます。** `prefix T` を押すと、ウィンドウごとに1行ずつ帯が並びます（Alt+/ にも出ます）。黄の █ が作業中、赤の ▓ が返事待ち、緑の ▒ が完了・未確認です。下には、稼働していた時間帯、作業時間、待たせた時間、同時に動いたウィンドウの最大数が出ます。`scripts/timeline.sh 1` で前日を表示します。標準では Alt キーを割り当てていません（Alt+t は Claude Code が思考の切り替えに使っているためです）。Alt キーで開きたい場合は `set -g @junban-key-timeline M-y` を書きます。

**マスコットがいます。** ステータスバーに、状況に合わせて表情が変わるマスコットが出ます。返事待ちがあれば `[▮ ▮]!`、終わったら `[◠ ◠]`、作業中は `[▮▮ ]`、何もないときは `[▬ ▬]z` です。`set -g @junban-mascot off` で消せます。

**英語・日本語・タイ語に対応しています。** 表示する言語は、環境変数 `LC_ALL`・`LC_MESSAGES`・`LANG` をこの順に見て決めます。固定したいときは `set -g @junban-lang ja` を書きます。日本語やタイ語のウィンドウ名も表示幅で切り詰めるので、タブの幅が崩れません。

**tmux と bash で動きます。** 一部の機能は python3 を使います。常駐プロセスはありません。テストは Linux と macOS の CI で実行しています。

## 設定

すべて任意です。`~/.tmux.conf` で、プラグインを読み込む行より**前に**書いてください。よく使う項目は **Alt+,** でも変えられ、`~/.config/junban/settings.conf` に保存されます。Alt+, で選んだ値は、プラグインを読み込む行より前に書いた同じ設定より優先されます。読み込む行より後ろに書いた設定は、次の起動でこの値を上書きします。その場合は Alt+, の画面にその行が表示され、無効にするかを選べます。

日本語の表示に固定したい場合は、次の1行を書きます。

```tmux
set -g @junban-lang ja
```

ウィンドウ名をローカルの LLM に付けさせる場合は、次のように書きます。

```tmux
set -g @junban-rename llm
set -g @junban-namer-url http://localhost:11434
set -g @junban-namer-model qwen3:8b
```

## Claude Code 以外のエージェント

| エージェント | 導入 | できること |
|---|---|---|
| Claude Code | Claude Code のプラグイン（[導入](#導入)の手順で入ります） | ✋ ✓ ●、1行要約、変更内容、ウィンドウ名。Esc で止めても印が自動で直る |
| Codex CLI | `scripts/setup.sh codex` のあと、Codex で `/hooks` を開いて一度だけ承認する | ✋ ✓ ●、1行要約（実行したいコマンドも含む）、変更内容、ウィンドウ名。Esc で印が消える |
| Gemini CLI | `scripts/setup.sh gemini` | ✋ ✓ ●、1行要約（実行したいコマンドも含む）、変更内容、ウィンドウ名 |

```sh
~/.tmux/plugins/junban/scripts/setup.sh codex    # ~/.codex/hooks.json に書く
~/.tmux/plugins/junban/scripts/setup.sh gemini   # ~/.gemini/settings.json に書く
```

どちらも既存のフックは残し、junban の分だけを入れ替えます（何度実行しても大丈夫です）。書き換える前のファイルは `.bak` に残ります（実行するたびに上書きされます）。`--print` を付けると、書き込まずに内容だけ表示します。`set -g @junban-agent-cmd codex` にすると Alt+n で Codex が起動します。

ほかのエージェントも、そのエージェントが動いている tmux のペインの中からコマンドを実行できれば、junban につなげられます。次の1行で状態を知らせるだけです。

```sh
~/.tmux/plugins/junban/scripts/state.sh running   # ほかに waiting | done | idle | clear
```

## 先行事例

機能が重なるツールです。用途によってはこちらの方が合うかもしれません。
[tmux-agent-indicator](https://github.com/accessd/tmux-agent-indicator) ·
[tmux-agent-status (RatulMaharaj)](https://github.com/RatulMaharaj/tmux-agent-status) ·
[tmux-agent-status (rorhcdream)](https://github.com/rorhcdream/tmux-agent-status)（セッション記録がフックより確かだと示したのはこのプロジェクトです） ·
[tmux-handlr](https://github.com/CRThaze/tmux-handlr) ·
[claude-code-tmux-status](https://github.com/XavierYounan/claude-code-tmux-status) ·
[tmux-window-notifier](https://github.com/mrf/tmux-window-notifier) ·
[tmux-agent-status (gs)](https://github.com/gs/tmux-agent-status) ·
[muxa](https://github.com/Open330/muxa)

MIT ライセンス。開発元の [Nameless](https://namelessjp.com) で毎日使っています。
