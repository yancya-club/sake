# sake.yancya.club 作業メモ

## サーバー構成

- 2026-12-18 に本番 LXC 107 をフル AOT 版に切り替えた。systemd の `90-full-aot.conf` が `/opt/sake-releases/33cf169` を指定（2026-12-29 配備。実行ファイルは `2960b62` のビルドと同一）。`/opt/sake` は Puma 復旧用。`deploy.sh` は AOT 版を更新しない。更新・復旧は `docs/deploy-proxmox.md` を参照。
- フル AOT 版は `SPINEL=~/.ghq/github.com/matz/spinel/spinel bundle exec rake` と同じ環境変数で `bin/test-browser --aot` を実行する。`SPINEL` があると E2E は `XPIN` より優先して AOT 版を選ぶ。
- `db/commands/*.rb` は `script/aot_commands.rb` がビルド時に取り込む。変更後は `bin/spinel-build --aot` が必要。`xpin check` は混成版専用。
- Fluxpinel 版（`bin/sake-spinel`、`lib/sake_spinel/`）は検証用。境界、制限、回避策は `docs/spinel.md` にまとめてある。
- 共通部分は `lib/sake_cellar/application.rb` の `SakeCellar::BaseApplication`。ここに C 拡張 gem の `require` を足さない（Fluxpinel 版が読み込めなくなる）。

- `public/` だけを変えた更新は、実行ファイルを前のリリースからコピーし、`git archive <コミット> public` を新しいリリースに展開すれば済む。`lib/`、`db/commands/`、`bin/` を変えたときはビルドし直す。
- AOT 版は `Dir.pwd` から公開ファイルを探す。`ExecStart` と `WorkingDirectory` を両方更新し、配備後は実プロセスの `exe` と `cwd`、公開 URL の `inventory.rb` と `cellar.rb` を照合する。

## テスト

- `bundle exec rake`：CRuby のテスト。Fluxpinel の E2E は omit される。
- `XPIN=~/.ghq/github.com/matz/spinel/fluxpinel/build/xpin bundle exec rake`：Fluxpinel 版もビルドして検証する（25 秒ほど）。
- `test/spinel_support_test.rb` は、Fluxpinel 版のうち素の Ruby で書いた部品（`StaticFiles`、`JwksFetcher`）を CRuby で検証する。
- どちらも使い捨ての PostgreSQL を `/tmp` 配下に立てる（Unix ソケットのパス長制限のため）。
- `Bundler::CorruptBundlerInstallError`（実行中の Bundler 4.1.2 と 4.0.20 の不一致）で落ちる Mac では、`BUNDLER_VERSION=4.1.2` を付けて `rake` や `bin/test-browser` を実行する。`bundle install` も同じ理由で失敗するので、足りない gem は `gem install` で個別に入れる。

## Fluxpinel 版を触るときの注意

- インタプリタ側のコード（`http_server.rb`、`application.rb` など）では、例外クラスを定義しない。`raise Klass, "msg"` も使わない（`docs/spinel.md` の制限を参照）。
- ネイティブ側（`aot.rb` から `require` されるファイル）を変えたら `bin/spinel-build` をやり直す。
- `vendor/sqlql` は `bin/spinel-build` が作るコピーで、git 管理外。シンボリックリンクにしない。
- ネイティブ側のメソッドに、インタプリタ側からしか渡さない Hash がある場合は、`lib/sake_spinel/native.rb` に型の手がかり（`witness_*`）を足す。足さないと `cannot convert a Hash with a String key into one Spinel typed with Symbol keys` になる。
- 標準ライブラリが CRuby と同じに動くとは限らない（`Net::HTTP`、`OpenSSL::PKey::RSA.new`、`require "time"` は動かなかった）。使う前に `build/xpin/fluxpinel` で小さなスクリプトを実行して確かめる。
- 待ち時間のある C の呼び出しは `ffi_func ..., offload: true` にする。ただしスレッドローカルな状態を持つライブラリ（libpg_query など）には付けない。

## 認証

- Cloudflare Access のログインは、`CF_ACCESS_TEAM_DOMAIN`、`CF_ACCESS_AUD`、`SAKE_ADMIN_EMAILS` の三つがそろったときだけ有効になる。`SAKE_ADMIN_EMAILS` が空だと、Access を通過した全員が admin になってしまうので無効にしている。
- SQLQL の `OIDCVerifier` は、署名と期限を検証したあと、渡された `TrustPolicy` で `Principal` まで解決する。発行者、audience、メールアドレスの照合は `TrustRule` の役目。

## LXC 107 での検証環境

- `/home/sake/spinel-verify/` に、spinel（`c37cf0644`）、libpg_query 18.1.0、このリポジトリの検証用チェックアウトがある（1.2 GB）。検証用のディレクトリと配備先は分離している。
- `sake` ユーザーのログインシェルでは Ruby に PATH が通っていない。`~/.local/share/mise/installs/ruby/4.0.10/bin` を PATH に足し、`LC_ALL=C.UTF-8` を指定する。

## ブラウザと HTTP の検証

- `bin/test-browser` は一時 PostgreSQL にシードを投入して実際に登録・削除する。呼び出すのはこのスクリプトだけにし、`test/browser.js` を本番に向けない。
- `XPIN=~/.ghq/github.com/matz/spinel/fluxpinel/build/xpin bin/test-browser --spinel` で Fluxpinel をビルドして同じブラウザテストを実行できる。
- Puma で `QUERY` を検証するときは `config/puma.rb` を読み込む。Puma 6.6.1 の既定設定では Rack 到達前に 501 になる。Rack 単体のテストでは検出できない。
- `lib/sake_cellar/application.rb` は接続数制限と heartbeat のために Live Query を SQLQL より先に処理する。SQLQL 更新時は Origin・Content-Type・認証の扱いも確認する。
- 用語の解説は `public/glossary.rb` の `Glossary::ENTRIES` にある。語を足すときは「本文中での書かれ方」も並べる。詳細ダイアログの `annotate` に通した欄だけがボタンになる（蔵元名は「桑原酒場」が「原酒」に当たるので通していない）。出典を確かめていない語は出典を `nil` にしてリンクを出さない。
- `public/*.rb` は PicoRuby で動く。`glossary.rb` は正規表現と `sort_by` を避けて書いてある。CRuby のテストが通っても、`bin/test-browser` で動くことを確かめる。
- Cloudflare とブラウザは `.js` と `.css` を4時間キャッシュする（`.rb` と `index.html` はキャッシュされない）。`boot.js` か `styles.css` を変えたら、`index.html` の `?v=` を `test/static_assets_test.rb` が示す値に直す。`app.js` と `vendor/funicular/` の JS にはこの仕組みが無い。
- ブラウザで実行される Ruby は `public/` 配下にある。Funicular の配布物を更新するときは README の展開元にある JS と WASM を同じ版で揃える。
