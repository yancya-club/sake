# home-proxmox (LXC 107) + Cloudflare Tunnel デプロイ手順

`https://sake.yancya.club` を自宅 Proxmox (`proxmox.tail14ac5.ts.net`) の専用 LXC コンテナ（VMID: `107` / hostname: `sake`）で運用するための手順です。

## アーキテクチャ

```text
Browser / AI Agent (HTTPS)
   │
   ▼
Cloudflare Edge (sake.yancya.club)
   │  Cloudflare Tunnel (outbound-only QUIC/HTTP2)
   ▼
home-proxmox LXC 107 ("sake", Ubuntu 24.04)
   ├── cloudflared.service ──▶ http://127.0.0.1:9292
   ├── sake-cellar.service (Spinel フル AOT / SQLQL)
   │     ├── Read  (sqlql_reader) ──▶ 127.0.0.1:5432/sake
   │     ├── Write (sqlql_app)    ──▶ app.cmd_* SECURITY DEFINER
   │     └── CDC   (LISTEN)       ──▶ pg_notify → SSE (EMIT CHANGES)
   └── postgresql@18 (127.0.0.1:5432 のみ待受・外部非公開)
```

- **PostgreSQL 5432 は外部非公開**（LXC 内 `127.0.0.1` のみ待受）
- **月額コスト $0**・コールドスタートなし・`pg_notify` によるリアルタイム SSE (`EMIT CHANGES`) がフル動作
- Proxmox Datacenter の週次 `vzdump`（`openclaw-hdd` へ保存・4世代保持）が自動で DB ごとバックアップ

---

## Step 1: LXC 107 を作成する（yancya/servers）

1. `yancya/servers` の PR（`machines/proxmox/terraform/sake.tf`）で CI の `terraform plan` を確認し、既存ゲストへの変更がないことを確認してマージする
2. `main` push で Terraform apply が走り、VMID `107` (`sake`) が起動する
3. Proxmox ホスト上で起動確認:
   ```sh
   ssh proxmox "pct status 107"
   ```

---

## Step 2: LXC 107 のプロビジョニング（PostgreSQL 18 + Ruby + SQLQL + cloudflared）

Proxmox ホストから LXC 107 内でプロビジョニングスクリプトを実行します（冪等）。

```sh
ssh proxmox "pct exec 107 -- bash -c 'curl -fsSL https://raw.githubusercontent.com/yancya-club/sake/main/deploy/proxmox/provision-lxc.sh | bash'"
```

このスクリプトは以下を自動実行します:
- PostgreSQL 18 公式 apt リポジトリ（PGDG）からインストールし `listen_addresses = 'localhost'` に設定
- SQLQL 4ロール（`sqlql_migrator`, `sqlql_writer`, `sqlql_reader`, `sqlql_app`）をランダムパスワードで作成し `/etc/sake-cellar/env`（`0640`）へ保存
- `SAKE_ADMIN_TOKEN` を自動生成して表示（パスワードマネージャに控えておく）
- `mise` で Ruby 4.0 を導入し `/opt/sake` に本リポジトリを clone、`bundle install` + `./bin/setup`（マイグレーション・6コマンド同期・初期10本シード）を実行
- `sake-cellar.service`（`127.0.0.1:9292`）を有効化・起動して `/healthz` を検証
- `cloudflared` をインストール

---

## Step 3: Cloudflare Tunnel で `https://sake.yancya.club` を公開する

1. Cloudflare Zero Trust ダッシュボードを開く → **Networks → Tunnels → Create a tunnel**
2. **Cloudflared** を選び、トンネル名を `sake-yancya-club` にする
3. 表示されたトークンを使い、LXC 107 内でサービス登録する:
   ```sh
   ssh proxmox "pct exec 107 -- cloudflared service install <CLOUDFLARE_TUNNEL_TOKEN>"
   ```
4. ダッシュボードの **Public Hostname** タブで以下を追加する（Cloudflare DNS の CNAME も自動作成されます）:
   - **Subdomain**: `sake`
   - **Domain**: `yancya.club`
   - **Service Type**: `HTTP`
   - **URL**: `127.0.0.1:9292`
5. 疎通確認:
   ```sh
   curl -sf https://sake.yancya.club/healthz
   ```

### （任意）Cloudflare Access による管理者認証を併用する場合

Bearer トークン認証に加えて Cloudflare Access の OIDC JWT 認証を併用できます。
`/etc/sake-cellar/env` に以下を追記し `systemctl restart sake-cellar` してください。

```dotenv
CF_ACCESS_TEAM_DOMAIN=yancya.cloudflareaccess.com
CF_ACCESS_AUD=<application-aud>
SAKE_ADMIN_EMAILS=yancya@upec.jp
```

三つとも必須です。
`SAKE_ADMIN_EMAILS` を省くと、Access を通過した全員が管理者になってしまうため、Cloudflare Access による認証は無効になります。

---

## 日常のアップデート

2026-12-18 に本番を SQLQL 0.2.1 を使うフル AOT 版 `2960b62` に更新しました。2026-12-29 に `public/` だけを更新した `33cf169` に切り替えました（実行ファイルは `2960b62` のビルドをコピーしたもの）。systemd の [ドロップイン](../deploy/proxmox/90-full-aot.conf) が起動先を指定します。基本ユニットと `/opt/sake` の Puma 版は復旧用に残しています。

1. Linux x86-64 の独立した作業ディレクトリで [フル AOT 版](spinel.md) をビルドし、`SPINEL` を設定した状態で `bundle exec rake` を実行します。本番 DB をテストに使わないでください。
2. 検証した `build/sake-aot` と同じコミットの `public/` を、新しい `/opt/sake-releases/<短縮SHA>/` の直下に配置します。サービスユーザーは sake、ポートは環境ファイルの 9292 です。DB の変更がある場合は旧版との互換性と関数の同期を別途確認します。
3. ドロップインの作業ディレクトリと実行ファイルを新しい版に合わせ、LXC 内の `/etc/systemd/system/sake-cellar.service.d/90-full-aot.conf` に配置します。`systemctl daemon-reload` と `systemctl restart sake-cellar` を実行します。
4. `readlink /proc/$(systemctl show -p MainPID --value sake-cellar)/exe` で実行ファイルを、`readlink /proc/$(systemctl show -p MainPID --value sake-cellar)/cwd` で作業ディレクトリを確認します。両方が同じリリースを指すことを確かめ、公開 URL の healthz、在庫、QUERY、LIVE 表示を確認します。

### `public/` だけを変えた更新

サーバー側のコード（`lib/`、`db/commands/`、`bin/`）が前のリリースから変わっていなければ、実行ファイルをビルドし直す必要はありません。手元のリポジトリから次を実行します。`OLD` は今のリリース、`NEW` は配備するコミットの短縮 SHA です。

```sh
git diff --stat OLD NEW -- lib db bin   # 何も出ないことを確かめる
git archive NEW public | ssh proxmox "pct exec 107 -- bash -c 'set -eu
  R=/opt/sake-releases; test ! -e \$R/NEW; mkdir \$R/NEW
  cp -a \$R/OLD/sake-aot \$R/OLD/public \$R/NEW/
  tar -x -C \$R/NEW --no-same-owner -f -
  chown -R root:root \$R/NEW; chmod -R u=rwX,go=rX \$R/NEW
  diff -rq \$R/OLD/public \$R/NEW/public'"
```

`diff` が意図したファイルだけを挙げることを確かめてから、上の手順 3 と 4 を行います。`.js` と `.css` は Cloudflare とブラウザが4時間キャッシュするので、`index.html` の `?v=` が新しい中身のハッシュになっていることを `bundle exec rake` で確かめておきます。

### Puma への切り戻し

LXC 内で以下を実行します。初回切り替え時の Puma 版は `fd64ba9` で、DB 変更はありません。以後の更新では先に DB 互換性を確認してください。

```sh
mv /etc/systemd/system/sake-cellar.service.d/90-full-aot.conf /etc/systemd/system/sake-cellar.service.d/90-full-aot.conf.disabled
systemctl daemon-reload
systemctl restart sake-cellar
curl --retry 10 --retry-connrefused -fsS http://127.0.0.1:9292/healthz
```

### Puma 版のみの更新

次のスクリプトは AOT 版の実行ファイルも公開素材も更新しません。

```sh
ssh proxmox "pct exec 107 -- /opt/sake/deploy/proxmox/deploy.sh"
```

## 手動バックアップ（`pg_dump`）

週次の Proxmox `vzdump` に加えて、SQL 論理バックアップを取りたい場合:

```sh
ssh proxmox "pct exec 107 -- su - postgres -c 'pg_dump -Fc sake'" > sake-$(date +%Y%m%d).dump
```
