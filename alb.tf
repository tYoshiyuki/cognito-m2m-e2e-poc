# ---------------------------------------------------------------
# PoC 用自己署名証明書 (ALB の DNS 名と一致しないので curl -k を使う)
# ---------------------------------------------------------------
resource "tls_private_key" "poc" {
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "tls_self_signed_cert" "poc" {
  private_key_pem = tls_private_key.poc.private_key_pem

  subject {
    common_name = "${var.name}.internal"
  }

  validity_period_hours = 24 * 30
  allowed_uses          = ["key_encipherment", "digital_signature", "server_auth"]
}

resource "aws_acm_certificate" "poc" {
  private_key      = tls_private_key.poc.private_key_pem
  certificate_body = tls_self_signed_cert.poc.cert_pem
}

# ---------------------------------------------------------------
# 内部 ALB (閉じた VPC 内。JWKS は ALB 自身が取得する)
# ---------------------------------------------------------------
resource "aws_security_group" "alb" {
  name        = "${var.name}-alb"
  description = "internal ALB for M2M JWT PoC"
  vpc_id      = aws_vpc.this.id

  ingress {
    description = "HTTPS from VPC (API client)"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_lb" "this" {
  name               = "${var.name}-alb"
  internal           = true
  load_balancer_type = "application"
  subnets            = aws_subnet.private[*].id
  security_groups    = [aws_security_group.alb.id]

  access_logs {
    bucket  = aws_s3_bucket.alb_logs.id
    prefix  = "alb"
    enabled = true
  }

  depends_on = [aws_s3_bucket_policy.alb_logs]
}

resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.this.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = aws_acm_certificate.poc.arn

  default_action {
    type = "fixed-response"
    fixed_response {
      content_type = "text/plain"
      message_body = "no rule matched"
      status_code  = "404"
    }
  }
}

# 認証なしの疎通確認用
resource "aws_lb_listener_rule" "ping" {
  listener_arn = aws_lb_listener.https.arn
  priority     = 5

  condition {
    path_pattern {
      values = ["/ping"]
    }
  }

  action {
    type = "fixed-response"
    fixed_response {
      content_type = "text/plain"
      message_body = "pong (no auth)"
      status_code  = "200"
    }
  }
}

# JWT 検証 → 成功したら固定レスポンス 200
resource "aws_lb_listener_rule" "api" {
  listener_arn = aws_lb_listener.https.arn
  priority     = 10

  condition {
    path_pattern {
      values = ["/api/*"]
    }
  }

  action {
    type  = "jwt-validation"
    order = 1

    jwt_validation {
      issuer = local.issuer
      # alb_jwks_source で切り替え (cognito / apigw / apigw_vpce / cognito_vpce)
      jwks_endpoint = local.alb_jwks_endpoint

      # ALB では scope は見ない (scope による認可はアプリ側で行う)。
      # 見る場合の注意: format = "space-separated-values" は指定した値を「全て」含む必要がある (AND)

      # 想定したクライアントからのトークンであること
      additional_claim {
        name   = "client_id"
        format = "single-string"
        values = [awscc_cognito_user_pool_client.client.client_id]
      }
    }
  }

  action {
    type  = "fixed-response"
    order = 2
    fixed_response {
      content_type = "text/plain"
      message_body = "token ok"
      status_code  = "200"
    }
  }
}
