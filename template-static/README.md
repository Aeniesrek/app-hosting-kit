# app-__APP_NAME__

app-hosting-kit の静的アプリ用テンプレートから生成したアプリです。HTML / CSS / JavaScript だけで動き、サーバーを持ちません。

| パス | 内容 |
|---|---|
| `site/` | 配信するファイル（自分のアプリに置き換える） |
| `tests/unit/` `tests/e2e/` | ユニットテスト・E2E テスト |
| `app.yaml` | アプリ設定（約束事 3章・12章） |
| `.github/workflows/` | app-hosting-kit の再利用ワークフローを呼び出すだけのファイル |

インフラ定義（Terraform）はこのリポジトリには置きません。

## ローカル実行

```bash
python -m http.server 8000 --directory site
```

## デプロイ・停止

- `develop` に push → CI／`main` に push → 本番デプロイ（S3 への配置と CloudFront のキャッシュ無効化）
- 公開の停止：Actions → Destroy (prod)。再開は Deploy (prod)。URL は変わらない
- 課金は配信量と保存量に対してのみ発生する。時間課金はない
