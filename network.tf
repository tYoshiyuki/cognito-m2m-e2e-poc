# ---------------------------------------------------------------
# 閉じた VPC (IGW も NAT もなし = インターネットに出られない)
# 内部 ALB は 2 AZ 必要なのでサブネットは 2 つ
# ---------------------------------------------------------------
data "aws_availability_zones" "available" {
  state = "available"
}

resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true # VPCE のプライベート DNS に必須
  enable_dns_hostnames = true # 同上
  tags                 = { Name = var.name }
}

resource "aws_subnet" "private" {
  count             = 2
  vpc_id            = aws_vpc.this.id
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, count.index + 1) # 10.98.1.0/24, 10.98.2.0/24
  availability_zone = data.aws_availability_zones.available.names[count.index]
  tags              = { Name = "${var.name}-private-${count.index + 1}" }
}

# ---------------------------------------------------------------
# cognito-idp インターフェイス VPC エンドポイント
# ---------------------------------------------------------------
resource "aws_security_group" "vpce" {
  count       = var.create_vpce ? 1 : 0
  name        = "${var.name}-vpce"
  description = "cognito-idp interface endpoint"
  vpc_id      = aws_vpc.this.id

  ingress {
    description = "HTTPS from VPC"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }
}

resource "aws_vpc_endpoint" "cognito_idp" {
  count               = var.create_vpce ? 1 : 0
  vpc_id              = aws_vpc.this.id
  service_name        = "com.amazonaws.${var.region}.cognito-idp"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = aws_subnet.private[*].id
  security_group_ids  = [aws_security_group.vpce[0].id]
  private_dns_enabled = true # cognito-idp.<region>.amazonaws.com をエンドポイントに向ける
}
