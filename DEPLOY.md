# デプロイ手順（Cloudflare Tunnel ＋ Fly.io）

所要時間の目安：30〜45分。トークン類はチャットに貼らず、パスワード
マネージャと Fly secrets の中だけで扱う。

## 前提：サイズと課金

- **256MB で動く。ただし Node ヒープ上限の設定が必須。** 素の状態
  では mailbox の PSS が負荷時約204MBまで膨らみ合計が256MBを超える
  が、`NODE_OPTIONS=--max-old-space-size=64 --max-semi-space-size=4`
  を入れると mailbox 約83MB・relay 約51MBまで下がる（2026-12-10
  実測、94MB blob 転送＋WebSocket 負荷の同時実行、転送速度は
  上限なしと同等）。cloudflared 推定40MB等を足しても合計
  約190MBで、256MB＋swap 512MB に収まる。`fly.toml` には上限を
  設定済み。**この行を消すと 256MB では足りなくなる。**
- サイズは小さい無料枠（shared-cpu-1x 256MB、Volume 1GB）に
  収まるよう選んである。プランごとの無料枠は Fly 公式の
  価格ページで確認すること。
- Volume は1GBで十分。mailbox は全デバイスが受け取るまでの一時
  保管で、受領確認（ack）が済んだものから消えるため、実使用量は
  通常ほぼゼロに近い。溜まるのは「あるデバイスが長期間オフライン
  の間に大きな添付が増えた」場合だけ。`QUOTA_BYTES` は 700MiB
  （`734003200`）で、超過時は新規投稿が 507 で拒否され、ack で
  空きが出れば再送される（データ喪失ではなく遅延）。足りなく
  なったら Fly ダッシュボードの Volumes から後から広げられる。

## Step 1: Cloudflare Tunnel を作る

1. Cloudflare ダッシュボード → Zero Trust → Networks → Tunnels →
   Create a tunnel
2. コネクタタイプは **Cloudflared** を選択、名前は `bramble-sync`、
   Save tunnel
3. 表示されるインストールコマンド内の `--token` の値（`eyJh...`）を
   パスワードマネージャに保存する。これが `TUNNEL_TOKEN`。
   コマンド自体は実行しない（cloudflared は Fly のイメージ内蔵）
4. Public Hostname タブ（Published application routes）で2つ追加する

   | Subdomain | Domain | Service Type | URL |
   |---|---|---|---|
   | `bramble-relay` | `example.com` | HTTP | `localhost:7400` |
   | `bramble-mailbox` | `example.com` | HTTP | `localhost:7401` |

   DNS レコードは自動で作られる。Service Type は HTTP（HTTPS ではない。
   TLS は Cloudflare 側で終端し、トンネル内は平文でよい）

5. Access を付ける場合は、アプリが通れる形にする（Bramble アプリは
   Access 認証できない）。自宅の固定 IPv4 と IPv6 プレフィックス
   （例：`xxxx:xxxx:xxxx:xx00::/64`）を Bypass し、Zero Trust の
   特定ユーザーだけを Allow する2ポリシー構成がおすすめ。出先では
   Cloudflare One（WARP）経由のデバイスだけが通る

この時点ではトンネルの状態は Down / Inactive のままで正しい
（コネクタは Step 3 のデプロイで初めて繋がる）。

## Step 2: トークンを用意する

パスワードマネージャで2つ生成する（32文字以上の英数字と `-` `_`）。

- `RELAY_TOKEN`
- `MAILBOX_TOKEN`（relay とは別の値）

## Step 3: Fly.io へデプロイ（Fly ダッシュボードのみ）

fly コマンドも GitHub Actions も使わない。Fly ダッシュボードの
Launch 機能で GitHub リポジトリから直接デプロイする。リポジトリに
`fly.toml` がある場合、Launch はそのまま使う（Fly 公式
Deployments API changelog）。本構成の `fly.toml` には
`[http_service]` / `[[services]]` がないため、fly.dev 直通経路は
作られない。

**リポジトリは SHA-1 形式でなければならない。** SHA-256 形式の
リポジトリでは Fly の取得（`git fetch origin <コミットSHA>`）が
`couldn't find remote ref` で失敗する（2026-12-10 実測）。

### 3-1. Launch する

1. Fly ダッシュボード → Launch an App → From GitHub
2. Fly.io GitHub App の認可を求められたら、`bramble-fly-sync`
   リポジトリへのアクセスを許可する（private リポジトリのため）
3. リポジトリ `<owner>/bramble-fly-sync` を選ぶ
4. フォームを確認する
   - App name: `bataokun-bramble-sync`（`fly.toml` の `app` と一致
     させること）
   - Region: `nrt`（Tokyo）
   - Memory: 256MB
   - Database（Managed Postgres 等）: すべてチェックなし
   - Environment Variables: 空欄（シークレットは 3-2 で入れる）
   - 内部ポート等の項目が出ても、`fly.toml` があるので設定は
     そちらが正になる。公開サービスを追加する選択肢があれば
     選ばない
5. Deploy を押す。イメージのビルドと Machine 起動、Volume
   （`initial_size = '1gb'`）の自動作成まで進む

この時点ではシークレット未設定のため cloudflared は起動せず、
外部からは到達できない（relay がトークンなしで開いていても、
入口自体がない）。

### 3-2. シークレットを設定する

Fly ダッシュボード → アプリ → Secrets で3つ追加する。

| 名前 | 値 |
|---|---|
| `RELAY_TOKEN` | Step 2 の値 |
| `MAILBOX_TOKEN` | Step 2 の値 |
| `TUNNEL_TOKEN` | Step 1 の値 |

保存すると Machine が再起動し、cloudflared がトンネルに接続する。

### 3-3. fly.dev 直通が閉じていることを確認する

1. アプリ → Machines: Machine が1台だけであること
2. アプリ → IPs: 公開 IP が割り当てられていないこと。割り当てが
   あれば Release する（IP がなければ fly.dev は到達不能）
3. 手元のターミナル等で確認する

```sh
curl -m 5 https://bataokun-bramble-sync.fly.dev/
# -> 接続できない（DNS 解決失敗または接続エラー）が正しい
```

### 3-4. ログを確認する

アプリ → Monitoring（Logs）。以下3点を確認する。

- `bramble signaling relay on ws://localhost:7400`
- `mailbox listening on http://localhost:7401`
- cloudflared の `Registered tunnel connection`（複数行）

Cloudflare ダッシュボードのトンネル状態が Healthy になれば接続成功。

**Machineが数分で勝手に止まる場合は、Launchがリポジトリの
fly.toml を生成版に上書きしていないか確認する。** Launchは
実行時に fly.toml を生成してリポジトリへ書き込むことがあり、
生成版には `[http_service]`（`auto_stop_machines = 'stop'`、
`internal_port = 8080`）が入る。通信はTunnel経由でFly Proxyを
通らないため、Proxyからは常時無通信に見えて数分で止められる。
Logsに `excess capacity, autostopping machine` と出たら、
まずリポジトリの fly.toml に有効な `[http_service]` が無いか
見ること。入っていたら意図した版（http_serviceなし）へ戻して
Deploy now する。Deploy now だけでは生成版が再適用されるため
直らない。ダッシュボードにMachine ConfigのJSON表示はないため、
解消の判定は挙動で行う：再デプロイ後10分以上 `started` が
維持されれば解消（autostopの判定は数分周期）。

### 3-5. 自動デプロイを入れる

Fly ダッシュボード → アプリ `bataokun-bramble-sync` →
**Deployments → Settings** を開き、**Auto Deploy**
（表示によっては **Deploy on Push**）を **ON** にする
（2026-12-18 決定の完全自動化。イメージ更新は Dependabot 検知
→自動マージ→自動デプロイまで GitHub＋Fly 内で無人で回る）。
注意：main への push はドキュメントだけの変更でも再デプロイが
走り、短い停止を伴う。

## Step 4: 動作確認

```sh
curl https://bramble-relay.example.com/
# -> bramble signaling relay

curl https://bramble-mailbox.example.com/health
# -> ok

curl -X POST 'https://bramble-relay.example.com/ice-servers?token=（RELAY_TOKEN）'
# -> {"iceServers":[{"urls":["stun:stun.cloudflare.com:3478"]}]}

curl -X POST https://bramble-relay.example.com/ice-servers
# -> 401（トークンなしは弾かれる）
```

/data の中身を確認したい場合は、Fly ダッシュボードの Machine
コンソール（ターミナル）から入る。

## Step 5: Bramble アプリ設定

ペアリングコード生成側デバイス（Settings ＞ Sync ＞ Advanced ＋
mailbox 設定）：

```text
Nostr relay URL        : wss://bramble-relay.example.com/?token=（RELAY_TOKEN）
TURN / ICE servers URL : （空欄にする。初期値の公式 ICE を消すこと）
Mailbox サーバー       : https://bramble-mailbox.example.com
Mailbox トークン       : （MAILBOX_TOKEN）
```

- ICE 欄は空欄必須。初期値が残っていると公式リレーの ICE を見に行く。
  空欄なら `https://bramble-relay.example.com/ice-servers?token=...` が
  自動導出される
- 初回ペアリング（デバイス追加）は同じ LAN で行う。TURN がないため、
  厳しい NAT 越しのペアリングは失敗することがある。ペアリング後の
  同期は mailbox 経由でも成立する
- ペアリングコードには relay トークンが含まれる。扱いは金庫の鍵と同等

## トラブルシューティング

| 症状 | 確認先 |
|---|---|
| トンネルが Healthy にならない | Fly ダッシュボードの Logs で cloudflared のエラー。`TUNNEL_TOKEN` の貼り間違いが最頻 |
| `curl` が 1033 / 530 | トンネル未接続。Machine が起動しているか、`TUNNEL_TOKEN` が正しいか |
| relay は応答するが mailbox が 404 | Public Hostname の URL が `localhost:7401` になっているか |
| ICE が 401 のまま | URL の `?token=` が `RELAY_TOKEN` と一致しているか |
| アプリでペアリング失敗 | 同じ LAN で再試行。relay URL のトークンと ICE 空欄を確認 |
| Machine が2台ある | Fly ダッシュボードの Machines から、Volume が付いていない方を Destroy する |
| Machineが数分で止まる（Logsに `autostopping machine`） | Launchが fly.toml を生成版（http_service入り）に上書きしている。3-4の対処（意図した版へ差し戻して Deploy now）を見る |

## 更新手順（自動）

イメージは全てバージョン＋digest固定（2026-12-13 決定）。
relay／mailbox は GHCR（`ghcr.io/bramble-sh/*`）、cloudflared は
Docker Hub から引く。更新は完全自動（2026-12-18 決定）で
GitHub 内で完結する：Dependabot が毎日レジストリを確認して
新版があれば PR を作り、`dependabot-auto-merge` ワークフローが
即マージ、Fly Auto Deploy がそのままデプロイする。メジャー
跳びも無条件で適用される。デプロイ後の自動確認・通知はない
（壊れた場合は同期停止で気づく）。手動で当てたい場合は pin を
書き換えて push すれば同じ経路でデプロイされる。戻す場合は
pin 更新コミットを revert して push。

- デプロイが失敗した場合、稼働中の旧リリースはそのまま動き
  続ける（Fly のデプロイ失敗は現行 Machine を止めない）
- デプロイ後は Step 4 の curl 確認（バナー、`/health`、ICE）を
  しておくと確実
- 上流の破壊的変更で同期が止まった場合の逃げ道は、アプリの
  relay URL を公式リレーに戻すこと。mailbox は自分のサーバーの
  ままでも、公式ホスト型に戻してもよい
