# cloud/aws/modules/ — app-runtime 用 Terraform モジュール

`../app-runtime/main.tf` から `module "network" { source = "../modules/network" ... }` の形で呼び出します。

- `variables.tf` … 入力変数
- `main.tf` … リソース定義
- `outputs.tf` … 出力値

## network/

| リソース | 内容 |
|---|---|
| VPC | 10.0.0.0/16。DNS ホスト名・DNS 解決を有効化 |
| パブリックサブネット ×2 | 2つの AZ に1つずつ（10.0.0.0/24・10.0.1.0/24） |
| インターネットゲートウェイ | VPC とインターネット間の通信 |
| ルートテーブル | 0.0.0.0/0 をインターネットゲートウェイへルーティング |

> コストを抑えるため、プライベートサブネット＋NAT ゲートウェイ構成は採用していない（NAT は月額数千円）。
> ECS タスクはパブリックサブネットに配置し、セキュリティグループで ALB からの通信のみに制限している。

## alb/

| リソース | 内容 |
|---|---|
| セキュリティグループ | 80（HTTP）・443（HTTPS）をインターネットから許可 |
| ALB | インターネット向け。2つのサブネットに配置 |
| ターゲットグループ | `target_type = "ip"`（Fargate）。15秒間隔で `health_check_path` をヘルスチェック |
| リスナー | 80番：証明書なしならターゲットグループへ転送、ありなら HTTPS へリダイレクト／443番：証明書ありの場合のみ作成 |

`certificate_arn`（ACM 証明書）を指定すると HTTPS が有効になります。

## ecs_service/

| リソース | 内容 |
|---|---|
| ECS クラスター | Container Insights は無効（有料のため） |
| キャパシティプロバイダー | Fargate と Fargate Spot（`use_spot = true` で併用） |
| セキュリティグループ | ALB のセキュリティグループからのコンテナポートへの通信のみ許可 |
| タスク定義 | イメージ・CPU・メモリ・環境変数・ログ出力先 |
| ECS サービス | `desired_count` 個のタスクを維持。デプロイ失敗時は自動ロールバック（deployment circuit breaker） |

CloudWatch Logs のロググループは夜間 destroy で削除されないよう app-base で作成し、本モジュールは名前（`log_group_name`）だけを受け取ります。

## モジュール間の依存

```
network ──(vpc_id, subnet_ids)──▶ alb ──(security_group_id, target_group_arn)──▶ ecs_service
   └────────────────(vpc_id, subnet_ids)────────────────────────────────────────▶ ecs_service
```
