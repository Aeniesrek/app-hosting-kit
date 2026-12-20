# モジュールの入力変数。

variable "name" {
  type = string
}

variable "vpc_id" {
  type = string
}

variable "subnet_ids" {
  description = "ALBを置くサブネット（2AZ以上）"
  type        = list(string)
}

# コンテナが待ち受けている番号（Dockerfile の EXPOSE 8000 と合わせる）。
variable "target_port" {
  type    = number
  default = 8000
}

# ヘルスチェック先のパス（アプリの GET /health）。
variable "health_check_path" {
  type    = string
  default = "/health"
}

variable "certificate_arn" {
  description = "ACM証明書のARN。指定するとHTTPSを有効化"
  type        = string
  default     = null
}
