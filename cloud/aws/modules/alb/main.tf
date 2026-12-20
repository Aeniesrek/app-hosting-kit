# インターネット向け ALB。certificate_arn を渡すと HTTPS(443) を有効にし、
# HTTP(80) は HTTPS へリダイレクトする。未指定なら HTTP のみ。

# 証明書が渡されたかどうか（null ＝ 渡されていない）。以降、これを見て HTTPS 用の物を作るか決める。
locals {
  https_enabled = var.certificate_arn != null
}

# ALB 用のセキュリティグループ。ルールは下の ingress / egress で定義する。
resource "aws_security_group" "alb" {
  name        = "${var.name}-alb"
  description = "ALB: allow HTTP/HTTPS from internet"
  vpc_id      = var.vpc_id
}

# 入ってくる通信（ingress）：0.0.0.0/0（＝ 世界中）から、80番（HTTP）は通す。
resource "aws_vpc_security_group_ingress_rule" "http" {
  security_group_id = aws_security_group.alb.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
}

# 443番（HTTPS）は、証明書があるときだけ通す。
# count = 0 なら作成しない、1 なら1つ作成する（条件付き作成の一般的な書き方）。
resource "aws_vpc_security_group_ingress_rule" "https" {
  count             = local.https_enabled ? 1 : 0
  security_group_id = aws_security_group.alb.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

# 出ていく通信（egress）：すべて許可（コンテナへ転送するため）。ip_protocol = "-1" ＝ 全種類。
resource "aws_vpc_security_group_egress_rule" "all" {
  security_group_id = aws_security_group.alb.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

# ALB 本体。internal = false ＝ インターネット向け。2つのサブネットに配置する。
resource "aws_lb" "this" {
  name               = var.name
  load_balancer_type = "application"
  internal           = false
  security_groups    = [aws_security_group.alb.id]
  subnets            = var.subnet_ids
}

# ターゲットグループ。ECS がタスクを起動するたびに自動で登録する。
#   target_type = "ip"     ＝ ターゲットを IP アドレスで登録する（Fargate はこの方式）
#   deregistration_delay  ＝ 登録解除時、処理中のリクエストの完了を最大30秒待つ
resource "aws_lb_target_group" "app" {
  name                 = "${var.name}-app"
  port                 = var.target_port
  protocol             = "HTTP"
  target_type          = "ip" # Fargate は ip ターゲット
  vpc_id               = var.vpc_id
  deregistration_delay = 30

  # 15秒間隔で /health にヘルスチェック。2回連続 200 で正常、3回連続失敗で異常と判定する。
  health_check {
    path                = var.health_check_path
    matcher             = "200"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
}

# 80番（HTTP）のリスナー。dynamic ＝ 条件によってブロックの中身を切り替える構文。
#   証明書なし → ターゲットグループへ転送する（forward）
#   証明書あり → HTTPS へリダイレクトする（HTTP 301）
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.this.arn
  port              = 80
  protocol          = "HTTP"

  dynamic "default_action" {
    for_each = local.https_enabled ? [] : [1]
    content {
      type             = "forward"
      target_group_arn = aws_lb_target_group.app.arn
    }
  }

  dynamic "default_action" {
    for_each = local.https_enabled ? [1] : []
    content {
      type = "redirect"
      redirect {
        port        = "443"
        protocol    = "HTTPS"
        status_code = "HTTP_301"
      }
    }
  }
}

# 443番（HTTPS）のリスナー。証明書があるときだけ作成する。
# ssl_policy ＝ 使ってよい暗号の種類（TLS 1.2 以上の安全なものだけ）。
resource "aws_lb_listener" "https" {
  count             = local.https_enabled ? 1 : 0
  load_balancer_arn = aws_lb.this.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = var.certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}
