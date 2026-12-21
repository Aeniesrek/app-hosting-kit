# prod 環境への入力。GitHub Actions は project と image_tag を -var で渡し、残りは default を使う。

# 【安全装置】既定値をあえて置かない（app-base と同じ理由）。
#   GitHub の Repository variable PROJECT から渡される。未設定ならここで止まる。
variable "project" {
  description = "リソース名の接頭辞（app-base の project と同じ値）"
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

# 同じ AWS アカウントで他のアプリが使っている project 名。
variable "reserved_projects" {
  description = "他のアプリが使用中の名前（デプロイワークフローが reserved-names.txt から自分以外を渡す）"
  type        = list(string)
  default     = []
}

variable "region" {
  type    = string
  default = "ap-northeast-1"
}

variable "image_tag" {
  description = "デプロイするイメージのタグ（GitHub Actions がコミットSHAを渡す）"
  type        = string
}

# --- アプリとの約束（差し込み口）。docs/how-to-swap-app.md 参照 ------------------
# コンテナが待ち受けるポート（Dockerfile の EXPOSE / uvicorn --port と合わせる）。
variable "container_port" {
  type    = number
  default = 8000
}

# ALB のヘルスチェック先のパス。アプリは 200 を返すこと（約束事 A2）。
variable "health_check_path" {
  type    = string
  default = "/health"
}

# コンテナ1台あたりの CPU / メモリ（256 = 0.25 vCPU、512 = 0.5GB）。重いアプリなら増やす。
variable "cpu" {
  type    = number
  default = 256
}

variable "memory" {
  type    = number
  default = 512
}

# アプリに渡す追加の環境変数（APP_TABLE_NAME など基本の値は自動で渡す）。
#   例: { APP_TTL_DAYS = "90" }
variable "app_environment" {
  type    = map(string)
  default = {}
}
# ------------------------------------------------------------------------------

# 常に動かしておくコンテナの台数。
variable "desired_count" {
  type    = number
  default = 2
}

# Fargate Spot（AWS の空き容量を割引価格で使う。中断されることがある）を使うか。true なら1台は通常の Fargate、残りは Spot。
variable "use_spot" {
  type    = bool
  default = true
}

# null ＝「値なし」。証明書を指定しなければ HTTP のみで動く。
variable "certificate_arn" {
  description = "独自ドメインでHTTPSにする場合のACM証明書ARN"
  type        = string
  default     = null
}

# --- app.yaml から設定される値 --------------------------------------------------
# デプロイワークフロー（app-deploy.yml）が scripts/app_config.py で app.yaml を読み、TF_VAR_* として渡す。

variable "storage_enabled" {
  description = "DynamoDB テーブルを使用するか（app.yaml の storage.enabled）"
  type        = bool
  default     = true
}

variable "ttl_days" {
  description = "データの保持日数（app.yaml の storage.ttl_days。0＝無期限）"
  type        = number
  default     = 30
}
