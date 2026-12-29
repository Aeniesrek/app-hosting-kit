# 約束事 v1（app-hosting-kit とアプリ間の仕様）

> 2026-12-20 確定（構成・命名とも承認済み）。未実装の部分を含む設計仕様。
> 同日、本リポジトリに移設し、実装に合わせて更新（ワークフロー名・検証スクリプト・GitHub Environments の構成・データストアの保存形式）。

用語：**app-hosting-kit**＝本リポジトリ（共通基盤）、**アプリ**＝各アプリケーションのリポジトリ、
**`app.yaml`**＝アプリ設定ファイル、**ストレージアダプター**＝データストアを抽象化する Python ライブラリ。

---

## 0. 決定事項

| # | 決定 | 理由・補足 |
|---|---|---|
| D1 | リポジトリは **3つ**：`app-hosting-kit`／`app-calculator`／`app-breakout` | クラウド接続の定義と新規アプリ用テンプレートは app-hosting-kit にまとめる |
| D2 | **アプリのリポジトリはクラウド別に分けない**（`電卓AWS`・`電卓Azure` のような分割は禁止） | 同じアプリケーションコードの二重管理を防ぐ |
| D3 | **1アプリ＝1クラウド**。`app.yaml` の `cloud:` は **1つだけ** 指定する | 複数クラウドへの同時デプロイは行わない。クラウド間のデータ共有・接続が不要になり構成が単純になる |
| D4 | クラウドの移行（例 AWS→Azure）は **`app.yaml` の `cloud:` の変更だけ** で行えること。データは任意でエクスポート→インポートで移行できる | 目標②（クラウドの置き換え） |
| D5 | **アプリが `app.yaml` で要件を宣言し、app-hosting-kit はそれに従ってリソースを構成する** | app-hosting-kit はアプリ固有の事情を推測しない |
| D6 | 名前にクラウド名を含めない（`app-breakout` であって `aws-app-breakout` ではない） | クラウドを移行しても名前が実態と食い違わない |
| D7 | 新規アプリは GitHub の「Use this template」を使わず、`scripts/new-app.sh <name>` で `template/` だけをコピーして作成する | 「Use this template」はリポジトリ全体をコピーしてしまう |

---

## 1. app-hosting-kit の構成

```
app-hosting-kit/
├─ docs/contract.md            … 本仕様（バージョンごとに更新）
├─ cloud/
│   ├─ aws/
│   │   ├─ account/            … アカウント共通リソース（アカウントに1回）：GitHub OIDC プロバイダー・予算アラート
│   │   ├─ app-base/           … アプリ別の永続リソース（destroy しない）：DynamoDB・ECR・tfstate・CloudWatch Logs・IAM ロール
│   │   ├─ app-runtime/        … アプリ別の実行環境（夜間 destroy）：VPC・ALB・ECS
│   │   └─ app-static/         … 静的アプリ用の永続リソース（12章。app-base・app-runtime の代わり）：S3・CloudFront
│   ├─ azure/                  … 同じ3層（手順5で追加）
│   └─ gcp/                    … 同じ3層（手順6で追加）
├─ adapters/python/            … ストレージアダプター（pip でインストール。クラウドごとの実装を含む）
├─ .github/workflows/
│   ├─ app-ci.yml / app-deploy.yml / app-destroy.yml / app-plan.yml
│   │                          … 再利用ワークフロー（アプリがバージョンを指定して呼ぶ。内部で app.yaml の cloud: を参照）
│   └─ kit-ci.yml              … 本リポジトリ自身の CI
├─ .github/actions/prepare/    … 再利用ワークフローの共通前処理（app.yaml の検証・安全チェック）
├─ scripts/
│   ├─ new-app.sh              … 新規アプリの生成（template/ をコピーして app-<name> を作成）
│   └─ app_config.py           … app.yaml の検証・変換・安全チェック
├─ reserved-names.txt          … 使用済みアプリ名の一覧（本ファイルのみで管理。各アプリにコピーしない）
└─ template/                   … 新規アプリのテンプレート（生成後は app-hosting-kit と独立）
```

- app-hosting-kit は **バージョンタグ** を発行する：`v1`, `v1.1`, `v2` …。後方互換を壊す変更はメジャーバージョン（`v2`）を上げる。
- 各アプリは **バージョンを指定して** app-hosting-kit を参照する（自動で最新にはならない）。

## 2. アプリのリポジトリ（app-<name>）の構成

```
app-breakout/
├─ app.yaml                    … アプリ設定（1ファイル）
├─ app/                        … アプリケーションコード（画面・API）
├─ tests/unit/  tests/e2e/     … ユニットテスト・E2E テスト
├─ Dockerfile
├─ requirements.txt            … 依存パッケージ（ストレージアダプターは app-hosting-kit のバージョンを指定）
├─ .dockerignore               … `.kit`（ワークフローが app-hosting-kit を checkout するパス）を必ず含める
└─ .github/workflows/          … ci / deploy / destroy / plan。いずれも app-hosting-kit の app-*.yml を呼び出すだけ
```

- バージョン指定は **3か所で揃える**：`app.yaml` の `kit_version`、`.github/workflows/*.yml` の `@v1`、`requirements.txt` の `v1.zip`。
  前2つが一致しない場合、安全チェックでエラーになる。
- ストレージアダプターのインストール指定（`requirements.txt`）：
  `hosting-kit-storage @ https://github.com/Aeniesrek/app-hosting-kit/archive/refs/tags/v1.zip#subdirectory=adapters/python`
  （コンテナに git を必要としない形式）

アプリのリポジトリには **インフラ定義（Terraform）を置かない**。

---

## 3. `app.yaml`（v1 のスキーマ）

```yaml
# アプリ設定（約束事 v1）
kit_version: v1          # 参照する app-hosting-kit のバージョン

name: breakout           # アプリ名。英小文字・数字・ハイフン、2〜20文字。全アプリで一意
cloud: aws               # デプロイ先クラウド。aws / azure / gcp のいずれか1つ（D3）

size:                    # コンピュートリソース
  cpu: 256               # 0.25 vCPU（各クラウドの近い値に変換する）
  memory: 512            # MB
  count: 1               # タスク（インスタンス）数

storage:                 # データストア
  enabled: true          # 使用しない場合は false（テーブルを作成しない）
  ttl_days: 30           # データの保持日数（0＝無期限）

schedule:
  nightly_stop: auto     # auto＝クラウドごとの既定（AWS は毎晩 0:00 JST に destroy／Azure・GCP はゼロスケールのため不要）
                         # off＝夜間 destroy しない（課金が継続する）／on＝auto と同じ（静的アプリでは意味が異なる。12章）

env:                     # アプリへ渡す追加の環境変数（秘密情報は書かない）
  LOG_LEVEL: INFO
```

- サーバーを持たないアプリは `runtime: static` を指定する（v1.1 で追加。12章）。省略時は `container`（上記の構成）。
- 記述するのは **アプリ側の要件のみ**。IAM ロールの ARN や tfstate バケット名などのクラウド固有の値は書かない（→ 4章）。
- 項目を追加する場合は app-hosting-kit のバージョンを上げる。未定義の項目は `app_config.py` がエラーにする（記述ミスの検出）。

## 4. クラウド固有の値の管理：GitHub Environments

アプリのリポジトリの Settings → Environments に、クラウドごとの Environment を作成する。

| Environment | Secrets（例。v1.1 までは Variables） |
|---|---|
| `aws-prod` | `AWS_ROLE_ARN`（デプロイ用 IAM ロール）・`TF_STATE_BUCKET`（tfstate バケット）。**デプロイブランチを main に限定** する |
| `aws-plan` | `AWS_PLAN_ROLE_ARN`（読み取り専用 IAM ロール）・`TF_STATE_BUCKET`。PR の plan 用のためブランチは限定しない |
| `azure-prod` | `AZURE_CLIENT_ID`・`AZURE_TENANT_ID`・`AZURE_SUBSCRIPTION_ID`・tfstate の保存先（手順5で確定） |

- ワークフローは `app.yaml` の `cloud:` に応じて `<cloud>-prod`（PR の plan は `<cloud>-plan`）の Environment を使用する。
- Environment を指定したジョブの OIDC トークンは、sub クレームが `repo:<owner>/<repo>:environment:aws-prod` になる。
  クラウド側（app-base の IAM ロール）は **この Environment からのトークンのみ** を信頼する。ブランチの制限は Environment のデプロイブランチ設定で行う（手順は `docs/setup-aws.md`）。
- 移行元クラウドの Environment（例 `aws-prod`）は、移行元のリソースを削除するまで残す。
- アカウント ID を含む値は Secrets に登録し、呼び出し側のワークフローに `secrets: inherit` を指定する。Variables に登録すると、公開リポジトリの Actions のログに値がそのまま出る。
- 長期のアクセスキーは使用しない。いずれのクラウドも GitHub の OIDC トークンによるフェデレーション認証とする。

---

## 5. アプリケーションの要件

| # | 要件 | 旧仕様（how-to-swap-app.md の5項目）からの変更 |
|---|---|---|
| A1 | 待ち受けポートは環境変数 **`PORT`** で受け取る（未設定時は 8000） | 8000 固定 → `PORT`（Cloud Run はポートをプラットフォーム側が指定するため） |
| A2 | **`GET /health` が 200** を返す。データストアに依存させない | 変更なし |
| A3 | データストアは **ストレージアダプター経由でのみ** 使用する。アプリケーションコードからクラウド SDK（boto3 等）を呼ばない | DynamoDB を直接使用 → アダプター経由 |
| A4 | ローカル・テストではデータストアなしで動作する（アダプターのインメモリ実装を使用） | `APP_STORAGE=memory` と同等 |
| A5 | テストは `tests/unit`（クラウド不要）と `tests/e2e`（`BASE_URL` を受け取る）に置く | 変更なし |
| A6 | ログは標準出力に出力する。ファイルに書かない | 明文化 |
| A7 | 実行環境が毎晩削除されても問題ない設計にする（永続化が必要なデータはデータストアに置き、コンテナのディスクに残さない） | 明文化 |

app-hosting-kit がアプリに設定する環境変数：

| 変数 | 値 |
|---|---|
| `PORT` | 待ち受けポート |
| `APP_NAME` | `app.yaml` の `name` |
| `APP_CLOUD` | `app.yaml` の `cloud`（`aws` 等）。アダプターが実装の選択に使う |
| `APP_VERSION` | デプロイしたコミット SHA |
| `APP_TTL_DAYS` | `app.yaml` の `storage.ttl_days` |
| （クラウド別） | アダプター用の接続情報（AWS では `APP_TABLE_NAME`・`AWS_REGION`）。**アプリケーションコードからは直接参照しない** |
| `env:` の内容 | `app.yaml` に記述した値 |

---

## 6. ストレージアダプター（Python）

アプリが使える操作は **3つ**（＋接続確認）。

```python
from hosting_kit.storage import get_store

store = get_store()                          # APP_CLOUD に応じて DynamoDB / インメモリ等の実装を返す

store.put(pk="SCORE", sk="0001200#2026-12-20T10:00:00Z#ab12", data={"name": "hiro", "score": 1200})
                                             # ① 書き込み（ttl_days は app.yaml の値。引数 ttl_days= で個別に指定可）
store.query(pk="SCORE", descending=True, limit=10)
                                             # ② パーティション内を sk の文字列順で取得（descending=True で降順）
store.get(pk="SCORE", sk="...")              # ③ 1件取得
store.ping()                                 # 接続確認（/health では使わない。/ready 等で使う）
```

- 並び順は **sk の文字列順**（数値は0埋めして文字列化する）。全クラウドで同じ順序になることをアダプターが保証する。
- 保持期限は書き込み時に `expires_at` を付与し、クラウド側の TTL 機能で削除する。TTL 削除は数時間〜数日遅れることがあるため、**アダプターは読み出し時に期限切れを除外する**。
- アプリのタスクロールに許可する操作は書き込み・読み取り・テーブル情報の参照のみ。**削除・全件スキャンは許可しない**（誤操作・侵害時の影響を限定する）。
- データストア上では、`data` の内容を pk・sk と **同じ階層にフラットに** 保存する（`pk`・`sk`・`expires_at` は data のキーに使用不可）。
  `expires_at` は UNIX 時刻（秒）。アダプター導入前の breakout が書き込んだスコアも同じ形式のため、そのまま読める。
- `APP_CLOUD` が未設定の場合はインメモリ実装を返す。`storage.enabled: false` のアプリで `get_store()` を呼ぶとエラーになる。

### 移行用の共通フォーマット（任意機能・D4。v1.0 では未実装 → v1.x で追加予定）

```jsonl
{"pk": "SCORE", "sk": "0001200#2026-12-20T10:00:00Z#ab12", "data": {"name": "hiro", "score": 1200}, "expires_at": "2027-01-19T10:00:00Z"}
```

- 1行1件の JSON Lines。どのクラウドのデータストアからも同じ形式でエクスポート・インポートできる。
- エクスポート・インポートは **管理者権限で** app-hosting-kit のスクリプトから実行する（アプリのタスクロールには全件読み取りを許可しない）。
- 移行中の数分間は書き込みを停止する。夜間のエクスポートをバックアップとして使ってもよい。

---

## 7. 命名規則

| 対象 | 形式 | 例 |
|---|---|---|
| アプリ名（`name`） | 英小文字・数字・ハイフン、2〜20文字 | `breakout` |
| アプリのリポジトリ | `app-<name>` | `app-breakout` |
| クラウドのリソース | `<name>-<役割>` | `breakout-prod`（ALB）・`breakout-nightly-destroy` |
| 共通基盤 | `app-hosting-kit` | — |

- 使用済みのアプリ名は `reserved-names.txt` のみで管理する（各アプリにコピーしない）。`new-app.sh` と `app_config.py` がこれを参照して重複を検出する。形式は「`<name> <owner/repo>`」の1行1アプリで、**登録されたリポジトリ以外** がその名前を使うとエラーになる。
- 名前は用途が分かるものにする（例 AWS CLI のプロファイル `dev-admin`）。

## 8. コスト方針

- 全クラウド共通の方針：**未使用時に課金されない構成にする**。
- 実現方法はクラウドごとに異なる：AWS＝app-runtime（ALB・Fargate）を毎晩 0:00 JST に destroy／Azure・GCP＝ゼロスケール可能なサービス（Container Apps・Cloud Run）を使い、destroy しない。
- 予算アラートは account 層（`cloud/<cloud>/account/`）に1つだけ置く。
- Azure・GCP の料金・仕様は、手順5・6の着手前に最新情報で確認する（本文書の記述は概算・未検証）。

## 9. デプロイワークフロー（app-deploy.yml）

1. ユニットテスト：`pytest`・`ruff`
2. 安全チェック：`app_config.py`（スキーマ・アプリ名の重複・tfstate バケット名が `<name>-tfstate-` で始まるか・kit バージョンの一致）
3. デプロイ：イメージをビルドして ECR へ push し、`cloud/<cloud>/app-runtime` を `app.yaml` の値で apply
4. E2E テスト：`BASE_URL` に対して `tests/e2e`
5. 失敗時は直前のイメージタグへロールバック

- `main` への push＝本番デプロイ（課金発生）。通常の作業は `feature/**` → `develop`。
- `app-base` と `account` は **管理者が手元で apply** する（IAM ロール作成など強い権限が必要なため）。

---

## 10. v1 の対象外

1. 複数クラウドへの同時デプロイ（D3）
2. データストアの複雑なクエリ（全文検索・複数条件での絞り込みなど）。必要なアプリは対象外
3. Python 以外のストレージアダプター（A1〜A7 を満たせば他言語のアプリも動作するが、データストアへの接続は各自で実装する）
4. 開発・検証環境（現在は `prod` のみ。必要になったら `<cloud>-dev` の Environment を追加する）

## 11. 現行構成からの移行手順

| 順 | 作業 | 備考 |
|---|---|---|
| 1 | 約束事 v1 を確定する | ✅ 2026-12-20 承認 |
| 2 | `app-hosting-kit` を作成し、共通部分（Terraform・ワークフロー・検証）を移す。`account` 層を作成し、**OIDC プロバイダーの管理を電卓の bootstrap から移管する**。`v1` タグを付ける | 🔨 リポジトリは作成済み（AWS 未変更）。OIDC プロバイダーの移管は import ＋電卓 tfstate からの `state rm` で行い、再作成しない（`cloud/aws/account/README.md`）。`v1` タグは手順3でブロック崩しが app-hosting-kit 経由でデプロイできてから付ける |
| 3 | `aws-app-template` を **`app-breakout` に改名** し、app-hosting-kit `v1` を参照する構成にする | 改名に合わせて IAM ロールの信頼ポリシー（リポジトリ名）を更新する apply が必要。旧 URL は GitHub がリダイレクトする |
| 4 | 電卓を `app-calculator` として作り直す（`app.yaml`＋アプリケーションコードのみ）。旧 `aws-calculator` は移行完了後に GitHub でアーカイブする | 電卓の夜間 destroy（`aws-calc-nightly-destroy`）も新構成に置き換える |
| 5 | Azure 用の3層とアダプター実装を追加し、ブロック崩しの `cloud:` を `azure` に変更して移行する | 目標②。事前に料金を確認する |
| 6 | GCP 用も同様に追加する | 後日 |

## 12. 静的アプリ（`runtime: static`。v1.1 で追加）

HTML / CSS / JavaScript だけで動き、サーバーもデータストアも使わないアプリ用の構成。S3（非公開）+ CloudFront で配信する。

```yaml
kit_version: v1.1
name: shogi
cloud: aws
runtime: static

static:
  dir: app/static        # 配信するフォルダー（リポジトリ内のサブフォルダー。直下に index.html が必要）
  headers:               # 全ファイルに付けるレスポンスヘッダー（任意）
    X-Robots-Tag: noindex

schedule:
  nightly_stop: auto     # auto・off＝停止しない／on＝毎晩 0:00 JST に公開を停止する
```

| 項目 | container（既定） | static |
|---|---|---|
| 配信 | ALB + ECS Fargate | S3 + CloudFront |
| URL | `http://…elb.amazonaws.com`。destroy のたびに変わる | `https://….cloudfront.net`。変わらない |
| 課金 | 時間課金（稼働中は常に発生） | 配信量・リクエスト数・保存量のみ。使われなければほぼ発生しない |
| 夜間停止 | 既定で destroy する | 既定で停止しない |
| Terraform | `app-base`（手元）+ `app-runtime`（GitHub Actions） | `app-static`（手元）のみ |
| GitHub Actions の権限 | VPC・ALB・ECS の作成・削除など | ファイルの配置・削除とキャッシュの無効化のみ |

- `size`・`storage`・`env` は指定できない（エラーになる）。
- 5章の要件のうち適用されるのは A2 と A5 のみ。`/health` は、デプロイ時に kit がバージョン入りのファイルとして配置する。
- `static.headers` は CloudFront の設定のため、変更したら `app-static` を apply し直す。apply 漏れはデプロイ時の検証でエラーになる。
- すべてのファイルを `Cache-Control: no-cache` で配信する（ブラウザは毎回更新の有無を確認する）。
- `nightly_stop: on` は、入口の `index.html` と `health` を削除して URL を開けなくする。再開は Deploy (prod)。他のファイルは残る。
- 公開をすぐに止めるときは Destroy (prod)。S3 の全ファイルを削除する。URL は変わらない。
- 配信量には上限がない。想定外のアクセスが続いた場合は課金が増えるため、予算アラート（account 層）で検知する。
- アカウント ID を含む値（IAM ロールの ARN・バケット名）は、公開リポジトリのログに出ないよう Environment の **Secrets** に登録する。
