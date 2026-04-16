#!/usr/bin/env bash
# 在清单目录上级或设置 MANIFESTS 后执行
set -euo pipefail
MANIFESTS="${MANIFESTS:-$(cd "$(dirname "$0")/../manifests" && pwd)}"
cd "$MANIFESTS"

echo "=== apply顺序（Secret 请已填好 04/05 或等价文件）==="
kubectl apply -f 00-namespace.yaml
kubectl apply -f 04-dify-secrets.yaml
kubectl apply -f 05-plugin-daemon-secret.yaml
kubectl apply -f 01-configmap-ssrf.yaml
kubectl apply -f 02-pvc.yaml
kubectl apply -f 03-redis.yaml
# 不用集群内 Weaviate 时注释下一行
kubectl apply -f 10-weaviate.yaml
kubectl apply -f 06-services.yaml
kubectl apply -f 07-dify-core.yaml
kubectl apply -f 08-plugin-daemon.yaml
kubectl apply -f 09-virtual-server.yaml

echo "=== 等待滚动（按需）==="
kubectl -n dify rollout status deploy/dify-redis --timeout=120s || true
kubectl -n dify rollout status deploy/dify-api --timeout=300s
kubectl -n dify rollout status deploy/dify-worker --timeout=300s
kubectl -n dify rollout status deploy/dify-plugin-daemon --timeout=300s

echo "=== kubectl -n dify get pods,svc,pvc ==="
kubectl -n dify get pods,svc,pvc
