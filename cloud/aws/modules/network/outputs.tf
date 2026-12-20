# モジュールの出力値。alb と ecs_service に渡される。

output "vpc_id" {
  value = aws_vpc.this.id
}

# [*] ＝ 全サブネットの id をリストで返す（splat 式）。
output "public_subnet_ids" {
  value = aws_subnet.public[*].id
}

output "azs" {
  value = local.azs
}
