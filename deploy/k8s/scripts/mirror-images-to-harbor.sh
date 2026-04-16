#!/usr/bin/env bash
#
# 将 Dify K8s 清单所需镜像同步到 Harbor（执行前: docker login <harbor>）
#
# 基本用法:
#   ./mirror-images-to-harbor.sh
# Apple Silicon 曾推错架构时先清本地再同步:
#   CLEAN=1 PLATFORM=linux/amd64 ./mirror-images-to-harbor.sh
#
# 环境变量（均为可选）:
#   HARBOR          默认 harbor.gentech-online.com:7443/library（无末尾斜杠）
#   PLATFORM        默认 linux/amd64；arm64 节点用 linux/arm64
#   CLEAN=1         同步前删除本表涉及的本地源镜像 + Harbor tag，避免错架构层残留
#   PULL_RETRIES   默认 3；docker pull 失败时重试次数
#   SKIP_ARCH_CHECK     非空则跳过「PLATFORM 与 inspect 架构」校验（不推荐）
#   SKIP_REPACK         非空则不在「无 Architecture 元数据」时自动重封装（Harbor 可能拒收）
#   SKIP_ARCH_PULL_RETRY 非空则不在「拉取后架构仍不符」时自动 rmi+重拉（默认可纠 Apple Silicon 上仍落到 arm64）
#
# Apple Silicon：脚本会在 main 里 export DOCKER_DEFAULT_PLATFORM与 PLATFORM 一致，避免 CLI 默认按主机架构解析多架构 tag。
#
set -euo pipefail

HARBOR="${HARBOR:-harbor.gentech-online.com:7443/library}"
PLATFORM="${PLATFORM:-linux/amd64}"
PULL_RETRIES="${PULL_RETRIES:-3}"

# 与 deploy/k8s/manifests 中 image 一致：每行「源:tag|Harbor 侧 repo:tag」（路径相对 ${HARBOR}/）
mirror_table_lines() {
  echo "langgenius/dify-api:1.13.3|dify-api:1.13.3"
  echo "langgenius/dify-web:1.13.3|dify-web:1.13.3"
  echo "langgenius/dify-sandbox:0.2.14|langgenius/dify-sandbox:0.2.14"
  echo "langgenius/dify-plugin-daemon:0.5.3-local|langgenius/dify-plugin-daemon:0.5.3-local"
  echo "redis:6-alpine|redis:6-alpine"
  echo "semitechnologies/weaviate:1.27.0|weaviate:1.27.0"
  echo "ubuntu/squid:latest|ubuntu-squid:latest"
}

# ---------------------------------------------------------------------------
expected_cpu_from_platform() {
  case "${PLATFORM}" in
    linux/amd64) printf '%s' amd64 ;;
    linux/arm64) printf '%s' arm64 ;;
    *) printf '%s' "" ;;
  esac
}

image_inspect_arch() {
  local ref="$1"
  local out
  out="$(docker image inspect "$ref" --format '{{.Architecture}}' 2>/dev/null || true)"
  if [[ -n "${out}" ]]; then
    printf '%s' "${out}"
  fi
}

docker_pull_with_retry() {
  local src="$1"
  local attempt=1
  while true; do
    if docker pull --platform "$PLATFORM" "$src"; then
      return 0
    fi
    if [[ "${attempt}" -ge "${PULL_RETRIES}" ]]; then
      echo "ERROR: pull失败（已重试 ${PULL_RETRIES} 次）: ${src}" >&2
      return 1
    fi
    echo "WARN: pull 失败，${attempt}/${PULL_RETRIES}，5s 后重试: ${src}" >&2
    attempt=$((attempt + 1))
    sleep 5
  done
}

# 用当前 Docker daemon 已缓存的层重打标签式封装，补全 OCI Architecture，避免 Harbor 报
# "does not provide any platform"。使用 docker build + --pull=false，避免 buildx 独立 builder
# 再次访问远端导致 blob not found（与 hub 清单不一致时常见）。
repack_image_from_local() {
  local base_ref="$1"
  local out_tag="$2"
  local ctx
  ctx="$(mktemp -d "${TMPDIR:-/tmp}/dify-mirror-ctx.XXXXXX")"
  printf 'FROM %s\n' "${base_ref}" >"${ctx}/Dockerfile"
  if ! DOCKER_BUILDKIT=1 docker build \
    --platform "${PLATFORM}" \
    --pull=false \
    --tag "${out_tag}" \
    "${ctx}"; then
    rm -rf "${ctx}"
    return 1
  fi
  rm -rf "${ctx}"
}

# CLEAN=1 时删除镜像；失败则提示（常见于容器仍引用该镜像），不中断后续同步。
rmi_or_warn() {
  local ref="$1"
  if [[ -z "${ref}" ]]; then
    return 0
  fi
  if ! docker image inspect "${ref}" >/dev/null 2>&1; then
    return 0
  fi
  local out
  out="$(docker rmi -f "${ref}" 2>&1)" && return 0
  echo "WARN: 未能删除镜像「${ref}」。" >&2
  echo "      Docker: ${out}" >&2
  echo "      若有容器引用，可先删容器再删镜像，例如:" >&2
  echo "        docker ps -a --filter ancestor=${ref} -q | xargs docker rm -f" >&2
  echo "        docker rmi -f ${ref}" >&2
}

clean_one_pair() {
  local src="$1"
  local dst="$2"
  rmi_or_warn "${src}"
  rmi_or_warn "${dst}"
}

mirror_one() {
  local src="$1"
  local dst="$2"
  local work_ref="$src"
  local repack_tag=""
  local arch
  local want

  echo ">>> [${PLATFORM}] ${src} -> ${dst}"

  docker_pull_with_retry "$src"

  arch="$(image_inspect_arch "$work_ref")"
  want="$(expected_cpu_from_platform)"
  if [[ -n "${want}" && -n "${arch}" && "${arch}" != "${want}" && -z "${SKIP_ARCH_PULL_RETRY:-}" ]]; then
    echo "    WARN: 拉取后架构为 ${arch}，期望 ${want}（常见于未固定默认平台）。删除本地 ${src} 并重拉一次…"
    docker rmi -f "$src" 2>/dev/null || true
    docker_pull_with_retry "$src"
    arch="$(image_inspect_arch "$work_ref")"
  fi

  if [[ -z "${arch}" && -z "${SKIP_REPACK:-}" ]]; then
    echo "    无 Architecture 元数据，使用本地层重封装（docker build --pull=false）..."
    repack_tag="dify-mirror-repack:job-$$-${RANDOM}"
    if ! repack_image_from_local "$src" "$repack_tag"; then
      echo "ERROR: 重封装失败。请确认已成功 pull ${src}，或尝试 CLEAN=1 后重试。" >&2
      docker rmi -f "$repack_tag" 2>/dev/null || true
      return 1
    fi
    work_ref="$repack_tag"
    arch="$(image_inspect_arch "$work_ref")"
  fi

  if [[ -z "${arch}" ]]; then
    echo "ERROR: 无法解析架构: ${src}。安装 BuildKit 并勿设 SKIP_REPACK=1，或检查镜像是否损坏。" >&2
    [[ -n "$repack_tag" ]] && docker rmi -f "$repack_tag" 2>/dev/null || true
    return 1
  fi

  echo "    本地镜像架构: ${arch}（须与 K8s 节点一致；amd64 节点用 linux/amd64）"

  if [[ -z "${SKIP_ARCH_CHECK:-}" && -n "${want}" && "${arch}" != "${want}" ]]; then
    echo "ERROR: PLATFORM=${PLATFORM} 需要 CPU 架构 ${want}，当前为 ${arch}。" >&2
    echo "       请升级 Docker Desktop，并试: CLEAN=1 PLATFORM=linux/amd64 $0" >&2
    echo "       自检: docker pull --platform ${PLATFORM} ${src} && docker image inspect ${src} --format '{{.Architecture}}'" >&2
    [[ -n "$repack_tag" ]] && docker rmi -f "$repack_tag" 2>/dev/null || true
    return 1
  fi

  docker tag "$work_ref" "$dst"
  docker push "$dst"

  if [[ -n "$repack_tag" ]]; then
    docker rmi -f "$repack_tag" 2>/dev/null || true
  fi
}

# ---------------------------------------------------------------------------
main() {
  # set -u：local 仅声明时变量处于「未赋值」状态，某些循环/continue 路径下可能触发展开报错
  local line=""
  local local_src=""
  local harbor_rel=""

  if ! docker info >/dev/null 2>&1; then
    echo "ERROR: 无法连接 Docker daemon。" >&2
    exit 1
  fi

  export DOCKER_DEFAULT_PLATFORM="${PLATFORM}"
  echo "=== DOCKER_DEFAULT_PLATFORM=${DOCKER_DEFAULT_PLATFORM}（多架构镜像按此默认平台拉取/构建）==="

  if [[ "${CLEAN:-}" == "1" ]]; then
    echo "=== CLEAN=1：删除本地 源+Harbor tag，避免沿用错误架构或脏层 ==="
    while IFS= read -r line; do
      [[ -z "${line}" || "${line}" =~ ^[[:space:]]*# ]] && continue
      local_src="${line%%|*}"
      harbor_rel="${line##*|}"
      clean_one_pair "$local_src" "${HARBOR}/${harbor_rel}"
    done < <(mirror_table_lines)
    echo "=== 清理完成，开始 pull --platform ${PLATFORM} ==="
  fi

  echo "=== 同步到 Harbor（${HARBOR}）==="
  while IFS= read -r line; do
    [[ -z "${line}" || "${line}" =~ ^[[:space:]]*# ]] && continue
    local_src="${line%%|*}"
    harbor_rel="${line##*|}"
    mirror_one "$local_src" "${HARBOR}/${harbor_rel}" || exit 1
  done < <(mirror_table_lines)

  echo "=== 完成。Pod exec format error：核对节点 ARCH 与 PLATFORM；Harbor 上坏 tag 可删后重推 ==="
}

main "$@"
