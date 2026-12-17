# Spinel 版サーバ

本番 LXC 107 では Spinel 単体のフル AOT 版を運用しています。[配備と復旧の手順](deploy-proxmox.md#日常のアップデート) を参照してください。Fluxpinel 版でも同じ HTTP サーバーを検証できます。

## フル AOT 版

macOS（Apple Silicon）で Spinel `c37cf0644` を使って検証しました。ビルドには Ruby、Bundler、C コンパイラ、Spinel、libpq、libpg_query、OpenSSL が必要です。リポジトリ直下で実行します。

```sh
export SPINEL="$HOME/.ghq/github.com/matz/spinel/spinel"
bundle install
bin/spinel-build --aot
# DB の接続先と認証情報は通常版と同じ環境変数で指定する
bin/sake-spinel --aot
```

`bin/sake-spinel.rb` をエントリーポイントに、Spinel が HTTP、SSE、認証、MCP、SQLQL と PostgreSQL の接続処理をまとめてコンパイルします。
`-D SAKE_FULL_AOT` で Fluxpinel の互換処理を外し、起動時の `eval` を使うローダーを差し替えます。
`script/aot_commands.rb` がファイル名順にコマンド定義を `build/aot_commands.rb` にまとめるので、定義の変更時には再ビルドが必要です。DB 関数の同期は従来どおり別途行います。

実行時は `build/sake-aot` と `public/` を配備し、`public/` の親ディレクトリで `SPINEL_WORKERS=1 ./sake-aot` を実行できます。
サーバーの Ruby ソースやインタプリタは不要です。動的リンクしたライブラリと、Cloudflare Access を使う場合は JWKS 取得用の curl が必要です。ブラウザの Ruby は引き続き PicoRuby.wasm で実行します。

上記の `SPINEL` を設定したシェルで `bundle exec rake` を実行すると、AOT バイナリと公開ファイルを一時ディレクトリにコピーして HTTP 経由で検証します。
`bin/test-browser --aot` では同じ構成をビルドし、使い捨ての PostgreSQL で画面操作と別タブへの反映を確認します。

## Fluxpinel 版のビルドと起動

[Fluxpinel](https://github.com/matz/spinel/tree/master/fluxpinel) は、Spinel が事前コンパイルしたネイティブコードとインタプリタを一つのバイナリに収めます。以下はこの混成版の手順です。AOT 版から切り替えるときは `unset SPINEL` を実行してください。

ビルドには、`xpin`（`matz/spinel` の `fluxpinel/` をビルドしたもの）、libpq、libpg_query、C コンパイラが必要です。
macOS では `brew install libpg_query` で libpg_query が入ります。
PostgreSQL 18 対応の libpg_query がパッケージで入らない環境では、`bin/build-libpg-query` がソースから `vendor/libpg_query/libpg_query.a` を作り、ビルドはこのファイルを優先して静的にリンクします。

```sh
XPIN=~/.ghq/github.com/matz/spinel/fluxpinel/build/xpin bin/spinel-build
SQLQL_READ_URL=... SQLQL_WRITE_URL=... SAKE_ADMIN_TOKEN=... bin/sake-spinel
```

環境変数は CRuby 構成と共通です（`SQLQL_READ_URL`、`SQLQL_WRITE_URL`、`SAKE_ADMIN_TOKEN`、`SAKE_ENABLE_CDC`、`HOST`、`PORT`、`CF_ACCESS_TEAM_DOMAIN`、`CF_ACCESS_AUD`、`SAKE_ADMIN_EMAILS`）。
Fluxpinel 構成だけが読む変数は `SAKE_HTTP_READ_TIMEOUT` です。
値は、リクエストのヘッダ全体を受け取るまでの制限秒数で、ボディの受信にも同じ秒数を別に与えます（既定値は 15）。
`XPIN=... bundle exec rake` を実行すると、`test/spinel_e2e_test.rb` がバイナリをビルドし、使い捨ての PostgreSQL を相手に、HTTP 越しに動作を検証します。
`xpin` が見つからない環境では、このテストは omit されます。

### ブラウザでの検証

`XPIN=/path/to/xpin bin/test-browser --spinel` は、Fluxpinel をビルドし、一時 PostgreSQL とローカルサーバーを起動して、Puma 版と同じテストを実行します。`playwright-cli` が必要です。
通常の読み取りと SSE 購読に HTTP QUERY を使い、別タブへの変更反映、管理操作、ログアウト、501 応答時の POST への切り替え、旧画面を確認します。
Fluxpinel 版の SSE 登録上限は HTTP サーバーの接続上限（256）から 1 を引いた値です。これはコード上の上限で、同時接続の性能を測定した値ではありません。

### Linux でのビルド

Ubuntu 24.04（LXC 107、x86_64）で、ビルドできることと、E2E テストが通ることを確認しています。
`gcc`、`make`、`git`、`curl`、`libffi-dev`、`libssl-dev`、`libpq-dev`、`zlib1g-dev`、Ruby、PostgreSQL 18 が入っている前提です。

```sh
git clone https://github.com/matz/spinel && cd spinel && git checkout c37cf0644
cd fluxpinel && LC_ALL=C.UTF-8 make deps SPINEL_JOBS=1 && LC_ALL=C.UTF-8 make
cd /path/to/sake
bin/build-libpg-query
XPIN=/path/to/spinel/fluxpinel/build/xpin bin/spinel-build
```

`LC_ALL=C.UTF-8` は、UTF-8 のロケールが設定されていない環境で必要です。
指定しないと、`fluxpinel/tools/fetch_libs.rb` が spinel の `Makefile` を読むところで `invalid byte sequence in US-ASCII` になります。
2 vCPU、メモリ 2 GB の LXC で、spinel と Fluxpinel のビルドと、libpg_query のビルドを、それぞれ 1 並列で同時に走らせたところ、前者に 15 分ほど、後者に 10 分ほどかかりました。
libpg_query を静的にリンクするこの手順でできたバイナリが、実行時に必要とする共有ライブラリは、libpq、libssl、libffi です。
Cloudflare Access のログインを使う場合は、JWKS の取得に `curl` コマンドも使います。

## ネイティブ部分とインタプリタ部分の境界

`spin.toml` の `[fluxpinel] aot` が `lib/sake_spinel/aot.rb` を指しており、Spinel はこのファイルと、そこから `require` されるファイルをコンパイルします。

| 層 | 実行方式 | 内容 |
|---|---|---|
| SQLQL Core（`vendor/sqlql/lib/sqlql/core/`） | ネイティブ | AST 検証、`LabelAuth`、`CTEBuilder`、`Engine`、`CommandDSL`、`LiveQueryManager` |
| `lib/sake_cellar/schema.rb` | ネイティブ | テーブル定義、`LabelPolicy`、`cellar_summary` |
| `lib/sake_spinel/pg_query_parser.rb` | ネイティブ | libpg_query の FFI と、JSON 構文木から SQLQL の型付きノードへの変換 |
| `lib/sake_spinel/pg_executor.rb` | ネイティブ | libpq の FFI、読み取り実行、バインド変数つきのコマンド実行、`LISTEN` |
| `lib/sake_spinel/oidc.rb`、`jwks_fetcher.rb` | インタプリタ | Cloudflare Access の JWT 検証に必要な差し替え（JWKS の取得と RSA 鍵の組み立て） |
| `lib/sake_spinel/http_server.rb`、`static_files.rb` | インタプリタ | HTTP/1.1 サーバと静的ファイル配信（Puma と `Rack::Files` の代役） |
| `lib/sake_cellar/application.rb` | インタプリタ | ルーティング、認証、SSE、ログ（CRuby 構成と同じソース） |
| SQLQL の Rack アダプタと MCP サーバ | インタプリタ | `vendor/sqlql` のソースをそのまま実行 |
| `db/commands/*.rb` | インタプリタ | 起動時に `eval` で読み込む `CommandDSL` 定義 |

`SakeCellar::BaseApplication` は、ランタイムに依存しない共通部分です。
この共通部分に、CRuby 用の `SakeCellar::Application` と Fluxpinel 用の `SakeSpinel::Application` が、SQL パーサ、静的配信、CDC リスナーをそれぞれ差し込みます。
C 拡張の gem（`pg`、`pg_query`、`puma`、`google-protobuf`）は Fluxpinel 構成では一切読み込みません。

## 性能

同じマシン（M4 Max）で、同じ PostgreSQL を相手に、16 並列で 1600 リクエスト（SQLQL クエリと静的ファイルが半々）を送って測りました。

| 構成 | スループット | RSS |
|---|---|---|
| CRuby 4.0.10 + Puma（2〜4 スレッド） | 約 5000 req/s | 約 56 MB |
| Fluxpinel（`SPINEL_WORKERS=1`） | 約 3500 req/s | 約 59 MB |

Fluxpinel 構成のほうが遅い原因は、プロファイルを取って確かめてはいません。
HTTP の読み書きとルーティングをインタプリタが実行しており、そのインタプリタが CRuby より遅いためと見ています。
この数値は、libpq の呼び出しを `offload: true` にする前に測ったもので、そのあとは測り直していません。
このサイトの負荷では、Fluxpinel 構成に性能上の利点はありません。

## 制限と回避策

以下は、spinel `c37cf0644` で、2026-12-10 に確認した挙動です。

- **ワーカーは 1 本に固定**：`SPINEL_WORKERS` を 2 以上にすると、並列リクエスト中に `sp_StringIO_read` で SIGSEGV になりました。`bin/sake-spinel` が `SPINEL_WORKERS=1` を設定し、`bin/sake-spinel.rb` はそれ以外の値での起動を拒否します。ワーカーが 1 本でも、PostgreSQL の応答を待つ libpq の呼び出し（`PQconnectdb`、`PQexec`、`PQexecParams`）は `offload: true` で別の OS スレッドに逃がしているので、遅いクエリの実行中もほかのリクエストに応答します。
- **ネイティブ部分のモジュールが持つ定数は、インタプリタのメソッド内からレキシカルスコープ経由で見えない**：`module SQLQL; module Adapters` の中で `Core::Engine` と書いた SQLQL のアダプタが `NameError` になります。`lib/sake_spinel/fluxpinel_compat.rb` が `SQLQL::Adapters::Core` という別名を置いて回避しています。
- **ネイティブ部分が例外クラスを定義していると、インタプリタ側で例外クラスを定義できず、`raise RuntimeError, "..."` の形でも送出できない**：インタプリタ側で例外クラスを定義するとプロセスごと異常終了し、`raise RuntimeError, "..."` は `TypeError` になります。`raise "..."` と、ランタイムが送出する例外の `rescue` は動きます。HTTP サーバは、リクエストの拒否を `catch` と `throw` で実装しています。標準ライブラリの `time` も例外クラスを定義するので、`require "time"` は失敗します。
- **`vendor/sqlql` はシンボリックリンクにできない**：Fluxpinel はプロジェクト内に実体のあるファイルだけをネイティブ部分として扱います。リンクにすると、インタプリタが同じファイルをもう一度読み込み、クラスが二重に定義されます。そのため、`bin/spinel-build` が、`Gemfile.lock` に記録されたリビジョンの `lib` を実体としてコピーします。
- **Spinel は引数の型を、コンパイル対象の呼び出しから推論する**：コマンド要求はインタプリタ側で組み立てるため、ネイティブ部分のコードだけを見る Spinel は、`Engine#execute_command` の引数を、同名メソッドを持つコマンドハンドラのキーワード引数（Hash）と推論しました。`SakeSpinel::Native.run_command` と `witness_args` が、型注釈つきの呼び出しを与えて推論を正しています。
- **`xpin build` は `ffi_cflags` を C コンパイラに渡さない**：そのため、FFI の C 断片では、ヘッダを `#include` する代わりに、必要な宣言を直接書いています。
- **`Net::HTTP` で接続を開けない**：`Net::HTTP.get_response` が `undefined method 'new' for class TCPSocket` で失敗します（`TCPSocket.new` を直接呼ぶと動きます）。Cloudflare Access の JWKS は、`SakeSpinel::JwksFetcher` が `curl` コマンドで取得します。
- **`OpenSSL::PKey::RSA.new` が DER を読まない**：Spinel の `openssl` パッケージの `RSA.new` は、モジュラスと指数のバイト列を引数に取ります。SQLQL の `OIDCVerifier` は JWK から DER を組み立てて `RSA.new` に渡すので、`lib/sake_spinel/oidc.rb` が RSA 鍵の組み立てだけを `RSA.from_public_components` に差し替えています。ES256 の鍵は差し替えておらず、未検証です。
- **JWT のクレームにも型の手がかりが必要**：`TrustRule` と `VerifiedClaims` が受け取る Hash は String キーですが、ネイティブ部分に呼び出しがないと Symbol キーの Hash と推論されます。`SakeSpinel::Native.witness_claims` が String キーの呼び出しを与えています。
- **Cloudflare Access のログインは、実際の Cloudflare を相手には検証していない**：テストは、自前の RSA 鍵で署名した JWT と、ファイルから読んだ JWKS で検証しています。`curl` で JWKS を取得する経路は、`https://<team>.cloudflareaccess.com/cdn-cgi/access/certs` の形の URL から鍵を取得できることだけを手で確認しました。
- **HTTP サーバには書き込みの期限がない**：読み取りには、ヘッダ全体とボディ全体のそれぞれに期限があります。応答を読まないクライアントは、接続数の上限（256）までスレッドを占有できます。cloudflared の後ろで動かす前提の割り切りです。
