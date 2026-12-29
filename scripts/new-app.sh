#!/usr/bin/env bash
# template/（--static なら template-static/）から新しいアプリのリポジトリを生成する（約束事 D7）。
#   使い方: scripts/new-app.sh [--static] <name> [出力先]
#     --static サーバーを持たない静的アプリ（S3 + CloudFront・HTTPS・URL 固定）
#     <name>  アプリ名（英小文字で始まる2〜20文字。英小文字・数字・ハイフン）
#     出力先   既定は本リポジトリと同じ階層の app-<name>/
#   GitHub の「Use this template」はリポジトリ全体をコピーするため使用しない。
#   GitHub リポジトリの作成とクラウド側の準備は、実行後に表示する手順で行う。
set -euo pipefail

KIT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
template="template"
base="app-base"
if [ "${1:-}" = "--static" ]; then
  template="template-static"
  base="app-static"
  shift
fi
name="${1:-}"
dest="${2:-$(dirname "$KIT_ROOT")/app-${name}}"

fail() { echo "❌ $1" >&2; exit 1; }

[ -n "$name" ] || fail "アプリ名を指定してください（例: scripts/new-app.sh hello）"
[[ "$name" =~ ^[a-z][a-z0-9-]{1,19}$ ]] || fail "アプリ名 $name は英小文字で始まる2〜20文字（英小文字・数字・ハイフン）で指定してください"

# reserved-names.txt（1列目）に登録済みの名前は使用不可
if sed 's/#.*//' "$KIT_ROOT/reserved-names.txt" | awk '{print $1}' | grep -qx -- "$name"; then
  fail "アプリ名 $name は使用済みです（reserved-names.txt）。別の名前を指定してください"
fi
[ ! -e "$dest" ] || fail "$dest は既に存在します"

mkdir -p "$dest"
# キャッシュ類はコピーしない
tar -C "$KIT_ROOT/$template" \
  --exclude='__pycache__' --exclude='.pytest_cache' --exclude='.ruff_cache' --exclude='.venv' \
  -cf - . | tar -C "$dest" -xf -

# プレースホルダー __APP_NAME__ をアプリ名に置換する
for f in app.yaml README.md; do
  [ -f "$dest/$f" ] && sed -i "s/__APP_NAME__/${name}/g" "$dest/$f"
done

if command -v git >/dev/null 2>&1; then
  git -C "$dest" init -q -b develop
fi

cat <<EOF
✅ app-${name} を作成しました: $dest

次の手順（詳細は docs/setup-aws.md）:
  1. 本リポジトリの reserved-names.txt に次の行を追加し、バージョンを上げる
       ${name}  <GitHubのowner>/app-${name}
  2. GitHub リポジトリを作成して develop を push する
       gh repo create <owner>/app-${name} --public --source "$dest" --push
  3. cloud/aws/${base} を手元で apply する（管理者権限が必要）
  4. GitHub Environments を作成して Variables・Secrets を登録する
  5. develop を main にマージするとデプロイされる（課金が発生する）
EOF
