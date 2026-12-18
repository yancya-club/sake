<!--
Qiita 下書き
title: 自作フレームワーク SQLQL で日本酒 10 本の在庫管理サイトを作り、CRuby なしで動かしている
tags: Ruby, PostgreSQL, SQLQL, Spinel, PicoRuby
注意: Qiita は段落内の改行をそのまま改行として表示するので、段落は一行で書いている。
-->

自宅の地下セラーに、島根の一升瓶が 10 本あります。どれを開栓したか、どれくらい残っているかを記録したくて、[sake.yancya.club](https://sake.yancya.club) を作りました。

このサイトは、自作の Web アプリケーションフレームワーク [SQLQL](https://github.com/sqlql/sqlql) で動いています。SQLQL の v0.1.0 を出した日に、このサイトの最初のコミットを積みました。

サーバーもブラウザも Ruby で書いています。ところが、本番で応答しているプロセスの中に CRuby はいません。サーバーは Ruby のソースを事前コンパイルした単一のバイナリで、ブラウザ側の Ruby は WebAssembly の上で動いています。

<!-- TODO(yancya): トップページのスクリーンショットを貼る -->

## 構成

```text
Browser / AI Agent (HTTPS)
   │
   ▼
Cloudflare Edge (sake.yancya.club)
   │  Cloudflare Tunnel
   ▼
自宅 Proxmox の LXC (Ubuntu 24.04)
   ├── cloudflared ──▶ http://127.0.0.1:9292
   ├── sake-aot (Spinel でコンパイルしたサーバー)
   │     ├── 読み取り ──▶ PostgreSQL (sqlql_reader)
   │     ├── 書き込み ──▶ app.cmd_* 関数 (sqlql_app)
   │     └── LISTEN  ──▶ pg_notify → SSE
   └── PostgreSQL 18 (127.0.0.1 のみ待受)
```

| 層 | 使っているもの |
|---|---|
| ブラウザ | [Funicular](https://rubygems.org/gems/funicular) 0.5.2（PicoRuby.wasm） |
| API | [SQLQL](https://github.com/sqlql/sqlql) 0.2.1（自作。HTTP QUERY、SSE、MCP） |
| サーバー | [Spinel](https://github.com/matz/spinel) のフル AOT バイナリ（復旧用に CRuby 4.0 + Puma） |
| DB | PostgreSQL 18 |
| 公開 | Cloudflare Tunnel、Cloudflare Access |
| 置き場所 | 自宅 Proxmox の LXC（2 vCPU、メモリ 2 GB） |

## ブラウザが SQL を書いて送る

このサイトには、在庫一覧を返す API のコードがありません。ブラウザが SQL を組み立てて、そのままサーバーへ送ります。SQLQL は、SQL そのものを API の問い合わせ言語にするフレームワークです。

```ruby
module Inventory
  def self.sql(admin, status, brewery, category, search, sort)
    columns = admin ? COLUMNS + ", private_notes, purchase_price_jpy" : COLUMNS
    filters = []
    filters << "status = #{literal(status)}" unless status == "all"
    filters << "brewery = #{literal(brewery)}" unless brewery.empty?
    # ...
    "SELECT #{columns} FROM sake_bottles#{where} ORDER BY #{ORDER[sort] || 'id ASC'}"
  end
end
```

文字列連結で SQL を作ってブラウザから送るのは、事故の予告に見えます。実際、ブラウザ側のエスケープはいくらでも迂回できます。開発者ツールから好きな SQL を送れるからです。

そこで SQLQL は、送られてきた SQL を信用しない前提で三重に絞るように作りました。一つめは構文木の検証です。サーバーは SQL を libpg_query（PostgreSQL 本体のパーサを切り出したライブラリ）で構文木にして、スキーマ定義に載っているテーブルと列を読むだけの `SELECT` かどうかを調べます。二つめは列ごとのラベルです。ラベルには `public`、`internal`、`confidential`、`pii` の順に高くなる段階があり、ロールごとに読める上限を決めます。購入価格と管理者用のメモ（購入店など）には `:confidential` を付けてあるので、上限が `:public` の未ログインのロールがこの列に触れる SQL は実行前に拒否されます。

```ruby
LABEL_POLICY = SQLQL::Core::LabelPolicy.new(
  roles: { anonymous: :public, admin: :pii }
)

SQLQL::Core::ColumnSpec.new(name: :purchase_price_jpy, label: :confidential, type: "integer")
```

三つめは PostgreSQL のロールです。DB のロールは、マイグレーション用、関数の所有者、読み取り用、アプリの書き込み用の 4 つに分けています。読み取りの接続は `SELECT` 権限しか持たない `sqlql_reader` で張っているので、検証に穴があっても書き込みはできません。

## 書き込みは関数の呼び出しだけ

では書き込みはどうするのか。アプリの書き込み用ロール `sqlql_app` は、テーブルへの `INSERT` も `UPDATE` も `DELETE` も許されていません。許されているのは、あらかじめ DB に置いた関数を呼ぶことだけです。

その関数は Ruby の DSL で定義します。

```ruby
SQLQL::Core::CommandDSL.define(:delete_sake_bottle) do |c|
  c.description "登録済みボトルを完全に削除する（2段階確認必須）"
  c.allowed_roles %w[admin]
  c.requires_confirmation true

  bottle_id = c.arg :bottle_id, :bigint, description: "削除対象のボトルID"
  v_name = c.var :name, :text

  c.select_into v_name, "SELECT name FROM public.sake_bottles WHERE id = #{bottle_id} FOR UPDATE"
  c.guard "#{v_name} IS NOT NULL", error: "指定されたボトルが見つかりません", errcode: "P0004"

  c.delete_from :sake_bottles do |d|
    d.where "id = #{bottle_id}"
  end
end
```

`sqlql db sync` がこの定義を PL/pgSQL の `SECURITY DEFINER` 関数に変換して DB へ配備します。登録、編集、開栓、テイスティング記録、飲み切り、削除の 6 個がこのサイトの書き込みのすべてです。`requires_confirmation` を付けた削除は、一度目の呼び出しで確認用トークンが返り、それを添えた二度目の呼び出しで初めて実行されます。

## 別のタブで開栓すると、こちらの画面も変わる

在庫の一覧は、開いたままにしておくと勝手に更新されます。SQL の末尾に `EMIT CHANGES` を付けると、SQLQL がその問い合わせを購読として扱い、結果を Server-Sent Events で流し続けるからです。`EMIT CHANGES` は PostgreSQL の構文ではないので、SQLQL が構文解析の前に末尾から切り離します。

```ruby
LIVE_SQL = "SELECT id, status, remaining_pct, updated_at FROM sake_bottles ORDER BY id EMIT CHANGES"
```

変更の検知は PostgreSQL に任せています。テーブルに張ったトリガが `pg_notify` で変更を知らせ、サーバーは `LISTEN` で受け取って購読中の SQL を実行し直します。

最初の実装では、ブラウザが 10 台つながっていれば、変更のたびに同じ SQL が 10 回走りました。そこで SQLQL 0.2.1 に、購読の再実行を共有する設定（`shared_queries`）を足しました。登録した SQL に限り、権限と実行条件が一致する購読の再実行を、変更通知ごとに一回にまとめます。権限の判定と監査の記録は、共有しても購読ごとに行います。このサイトでは上の `LIVE_SQL` だけを登録しています。

## SQL を HTTP QUERY で運ぶ

読み取りには HTTP の `QUERY` メソッド（[RFC 10008](https://www.rfc-editor.org/rfc/rfc10008.html)）を使っています。`GET` と同じく安全で冪等な扱いのまま、ボディに SQL を載せられます。SQLQL では 0.2.0 から、読み取りと購読の両方で受け付けるようにしました。

このサイトに組み込むと、二つ引っかかりました。

- **Puma が `QUERY` を知らない**：Puma 6.6.1 は既定で、Rack に届く前に 501 を返します。`supported_http_methods` に `QUERY` を足す必要があります。Rack 単体のテストは通ってしまうので、実サーバーを立てるまで気づけませんでした。
- **`EventSource` はボディを送れない**：SSE の購読にも SQL を載せたいので、`fetch` でストリームを読んで自前でフレームを切っています。

ブラウザ側は、`QUERY` に 405 か 501 が返ったときだけ `POST` で送り直します。

## ブラウザの Ruby

画面は Funicular のコンポーネントです。PicoRuby を WebAssembly にしたランタイムの上で、Ruby が DOM を直接触ります。

```ruby
class Cellar < Funicular::Component
  def initialize_state
    { bottles: [] }
  end

  def el(id)
    JS.document.getElementById(id)
  end

  def component_mounted
    wire_events
    token = JS.global.sessionStorage.getItem(TOKEN).to_s
    authenticate(token, false)
  end
end
```

ブラウザ向けの Ruby は 5 ファイルで 560 行ほど、ランタイムの `picoruby.wasm` は 2.1 MB です。gem を展開して出てくる配布物を `public/` に置き、外部の CDN には頼っていません。JavaScript も 80 行だけ残っています。SSE のストリームを読む処理と、検索入力の間引きです。

## サーバーから CRuby を抜く

最初の版は CRuby と Puma で動いていました。それを Spinel でコンパイルした単一のバイナリに置き換えています。Spinel は Ruby のソースを事前コンパイルしてネイティブコードにするコンパイラです。

SQLQL の中核（構文木の検証、ラベルの判定、コマンド、購読の管理）は、最初から Spinel でコンパイルできる書き方に絞って書いてあります。ただ、中核がコンパイルできることと、それを使ったサーバーが丸ごと動くことのあいだには距離がありました。

<!-- TODO(yancya): SQLQL を Spinel でコンパイルできるように作った動機を一段落 -->

一足飛びには行けませんでした。最初に動いたのは Fluxpinel という混成の構成です。コンパイルしたネイティブコードとインタプリタを一つのバイナリに収め、コンパイルできない部分をインタプリタに任せます。SQLQL の中核と、libpq、libpg_query を FFI で呼ぶ部分をネイティブにし、HTTP サーバーとルーティング、SQLQL の Rack アダプタはインタプリタで動かしました。`pg`、`pg_query`、`puma` といった C 拡張の gem は読み込めないので、HTTP/1.1 サーバーも PostgreSQL のクライアントも書き直しています。

この段階で三つ踏みました（Spinel `c37cf0644` での挙動です）。

- **ワーカーを 2 本以上にすると落ちる**：並列リクエスト中に SIGSEGV になりました。ワーカーは 1 本に固定し、PostgreSQL の応答を待つ呼び出しだけを別の OS スレッドへ逃がしています。
- **引数の型が、コンパイル対象の呼び出しから推論される**：インタプリタ側からしか渡さない Hash があると、Spinel は別の型だと推論します。String キーの Hash を渡したのに Symbol キーの Hash として扱われる、という形で現れました。型の手がかりになる呼び出しをネイティブ側に書き足して解決しています。
- **`Net::HTTP` で接続できない**：Cloudflare Access の公開鍵は `curl` コマンドで取りに行っています。

<!-- TODO(yancya): 混成版からフル AOT 版へ進めたときに何を変えたか、一文 -->

そのあと、HTTP、SSE、認証、MCP まで含めたサーバー全体を Spinel 単体でコンパイルできるようになり、本番をこのフル AOT 版に切り替えました。配備するのはバイナリ一つと `public/` だけです。サーバーの Ruby ソースもインタプリタも要りません。

速くなったのか。Fluxpinel 版は速くなりませんでした。同じマシンで 16 並列、1600 リクエストを送ると、CRuby + Puma が約 5000 req/s、Fluxpinel 版が約 3500 req/s で、メモリの使用量はほぼ同じです。フル AOT 版はまだ測っていません。一升瓶 10 本のサイトには、どちらでも余ります。

## 自宅のコンテナと Cloudflare Tunnel

置き場所は自宅の Proxmox に立てた LXC コンテナです。PostgreSQL とサーバーと `cloudflared` を同居させ、`cloudflared` が Cloudflare へ外向きに張ったトンネルだけが外との接点です。ルーターのポートは開けていません。PostgreSQL はコンテナ内の `127.0.0.1` でしか待ち受けていません。

管理者のログインには Cloudflare Access を使えます。Access が発行した JWT の署名と期限をサーバーが検証し、メールアドレスが許可リストにあるときだけ `admin` にします。許可リストが空のときは、この認証ごと無効にしています。空のまま有効にすると、Access を通過した全員が管理者になるからです。

systemd の設定は、リリースごとのディレクトリを指すだけです。

```ini
[Service]
WorkingDirectory=/opt/sake-releases/2960b62
Environment=HOST=127.0.0.1 SPINEL_WORKERS=1
ExecStart=
ExecStart=/opt/sake-releases/2960b62/sake-aot
```

CRuby + Puma の版も同じコンテナに残してあり、この設定ファイルを外して再起動すれば戻せます。

## AI エージェントも同じ口から入る

SQLQL は MCP サーバーにもなります。スキーマの説明、読み取りのクエリ、コマンドの実行の三つがツールとして公開され、検証とラベルとロールの絞り込みはブラウザのときと同じものが効きます。「開栓済みのボトルはどれ」とエージェントに聞くと、エージェントが SQL を書いて答えを持ってきます。

## 一升瓶 10 本に対して

最初のコミットから本番の切り替えまで 9 日でした。そのあいだに SQLQL は 0.1.0 から 0.2.1 まで 4 回リリースしています。構文木の検証、4 つの DB ロール、事前コンパイル、どれも 10 行のテーブルには釣り合いません。ただ、漏れて困るデータが購入価格と購入店のメモくらいしかない場所だからこそ、リリースした当日のフレームワークも、コンパイルしたばかりのバイナリも、ためらわず本番に出せました。

次に開ける一本は、ブラウザから開栓ボタンを押して記録します。その押下が、PicoRuby から `POST` され、Spinel のバイナリを通り、PL/pgSQL の関数に届くはずです。
