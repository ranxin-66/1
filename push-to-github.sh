#!/usr/bin/env bash
# 把这份源码推上 GitHub，让 CI 打出 APK。
#
# 手机上没有 Flutter/NDK 的 arm64 主机版，APK 只能在 x86_64 的 runner 上产出。
# 这个脚本负责把"推到 GitHub"这一步也变成一条命令。
#
# 用法（在解压出来的 kelivo-st 目录里）：
#
#   export GH_TOKEN=ghp_xxxxxxxx        # 需要 repo 权限的 Personal Access Token
#   ./push-to-github.sh <用户名>/<仓库名> [标签]
#
# 例子：
#   export GH_TOKEN=ghp_xxx
#   ./push-to-github.sh xiaomajiang/kelivo-st v1.3.9-st.1
#
# 推完去仓库的 Actions 页面看 "Release APK"，跑完在 Releases 里下 arm64-v8a 那个。
set -euo pipefail

REPO="${1:?用法: ./push-to-github.sh <用户名>/<仓库名> [标签]}"
TAG="${2:-}"

if [ -z "${GH_TOKEN:-}" ]; then
  echo "缺少 GH_TOKEN。先建一个 PAT（Settings → Developer settings → Personal access tokens，勾 repo 权限）：" >&2
  echo "  export GH_TOKEN=ghp_xxxx" >&2
  exit 1
fi

cd "$(dirname "$0")"

if [ ! -d .git ]; then
  git init -q
  git checkout -q -b main 2>/dev/null || true
fi

git add -A
if ! git diff --cached --quiet; then
  git -c user.name="${GIT_AUTHOR_NAME:-kelivo-st}" \
      -c user.email="${GIT_AUTHOR_EMAIL:-kelivo-st@local}" \
      commit -q -m "Kelivo x SillyTavern: 导入层 + 提示词顺序 + 发版流水线"
  echo "✅ 已提交"
else
  echo "没有新改动，跳过提交"
fi

# 用 token 作为凭据推送，但不要把它写进 remote URL 存盘。
REMOTE="https://x-access-token:${GH_TOKEN}@github.com/${REPO}.git"
git remote remove origin 2>/dev/null || true
git remote add origin "https://github.com/${REPO}.git"

echo "==> 推送 main"
git -c credential.helper= \
    push "https://x-access-token:${GH_TOKEN}@github.com/${REPO}.git" HEAD:main

if [ -n "$TAG" ]; then
  echo "==> 打标签 $TAG 并推送（触发 Release）"
  git tag -f "$TAG"
  git -c credential.helper= \
      push "https://x-access-token:${GH_TOKEN}@github.com/${REPO}.git" "refs/tags/$TAG"
fi

echo
echo "完成。打开："
echo "  https://github.com/${REPO}/actions   （看构建进度）"
echo "  https://github.com/${REPO}/releases  （构建完成后下载 APK）"
echo
echo "第一次记得去 Settings → Actions → General → Workflow permissions 选 Read and write，"
echo "否则建 Release 会 403。"
