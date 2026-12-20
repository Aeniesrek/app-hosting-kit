# account 層の入力変数。default のない budget_email は指定必須。

variable "region" {
  type    = string
  default = "ap-northeast-1"
}

variable "budget_enabled" {
  description = "予算アラートを作るか"
  type        = bool
  default     = true
}

variable "budget_name" {
  description = "予算アラートの名前（既存の予算を引き取るときは、その名前に合わせる）"
  type        = string
  default     = "account-monthly"
}

variable "budget_limit_usd" {
  description = "月の予算上限（USD）。80%超過・100%超過見込みでメール通知"
  type        = number
  default     = 10
}

variable "budget_email" {
  description = "予算アラートの通知先メールアドレス"
  type        = string
}
