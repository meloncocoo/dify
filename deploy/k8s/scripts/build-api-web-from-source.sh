#!/usr/bin/env bash
# 从源码构建 API/Web并推 Harbor（内网基础镜像已就绪时使用）
# 用法：export DIFY_ROOT=/path/to/dify 后执行 ./build-api-web-from-source.sh
# 默认构建 linux/amd64（可用 PLATFORM=linux/arm64 覆盖）
set -euo pipefail

HARBOR="${HARBOR:-harbor.gentech-online.com:7443/library}"
TAG="${TAG:-1.13.3}"
PLATFORM="${PLATFORM:-linux/amd64}"
DIFY_ROOT="${DIFY_ROOT:?请设置 DIFY_ROOT 为 Dify 仓库根目录}"

echo "=== 构建 API 镜像（上下文：api/，平台 $PLATFORM）==="
docker build --platform "$PLATFORM" \
  -f "${DIFY_ROOT}/api/Dockerfile" \
  -t "${HARBOR}/dify-api:${TAG}" \
  "${DIFY_ROOT}/api"
docker push "${HARBOR}/dify-api:${TAG}"

echo "=== 构建 Web 镜像（上下文：仓库根目录，平台 $PLATFORM）==="
docker build --platform "$PLATFORM" \
  -f "${DIFY_ROOT}/web/Dockerfile" \
  -t "${HARBOR}/dify-web:${TAG}" \
  "${DIFY_ROOT}"
docker push "${HARBOR}/dify-web:${TAG}"

echo "=== 完成：${HARBOR}/dify-api:${TAG} 与 ${HARBOR}/dify-web:${TAG}"
