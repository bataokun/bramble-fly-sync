# bramble-fly-sync

[English](README.md) | 日本語

[Bramble](https://github.com/bramble-sh/bramble) の同期基盤
（Nostrリレー＋mailbox）を、Fly.io の Machine 1台に載せて
Cloudflare Tunnel で前段を張るセルフホスト構成です。公式イメージを
そのまま使い、Bramble のコードは無改変です。

```text
Bramble アプリ
  │  wss://bramble-relay.example.com/?token=...   （Nostrリレー）
  │  https://bramble-mailbox.example.com          （mailbox、トークンはヘッダ）
  ▼
Cloudflare（Tunnel）
  ▼
┌─ Fly Machine 1台（shared-cpu-1x / 256MB + swap 512MB）┐
│  cloudflared ─► relay :7400                           │
│             └─► mailbox :7401 ──► /data（Volume 1GB） │
└───────────────────────────────────────────────────────┘
```

- ホスト名を2つに分けることで、Tunnel のホスト名振り分けだけで
  完結し、パス振り分けプロキシは不要です
- fly.dev 直通は閉鎖しています（`fly.toml` に公開サービスなし）。
  入口は Tunnel 経由の2ホスト名だけです
- **必ず1台だけ**で運用してください。relay のソケットは1プロセスの
  メモリ内、mailbox は SQLite のため、スケールアウトすると壊れます
- 256MB に収まるよう Node ヒープ上限を設定済みです
  （`NODE_OPTIONS=--max-old-space-size=64 --max-semi-space-size=4`）。
  この行を消すと 256MB では足りなくなります

## 前提

- Fly.io アカウント
- Cloudflare アカウントと、Tunnel のホスト名に使えるドメイン
- Bramble アプリ（同期したいデバイス分）

fly コマンドも GitHub Actions でのデプロイも不要です。Fly
ダッシュボードと GitHub の Web UI だけで完結します。

## セットアップ

### 0. このリポジトリを fork する

fork したら `fly.toml` の `app` を自分の Fly アプリ名に書き換えて
ください（例：`app = 'my-bramble-sync'`）。リージョン
（`primary_region`）も好みで変更できます。

> 自分でリポジトリを作り直す場合は、GitHub のハッシュ形式を
> **SHA-1** にしてください。SHA-256 形式のリポジトリは Fly の
> 取得（`git fetch origin <コミットSHA>`）が失敗します。

### 1. Cloudflare Tunnel を作る（Bramble 専用の新規トンネル）

既存の別アプリ用トンネルは流用しないでください。同じトンネルに
複数コネクタを繋ぐと、ホスト名のルーティングが Machine 間で
振り分けられてしまいます。

1. Zero Trust ダッシュボード ＞ Networks ＞ Tunnels ＞ Create a tunnel
   （Cloudflared）。名前は `bramble-sync` など
2. 表示されるトークンを控える（後で Fly secrets に入れます）
3. Public hostnames を2つ追加する（ドメインは自分のものに読み替え）
   - `bramble-relay.example.com` → `http://localhost:7400`
   - `bramble-mailbox.example.com` → `http://localhost:7401`
4. Cloudflare Access を付ける場合は、アプリが認証を通れる形に
   してください。Bramble アプリは Access のブラウザログインも
   サービストークンヘッダ送信もできません。おすすめは次の2ポリシー
   構成です
   - **Bypass**：自宅の固定 IPv4 と IPv6 プレフィックス
     （例：`xxxx:xxxx:xxxx:xx00::/64`）からのアクセスを素通しする。
     自宅のデバイスはそのまま同期できます
   - **Allow**：Zero Trust の特定ユーザーだけを許可する。出先では
     Cloudflare One（WARP）でそのユーザーとして接続したデバイス
     だけが通ります

   この形だと、入口は「自宅」か「Cloudflare One 経由」に絞れます。
   逆に、出先で WARP を繋いでいないデバイスは同期できません。
   Access を付けない場合は `RELAY_TOKEN` / `MAILBOX_TOKEN` と
   デバイス鍵の署名検証が防御を担います

### 2. Fly.io へデプロイ

1. Fly ダッシュボード ＞ Launch an App ＞ From GitHub で fork した
   リポジトリを選ぶ。`fly.toml` があるのでそのまま使われます
2. デプロイ後、アプリの Secrets タブで3つを設定する
   - `RELAY_TOKEN`：32文字以上の英数字・`-`・`_`（パスワード
     マネージャで生成推奨）
   - `MAILBOX_TOKEN`：`RELAY_TOKEN` とは別の値で同様に生成
   - `TUNNEL_TOKEN`：手順1で控えた Tunnel トークン
3. アプリの IPs 画面で公開 IP が付いていたら Release する
   （入口を Tunnel だけに絞るため）

手順の詳細とトラブルシューティングは [DEPLOY.md](DEPLOY.md)
（日本語）にあります。

### 3. 動作確認

```sh
curl https://bramble-relay.example.com/          # bramble signaling relay
curl https://bramble-mailbox.example.com/health  # ok
curl -X POST 'https://bramble-relay.example.com/ice-servers?token=...'  # STUN 一覧
# トークンなしの ICE 取得は 401 になるのが正常
```

### 4. Bramble アプリ設定

ペアリングコード生成側デバイス（Settings ＞ Sync ＞ Advanced ＋
mailbox 設定）：

```text
Nostr relay URL        : wss://bramble-relay.example.com/?token=（RELAY_TOKEN）
TURN / ICE servers URL : （空欄。relay URL から ICE URL が自動導出される）
Mailbox サーバー       : https://bramble-mailbox.example.com
Mailbox トークン       : （MAILBOX_TOKEN）
```

- mailbox の URL はパスなしオリジン必須です（アプリがパス付きを
  拒否します）
- mailbox トークンの変更は「先にアプリ側で変える」。旧トークンでの
  最終同期で新トークンが各デバイスへ渡ります。サーバー側を先に
  変えると mailbox 経由でしか会えないデバイスが締め出されます
- 初回ペアリングは同じ LAN で行うのが確実です（下記 TURN の制約）

## 更新の自動化（任意）

全イメージはバージョン＋digest で固定しています
（relay／mailbox は GHCR `ghcr.io/bramble-sh/*`、cloudflared は
Docker Hub `cloudflare/cloudflared`）。次の3つを有効にすると、
更新が無人で回ります。

1. Dependabot（`.github/dependabot.yml` 同梱。毎日確認し、新版が
   あれば1本の PR に集約）
2. 自動マージ（`.github/workflows/dependabot-auto-merge.yml` 同梱。
   Settings ＞ Actions ＞ General ＞ Workflow permissions を
   Read and write permissions にする必要があります）
3. Fly Auto Deploy（Deploy on Push。Fly ダッシュボードの
   アプリ設定で有効化）

この構成ではメジャー跳びも無条件で適用されます。慎重にいきたい
場合は自動マージを外し、PR を確認してからマージしてください。
なお Auto Deploy 有効時は、ドキュメントだけの push でも
再デプロイ（短い停止）が走ります。mailbox の DB マイグレーションは
起動時に自動適用され、ダウングレードできない場合があります。
上流の更新で壊れた場合は、アプリの relay URL を公式リレーに戻すか、
pin 更新コミットを revert してください。

## 運用メモ

- **TURN は STUN のみ**。Node 版 relay の TURN は coturn 方式専用で
  Cloudflare TURN キーは使えません。P2P が張れない環境でも
  mailbox 経由で同期できます
- **障害時**：アプリプロセスが死ぬとコンテナが終了し Fly が
  再起動します。cloudflared が死ぬと entrypoint が5秒間隔で
  再起動を試みます。Tunnel 自体が使えない場合は `fly.toml` の
  `[[services]]` のコメントを外してデプロイすれば fly.dev 直通に
  復旧できます（relay は 443、mailbox は 8443）
- **/data の確認**：Fly ダッシュボードの Machine コンソールから
  入れます。コンテナ内に SSH サーバーは入れていません
- mailbox の中身は全デバイスが受け取るまでの一時保管で、実体は各
  デバイス側にあります。Volume を失ってもアプリが再セットアップ
  します
- **費用**：小さい無料枠に収まるサイズ（256MB Machine・Volume
  1GB）です。プランごとの無料枠は Fly 公式の価格ページで
  確認してください

## ファイル

| ファイル | 内容 |
|---|---|
| `Dockerfile` | 公式2イメージ＋cloudflared の合成 |
| `entrypoint.sh` | relay/mailbox が主プロセス。cloudflared は `TUNNEL_TOKEN` がある時だけ起動する副プロセス |
| `fly.toml` | 1台固定・Volume・Machine ヘルスチェック2本 |
| `DEPLOY.md` | デプロイ手順書（Tunnel 作成〜動作確認、日本語） |
| `.github/dependabot.yml` | 固定イメージの新版検知（毎日、1PRに集約） |
| `.github/workflows/dependabot-auto-merge.yml` | Dependabot PR の自動マージ |

## ライセンス

[Bramble](https://github.com/bramble-sh/bramble) と同じ GPL-3.0 です。
[LICENSE](LICENSE) を参照してください。
