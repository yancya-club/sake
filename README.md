# sake.yancya.club

地下セラーに保存している日本酒の在庫・熟成・テイスティング記録を管理する Web アプリケーション。
[github.com/sqlql/sqlql](https://github.com/sqlql/sqlql) を使用して構築しています。

## 特徴（SQLQL の活用ポイント）

- **公開閲覧 + 管理者認証書き込み**:
  - 未ログイン（`anonymous`）でも地下セラーの在庫・表裏ラベル写真・テイスティングログ・集計サマリを閲覧可能
  - 追加・編集・開栓・テイスティング記録・飲み切り・削除は `admin` ロール（Bearer トークン または Cloudflare Access OIDC JWT）のみ許可
- **カラム単位のセキュリティラベル (`LabelPolicy`)**:
  - `private_notes`（購入店・入手メモ）と `purchase_price_jpy`（購入価格）は `:confidential` ラベルを付与し、`anonymous` クエリからは AST レベルでブロック
- **PostgreSQL 4ロール分離 + CQRS `CommandDSL`**:
  - 全書き込みコマンドは `db/commands/*.rb` に定義し、`sqlql db sync` で `sqlql_writer` 所有の `SECURITY DEFINER` 関数（`app.cmd_*`）へデプロイ
  - アプリの書き込み接続（`sqlql_app`）にはテーブルへの直接 `INSERT`/`UPDATE`/`DELETE` 権限を与えない
  - 削除コマンド（`delete_sake_bottle`）は SQLQL の 2 段階確認（`requires_confirmation`）を必須化
- **VirtualCTE (`cellar_summary`)**:
  - `SELECT * FROM cellar_summary` で在庫本数・推定残量・蔵元数・都道府県数を直接集計
- **リアルタイム更新 (`EMIT CHANGES`)**:
  - PostgreSQL `LISTEN/NOTIFY` トリガと SQLQL SSE により、在庫変更をブラウザへ即時反映
- **インタラクティブ SQLQL Console & MCP Server**:
  - UI 上から `QUERY /sqlql` に対して読み取り専用 SQL を直接実行可能
  - AI エージェント向け MCP サーバーを HTTP (`POST /mcp`) と stdio (`bin/mcp-stdio`) の両方で提供

## Spinel 版サーバ

`bin/spinel-build --aot` で HTTP、SQLQL、SSE、認証、MCP を含むサーバーをコンパイルし、`bin/sake-spinel --aot` で起動します。
両方のコマンドで引数を省くと従来の Fluxpinel 版を使います。[ビルドと検証の手順](docs/spinel.md)

## ブラウザ版

`/` では PicoRuby.wasm 上の Funicular が在庫一覧を描画します。既存の JavaScript 版は `/?legacy` で開けます。どちらも同じデータを読み書きします。

- `public/sqlql.rb` が SQLQL に JSON を送信します。読み取りは `QUERY` を使い、405 または 501 が返った場合だけ `POST` で再試行します。コマンドは最初から `POST` で送り、自動再試行しません。
- 在庫の購読 SQL は `public/inventory.rb` の `Inventory::LIVE_SQL` に定義しています。SQLQL の `shared_queries` にこの SQL だけを登録し、同じプロセス内で権限・実行条件・CTE が一致する購読の再検索を変更通知ごとにまとめます。初回の読み込みと各画面の再取得は個別に実行します。
- `public/boot.js` が Fetch で SSE を受信します。初回接続・再接続の snapshot と更新通知のたびに、Ruby 側で一覧・集計・フィルター・表示中の詳細を再取得します。
- `public/vendor/funicular/` の実行ファイルは `gem unpack funicular -v 0.5.2` で展開した `lib/funicular/vendor/picoruby/dist/` の配布物です。Rails や外部 CDN を使わず、Rack から配信します。

## 初期登録済みボトル（地下セラー 10本・すべて一升瓶 1800ml）

1. **誉池月 純米 山田錦 60 ひやおろし**（池月酒造 / 島根県邑南町 / 2025BY）
2. **七冠馬 純米吟醸 漆黒のS**（簸上清酒 / 島根県奥出雲町）
3. **扶桑鶴 特別純米酒**（桑原酒場 / 島根県益田市 / 2024BY）
4. **無窮天穏 天雲**（板倉酒造 / 島根県出雲市 / 2024BY）
5. **玉櫻 純米 佐香錦**（玉櫻酒造 / 島根県邑南町 / 30BY）
6. **十旭日 純米酒 ひやおろし 五百万石**（旭日酒造 / 島根県出雲市 / R7BY）
7. **十旭日 生酛純米 改良雄町70 加水火入**（旭日酒造 / 島根県出雲市 / R4BY）
8. **十旭日 わんにゃん純米酒（寄付金つき）**（旭日酒造 / 島根県出雲市）
9. **十旭日 生酛純米原酒「鏡草80」仕込31 火入原酒**（旭日酒造 / 島根県出雲市 / R1BY）
10. **十旭日 生酛純米酒「大呂御幡の元氣米」加水火入**（旭日酒造 / 島根県出雲市 / H30BY）

## ローカル起動手順

### 1. 依存関係インストール

```sh
bundle install
cp .env.example .env
# .env の SAKE_ADMIN_TOKEN を任意のトークンに変更
```

### 2. PostgreSQL 18 起動 & マイグレーション・コマンド同期・シード投入

```sh
docker compose up -d
bin/setup
```

### 3. サーバー起動

```sh
bin/dev
# => http://localhost:9292
```

## API / MCP エンドポイント

| エンドポイント | メソッド | 説明 |
|---|---|---|
| `/` | `GET` | 日本酒セラー Web UI |
| `/sqlql` | `QUERY` / `POST` | SQLQL 読み取り専用クエリ（末尾 `EMIT CHANGES` で SSE 配信） |
| `/sqlql/commands/:name` | `POST` | CQRS コマンド実行（`admin` 認証必須） |
| `/mcp` | `POST` | MCP JSON-RPC 2.0 エンドポイント（`describe_schema` / `query` / `run_command`） |
| `/auth/status` | `GET` | 現在の認証ロール確認 |
| `/healthz` | `GET` | ヘルスチェック |

### ローカル MCP (stdio) 接続

```sh
# 読み取り専用（既定: anonymous）
./bin/mcp-stdio

# 管理者権限で接続する場合
SAKE_MCP_ROLE=admin ./bin/mcp-stdio
```

## テスト

ローカルに PostgreSQL (`initdb` / `pg_ctl`) が入っていれば、実データベースを使った全 E2E テスト（マイグレーション、4ロール分離、CommandDSL、LabelPolicy、2段階確認削除、MCP、pg_notify CDC）が実行されます。

```sh
bundle exec rake
node --test test/logout_test.js
```

`playwright-cli` が使える環境では `bin/test-browser` で一時 PostgreSQL とローカルの Puma を起動し、検索、管理操作、別タブへの反映、ログアウト、501 受信時の互換動作、旧画面を検証できます。

## デプロイ構成（home-proxmox LXC 107 + PostgreSQL 18 + Cloudflare Tunnel）

本番運用は自宅 Proxmox（`yancya/servers` の `machines/proxmox/terraform/sake.tf` / VMID `107`）上の Ubuntu 24.04 LXC に **PostgreSQL 18 + SQLQL (Spinel フル AOT) + `cloudflared`** を同居させ、`https://sake.yancya.club` のみを Cloudflare Tunnel で公開する構成です（PostgreSQL 5432 は非公開・レイテンシゼロ・月額 $0）。

詳細な構築・更新手順は [docs/deploy-proxmox.md](docs/deploy-proxmox.md) を参照してください。

- LXC プロビジョニング: `deploy/proxmox/provision-lxc.sh`
- systemd サービス定義: `deploy/proxmox/sake-cellar.service`
- Puma 用の更新スクリプト（AOT 配備には使わない）: `deploy/proxmox/deploy.sh`
- （代替）Docker Compose 本番構成: `compose.prod.yml`
- （参考）Cloudflare Hyperdrive + Workers/Containers 用 Terraform 雛形: `infra/cloudflare/` / `wrangler.jsonc`
