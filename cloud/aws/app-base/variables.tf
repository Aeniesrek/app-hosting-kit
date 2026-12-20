# 入力（変数）の定義。値は terraform.tfvars に書く。書かなければ default（初期値）が使われる。
# default がないもの（project, github_repo, alert_email）は、必ず指定が必要。

# 【安全装置】プロジェクト名はアプリごとに必ず変える。既定値をあえて置かない。
#   同じ名前を使うと、別のアプリの tfstate・ECR・IAM ロールを上書きしてしまうため。
#   既に使っている名前（電卓の aws-calc）は、指定するとエラーで止まる。
variable "project" {
  description = "リソース名の接頭辞（アプリごとに一意。英小文字・数字・ハイフン、2〜20文字）"
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,19}$", var.project))
    error_message = "project は英小文字で始まる2〜20文字（英小文字・数字・ハイフン）にしてください。"
  }
  validation {
    condition     = !contains(var.reserved_projects, var.project)
    error_message = "その project 名は既存のアプリが使っています（reserved_projects 参照）。別の名前にしてください。"
  }
}

# 同じ AWS アカウントで既に使っている project 名。ここに載っている名前は使えない（上書き事故の防止）。
variable "reserved_projects" {
  description = "他のアプリが使っている project 名（app_config.py が reserved-names.txt から自分以外を入れる）"
  type        = list(string)
  default     = []
}

# AWS のリージョン。ap-northeast-1 ＝ 東京。
variable "region" {
  type    = string
  default = "ap-northeast-1"
}

variable "github_repo" {
  description = "GitHubリポジトリ（例: yourname/app-breakout）"
  type        = string
}

variable "github_repo_immutable" {
  description = <<-EOT
    GitHubのimmutable subject形式のリポジトリ識別子（例: yourname@12345678/app-breakout@987654321）。
    確認: gh api repos/OWNER/REPO/actions/oidc/customization/sub の sub_claim_prefix から "repo:" を除いた値。
    空なら旧形式のみ許可。
  EOT
  type        = string
  default     = ""
}

variable "environments" {
  description = "環境名の一覧。dev/staging を足すとテーブルも増える"
  type        = list(string)
  default     = ["prod"]
}

# アプリに許可する DynamoDB の操作。最小権限が基本。アプリが必要とする操作だけ足す。
#   DeleteItem / Scan は既定では許可しない（誤操作・全件読み出しの防止）。
variable "app_table_actions" {
  description = "アプリ（ECS タスク）に許可する DynamoDB 操作"
  type        = list(string)
  default     = ["dynamodb:PutItem", "dynamodb:GetItem", "dynamodb:Query", "dynamodb:DescribeTable"]
}

variable "alert_email" {
  description = "夜間 destroy 失敗の通知先メールアドレス（最初に購読確認メールが届く）"
  type        = string
}

variable "log_retention_days" {
  description = "CloudWatch Logs の保持日数"
  type        = number
  default     = 14
}

variable "terraform_version" {
  description = "夜間 destroy で使う Terraform のバージョン（GitHub Actions と合わせる）"
  type        = string
  default     = "1.17.3"
}

variable "nightly_destroy_schedule" {
  description = "夜間 destroy の時刻（日本時間）。cron(分 時 日 月 曜日 年)"
  type        = string
  default     = "cron(0 0 * * ? *)" # 毎日 0:00
}

variable "nightly_destroy_enabled" {
  description = "夜間 destroy を動かすか（一時的に止めたいときは false）"
  type        = bool
  default     = true
}

# --- app-hosting-kit（約束事 v1）で追加した変数 ---------------------------------

variable "storage_enabled" {
  description = "DynamoDB テーブルを作成するか（app.yaml の storage.enabled）"
  type        = bool
  default     = true
}

variable "kit_repo" {
  description = "app-hosting-kit のリポジトリ。夜間 destroy はここから app.yaml の kit_version のバージョンを取得する"
  type        = string
  default     = "Aeniesrek/app-hosting-kit"
}

variable "deploy_environment" {
  description = "デプロイ用ロールの引き受けを許可する GitHub Environment（main ブランチに限定して運用する）"
  type        = string
  default     = "aws-prod"
}

variable "plan_environment" {
  description = "読み取り専用ロール（PR の plan）の引き受けを許可する GitHub Environment"
  type        = string
  default     = "aws-plan"
}
