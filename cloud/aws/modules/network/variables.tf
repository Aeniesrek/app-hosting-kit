# モジュールの入力変数。

# 作るものに付ける名前の先頭部分。
variable "name" {
  type = string
}

# VPC の CIDR。/16 ＝ 約65,000アドレス。
variable "cidr_block" {
  type    = string
  default = "10.0.0.0/16"
}

variable "az_count" {
  description = "使うAZの数（マルチAZにするため2以上）"
  type        = number
  default     = 2
  # validation ＝ 入力チェック。条件を満たさなければ、plan の時点でエラーにする。
  validation {
    condition     = var.az_count >= 2
    error_message = "マルチAZ構成のため az_count は2以上にしてください。"
  }
}
