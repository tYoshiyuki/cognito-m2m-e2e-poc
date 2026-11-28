# cognito-m2m-e2e-poc

Amazon Cognito の M2M (machine-to-machine) 認証を、**NAT Gateway / インターネットゲートウェイのない閉じた VPC** で
エンドツーエンドに動かす検証用 Terraform です。

- トークン取得: ユーザープール**ドメインなし**で `GetClientToken` API を cognito-idp **VPC エンドポイント経由**で呼ぶ (IAM 不要)
- トークン検証: **内部 ALB の JWT 検証 (`jwt-validation` アクション)** を、NAT なしで動かす

## 推奨構成

![推奨構成](docs/architecture-recommended.png)

1. クライアントは `GetClientToken` (client_id / client_secret) で、cognito-idp VPC エンドポイント経由でアクセストークンを取得
2. `Authorization: Bearer <token>` を付けて内部 ALB を呼ぶ (クロスアカウントなら Transit Gateway / VPC ピアリング等)
3. ALB は JWKS を **cognito-idp VPC エンドポイントの DNS 名** (`vpce-xxx.cognito-idp.<region>.vpce.amazonaws.com`) から取得して署名を検証
4. 検証 OK ならバックエンドへ転送、NG なら ALB が 401 を返す

## 分かったこと

### Cognito
- ドメインを持つユーザープールは PrivateLink 非対応。`/oauth2/token` (client credentials) は VPC エンドポイント経由で使えない
- ドメインなしでも `GetClientToken` API で M2M のアクセストークンを取得できる
  - アプリクライアントに client secret と `ALLOW_CLIENT_TOKEN_AUTH` (唯一の認証フローである必要あり) が必要
  - IAM ポリシーは評価されない (呼び出し元に IAM ロール不要)。AWS CLI では `--no-sign-request` が必要
  - トークンのクレームは `token_use=access` / `scope` / `client_id` / `iss=https://cognito-idp.<region>.amazonaws.com/<poolId>`
- M2M のトークンはリソースサーバーのカスタムスコープを認可するもの。本サンプルは全操作を表す `poc-api/all_access` を 1 つ定義

### 内部 ALB の JWT 検証と JWKS
ALB は JWKS を「**ALB ノード (VPC 内) から、パブリック DNS で名前解決して**」取得していました (VPC の private DNS は使わない)。
そのため `jwks_endpoint` に何を指定するかで結果が変わります (ALB アクセスログの `error_reason` で確認)。

![PoC 検証構成](docs/architecture-poc.png)

| `alb_jwks_source` | ALB の jwks_endpoint | パブリック DNS の解決先 | 正しいトークン | error_reason |
|---|---|---|---|---|
| `cognito` | `cognito-idp.<region>.amazonaws.com/<poolId>/.well-known/jwks.json` | パブリック IP | 500 | `JWKSRequestTimeout` (NAT なしでは届かない) |
| `apigw` | Private API `<api-id>.execute-api...` (JWKS プロキシ) | NXDOMAIN | 562 | `JWKSRequestFailed` |
| `apigw_vpce` | Private API の VPCE 固有名 `<api-id>-<vpce-id>.execute-api...` | VPCE のプライベート IP | **200** | - (改ざんトークンは 401) |
| **`cognito_vpce` (既定・推奨)** | `vpce-xxx.cognito-idp.<region>.vpce.amazonaws.com/<poolId>/.well-known/jwks.json` | VPCE のプライベート IP | **200** | - (改ざんトークンは 401) |

- `cognito_vpce` が一番シンプル (API Gateway 不要)。証明書の SAN に `*.cognito-idp.<region>.vpce.amazonaws.com` が含まれるので TLS 検証も通る
- `vpce-xxx...vpce.amazonaws.com` は VPC エンドポイント作成時に自動登録されるパブリック DNS レコードのため、**VPC エンドポイントの private DNS を無効化する必要はない**
  (クライアント側は `GetClientToken` を通常ホスト名で呼ぶので private DNS 有効が必須)
- ALB は JWKS をキャッシュする (2 回の検証で JWKS 取得は 1 回)
- 参考: Private REST API + Cognito オーソライザー + VPC link V2 → 内部 ALB の構成も閉じた VPC で動作した (本リポジトリのコードには含まない)

## 注意
- **ALB が JWKS をパブリック DNS で解決し VPC 内の経路で接続する挙動は、AWS ドキュメントに記載がありません。** 本番採用前に AWS サポートへの確認を推奨します
- `jwks_endpoint` の URL に VPC エンドポイント ID が含まれるため、エンドポイントを作り直したら ALB の設定も更新が必要です (Terraform で参照していれば追従)
- ALB の追加クレーム検証で `format = "space-separated-values"` を使うと、指定した値を**すべて**含む必要があります (AND)。本サンプルでは ALB は `client_id` のみ検証し、scope はアプリ側で扱う想定です
- `hashicorp/aws` provider (6.74.0 時点) は `explicit_auth_flows` に `ALLOW_CLIENT_TOKEN_AUTH` を指定できないため、アプリクライアントのみ **`hashicorp/awscc`** (Cloud Control API) で作成しています
  - `generate_secret` などの変更はクライアントの作り直し (client_id / secret が変わる) になるので plan を確認してください
- client_secret は Terraform state に平文で保存されます。state の保管場所に注意してください
- ALB の証明書は検証用の自己署名証明書です (テストでは `curl -k`)

## 構成 (このリポジトリで作られるもの)
| ファイル | 内容 |
|---|---|
| [network.tf](network.tf) | IGW / NAT なしの VPC (10.98.0.0/16)、プライベートサブネット × 2 AZ、cognito-idp VPC エンドポイント |
| [cognito.tf](cognito.tf) | ユーザープール (ドメインなし)、リソースサーバー (`poc-api/all_access`)、アプリクライアント (awscc) |
| [alb.tf](alb.tf) | 内部 ALB (HTTPS)。`/ping` は認証なし、`/api/*` は jwt-validation → 固定レスポンス `token ok` |
| [ec2.tf](ec2.tf) | クライアント役のテスト EC2 (AL2023、IAM ロールなし) + EC2 Instance Connect Endpoint |
| [apigw.tf](apigw.tf) | 比較用: execute-api VPC エンドポイント + Private REST API (`GET /jwks` で Cognito JWKS をプロキシ) |
| [logs.tf](logs.tf) | ALB アクセスログ用 S3 バケット (1 日で削除) |
| [scripts/](scripts/) | テスト用スクリプト (ローカルから EC2 Instance Connect Endpoint 経由で EC2 上の検証を実行) |

## 前提
- Terraform >= 1.6
- AWS CLI v2 (`ec2-instance-connect open-tunnel` / `send-ssh-public-key` を使用)
- bash と OpenSSH (Linux / macOS / Windows の Git Bash など)
- 実行する IAM プリンシパルに、上記リソースの作成権限に加えて Cloud Control API 用の
  `cloudformation:CreateResource` / `GetResource` / `UpdateResource` / `DeleteResource` / `GetResourceRequestStatus`

## 使い方
```bash
terraform init
terraform apply

# EC2 上で、名前解決 → GetClientToken → トークンのクレーム表示 → ALB の JWT 検証 までまとめて実行
scripts/run-remote-test.sh
```

ALB に指定する JWKS の取得先を切り替えて比較する場合:
```bash
terraform apply -var alb_jwks_source=cognito   # cognito / apigw / apigw_vpce / cognito_vpce
scripts/run-remote-test.sh
```
ALB アクセスログ (`error_reason`) は数分後に S3 バケットへ出力されます。

### テストの見方 (`scripts/run-remote-test.sh` の出力)
| セクション | 期待する結果 |
|---|---|
| 1. 名前解決 | `cognito-idp.<region>.amazonaws.com` が VPC エンドポイントのプライベート IP |
| 2. インターネット到達性 | `internet: NG (expected)` |
| 3. EC2 の認証情報 | IMDS の security-credentials が 404 (IAM ロールなし) |
| 4-5. GetClientToken | CLI (`--no-sign-request`) / 署名なしの API 呼び出しともに HTTP 200 |
| 6. クレーム | `scope=poc-api/all_access`、`client_id`、`iss` |
| 7. 内部 ALB | `/ping` 200、トークンなし 401、正しいトークン 200、偽トークン 401、署名改ざん 401 |
| 8. JWKS プロキシ | EC2 から Private API の `/jwks` が 200 (比較用) |

## 後片付け
```bash
terraform destroy
```

コストの目安 (ap-northeast-1): 内部 ALB、VPC エンドポイント 2 種 × 2 AZ、t3.micro、API Gateway / S3 の少量利用。
検証後は早めに destroy してください。

## License
[MIT](LICENSE)
