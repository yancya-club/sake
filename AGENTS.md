# sake.yancya.club 作業メモ

## 構成が二つある

- 本番（LXC 107）は CRuby + Puma（`app.rb`、`lib/sake_cellar/app.rb`）。
- Fluxpinel 版（`bin/sake-spinel`、`lib/sake_spinel/`）は検証用。境界、制限、回避策は `docs/spinel.md` にまとめてある。
- 共通部分は `lib/sake_cellar/application.rb` の `SakeCellar::BaseApplication`。ここに C 拡張 gem の `require` を足さない（Fluxpinel 版が読み込めなくなる）。

## テスト

- `bundle exec rake`：CRuby のテスト。Fluxpinel の E2E は omit される。
- `XPIN=~/.ghq/github.com/matz/spinel/fluxpinel/build/xpin bundle exec rake`：Fluxpinel 版もビルドして検証する（20 秒ほど）。
- どちらも使い捨ての PostgreSQL を `/tmp` 配下に立てる（Unix ソケットのパス長制限のため）。

## Fluxpinel 版を触るときの注意

- インタプリタ側のコード（`http_server.rb`、`application.rb` など）では、例外クラスを定義しない。`raise Klass, "msg"` も使わない（`docs/spinel.md` の制限を参照）。
- ネイティブ側（`aot.rb` から `require` されるファイル）を変えたら `bin/spinel-build` をやり直す。
- `vendor/sqlql` は `bin/spinel-build` が作るコピーで、git 管理外。シンボリックリンクにしない。
