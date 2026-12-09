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
  - UI 上から `POST /sqlql` に対して読み取り専用 SQL を直接実行可能
  - AI エージェント向け MCP サーバーを HTTP (`POST /mcp`) と stdio (`bin/mcp-stdio`) の両方で提供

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
| `/sqlql` | `POST` | SQLQL 読み取り専用クエリ（末尾 `EMIT CHANGES` で SSE 配信） |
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
```

## デプロイ構成（Cloudflare + Neon PostgreSQL）

DNS を管理している Cloudflare と一元化する構成を用意しています。

1. **PostgreSQL（Neon 等）を準備**し、`db/init/00_roles.sql` で 4 ロール作成後、マイグレーション・コマンド同期・シードを実行:
   ```sh
   DATABASE_URL="postgres://..." bin/setup
   ```
2. **Cloudflare Hyperdrive (Terraform)** を適用（`sqlql g deploy --cloud=cloudflare --db=neon` で生成）:
   ```sh
   cd infra/cloudflare
   cp terraform.tfvars.example terraform.tfvars
   terraform init && terraform apply
   ```
3. **Cloudflare Workers + Containers** へデプロイ（`wrangler.jsonc` / `Dockerfile` / `worker/index.ts`）:
   ```sh
   wrangler secret put SQLQL_READ_URL
   wrangler secret put SQLQL_WRITE_URL
   wrangler secret put SAKE_ADMIN_TOKEN
   wrangler deploy
   ```
   `wrangler.jsonc` の `custom_domain: true` により `https://sake.yancya.club` が自動設定されます。
   さらに Cloudflare Access を併用する場合は `CF_ACCESS_TEAM_DOMAIN` / `CF_ACCESS_AUD` / `SAKE_ADMIN_EMAILS` を環境変数に設定してください。
