# Fluxpinel 版サーバ（Spinel AOT とインタプリタの混成）

このサーバには、CRuby と Puma で動く本番構成のほかに、[Fluxpinel](https://github.com/matz/spinel/tree/master/fluxpinel) で動く構成があります。
Fluxpinel は、Spinel が事前コンパイルしたネイティブコードと、ツリーウォーク型のインタプリタを一つのバイナリに収める Ruby 処理系です。
本番（LXC 107）は CRuby 構成のままで、Fluxpinel 構成は検証用です。

## ビルドと起動

`xpin`（`matz/spinel` の `fluxpinel/` をビルドしたもの）、libpq、libpg_query、C コンパイラが必要です。
macOS では `brew install libpg_query` で libpg_query が入ります。

```sh
XPIN=~/.ghq/github.com/matz/spinel/fluxpinel/build/xpin bin/spinel-build
SQLQL_READ_URL=... SQLQL_WRITE_URL=... SAKE_ADMIN_TOKEN=... bin/sake-spinel
```

環境変数は CRuby 構成と共通です（`SQLQL_READ_URL`、`SQLQL_WRITE_URL`、`SAKE_ADMIN_TOKEN`、`SAKE_ENABLE_CDC`、`HOST`、`PORT`）。
`XPIN=... bundle exec rake` を実行すると、`test/spinel_e2e_test.rb` がバイナリをビルドし、使い捨ての PostgreSQL に対して HTTP 越しに検証します。
`xpin` が見つからない環境では、このテストは omit されます。

## ネイティブ部分とインタプリタ部分の境界

`spin.toml` の `[fluxpinel] aot` が `lib/sake_spinel/aot.rb` を指しており、Spinel はこのファイルと、そこから `require` されるファイルをコンパイルします。

| 層 | 実行方式 | 内容 |
|---|---|---|
| SQLQL Core（`vendor/sqlql/lib/sqlql/core/`） | ネイティブ | AST 検証、`LabelAuth`、`CTEBuilder`、`Engine`、`CommandDSL`、`LiveQueryManager` |
| `lib/sake_cellar/schema.rb` | ネイティブ | テーブル定義、`LabelPolicy`、`cellar_summary` |
| `lib/sake_spinel/pg_query_parser.rb` | ネイティブ | libpg_query の FFI と、JSON 構文木から SQLQL の型付きノードへの変換 |
| `lib/sake_spinel/pg_executor.rb` | ネイティブ | libpq の FFI、読み取り実行、バインド変数つきのコマンド実行、`LISTEN` |
| `lib/sake_spinel/http_server.rb`、`static_files.rb` | インタプリタ | HTTP/1.1 サーバと静的ファイル配信（Puma と `Rack::Files` の代役） |
| `lib/sake_cellar/application.rb` | インタプリタ | ルーティング、認証、SSE、ログ（CRuby 構成と同じソース） |
| SQLQL の Rack アダプタと MCP サーバ | インタプリタ | `vendor/sqlql` のソースをそのまま実行 |
| `db/commands/*.rb` | インタプリタ | 起動時に `eval` で読み込む `CommandDSL` 定義 |

`SakeCellar::BaseApplication` はランタイムに依存しない共通部分で、CRuby 用の `SakeCellar::Application` と Fluxpinel 用の `SakeSpinel::Application` が、SQL パーサ、静的配信、CDC リスナーをそれぞれ差し込みます。
C 拡張の gem（`pg`、`pg_query`、`puma`、`google-protobuf`）は Fluxpinel 構成では一切読み込みません。

## 性能

同じマシン（M4 Max）、同じ PostgreSQL に対して、16 並列で 1600 リクエスト（SQLQL クエリと静的ファイルが半々）を送った結果です。

| 構成 | スループット | RSS |
|---|---|---|
| CRuby 4.0.10 + Puma（2〜4 スレッド） | 約 5000 req/s | 約 56 MB |
| Fluxpinel（`SPINEL_WORKERS=1`） | 約 3500 req/s | 約 59 MB |

Fluxpinel 構成のほうが遅いのは、HTTP の読み書きとルーティングをインタプリタが実行しており、そのインタプリタが CRuby より遅いためです。
このサイトの負荷では、性能上の利点はありません。

## 制限と回避策

spinel `c37cf0644`（2026-12-10）で確認した挙動です。

- **ワーカーは 1 本に固定**：`SPINEL_WORKERS` を 2 以上にすると、並列リクエスト中に `sp_StringIO_read` で SIGSEGV になりました。`bin/sake-spinel` が `SPINEL_WORKERS=1` を設定し、`bin/sake-spinel.rb` はそれ以外の値での起動を拒否します。
- **ネイティブ部分のモジュールが持つ定数は、インタプリタのメソッド内からレキシカルスコープ経由で見えない**：`module SQLQL; module Adapters` の中で `Core::Engine` と書いた SQLQL のアダプタが `NameError` になります。`lib/sake_spinel/fluxpinel_compat.rb` が `SQLQL::Adapters::Core` という別名を置いて回避しています。
- **ネイティブ部分が例外クラスを定義していると、インタプリタ側で例外クラスを定義できず、`raise RuntimeError, "..."` の形でも送出できない**：前者はプロセスごと異常終了し、後者は `TypeError` になります。`raise "..."` と、ランタイムが送出する例外の `rescue` は動きます。HTTP サーバは、リクエストの拒否を `catch` と `throw` で実装しています。同じ理由で `require "time"` も失敗します。
- **`vendor/sqlql` はシンボリックリンクにできない**：Fluxpinel はプロジェクト内に実体のあるファイルだけをネイティブ部分として扱います。リンクにすると、インタプリタが同じファイルをもう一度読み込み、クラスが二重に定義されます。`bin/spinel-build` が `Gemfile.lock` のリビジョンの `lib` をコピーします。
- **Spinel は引数の型を、コンパイル対象の呼び出しから推論する**：コマンド要求はインタプリタ側で組み立てるため、ネイティブ部分だけでは `Engine#execute_command` の引数が、同名メソッドを持つコマンドハンドラのキーワード引数（Hash）と推論されました。`SakeSpinel::Native.run_command` と `witness_args` が、型注釈つきの呼び出しを与えて推論を正しています。
- **`xpin build` は `ffi_cflags` を C コンパイラに渡さない**：FFI の C 断片では、ヘッダを `#include` する代わりに、必要な宣言を直接書いています。
- **Cloudflare Access の OIDC 検証は未検証**：アダプタの読み込みまでは確認しましたが、JWT の検証は動かしていません。Bearer トークン認証は E2E テストで検証しています。
- **Linux（LXC 107）でのビルドは未検証**：libpg_query をソースからビルドして共有ライブラリを置く必要があります。
