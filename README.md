# bramble-fly-sync

Bramble の同期基盤（Nostrリレー＋mailbox）を Fly.io の Machine 1台に載せ、
Cloudflare Tunnel で前段を張る構成。ホスト名を2つに分けることで、Tunnel のホスト名
振り分けだけで完結し、パス振り分けプロキシは不要。

```text
Bramble アプリ
  │  wss://bramble-relay.example.com/?token=...   （Nostrリレー）
  │  https://bramble-mailbox.example.com             （mailbox、トークンはヘッダ）
  ▼
Cloudflare（Tunnel）
  ▼
┌─ Fly Machine 1台（nrt / shared-cpu-1x / 256MB + swap 512MB）┐
│  cloudflared ─► relay :7400                                │
│             └─► mailbox :7401 ──► /data（Volume 1GB）      │
└────────────────────────────────────────────────────────────┘
```

- アプリイメージは公式イメージ（relay／mailbox は GHCR
  `ghcr.io/bramble-sh/*`、cloudflared は Docker Hub
  `cloudflare/cloudflared`）をバージョン＋digest で固定。
  更新は完全自動：Dependabot検知→自動マージ→Fly Auto Deploy
  （GitHub内で完結）。Bramble のコードは無改変
- fly.dev 直通は閉鎖（`fly.toml` の `[[services]]` はコメントアウト。
  復旧時はコメントを外してデプロイ）
- **必ず1台だけ**。relay のソケットは1プロセスのメモリ内、mailbox は
  SQLite のため、スケールアウトすると壊れる

## ファイル

| ファイル | 内容 |
|---|---|
| `Dockerfile` | 公式2イメージ＋cloudflared の合成 |
| `entrypoint.sh` | relay/mailbox が主プロセス。cloudflared は `TUNNEL_TOKEN` がある時だけ起動する副プロセス |
| `fly.toml` | 1台固定・Volume・Machine ヘルスチェック2本 |
| `DEPLOY.md` | デプロイ手順書（Tunnel 作成〜動作確認） |
| `.github/dependabot.yml` | 固定イメージの新版検知（毎日、1PRに集約） |

## セットアップ

### 1. Cloudflare Tunnel を作る（Bramble 専用の新規トンネル）

既存の別アプリ用トンネルは流用しない。同じトンネルに複数コネクタを
繋ぐと、ホスト名のルーティングが Machine 間で振り分けられてしまうため。

1. Zero Trust ダッシュボード ＞ Networks ＞ Tunnels ＞ Create a tunnel
   （Cloudflared）。名前は `bramble-sync` など
2. 表示されるトークンを控える（後で Fly secrets に入れる）
3. Public hostnames を2つ追加する
   - `bramble-relay.example.com` → `http://localhost:7400`
   - `bramble-mailbox.example.com` → `http://localhost:7401`
4. ホスト名に Access は付けない（Bramble アプリは Access 認証
   できない）。防御は `RELAY_TOKEN` / `MAILBOX_TOKEN` と署名検証が担う。
   WAF の日本国内限定ルールは、海外からの同期を止めてしまうため既定では
   付けない

### 2. Fly.io へデプロイ

fly コマンドも GitHub Actions も使わない。Fly ダッシュボードの
Launch an App（From GitHub）でこのリポジトリを選んでデプロイし、
Secrets タブで `RELAY_TOKEN` / `MAILBOX_TOKEN` / `TUNNEL_TOKEN`
を設定する。`fly.toml` に公開サービスがないため fly.dev 直通は
作られない。手順の詳細は [DEPLOY.md](DEPLOY.md) の Step 3。

トークンはパスワードマネージャで生成した32文字以上の英数字・`-`・`_`。
`RELAY_TOKEN` と `MAILBOX_TOKEN` は別々の値にする。

### 3. 動作確認

```sh
curl https://bramble-relay.example.com/          # bramble signaling relay
curl https://bramble-mailbox.example.com/health    # ok
curl -X POST 'https://bramble-relay.example.com/ice-servers?token=...'  # STUN 一覧
# ログは Fly ダッシュボード → アプリ → Monitoring（Logs）で確認
```

### 4. Bramble アプリ設定

ペアリングコード生成側デバイス（Settings ＞ Sync ＞ Advanced ＋ mailbox 設定）：

```text
Nostr relay URL        : wss://bramble-relay.example.com/?token=（RELAY_TOKEN）
TURN / ICE servers URL : （空欄。https://bramble-relay.example.com/ice-servers?token=... が自動導出される）
Mailbox サーバー       : https://bramble-mailbox.example.com
Mailbox トークン       : （MAILBOX_TOKEN）
```

- mailbox の URL はパスなしオリジン必須（アプリがパス付きを拒否する）
- mailbox トークンの変更は「先にアプリ側で変える」。旧トークンでの最終
  同期で新トークンが各デバイスへ渡る。サーバー側を先に変えると
  mailbox 経由でしか会えないデバイスが締め出される

### 5. /data の確認

Fly ダッシュボードの Machine コンソール（ターミナル）から入れる。
コンテナ内に SSH サーバーは入れていない。mailbox の中身は一時保管
なので、通常は触る必要がない。

## 運用メモ

- **TURN は STUN のみ**。Node 版 relay の TURN は coturn 方式専用で
  Cloudflare TURN キーは使えない。P2P が張れない環境でも mailbox 経由で
  同期できる。初回ペアリングは同じ LAN で行うのが確実
- **更新**：全イメージはバージョン＋digest固定で、更新は完全自動
  （2026-12-18 決定）。Dependabot検知→自動マージ→Fly Auto Deploy
  まで GitHub＋Fly 内で無人で回り、メジャー跳びも無条件で
  適用される。main への push はドキュメントだけでも再デプロイが
  走る。mailbox の DB マイグレーションは起動時に自動適用される
- **障害時**：アプリプロセスが死ぬとコンテナが終了し Fly が再起動する。
  cloudflared が死ぬと entrypoint が5秒間隔で再起動を試みる。
  Tunnel 自体が使えない場合は `fly.toml` の `[[services]]` の
  コメントを外してデプロイすれば fly.dev 直通に復旧できる
  （relay は 443、mailbox は 8443）
- **費用**：小さい無料枠に収まるサイズ（256MB Machine・Volume 1GB）。
  メモリは Node ヒープ
  上限（`NODE_OPTIONS=--max-old-space-size=64 --max-semi-space-size=4`）
  前提で実測合計約190MB（mailbox 約83MB、relay 約51MB、cloudflared
  推定40MB）。上限を外すと mailbox だけで約204MBまで膨らむため、
  256MB 運用ではこの設定が必須
- mailbox の中身は全デバイスが受け取るまでの一時保管で、実体は各
  デバイス側にある。Volume を失ってもアプリが再セットアップする
