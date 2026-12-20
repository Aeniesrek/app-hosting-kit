# モジュールの入力変数。default があるものは省略時にその値を使う。

variable "region" {
  description = "ログ出力先のリージョン"
  type        = string
}

variable "name" {
  type = string
}

variable "vpc_id" {
  type = string
}

variable "subnet_ids" {
  type = list(string)
}

variable "alb_security_group_id" {
  type = string
}

variable "target_group_arn" {
  type = string
}

variable "image" {
  description = "コンテナイメージ（例: <account>.dkr.ecr.ap-northeast-1.amazonaws.com/<project>:<sha>）"
  type        = string
}

variable "container_port" {
  type    = number
  default = 8000
}

variable "environment" {
  description = "コンテナに渡す環境変数"
  type        = map(string)
  default     = {}
}

variable "cpu" {
  type    = number
  default = 256 # 0.25 vCPU
}

variable "memory" {
  type    = number
  default = 512 # 0.5 GB
}

variable "cpu_architecture" {
  type    = string
  default = "X86_64"
}

variable "desired_count" {
  description = "タスク数。マルチAZにするため2以上"
  type        = number
  default     = 2
}

variable "use_spot" {
  description = "Fargate Spot を使うか"
  type        = bool
  default     = true
}

variable "on_demand_base_count" {
  description = "Spotでなく通常Fargateで必ず動かす台数（Spot中断への保険）"
  type        = number
  default     = 1
}

variable "execution_role_arn" {
  type = string
}

variable "task_role_arn" {
  type = string
}

variable "log_group_name" {
  description = "ログの送り先（bootstrap で作った CloudWatch Logs のロググループ名）"
  type        = string
}
