# ---------------------------------------------------------------
# Cognito ユーザープール (ドメインなし = PrivateLink 対応)
# ---------------------------------------------------------------
resource "aws_cognito_user_pool" "this" {
  name = "${var.name}-pool"
}

# M2M 用のスコープ。全操作を許可する意味の 1 つだけ定義する (poc-api/all_access)
# 細かい認可が必要になったらここに scope を足し、アプリ側で scope を見て判定する
resource "aws_cognito_resource_server" "api" {
  user_pool_id = aws_cognito_user_pool.this.id
  identifier   = "poc-api"
  name         = "PoC API"

  scope {
    scope_name        = "all_access"
    scope_description = "Full access to all PoC API operations"
  }
}

# 呼び出し元 (クライアントアプリ) 用の M2M クライアント (GetClientToken 用)
#
# hashicorp/aws (6.74.0 時点) は explicit_auth_flows に ALLOW_CLIENT_TOKEN_AUTH を指定できない
# (validate でエラー) ため、このリソースだけ hashicorp/awscc (Cloud Control API) で作る。
# 注意:
#   - generate_secret / user_pool_id は作成時のみ指定できる項目 (CloudFormation の createOnlyProperties)。
#     変更するとクライアントの作り直し = client_id と secret が変わる。
#     plan で "must be replaced" が出ていないか必ず確認する (本番は prevent_destroy を推奨)
#   - Cognito の UpdateUserPoolClient API は、リクエストで省略した項目を既定値に戻す仕様。
#     awscc 経由で設定から項目を外したときの挙動は plan で確認し、意図した値は全て明示しておく
#   - client_secret は state に平文で保存される (aws provider でも同じ)。
#     さらに awscc は client_secret を sensitive 扱いしないため、terraform show / state show で表示される
#     (aws provider は sensitive)。output 側では sensitive = true にしている
resource "awscc_cognito_user_pool_client" "client" {
  user_pool_id = aws_cognito_user_pool.this.id
  client_name  = "${var.name}-client"

  generate_secret = true

  # GetClientToken 専用。ユーザー認証フローとは併用できず、これが唯一のフローである必要がある
  explicit_auth_flows   = ["ALLOW_CLIENT_TOKEN_AUTH"]
  allowed_o_auth_scopes = tolist(aws_cognito_resource_server.api.scope_identifiers)

  access_token_validity = 60
  token_validity_units = {
    access_token = "minutes"
  }
}

locals {
  issuer        = "https://cognito-idp.${var.region}.amazonaws.com/${aws_cognito_user_pool.this.id}"
  jwks_endpoint = "${local.issuer}/.well-known/jwks.json"
}
