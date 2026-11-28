# ---------------------------------------------------------------
# (比較用) Private API Gateway を Cognito JWKS のプロキシにする
#   ALB (jwt-validation) ──jwks_endpoint──▶ execute-api VPCE ──▶ Private REST API /jwks ──HTTP_PROXY──▶ Cognito JWKS
#
# alb_jwks_source = "apigw" / "apigw_vpce" のときに ALB の jwks_endpoint として使う。
# 推奨構成 (alb_jwks_source = "cognito_vpce") では不要だが、ALB の JWKS 取得の挙動を確かめる比較用に残している。
#   - apigw      : <api-id>.execute-api...          → パブリック DNS で NXDOMAIN のため失敗 (562 JWKSRequestFailed)
#   - apigw_vpce : <api-id>-<vpce-id>.execute-api... → パブリック DNS で VPCE の IP に解決され成功
# API Gateway → Cognito は API Gateway 側 (AWS ネットワーク) から出るので VPC の経路は不要。
# ---------------------------------------------------------------

# --- execute-api インターフェイス VPC エンドポイント ---
resource "aws_security_group" "apigw_vpce" {
  name        = "${var.name}-apigw-vpce"
  description = "execute-api interface endpoint"
  vpc_id      = aws_vpc.this.id

  ingress {
    description = "HTTPS from VPC (ALB nodes / EC2)"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }
}

resource "aws_vpc_endpoint" "execute_api" {
  vpc_id              = aws_vpc.this.id
  service_name        = "com.amazonaws.${var.region}.execute-api"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = aws_subnet.private[*].id
  security_group_ids  = [aws_security_group.apigw_vpce.id]
  private_dns_enabled = true # <api-id>.execute-api.<region>.amazonaws.com をエンドポイントに向ける
}

# --- Private REST API ---
resource "aws_api_gateway_rest_api" "this" {
  name = "${var.name}-jwks-proxy"

  endpoint_configuration {
    types            = ["PRIVATE"]
    vpc_endpoint_ids = [aws_vpc_endpoint.execute_api.id]
  }
}

# この VPCE 経由の呼び出しだけ許可
resource "aws_api_gateway_rest_api_policy" "this" {
  rest_api_id = aws_api_gateway_rest_api.this.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Allow"
        Principal = "*"
        Action    = "execute-api:Invoke"
        Resource  = "${aws_api_gateway_rest_api.this.execution_arn}/*"
      },
      {
        Effect    = "Deny"
        Principal = "*"
        Action    = "execute-api:Invoke"
        Resource  = "${aws_api_gateway_rest_api.this.execution_arn}/*"
        Condition = { StringNotEquals = { "aws:SourceVpce" = aws_vpc_endpoint.execute_api.id } }
      }
    ]
  })
}

# --- GET /jwks → Cognito の JWKS をそのまま返す ---
resource "aws_api_gateway_resource" "jwks" {
  rest_api_id = aws_api_gateway_rest_api.this.id
  parent_id   = aws_api_gateway_rest_api.this.root_resource_id
  path_part   = "jwks"
}

resource "aws_api_gateway_method" "jwks" {
  rest_api_id   = aws_api_gateway_rest_api.this.id
  resource_id   = aws_api_gateway_resource.jwks.id
  http_method   = "GET"
  authorization = "NONE" # JWKS は公開鍵なので認証なし (アクセス元はリソースポリシーで VPCE に限定)
}

resource "aws_api_gateway_integration" "jwks" {
  rest_api_id             = aws_api_gateway_rest_api.this.id
  resource_id             = aws_api_gateway_resource.jwks.id
  http_method             = aws_api_gateway_method.jwks.http_method
  type                    = "HTTP_PROXY"
  integration_http_method = "GET"
  uri                     = local.jwks_endpoint
}

# --- デプロイ ---
resource "aws_api_gateway_deployment" "this" {
  rest_api_id = aws_api_gateway_rest_api.this.id

  triggers = {
    # リソース丸ごとだと apply 後に埋まる computed 値で毎回差分が出るので、設定値だけをハッシュする
    redeploy = sha1(jsonencode([
      aws_api_gateway_resource.jwks.path_part,
      aws_api_gateway_method.jwks.http_method,
      aws_api_gateway_method.jwks.authorization,
      aws_api_gateway_integration.jwks.type,
      aws_api_gateway_integration.jwks.uri,
      aws_api_gateway_rest_api_policy.this.policy,
    ]))
  }

  lifecycle {
    create_before_destroy = true
  }

  depends_on = [
    aws_api_gateway_integration.jwks,
    aws_api_gateway_rest_api_policy.this,
  ]
}

# --- ログ (ALB からのアクセスが届いているかの確認用) ---
# アカウントの CloudWatch Logs ロール (aws_api_gateway_account) は既存の設定を使う
resource "aws_cloudwatch_log_group" "apigw_access" {
  name              = "/apigw/${var.name}/access"
  retention_in_days = 1
}

resource "aws_api_gateway_stage" "poc" {
  rest_api_id   = aws_api_gateway_rest_api.this.id
  deployment_id = aws_api_gateway_deployment.this.id
  stage_name    = "poc"

  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.apigw_access.arn
    format = jsonencode({
      requestTime   = "$context.requestTime"
      requestId     = "$context.requestId"
      sourceIp      = "$context.identity.sourceIp"
      vpceId        = "$context.identity.vpceId"
      vpcId         = "$context.identity.vpcId"
      userAgent     = "$context.identity.userAgent"
      httpMethod    = "$context.httpMethod"
      path          = "$context.path"
      status        = "$context.status"
      errorMessage  = "$context.error.message"
      responseType  = "$context.error.responseType"
      authzError    = "$context.authorize.error"
      integStatus   = "$context.integration.status"
      integLatency  = "$context.integration.latency"
      responseBytes = "$context.responseLength"
    })
  }
}

# 実行ログ (リソースポリシーでの拒否理由なども出る)。
# ロググループ API-Gateway-Execution-Logs_<api-id>/poc は API Gateway が自動作成する
resource "aws_api_gateway_method_settings" "all" {
  rest_api_id = aws_api_gateway_rest_api.this.id
  stage_name  = aws_api_gateway_stage.poc.stage_name
  method_path = "*/*"

  settings {
    logging_level      = "INFO"
    data_trace_enabled = false
    metrics_enabled    = true
  }
}

locals {
  apigw_jwks_url = "${aws_api_gateway_stage.poc.invoke_url}/jwks"
  # VPCE 固有ホスト名 (API に vpc_endpoint_ids を関連付けていると使える。パブリック DNS で解決可能)
  apigw_vpce_jwks_url = "https://${aws_api_gateway_rest_api.this.id}-${aws_vpc_endpoint.execute_api.id}.execute-api.${var.region}.amazonaws.com/${aws_api_gateway_stage.poc.stage_name}/jwks"

  # cognito-idp VPCE のリージョン DNS 名 (dns_entry の先頭。AZ 別名・private DNS 名より前に来る)
  cognito_vpce_jwks_url = var.create_vpce ? "https://${aws_vpc_endpoint.cognito_idp[0].dns_entry[0].dns_name}/${aws_cognito_user_pool.this.id}/.well-known/jwks.json" : ""

  alb_jwks_endpoint = {
    cognito      = local.jwks_endpoint
    apigw        = local.apigw_jwks_url
    apigw_vpce   = local.apigw_vpce_jwks_url
    cognito_vpce = local.cognito_vpce_jwks_url
  }[var.alb_jwks_source]
}
