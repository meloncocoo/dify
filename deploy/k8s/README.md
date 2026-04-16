# Dify Kubernetes 部署（对齐官方 1.13.3）

本目录在 **`docker/docker-compose.yaml`（1.13.3 镜像行）** 与既有实践（原 `.openclaw/workspaces/dify-agent/k8s`）基础上，提供可维护的 **拆分清单**与 **脚本**。

---

## 使用方法（推荐按顺序执行）

### 1. 前置条件

| 项 | 说明 |
|----|------|
|集群 | 可执行 `kubectl`，且节点架构多为 **linux/amd64**（镜像同步/构建见下文） |
| Harbor | `harbor.gentech-online.com:7443` 可登录；工作负载使用 **`imagePullSecrets`** 时请先创建并挂在 Pod 上（本清单未内置） |
| PostgreSQL | 集群外或集群内均可；库 **`dify`**、库 **`dify_plugin`** 已建，账号与 Secret 一致 |
| 存储 | `02-pvc.yaml` 中 `storageClassName`（如 `cephfs-storage`）与集群一致 |
| 入口 | 已安装 **NGINX Ingress Operator**（`VirtualServer` / `k8s.nginx.org/v1`） |

### 2. 准备镜像（二选一或混用）

**方式 A：从 Docker Hub 同步到 Harbor（常见）**

在能访问公网镜像的机器上：

```bash
docker login harbor.gentech-online.com:7443
chmod +x deploy/k8s/scripts/mirror-images-to-harbor.sh
# 默认拉取/推送 linux/amd64，避免在 Apple Silicon 上误推 arm64
./deploy/k8s/scripts/mirror-images-to-harbor.sh
```

若在 **Apple Silicon** 上曾把 **arm64** 推上 Harbor（`dify-web` / `ubuntu-squid` 等 `exec format error`），先删本地再同步：

```bash
export PLATFORM=linux/amd64
CLEAN=1 ./deploy/k8s/scripts/mirror-images-to-harbor.sh
```

然后在集群上对相关 Deployment 执行 `kubectl -n dify rollout restart deploy/<name>` 或删 Pod 触发重拉。

可选环境变量：

- **`PLATFORM`**：默认 `linux/amd64`；节点为 arm64 时执行 `export PLATFORM=linux/arm64` 后再跑脚本。
- 其余 **`CLEAN=1`**、**`HARBOR`**、**`PULL_RETRIES`**、**`SKIP_ARCH_CHECK`**、**`SKIP_REPACK`**、**`SKIP_ARCH_PULL_RETRY`** 见 `mirror-images-to-harbor.sh` 文件头；脚本会 **`export DOCKER_DEFAULT_PLATFORM=$PLATFORM`**，减轻 Apple Silicon 上多架构 tag 仍被解成 **arm64** 的问题。若 pull/build 报远端 **blob / descriptor not found**，可先 **`CLEAN=1`** 清本地再拉（重封装走 **`docker build --pull=false`**，只用本机已拉取的层）。

**方式 B：从源码构建 API / Web**

内网基础镜像（`Dockerfile` 中 `FROM`）已能在构建机拉取时使用：

```bash
export DIFY_ROOT=/path/to/dify   # 本仓库根目录
docker login harbor.gentech-online.com:7443
chmod +x deploy/k8s/scripts/build-api-web-from-source.sh
./deploy/k8s/scripts/build-api-web-from-source.sh
```

同样支持 **`PLATFORM=linux/amd64`**（默认）。

**清单涉及的镜像与 tag**（须与 `manifests/*.yaml` 中 `image:` 完全一致）：`dify-api:1.13.3`、`dify-web:1.13.3`、`langgenius/dify-sandbox:0.2.14`、`langgenius/dify-plugin-daemon:0.5.3-local`、`redis:6-alpine`、`weaviate:1.27.0`、`ubuntu-squid:latest`（或你们 Harbor 中等价名）。

### 3. 准备 Secret（勿提交 Git）

```bash
cp deploy/k8s/manifests/04-dify-secrets.example.yaml deploy/k8s/manifests/04-dify-secrets.yaml
cp deploy/k8s/manifests/05-plugin-daemon-secret.example.yaml deploy/k8s/manifests/05-plugin-daemon-secret.yaml
# 编辑上述两个文件填入真实密码、DB、Redis、SMTP 等
```

`.gitignore` 已忽略常见 Secret 文件名（含 `04-dify-secrets.yaml`、`05-plugin-daemon-secret.yaml` 等）。**`CELERY_BROKER_URL` 中 Redis 密码须与 `REDIS_PASSWORD` 一致**；**`SANDBOX_API_KEY`** 与 API/Worker 的 **`CODE_EXECUTION_API_KEY`**、Sandbox 的 **`API_KEY`** 一致（`07-dify-core.yaml` 已从同一 Secret 注入）。

### 4. 清理旧部署（可选）

仅需清空命名空间内资源时：

```bash
kubectl delete namespace dify
# 等待 Terminating 结束；若使用 Retain 的 PV，可 kubectl get pv 检查是否需手工释放
```

**不会**删除集群外的 PostgreSQL 数据；若要全新数据需自行删库/建库。

### 5. 部署清单

**方式 A：使用脚本（需 Secret 文件名为脚本内引用名）**

编辑 `deploy/k8s/scripts/apply-manifests.sh`：确认 `kubectl apply -f` 的 Secret 文件名与本地一致（默认示例为 `04-dify-secrets.yaml`、`05-plugin-daemon-secret.yaml`）；**不需要 Weaviate** 时注释掉其中 `10-weaviate.yaml` 一行。

```bash
chmod +x deploy/k8s/scripts/apply-manifests.sh
./deploy/k8s/scripts/apply-manifests.sh
```

**方式 B：手动 apply**

在仓库根目录执行（按顺序）：

```bash
kubectl apply -f deploy/k8s/manifests/00-namespace.yaml
kubectl apply -f deploy/k8s/manifests/04-dify-secrets.yaml
kubectl apply -f deploy/k8s/manifests/05-plugin-daemon-secret.yaml
kubectl apply -f deploy/k8s/manifests/01-configmap-ssrf.yaml
kubectl apply -f deploy/k8s/manifests/02-pvc.yaml
kubectl apply -f deploy/k8s/manifests/03-redis.yaml
# 需要集群内 Weaviate 时：
kubectl apply -f deploy/k8s/manifests/10-weaviate.yaml
kubectl apply -f deploy/k8s/manifests/06-services.yaml
kubectl apply -f deploy/k8s/manifests/07-dify-core.yaml
kubectl apply -f deploy/k8s/manifests/08-plugin-daemon.yaml
kubectl apply -f deploy/k8s/manifests/09-virtual-server.yaml
```

PostgreSQL 在集群外时：**不要**再部署集群内 Postgres，只需 Secret 中 `DB_HOST`等正确即可。

### 6. 验证

```bash
kubectl -n dify get pods,svc,pvc
kubectl -n dify rollout status deploy/dify-api
kubectl -n dify rollout status deploy/dify-worker
kubectl -n dify rollout status deploy/dify-plugin-daemon
```

浏览器访问 **`http://dify-qas.gentech-online.com`**（与 `07`、`09` 中域名、协议保持一致；若前面做了 HTTPS 终止，需把环境变量与 VirtualServer 一并改为 `https://`）。

排障：`kubectl -n dify describe pod <pod名>`、`kubectl -n dify logs deploy/dify-api --tail=200`。

### 7. 升级

对照官方 **`docker/docker-compose.yaml`** 的 `image:` 行，更新本目录 **镜像 tag**、脚本 `mirror-images-to-harbor.sh` 内 **`mirror_table_lines()`** 中的源/Harbor 行，重新同步/构建后 `kubectl apply` 并观察滚动升级。

---

## 清单文件（`manifests/`）

| 文件 | 说明 |
|------|------|
| `00-namespace.yaml` | `Namespace`：`dify` |
| `01-configmap-ssrf.yaml` | Squid 模板 + entrypoint（源自 `docker/ssrf_proxy/`） |
| `02-pvc.yaml` | `dify-redis-pvc`、`dify-api-storage-pvc`（按需改 `storageClassName`） |
| `03-redis.yaml` | Redis `Deployment` + `Service` |
| `04-dify-secrets.example.yaml` | 主 Secret 示例；复制为 `04-dify-secrets.yaml` 等本地文件后填写 |
| `05-plugin-daemon-secret.example.yaml` | 插件 Secret 示例；复制为 `05-plugin-daemon-secret.yaml` 等 |
| `06-services.yaml` | `dify-api` / `dify-web` / `dify-sandbox` / `dify-ssrf` |
| `07-dify-core.yaml` | `dify-api`（`MODE=api`）、`dify-worker`、`dify-worker-beat`（单副本）、`dify-web`、`dify-sandbox`、`dify-ssrf` |
| `08-plugin-daemon.yaml` | `dify-plugin-daemon`（镜像 `0.5.3-local`，与 compose 一致） |
| `09-virtual-server.yaml` | **NGINX VirtualServer**（`k8s.nginx.org/v1`），路径与 `docker/nginx/conf.d/default.conf.template` 对齐 |
| `10-weaviate.yaml` | 可选；`VECTOR_STORE=weaviate` 时使用 |

**镜像前缀**：清单中默认为 `harbor.gentech-online.com:7443/library/...`，请与你们 Harbor **项目/仓库路径**一致（含 `langgenius/dify-sandbox` 等多级路径时，Harbor 须支持或改为单层仓库名并同步改 YAML）。

**当前 QAS 域名**：清单使用 **`http://dify-qas.gentech-online.com`**。若改为 HTTPS，请同步修改所有 `CONSOLE_*` / `APP_*` / `FILES_URL` / `TRIGGER_URL`（**不要**在 `CONSOLE_API_URL` 等末尾加 `/api`）。

**内部 API**：`SERVICE_API_URL` 为 `http://dify-api:5001`。

**存储权限**：API / Worker `securityContext.fsGroup: 1001`；若 PVC 权限仍报错再按环境调整。

---

## 脚本一览

| 脚本 | 作用 |
|------|------|
| `scripts/mirror-images-to-harbor.sh` | Docker Hub → Harbor：`pull --platform`、缺架构元数据时用 **`docker build --pull=false`** 基于本地层重封装、`tag` / `push`（见脚本头注释环境变量） |
| `scripts/build-api-web-from-source.sh` | 源码 `docker build --platform` API/Web 并 `push` |
| `scripts/apply-manifests.sh` | 按顺序 `kubectl apply`（可按需改 Secret 文件名、注释 Weaviate） |

同步脚本**已带** `docker pull --platform "${PLATFORM:-linux/amd64}"`；若未设置 `PLATFORM`，默认按 **amd64** 推镜像。

---

## 排障：`exec /bin/bash: exec format error`（常见于 `dify-ssrf`）

含义：容器内二进制架构与 **K8s 节点 CPU** 不一致（例如镜像是 **arm64**，节点是 **amd64**，或相反）。

1. 看节点架构：`kubectl get nodes -o wide`（`ARCH` 列或 `STATUS` 旁）。
2. **节点为 `amd64`**：同步镜像时应使用默认 `PLATFORM=linux/amd64`（或显式 `export PLATFORM=linux/amd64`）后重新 `pull` + `push` **ubuntu-squid**（及同类单架构镜像）；脚本会在每次 pull 后打印 **本地镜像架构** 供核对。
3. **节点为 `arm64`**：执行 `export PLATFORM=linux/arm64` 后重新跑 `mirror-images-to-harbor.sh`（至少重推 `ubuntu/squid` 对应 Harbor tag），再 `kubectl -n dify rollout restart deploy/dify-ssrf`。
4. 若 Harbor 上该 tag 曾被 **错误架构** 推过，需用正确平台 **覆盖推送** 同一 tag，或删 Harbor 上 tag 后重推，并重启 Deployment拉新 manifest。

---

## 常见问题实录（镜像 / 存储 / 插件 / 控制台）

以下为本次 QAS 部署过程中**实际出现过**的问题与结论，便于后人少踩坑。

### 1. 镜像同步脚本 `mirror-images-to-harbor.sh`

| 现象 | 原因 | 处理 |
|------|------|------|
| `arch: unbound variable`（`set -u`） | 旧逻辑里变量/全角括号与 `-u` 冲突 | 使用当前脚本（已改为安全初始化与 `image_arch` 等） |
| `PLATFORM=linux/amd64` 但 `inspect` 仍为 `arm64` | Apple Silicon 上多架构 tag 默认解析到主机架构 | 脚本已 `export DOCKER_DEFAULT_PLATFORM=$PLATFORM`，并可在架构不符时自动 `rmi` + 重拉；仍建议 **`CLEAN=1`** |
| `docker rmi` 报 **container is using** | 本地仍有容器引用该镜像 | `docker ps -a --filter ancestor=<镜像> -q \| xargs docker rm -f` 后再 `rmi`；脚本在 **`CLEAN=1`** 时若删镜像失败会 **WARN**（不中断后续同步） |
| `blob / descriptor ... not found` | Hub 清单与层不一致，或 buildx 独立环境再拉远端失败 | 当前脚本对「缺 Architecture」用 **`docker build --pull=false`** 只消费本机已 pull 的层 |
| `does not provide any platform`（推 Harbor） | 部分镜像 OCI 无 `Architecture` | 同上，本地重封装后再 `push` |
| 同步看似成功但退出时报 **`local_src: unbound variable`** | `main` 内 `local` 未赋初值 + `set -u` | 当前脚本已对 `line` / `local_src` / `harbor_rel` 赋 `""` |

### 2. API：`PrivkeyNotFoundError`（私钥不存在）

- **含义**：解密租户凭据需要 `/app/api/storage/privkeys/<tenant_id>/private.pem`，文件缺失即报错。
- **典型场景**：**PostgreSQL 是旧数据**，但 **`dify-api-storage-pvc` 是新卷**（或曾删 namespace），卷上无 `privkeys`。
- **处理（二选一）**：
  - **有旧环境备份**：把旧实例 **`privkeys/`** 拷回当前 PVC（路径仍为 `/app/api/storage/privkeys/`）。
  - **无备份且可接受重配凭据**：在 **API Pod** 内执行官方重置（会作废已保存的模型密钥，需在界面重新填写）：
    ```bash
    kubectl -n dify exec -it deploy/dify-api -- /app/api/.venv/bin/flask reset-encrypt-key-pair --yes
    # 或：kubectl -n dify exec -it deploy/dify-api -- env MODE=job bash /entrypoint.sh reset-encrypt-key-pair --yes
    ```
  - **说明**：交互 shell 若用 `bash -lc` 可能冲掉 `PATH`，导致 **`flask: command not found`**，请用 **`/app/api/.venv/bin/flask`** 或上面 **`MODE=job`** 方式。

### 3. 控制台：模型供应商图标请求 `400`（如 `.../icon_small/zh_Hans`）

- 多为**图标资源**或前端缓存出的 **URL 异常**（例如路径重复），一般**不影响对话与模型调用**。
- 可先 **强刷**、删除该供应商后重新添加；若仅图标失败可暂忽略，结合 API 日志判断是否另有凭据错误。

### 4. 插件：重装时 `decode/from_identifier` → `400 Bad Request`（plugin-daemon）

- **含义**：API 请求 `http://dify-plugin-daemon:5002/plugin/<tenant>/management/decode/from_identifier?plugin_unique_identifier=...` 时，daemon 需**本地已有对应插件包**才能解码；**包不在缓存/存储里**则返回 400。
- **常见原因**：删除插件或 **新装 plugin-daemon /新 PVC** 后，本地已无该 `plugin_unique_identifier` 的包，却仍走「按 identifier 直接 decode」的安装路径。
- **处理**：
  1. `kubectl -n dify rollout restart deploy/dify-plugin-daemon` 后重试。
  2. 优先从 **Marketplace** 完整走下载安装（让 API 侧触发 `upload_pkg`）；**内网无法访问市场**时，需 **上传 `.difypkg`** 再 **`install/pkg`**，不能指望仅靠旧 identifier 解码。
  3. 排障：`kubectl -n dify logs deploy/dify-plugin-daemon --since=15m`，搜索 `failed to get plugin package`、`decode`、`plugin_unique_identifier`。

---

## 架构（与 Compose 等价）

```mermaid
flowchart TB
  subgraph ingress [入口]
    VS[VirtualServer]
  end
  subgraph app [应用]
    WEB[dify-web]
    API[dify-api]
    WK[dify-worker]
    WB[dify-worker-beat]
    PD[dify-plugin-daemon]
    SB[dify-sandbox]
    SQ[dify-ssrf]
  end
  subgraph data [数据]
    PG[(外部 PostgreSQL)]
    RD[(Redis)]
    PVC[PVC 文件存储]
    W[(可选 Weaviate)]
  end
  VS --> WEB
  VS --> API
  VS --> PD
  WEB --> API
  API --> PG
  API --> RD
  API --> W
  API --> SB
  API --> PD
  WK --> PG
  WK --> RD
  WK --> W
  WB --> PG
  WB --> RD
  SB --> SQ
  API --> SQ
  WK --> SQ
  API --> PVC
  WK --> PVC
```

---

## 运维备忘

- **文件存储**：`/app/api/storage` 必须持久化，否则 `privkeys` 丢失会导致模型凭据解密失败（恢复或 `reset-encrypt-key-pair` 见上文 **常见问题实录**）。
- **Celery**：Worker 须配置 `CELERY_BROKER_URL`、`CELERY_BACKEND=redis`。
- **插件**：`dify-api` 与 `dify-plugin-daemon` 版本需与官方同一发行线；删除/重装插件与 daemon 缓存见 **常见问题实录**。
- 更完整的故障案例可参考原 **`DIFY_DEPLOY_MEMO.md`**（OpenClaw 目录，未迁入本仓库）。

---

## `dify-api` 与 `dify-web` 版本

二者为**不同镜像**（后端 / 前端）；同一 Dify 发行版（如 **1.13.3**）下 **tag 通常一致**。Sandbox、Plugin Daemon 常为**独立版本号**，以官方 compose 为准。
