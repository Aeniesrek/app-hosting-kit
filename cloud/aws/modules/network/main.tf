# VPC と、複数AZにまたがるパブリックサブネット。
# コスト優先のため NAT Gateway は作らない（タスクはパブリックサブネットに置き、
# セキュリティグループで ALB からの通信だけ受け付ける）。
# 将来プライベートサブネット＋NATが必要になったら、このモジュールに追加する。

# この地域（東京）で今使える AZ（データセンター）の一覧を調べる。
data "aws_availability_zones" "available" {
  state = "available"
}

# その中から先頭の az_count 個（2個）を使う。例: ["ap-northeast-1a", "ap-northeast-1c"]
# slice(リスト, 開始, 終了) ＝ リストの一部を切り出す関数。
locals {
  azs = slice(data.aws_availability_zones.available.names, 0, var.az_count)
}

# VPC。
# enable_dns_* ＝ VPC 内で DNS による名前解決を有効にする。
resource "aws_vpc" "this" {
  cidr_block           = var.cidr_block
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = var.name }
}

# インターネットゲートウェイ。VPC とインターネット間の通信に必要。
resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = var.name }
}

# パブリックサブネットを AZ の数だけ作成する。count.index には 0, 1 が順に入る。
# cidrsubnet(...) ＝ VPC の CIDR を分割する関数。10.0.0.0/24 と 10.0.1.0/24（各256アドレス）になる。
# map_public_ip_on_launch = false ＝ 自動では公開IPを付けない（必要なものだけ個別に付ける）。
resource "aws_subnet" "public" {
  count                   = var.az_count
  vpc_id                  = aws_vpc.this.id
  availability_zone       = local.azs[count.index]
  cidr_block              = cidrsubnet(var.cidr_block, 8, count.index)
  map_public_ip_on_launch = false
  tags                    = { Name = "${var.name}-public-${local.azs[count.index]}" }
}

# ルートテーブル。0.0.0.0/0（すべての宛先）をインターネットゲートウェイへ向ける。
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.this.id
  }
  tags = { Name = "${var.name}-public" }
}

# ルートテーブルを各サブネットに関連付ける。
resource "aws_route_table_association" "public" {
  count          = var.az_count
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}
