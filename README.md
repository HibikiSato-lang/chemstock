# ChemStock

大学の研究室・溶媒庫向け溶媒在庫管理アプリ。画面設計は [UI案](docs/UI案.md)、画面遷移は [画面遷移図](docs/画面遷移図.md) に記載しています。

## 画面を確認する

```bash
npm ci
npm run dev
```

ブラウザーで `http://localhost:3000/preview` を開くと、画面確認用データでログイン後の全画面を操作できます。上部の権限切替で研究室・溶媒庫管理・全体管理者の表示を確認できます。操作内容はそのブラウザーの `localStorage` にだけ保存され、実際の在庫やDBには反映されません。ログイン画面は `http://localhost:3000/` です。

チーム向けには、主要操作を順番にたどれる [追加機能の操作フロー](docs/チーム共有_実装機能ガイド.html) と [画面遷移マップ](docs/ui-mockup/画面遷移マップ.html) を用意しています。HTMLは単体でも閲覧できます。操作を試す場合は上の手順でプレビューを起動してください。

## 実データを表示する

`.env.local` に `NEXT_PUBLIC_SUPABASE_URL`、`NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY` と、サーバー専用の `SUPABASE_SERVICE_ROLE_KEY` を設定します。管理用キーに `NEXT_PUBLIC_` を付けたり、ブラウザーへ渡したりしないでください。対応する Supabase Auth ユーザー、`accounts` 行、[DBマイグレーション](supabase/README.md) が必要です。ログイン後、所属研究室の在庫・履歴を読み込みます。全体管理者は研究室を選択できます。

ログインには管理者が事前発行したアカウントID（`accounts.login_id`、例 `yamada_lab`）とパスワードを使います。IDの前後の空白は除き、大小文字は区別します。サーバー内で `accounts.id` と同じUUIDのAuthユーザーを照合し、現在のAuthメールを認証に使います。任意の連絡先である `accounts.email` は認証には使いません。アカウントの作成・回復は管理者が行い、自己登録・メール回復の旧画面はログイン画面へ戻ります。アプリ側の画面変更だけでは、Supabase側のサインアップ設定は変わりません。

### 開発用テストアカウント

新スキーマを適用した開発用 Supabase に対し、`CHEMSTOCK_TEST_SUPABASE_URL` と `SUPABASE_SERVICE_ROLE_KEY` を環境変数で設定して `npm run test-accounts:create` を実行します。管理用キーはサーバー内だけで使い、`NEXT_PUBLIC_` 付きの変数には入れません。スクリプトは `テスト研究室` を作成または再利用し、次の3アカウントを作成します。

| 種類 | アカウントID | DBロール | 所属 |
|---|---|---|---|
| 一般ユーザー | `test-lab` | `lab` | テスト研究室 |
| admin | `test-admin` | `global_admin` | なし |
| 管理者（溶媒） | `test-solvent-admin` | `solvent_room_admin` | テスト研究室 |

生成されたパスワードは Git 管理外の `test-accounts.credentials.json` に保存されます。再実行時は既存アカウントの権限を照合し、不一致があれば停止します。ファイルを失った場合はスクリプト管理下のテストユーザーのパスワードを再発行します。メール確認は作成時に済ませるため、テストドメインへのメール配信は不要です。

8つの[DBマイグレーション](supabase/README.md)を順に適用すると、入出庫・履歴の訂正と取消・在庫下限値の変更・利用停止、管理対象の追加・再開をCommand RPCで保存できます。管理者は指定数量の合算倍率・通知、欠品予測、溶媒マスタ・設定を画面で確認でき、全体管理者は法令値と限定設定を監査付きで変更できます。[共有アドレス向けメール通知](docs/指定数量メール通知設計案.md)の送信機能は初期状態で無効です。実Supabase環境へのマイグレーション適用とAuth・Data APIでの通し確認は未実施です。画面確認用データによる予測は実データの計算結果ではありません。残りの工程は [実装タスク一覧](docs/実装タスク一覧.html) を参照してください。

`supabase/setup.sql` は旧デモ向けであり、上記の基礎マイグレーションを適用するDBへ投入しません。詳細は [supabase/README.md](supabase/README.md) を参照してください。

## ローカル検証

変更した機能に合わせて、既存の検証スクリプトをまとめて実行できます。

```bash
python3 scripts/verify.py auth
python3 scripts/verify.py inventory
python3 scripts/verify.py mail
```

| 対象 | 検証内容 |
| --- | --- |
| `auth` | 共有アカウントIDでのログイン、Supabase SDKとの接続処理、ログインアクションを合成データで確認 |
| `inventory` | 一時PostgreSQLでスキーマ、在庫操作のRPC、認可、監査を確認 |
| `mail` | メールworkerとGoogle Apps Scriptの模擬送信を確認 |

`auth` はNode.jsと `npm ci` で入る依存パッケージが必要です。`mail` にはNode.jsが必要です。
`inventory` には `initdb`、`pg_ctl`、`psql` が必要です。必要に応じて `PG_BIN_DIR` で場所を指定できます。
各コマンドの結果を表示します。失敗や依存コマンドの不足で未実行になった検証がある場合、終了コードは非ゼロになります。

出庫データ収集の検証スクリプトが揃っているブランチでは、
`python3 scripts/verify.py usage` でTypeScript側とDB側を検証できます。TypeScriptを直接読み込む検証（`usage` や認証のリダイレクト・セッションなど）には Node.js 22.18 以降が必要です。

`python3 scripts/verify.py auth --dry-run` で実行予定のコマンドを表示できます。
`python3 scripts/verify.py --changed --dry-run` は、ステージ済み・未ステージの差分と未追跡ファイルから候補を表示します。
「要確認」が出た場合は、変更内容から実行する検証を判断してください。
