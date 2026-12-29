# 入力変数。値は app_config.py base-tfvars が app.yaml から生成する。

variable "project" {
  description = "リソース名の接頭辞（app.yaml の name。アプリごとに一意）"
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

variable "reserved_projects" {
  description = "他のアプリが使っている project 名（app_config.py が reserved-names.txt から自分以外を入れる）"
  type        = list(string)
  default     = []
}

variable "region" {
  type    = string
  default = "ap-northeast-1"
}

variable "github_repo" {
  description = "GitHub リポジトリ（例: yourname/app-hello）"
  type        = string
}

variable "github_repo_immutable" {
  description = "immutable subject 形式のリポジトリ識別子（例: yourname@123/app-hello@456。app-base の同名の変数を参照）"
  type        = string
  default     = ""
}

variable "deploy_environment" {
  description = "デプロイ用ロールの引き受けを許可する GitHub Environment（main ブランチに限定して運用する）"
  type        = string
  default     = "aws-prod"
}

variable "response_headers" {
  description = "全ファイルに付けるレスポンスヘッダー（app.yaml の static.headers）"
  type        = map(string)
  default     = {}
}

variable "nightly_stop_enabled" {
  description = "毎晩公開を停止するか（app.yaml の schedule.nightly_stop: on）"
  type        = bool
  default     = false
}

variable "nightly_stop_schedule" {
  description = "公開を停止する時刻（日本時間）。cron(分 時 日 月 曜日 年)"
  type        = string
  default     = "cron(0 0 * * ? *)"
}
