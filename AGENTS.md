# sake の検証

- `bin/test-browser` は一時 PostgreSQL にシードを投入して実際に登録・削除する。呼び出すのはこのスクリプトだけにし、`test/browser.js` を本番に向けない。
- `QUERY` を検証するときは `config/puma.rb` を読み込む。Puma 6.6.1 の既定設定では Rack 到達前に 501 になる。Rack 単体のテストでは検出できない。
- `lib/sake_cellar/app.rb` は接続数制限と heartbeat のために Live Query を SQLQL より先に処理する。SQLQL 更新時は Origin・Content-Type・認証の扱いも確認する。
- ブラウザで実行される Ruby は `public/` 配下にある。Funicular の配布物を更新するときは README の展開元にある JS と WASM を同じ版で揃える。
