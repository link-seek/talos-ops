# B 集群（talos-ops）声明式管理方案

> 状态：设计提案（Draft）  
> 范围：B 集群（`talos-ops`）的 Talos OS、Kubernetes、应用、基础设施与灾备  
> 目标：**Git 是唯一真值，所有变更可复现、可审计、可回滚；不再依赖手工 `talosctl` / `kubectl apply`**

---

## 0. 结论（TL;DR）

1. **B 当前的 70 分钟重启不是 ops-oc 的 bug**：CP 的 `ext-tailscale` 因缺少 `ExtensionServiceConfig` 永远 `Waiting`，`startAllServices` 无法完成，Talos `BootTimeout=70m` 到点重启；同节点所有 Pod（coredns/flannel/kube-proxy/ops-oc）一起重启。
2. B 仓现在**不是声明式**：`clusters/ops` 只有 README，没有 Flux；`apps/` 是手工 `kubectl apply`；`talos/patches` 缺 tailscale 配置；`gen-configs.sh` 不可在 CI 跑（缺 secrets 输入）；没有 `talos-config-check/apply/verify/upgrade/rebuild` 流水线。
3. 推荐方案：**CI 驱动的 `talosctl` 声明式管线 + Flux OCI GitOps**（沿用 A 仓已验证的模式），不引入 Omni/CAPI 作为 B 的依赖。
4. 配置生成遵循社区最佳实践：**只存输入（version、schematic、secrets bundle、patches、nodes），不存生成的 machine config**；每次 CI 现生成、现校验、现 dry-run。
5. **B 是跨云（华为 cn-north-9 CP + OCI ap-tokyo-1 edge）**：KubeSpan 走公网数据面，**Tailscale 保留并统一两台节点**，用于机器/运维网络；edge 也必须换到带 tailscale 的 schematic，不能停留在 vanilla。
6. 立即动作（Phase 0）：给 CP 补一个最小 `ExtensionServiceConfig`（`--mode=no-reboot`），先止血；随后按本方案把补丁、渲染链、CI 门禁和 Flux 全部落仓。

---

## 1. 现状与证据（2026-12-09）

### 1.1 故障证据

- `dashboard.log` 每次启动间隔恒定 **70m28s**：
  `14:14:03 → 15:24:31 → 16:34:59 → … → 00:48:12`
- CP `machinestatus.stage = booting`，`startAllServices` 每 15s 报：
  `service "ext-tailscale" to be up/finished`
- `talosctl get extensionserviceconfigs` 为空；`ext-tailscale` 状态 `Waiting for extension service config`
- Talos 常量 `BootTimeout = 70 * time.Minute`：启动任务 70 分钟未完成即重启
- 同节点 Pod 重启次数：`coredns 29`、`kube-flannel 29`、`kube-proxy 29`、`ops-oc 21`；ops-oc 的 `exitCode=255 / reason=Unknown` 是节点重启时被连带杀掉，不是 OOM
- edge 节点 `machinestatus.stage = running`，无 `ext-tailscale` 服务；`build-oci-amd64.yml` 使用的是 **vanilla schematic**（`376567...`），所以 edge 稳定

### 1.2 仓库/运行时漂移

| 项 | 现状 | 问题 |
|---|---|---|
| Flux | `clusters/ops` 只有 README，集群内无 `flux-system` | `apps/` 是手工 apply，Git 不是真值 |
| ops-oc 运行时 | 手工加了 `envFrom`、`LITELLM_API_KEY`、OCI env | 仓库里的 `deployment.yaml` 没有这些字段，重建即回退 |
| tailscale | `schematic.yaml` 含 tailscale，CP 已安装；无 `ExtensionServiceConfig` | 启动阻塞 → 70m 重启 |
| edge | 使用 vanilla schematic，无 tailscale | **跨云机器网络缺一半**；必须换到与 CP 同一 tailscale schematic（这是 Phase 1 的硬项） |
| 文档 | README 写 edge `10.0.0.4 / 168.110.36.240`，`nodes.yaml` 是 `10.0.0.3 / 155.248.188.63` | 文档与声明不一致 |
| 节点补丁 | `patches/nodes/talos-ops-cp-01.yaml` 写 `192.168.0.0/24 / cn-north-4`，实际 `192.168.1.0/24 / cn-north-9` | 未被 `gen-configs.sh` 使用，但留在仓里易误用 |
| 密钥 | B 仓有 admin/deploy kubeconfig；org `TS_API_KEY`（visibility=all）已可用；仍缺 `SOPS_AGE_KEY`、`TALOS_SECRETS_B64`、`TALOS_READER_CONFIG_B64` | 声明式管线仍缺 Talos secrets/reader |
| 备份 | 无 etcd 快照 CronJob、无恢复演练 | 单 CP 无异地恢复证据 |
| 准入 | 无 Flux/Kyverno/策略门 | 工作负载无统一基线 |

---

## 2. 设计原则

1. **Git 是唯一真值**：节点清单、版本、schematic、patch、应用 manifest、基础设施全部在仓里；线上只接受流水线/Flux 对账。
2. **只存输入，不存产物**：不把 `out/cp.yaml` 提交进 git；每次从 `version + schematic + secrets + patches + nodes` 生成。
3. **Talos 与 K8s 分层**：Talos OS/配置走 CI（`talosctl`）；K8s 工作负载走 Flux（OCI 制品）；两者互不越权。
4. **无 SSH、API 优先**：Talos 只有 `:50000`/`:6443`，所有操作走 `talosctl`/`kubectl`，不引入 SSH 依赖。
5. **默认只读、写操作双闸门**：诊断用 reader；apply/upgrade/rebuild/peer-key 必须 GitHub Environment + required reviewers + confirm。
6. **启动可观测**：健康不只看 Kubelet Ready，必须看 `machinestatus.stage=running`、扩展服务 `Running`、KubeSpan peer `up`。
7. **最小化启动依赖**：boot 路径里的扩展必须有完整 `ExtensionServiceConfig` 和 CI 断言；没有明确收益的扩展不装。
8. **单点也要可重建**：单 CP 可接受，但必须有 etcd 快照、PKI/密钥离线副本、30 分钟重建 runbook 和定期演练。
9. **变更即 PR**：`.github/workflows/**` 与 `talos/**` 加 CODEOWNERS；禁止直推 main。
10. **故障可回滚**：Talos 升级用 A/B 镜像 + `rollback`；配置用 `--mode=try`（5 分钟不健康自动回滚）；应用用 Flux revert。

---

## 3. 目标分层

```
┌─────────────────────────────────────────────────────────────┐
│ 5. 应用层   ops-oc / gateway / traefik / 未来业务            │
│    Flux OCI GitOps（SWR 制品，Gitless GitOps）               │
├─────────────────────────────────────────────────────────────┤
│ 4. K8s 平台层  CNI / CoreDNS / metrics / Kyverno / ingress    │
│    Flux Kustomization（按需，保持 lifeboat 最小集）           │
├─────────────────────────────────────────────────────────────┤
│ 3. Talos OS 层  version / schematic / patches / 扩展配置      │
│    GitHub Actions + talosctl（render → validate → plan →     │
│    apply → verify；environment 人工闸门）                     │
├─────────────────────────────────────────────────────────────┤
│ 2. 基础设施层  VPC / SG / EIP / ECS / OCI / DNS / Tunnel      │
│    Terraform/OpenTofu（plan 人工确认，state 加密后端）        │
├─────────────────────────────────────────────────────────────┤
│ 1. 真值层  Git: talos/ + clusters/ops/ + apps/ + iac/        │
└─────────────────────────────────────────────────────────────┘
```

**边界**：Flux 不管理 Talos OS（它运行在 OS 之上）；`talosctl` 不管理 K8s 业务对象（除 bootstrap/health）。

### 3.1 网络平面（跨云）

| 平面 | 承载 | 端点 | 依赖 |
|---|---|---|---|
| **KubeSpan** | K8s 节点间 Pod/Service 数据面 | 华为 `121.37.127.185:51820` ↔ OCI `155.248.188.63:51820`（公网 UDP） | Talos 内置，**不依赖 Tailscale** |
| **Tailscale** | 统一机器/运维网络（CP、edge、A/B、你的终端） | 每节点 tailnet IP；`tag:hw`/`tag:oci`（按服务商）；`--accept-dns=false` | `ext-tailscale` + `ExtensionServiceConfig` + 现签 auth key |
| **Cloudflare Tunnel** | `ops-oc.xieyucheng.top` HTTP 入口 | edge Traefik → ops-oc Service | 独立于 CP API（但 ops-oc Pod 在 CP 上） |

结论：**Tailscale 保留且两台都装**，它只承载“机器网络”，不替代 KubeSpan 数据面；KubeSpan 也不替代 Tailscale 的跨云运维可达性。

### 3.2 Tailscale 命名（沿用 `docs/tailnet-naming.md` / `docs/node-naming.md`）

规范：`<集群>-<云>-<区域>-<角色><序号>`。B 的集群名是 `talos-ops`，**不再用 `lb` 这种功能前缀**；名字本身就是集群身份 + 服务商 + 区域 + 角色。**名字里必须能看出集群、区域和服务商**：

| 节点 | 实际位置 | tailnet 名 | 标签 |
|---|---|---|---|
| B CP | 华为 cn-north-9（hw69，192.168.1.69） | `ops-hw-cn9-cp1` | `tag:hw` |
| B edge | OCI ap-tokyo-1 实例 `vm-proxy`（10.0.0.3 / 155.248.188.63） | `ops-oci-tky-edge1` | `tag:oci` |

A 集群未来是**生产集群**，机器名不再带 `poc`。正式集群名用 **`prod`**，机器名格式是 `prod-hw-cn9-cp1` / `prod-oci-tky-wk1`；不要再用 `poc` 或 `talos-prod` 作为机器名前缀。`talos-poc` 只是历史仓名。A 已经在跑，现有节点保留旧名，先加 `ops.link-seek/display-name` 注解，等重建/维护窗口再改，避免 etcd member/Longhorn 对象牵连。

- `TS_HOSTNAME` 从 `talos/nodes.yaml` 的 `tailscale_hostname` 注入，禁止两台同名。
- **一台机器一个设备**：重装/清 state 会产生新设备，必须删旧设备；改名救不了重复设备。
- `TS_AUTH_ONCE=true` 是稳态（有 state 不重复登录）；**改 `TS_HOSTNAME`/首次注册时**临时用 `TS_AUTH_ONCE=false` + 现签 key，`restart ext-tailscale` 让新名字生效，改完回到 `true`。
- `mesh-hw-69` 是**旧宿主 mesh**设备（不是 Talos 扩展），已离线；新的 Talos 扩展设备是 `ops-hw-cn9-cp1`，不要混。
- B edge 是 OCI 实例 `vm-proxy`（10.0.0.3 / 155.248.188.63），升级到 tailscale schematic 后新设备是 `ops-oci-tky-edge1`；旧的 `mesh-oci-proxy` 是 **A litellm egress 目标**，先别删。

### 3.3 tailnet 盘点（2026-12-09，`ts-acl-apply verify` + `ts-cleanup` dry-run）

当前 21 台设备，分四类：

| 类别 | 设备（IP / 状态 / tag） | 动作 |
|---|---|---|
| **在用 A 节点** | `talos-poc-cp` 100.103.138.13 online `tag:oci`；`talos-hw21` 100.87.204.63 online `tag:oci`；`talos-poc-worker` 100.99.14.109 online `tag:oci`；`talos-ali-sz` 100.126.150.106 online `tag:oci`；`talos-dxp-hrb` 100.71.71.93 online `tag:oci`；`talos-edk-lpt` 100.78.139.91 online `tag:oci` | **保留；修正 tag**：`talos-poc-cp`/`talos-hw21` → `tag:hw`；`talos-ali-sz` → `tag:ali`；其余保持 `tag:oci` |
| **在用 B CP** | `ops-hw-cn9-cp1` 100.72.209.31 online `tag:hw` | 保留（2026-12-09 03:41 现签 key 登录成功） |
| **在用个人设备** | `mesh-xyc-pc` 100.69.220.112 online；`mesh-yx-wsl` 100.114.10.121 online | 保留 |
| **退网垃圾（待删）** | `talos-poc-cp` 100.127.163.22 offline；`talos-hw21` 100.92.157.97 offline；`talos-ali-sz` 100.74.132.63 offline；`talos-dxp-hrb` 100.124.44.25 offline；`talos-edk-lpt` 100.67.113.71 offline；`mesh-hw-21` 100.100.246.95 offline；`mesh-hw-41` 100.73.182.4 offline；`mesh-hw-69` 100.93.119.21 offline；`mesh-ali-gz` 100.85.128.116 offline | **删除**（逐个 `ts-acl-apply mode=delete-device`，只删离线；删前确认 IP 不在用） |
| **暂缓删除（A 依赖，latent）** | `mesh-oci-proxy` 100.73.221.121 offline | **先别删**：A 的 `litellm-prod` `HTTPS_PROXY` 仍指向它；但 litellm 24h 内 0 次模型请求（仅健康检查），属闲置依赖；确认退役或修好后再删 |
| **个人设备（用户定）** | `mesh-yx-mac` 100.78.144.89 offline；`nova 12 Ultra 星耀版` 100.103.174.2 offline | 用户决定，不擅自删 |

清理顺序（避免把 ACL 的 `tag:hw` 清空）：

0. **先确认 A 的 litellm 去留**：A `litellm-prod` 目前 `HTTPS_PROXY=http://100.73.221.121:3128`（旧 `mesh-oci-proxy`，离线），但 24h 日志只有 5760 次健康检查、**0 次模型请求**；A 当前真正在用的是 `opencode-go-policy`。若确认 litellm 退役，可直接删 `mesh-oci-proxy`；若要保留，先在 A 侧换成自己的代理。
1. 再删**同名重复**的离线旧注册（`talos-poc-cp`/`talos-hw21`/`talos-ali-sz`/`talos-dxp-hrb`/`talos-edk-lpt` 的 offline IP），让 hostname 唯一；
2. 把在线 A 节点 retag 到 `tag:hw`/`tag:ali`/`tag:oci`；
3. 再删旧宿主 mesh（`mesh-hw-21/41/69`、`mesh-ali-gz`）；`mesh-oci-proxy` 等 A egress 修好后再删；
4. B CP 已按 `ops-hw-cn9-cp1`（`tag:hw`）注册；edge 待重装/升级到统一 schematic 后按 `ops-oci-tky-edge1`（`tag:oci`）注册。

> 现状的 `tag:hw` 仍在旧 `mesh-*` 宿主设备上；B CP 已先补上 `tag:hw`，所以后续删除旧 mesh 不会让 ACL 的 `tag:hw` 为空。A 节点的 retag 仍建议先删同名离线旧注册再执行。
> **跨集群依赖（已核实为 latent）**：OCI 实例 `vm-proxy`（10.0.0.3 / 155.248.188.63）现在就是 B edge `talos-ops-edge-01`；A 的旧 K3S egress 已退役。A `litellm-prod` 的 `HTTPS_PROXY` 仍写死 `100.73.221.121:3128`（旧 `mesh-oci-proxy`，离线），但 litellm 24h **0 次模型请求**，当前 A 的活跃模型网关是 `opencode-go-policy`。另：A `opencode-team` 的 `LITELLM_BASE_URL` 仍是旧 tailnet `http://100.127.163.22:4000`（已离线），属 A 侧遗留配置；如该实例要用模型，需要单独修。B edge 重装不会影响 A 的活跃模型流量，但 `mesh-oci-proxy` 在确认 litellm 去留前先保留。
> 2026-12-09 03:41 实测：`ops-hw-cn9-cp1` online、`ext-tailscale Running`、`machinestatus.stage=running`，uptime 已跨过 70 分钟且未重启。
> `ts-cleanup` 的 `NEVER` 列表还保护着 `mesh-hw-21/41/ali-gz`，需要同步改成“只保护在用设备”，否则它们永远不会被清。

---

## 4. 仓库结构（建议）

```text
talos-ops/
├── talos/
│   ├── version                    # Talos 版本单一来源（v1.14.7）
│   ├── kubernetes-version         # K8s 版本单一来源（v1.37.1）
│   ├── schematic.yaml             # Image Factory schematic（扩展/kernel args）
│   ├── schematic-id               # 内容哈希，CI 校验与镜像 pin
│   ├── nodes.yaml                 # 节点清单（name/role/address/public_ip/disk/cidr/endpoint）
│   ├── secrets.sops.yaml          # Talos secrets bundle（SOPS/age 加密；不进日志）
│   ├── patches/
│   │   ├── common.yaml            # resolvers / registry mirrors / network
│   │   ├── installer.yaml         # install image / disk / wipe
│   │   ├── kubespan-l1.yaml       # KubeSpan 纯公网端点
│   │   ├── extension-tailscale.yaml  # 跨云机器网络，必须有完整 env
│   │   ├── cp-node.yaml           # CP 角色
│   │   ├── edge-node.yaml         # worker 角色
│   │   └── nodes/<name>.yaml      # 真正的 per-node 覆盖（可选）
│   └── scripts/
│       ├── render-configs.sh      # gen secrets + gen config + patches
│       ├── check-config.py        # 静态断言（启动可完成性）
│       ├── plan.sh                # dry-run diff
│       └── verify.sh              # 漂移/健康/启动阶段
├── clusters/ops/
│   ├── flux-system/               # OCIRepository + Kustomizations
│   ├── apps.yaml                  # 应用 Kustomization 入口
│   └── README.md                  # 本集群 Flux 对账说明
├── apps/
│   ├── namespaces.yaml
│   ├── ops-oc/                    # Deployment/Service/Ingress/PVC/Secret 引用
│   ├── gateway/                   # go-policy / opendesign-policy
│   └── traefik/                   # 入口
├── iac/
│   ├── terraform/huawei/          # VPC/SG/EIP/ECS
│   ├── terraform/oci/             # edge 实例/卷
│   └── terraform/cloudflare/      # DNS / Tunnel
├── docs/
│   ├── architecture.md            # 本文件
│   ├── runbooks/rebuild.md
│   ├── runbooks/restore.md
│   └── runbooks/peer-keys.md
└── .github/workflows/
    ├── talos-config-check.yml     # PR：render + validate + 静态断言（不连集群）
    ├── talos-plan.yml             # PR/dispatch：dry-run diff（只读）
    ├── talos-apply.yml            # dispatch：apply（environment 闸门）
    ├── talos-verify.yml           # schedule：漂移 + 健康 + 启动阶段
    ├── talos-upgrade.yml          # dispatch：串行升级 + etcd 快照
    ├── talos-rebuild.yml          # dispatch：reset + apply + bootstrap
    ├── talos-node-stats.yml       # schedule：CPU/内存/etcd/扩展
    ├── etcd-backup.yml            # schedule：快照 → OBS，age 加密
    ├── restore-drill.yml          # dispatch：离线恢复演练
    ├── flux-artifact.yml          # push main：打包 OCI → SWR
    ├── peer-keys-export.yml       # dispatch：A/B 互持密钥同步（闸门）
    ├── kubeconform.yml            # PR：K8s manifest schema
    └── secret-hygiene.yml         # PR：密钥卫生/明文扫描
```

**删除/收敛**：
- 删掉或接入 `talos/patches/nodes/talos-ops-cp-01.yaml`，避免与 `cp-node.yaml` 冲突；per-node 只保留一份真值。
- `build-oci-amd64.yml` 的 vanilla schematic 与 CP 的 `4a0d65c...` 必须统一为**带 tailscale 的同一 schematic**；B 是跨云的，不允许 edge 留在 vanilla，否则机器网络只有 CP 一半。

---

## 5. 配置生成链（只存输入）

参考 Talos 官方讨论 #10612：**不要提交生成的 machine config，提交生成它的输入**。

```bash
# 输入：talos/version + talos/secrets.sops.yaml + talos/patches/* + talos/nodes.yaml
talosctl gen config talos-ops https://192.168.1.69:6443 \
  --with-secrets out/secrets.yaml \
  --talos-version "$(cat talos/version)" \
  --kubernetes-version "$(cat talos/kubernetes-version)" \
  --install-image "factory.talos.dev/metal-installer/$(cat talos/schematic-id):$(cat talos/version)" \
  --config-patch @talos/patches/common.yaml \
  --config-patch @talos/patches/installer.yaml \
  --config-patch @talos/patches/kubespan-l1.yaml \
  --config-patch @talos/patches/extension-tailscale.yaml \  # 跨云机器网络，必需
  --config-patch-control-plane @talos/patches/cp-endpoint.yaml \
  --config-patch-control-plane @talos/patches/cp-node.yaml \
  --output-types controlplane --output out/cp.yaml
```

**硬规则**：
- `talosctl` 版本必须与 `talos/version` 一致；`talosctl version --client` 进 CI 断言。
- `machine.install.image` 必须等于 `factory.talos.dev/metal-installer/<schematic-id>:<version>`；否则升级会静默丢扩展（A 仓 `docs/talos-codify.md` 已踩过）。
- `schematic.yaml` 内容哈希必须等于 `schematic-id`；CI 用 `curl -X POST https://factory.talos.dev/schematics` 或本地哈希校验。
- `TS_API_KEY` 是 **org 级 secret（visibility=all）**，B 仓可直接用，**不需要复制**；`TS_AUTHKEY` 在 apply/rebuild 时**现签**，不落仓；`TS_HOSTNAME` 来自 `nodes.yaml`。

**启动可完成性断言（`check-config.py`）**：
1. 每台节点有且仅有一个 `HostnameConfig`、`KubeNodeConfig`、`ResolverConfig`、`KubeSpanConfig`。
2. **schematic 里每个 system extension 都必须有对应 `ExtensionServiceConfig`**（tailscale 是本次事故的直接原因）。
3. `nodeIP.validSubnets` 与 `nodes.yaml` 的 `node_cidr` 一致。
4. `certSANs` 包含节点私网 IP、公网 IP、tailnet CIDR。
5. `machine.install.image` 与 schematic/version 一致。
6. `talosctl validate --config ... --mode metal --strict` 通过。
7. 无重复/冲突的 document（例如两份 `KubeNodeConfig`）。

**Tailscale 配置模板（跨云机器网络，必需）**：

```yaml
apiVersion: v1alpha1
kind: ExtensionServiceConfig
name: tailscale
environment:
  - TS_AUTHKEY=${TS_AUTHKEY}       # CI 现签，短有效期（如 1h）；首次登录用
  - TS_HOSTNAME=${TS_HOSTNAME}     # 来自 nodes.yaml，如 ops-hw-cn9-cp1
  - TS_AUTH_ONCE=true              # 有 state 时不再登录；重建时现签新 key
  - TS_EXTRA_ARGS=--accept-dns=false
  - TS_STATE_DIR=/var/lib/tailscale # 持久状态，重启不重新登录
```

要点：
- **只要这个 document 存在，`ext-tailscale` 就会启动**，`startAllServices` 能完成，70 分钟 BootTimeout 不再触发；auth 是否成功是第二个独立问题。
- `TS_AUTHKEY` 失效/过期时：已有 `TS_STATE_DIR` 的设备不受影响；重建/state 丢失时由 `talos-rebuild` 用 org `TS_API_KEY` 重新现签。`talos-verify` 报“机器网络未登录”，但不应再导致整机重启。
- 每台节点的 `TS_HOSTNAME` 必须来自 `nodes.yaml`，禁止两台同名设备（Tailscale 的“一机一设备”铁律）。

**CI 现签 auth key（不落仓）**：

```bash
KEY="$(curl -sS -m 30 -X POST https://api.tailscale.com/api/v2/tailnet/-/keys \
  -H "Authorization: Bearer $(printf '%s' "$TS_API_KEY" | tr -d '\r\n ')" \
  -H 'Content-Type: application/json' \
  -d '{"capabilities":{"devices":{"create":{"reusable":true,"ephemeral":false,"preauthorized":true,"tags":["tag:hw"]}}},"expirySeconds":3600}' \
  | python3 -c 'import json,sys;print(json.load(sys.stdin).get("key",""))')"
[ -n "$KEY" ] || { echo "FAIL: mint tailscale key"; exit 1; }
echo "::add-mask::$KEY"
export TS_AUTHKEY="$KEY"
./talos/scripts/gen-configs.sh
```

- `reusable:true` 允许一次 key 在有效期内注册多台；`ephemeral:false` 让节点设备持久；`preauthorized:true` 免管理员批准；`tags` 按节点服务商选 `tag:hw`（华为）或 `tag:oci`（OCI），**没有 `tag:lifeboat` 这类功能 tag**。
- key 有效期 1h，只用于首次登录/重建；设备登录后靠 `TS_STATE_DIR` 持久状态，不在每次重启重新签。
- `TS_API_KEY` 是 org secret（all），B 仓直接用；apply/rebuild job 仍走 `nodes-prod` environment 人工闸门。日志里只出现 masked 后的 key，rendered config 用完即删。

---

## 6. CI/CD 工作流（建议）

| 工作流 | 触发 | 权限/密钥 | 动作 | 失败策略 |
|---|---|---|---|---|
| `talos-config-check` | PR `talos/**` | `SOPS_AGE_KEY`；无集群访问 | render + validate + `check-config.py` | 阻断合并 |
| `talos-plan` | PR / dispatch | `TALOS_READER_CONFIG_B64`（只读） | 对每台 `apply-config --dry-run`，PR 评论 diff | 有 drift 标红，不阻断（除非 main） |
| `talos-apply` | dispatch | `TALOSCONFIG_B64` + `nodes-prod` environment | 逐台 `apply-config --mode=try/staged/no-reboot`，等 `stage=running` + `health` | `try` 5 分钟不健康自动回滚；失败停 |
| `talos-verify` | cron 6h | `TALOSCONFIG_B64`（只读/reader 优先） | `dry-run` 必须 No changes；`health`；`stage=running`；`ext-tailscale Running`；`KubeSpan up`；`etcd members` 健康 | 失败发邮件/告警 |
| `talos-upgrade` | dispatch | `TALOSCONFIG_B64` + environment | 逐台：etcd 快照 → `upgrade --wait` → `health`；`--max-parallel=1` | 失败停 + 保留快照 |
| `talos-rebuild` | dispatch + confirm | `TALOSCONFIG_B64` + environment | `reset` → `apply-config`（maintenance）→ `bootstrap` → `health` → Flux | confirm 短语 + 快照前置 |
| `talos-node-stats` | cron 1h | reader | CPU/内存/load/etcd/扩展/启动阶段 | 超阈值告警 |
| `etcd-backup` | cron 6h | `os:etcd:backup` 专用身份 | `etcd snapshot` → age 加密 → OBS/S3；校验 sha256 | 失败告警 |
| `restore-drill` | dispatch | 只碰 scratch | 快照 → `etcdutl` 恢复 → 读回 namespace/key | 月度演练 |
| `flux-artifact` | push main | SWR 凭据 | 仓打包 OCI → SWR；Flux 拉取 | 失败阻断发布 |
| `peer-keys-export` | dispatch | peer token + environment | A/B admin 密钥互持/轮换；不打印 | 人工闸门 |

**环境闸门**：`nodes-prod` 配 required reviewers；`talos-apply/upgrade/rebuild/peer-keys` 必须走该 environment。`.github/workflows/**` 与 `talos/**` 加 CODEOWNERS。

**计划（plan）阶段的只读身份**：优先使用 `os:reader`；若 `apply-config --dry-run` 需要更高权限，则把 plan 放到 `nodes-prod` environment 下，并只允许 `dry-run`（无 apply 步骤）。

---

## 7. 密钥模型

| 密钥 | 存放 | 用途 | 约束 |
|---|---|---|---|
| `talos/secrets.sops.yaml` | Git（SOPS/age 加密） | Talos CA/token/bootstrap | 明文只在 CI 临时目录；用完删 |
| `SOPS_AGE_KEY` | GitHub Environment Secret + 离线冷备 | 解密 secrets bundle | 不进仓、不进日志 |
| `TALOSCONFIG_B64`（admin） | GitHub Environment Secret | apply/upgrade/rebuild | 只在闸门 Job；不挂 Pod |
| `TALOS_READER_CONFIG_B64` | GitHub Secret | 诊断/verify/stats | `os:reader`，只读 |
| `KUBECONFIG_ADMIN_B64` | GitHub Environment Secret | bootstrap/Flux/break-glass | 只在闸门 Job |
| `KUBECONFIG_DEPLOY_B64` | K8s Secret（由 Environment 注入） | ops-oc 日常本 ns 写 + 全局读 | 挂 `/root/.kube/config`，非 admin |
| `TS_API_KEY`（org Tailscale API token） | GitHub **org** secret（visibility=all） | apply/rebuild 时现签 device auth key | B 仓直接用，无需复制；只在闸门 Job 使用，不打印 |
| `TS_AUTHKEY`（现签） | 只在 CI 内存/rendered config | 首次登录/重建 | 短有效期（1h）；masked；用完即弃 |
| 云 AK/SK | GitHub Secrets | Terraform/ECS/OCI | 最小权限；优先 OIDC（若云支持） |
| 应用 Secret | Infisical/External Secrets | ops-oc/gateway 运行时 | 不进 git；不写日志 |

**互持模型**：
- A 持 `B_TALOSCONFIG_ADMIN` + `B_KUBECONFIG_ADMIN`；B 持 `A_TALOSCONFIG_ADMIN` + `A_KUBECONFIG_ADMIN`。
- 只存 GitHub Secrets（冷备）；救命时起一次性 Job 挂载，用完即删；**永不进 ops-oc 常态 Pod**。
- 轮换：`peer-keys-export` 每季度/重建后执行；轮换后跑一次 `verify`。

**ops-oc 权限**：
- 日常：`KUBECONFIG_DEPLOY_B64`（`ops-oc` ns 写 + 全局只读）。
- 诊断：`TALOS_READER_CONFIG_B64`（`os:reader`），只读。
- 无 admin、无 `talosconfig` admin。

---

## 8. 漂移、健康与启动门禁

### 8.1 `talos-verify` 检查项

- `talosctl apply-config --dry-run --file out/<node>.yaml` → **No changes**
- `talosctl health --wait-timeout 5m`
- `talosctl get machinestatus -o yaml` → `stage: running`
- `talosctl service ext-tailscale` → `Running`；`/var/lib/tailscale/tailscaled.state` 的 `BackendState=Running`（跨云机器网络在线）
- `talosctl get kubespanpeerstatuses` → `up`
- `talosctl etcd members`（CP）→ 成员数与预期一致
- `kubectl get nodes` → 全部 `Ready`
- `kubectl get pods -A` → 非 `Running/Completed` 为 0（允许白名单）
- `machine.install.image` / schematic / `certSANs` / `nodeIP` 与仓一致

### 8.2 启动阶段告警（本次事故的“防再发”）

- 每 15 分钟采样 `machinestatus.stage`；连续 2 次不是 `running` → 告警。
- 每 15 分钟采样 `ext-tailscale`/其他扩展状态；`Waiting` 超过 5 分钟 → 告警。
- 节点 uptime < 15 分钟且重启次数增长 → 告警“疑似重启循环”。
- `ops-oc` 连续 24h `RESTARTS` 增长 → 告警。

### 8.3 变更前静态门禁

- `check-config.py` 的“扩展配置完整性”是硬门禁；没有 `ExtensionServiceConfig` 的扩展直接阻断 PR。
- `machine.install.image` 与 schematic 一致性是硬门禁。
- `talosctl validate --strict` 是硬门禁。

### 8.4 可选：一次性启动冒烟

- 在 PR 的 `talos-config-check` 里用 **QEMU/`talosctl cluster create`** 起一个 disposable 节点，套用同一份 rendered config，断言：
  - `machinestatus.stage=running` ≤ 5m
  - 所有扩展 `Running`
  - `talosctl health` OK
- 成本较高，建议只对 `talos/**` 关键变更或 nightly 跑；跑在 GitHub ephemeral runner，不落生产节点。

---

## 9. 升级、回滚与灾备

### 9.1 升级

- 单一来源：`talos/version`、`kubernetes-version`、`schematic-id`；Renovate/Dependabot 提 PR。
- 串行：`--max-parallel=1`；CP 逐台；每次升级前 `etcd snapshot`。
- `talosctl upgrade --image factory.talos.dev/metal-installer/<schematic-id>:<version> --wait`。
- Talos 升级是 A/B 镜像；失败可 `talosctl rollback`；K8s 升级单独用 `talosctl upgrade-k8s`（不要和 OS 升级混在一个 PR）。
- **单 CP（B 的既定口径，2026-12-09 决定不上 3 节点）**：升级窗口内 API 必然中断，必须公告 + etcd 快照 + 选 A 空闲窗口；不做 3 CP 滚动升级。

### 9.2 灾备

- **etcd 快照**：每 6h，`talosctl etcd snapshot`，age 加密，上传 OBS/S3，保留 30 天；校验 sha256。
- **PKI/密钥**：etcd 快照**不等于**完整恢复；必须另有 Talos secrets bundle、admin kubeconfig/talosconfig、age 私钥的离线副本（1Password/Bitwarden/离线介质）。
- **应用数据**：PV/PVC 数据由应用方备份；etcd 恢复只恢复对象，不恢复卷数据。
- **恢复路径**：`talosctl reset` → maintenance → `talosctl bootstrap --recover-from=<snapshot>` → apply configs → Flux → 验证。**禁止空 bootstrap**。
- **演练**：`restore-drill` 月度；记录 RTO/RPO；`rebuild` 季度。
- **互持**：A/B 交叉冷备；B 挂了 A 可用 B 的 admin 重建；A 挂了 B 可用 A 的 admin 救。

### 9.3 回滚

- 配置：`--mode=try` 自动回滚；或 `apply-config` 回上一个 commit 的 rendered config。
- 应用：Flux revert + reconcile；`git revert` 即回滚。
- OS：`talosctl rollback` 或 `upgrade` 回旧 image。

---

## 10. 节点生命周期

| 场景 | 流程 |
|---|---|
| 新节点 | 改 `nodes.yaml` → PR → `talos-config-check` → Terraform 建机 → `apply-config --insecure`（maintenance）→ `bootstrap`（仅首 CP）→ 加入 → `talos-verify` |
| 换 IP | 改 `nodes.yaml` public_ip + `KubeSpanEndpointsConfig` → PR → apply `--mode=no-reboot` → 验 KubeSpan up |
| 重装 | `talos-rebuild`（confirm + 快照 + reset + apply + bootstrap） |
| 下线 | `talos-teardown`（drain + reset + Terraform destroy；先确认数据/密钥已备份） |
| 扩 CP | **B 不做跨云多 CP**；若未来真要 HA，只在华为同 VPC 加奇数成员（3/5），绝不允许跨云 etcd quorum |
| 缩 CP | 先从 etcd 移除成员 → reset → Terraform destroy；保持奇数 |

**HA 口径（2026-12-09 决定：不上 3 节点；两台宿主机跨云）**：

- B 是**单 CP 非 HA**；任何 CP 故障/升级/重启都会导致 API 中断，这是明确接受的风险。
- **不要跨云做 3 CP**：etcd quorum 压在跨境链路（~180ms、10–20% 丢包）上，比单 CP 更危险。未来若真要 HA，新增 CP 必须放**华为同 VPC**（低延迟），edge 继续只做 worker。
- 单 CP 的补偿：
  1. etcd 快照 **1h** 一次 + age 加密 + OBS/S3（单 CP 的 RPO 不能按 6h 放）；
  2. Talos secrets bundle / PKI / admin kubeconfig 的离线副本；
  3. `talos-rebuild` 自动化，RTO ≤ 30m；
  4. A 持 B admin，B 挂了由 A 重建；B 持 A admin，A 挂了由 B 救；
  5. 季度重建演练 + 月度恢复演练。
- **edge 必须装 tailscale**（统一机器网络），但不参与 etcd。

---

## 11. 应用层 GitOps（Flux）

- **Gitless GitOps**（沿用 A/K3S 模式）：main push → `flux-artifact.yml` 打包 OCI → SWR `talos-ops-manifests`；集群 `OCIRepository` 拉取；`Kustomization` 对账。
- **bootstrap**：`flux install` + `OCIRepository` + `apps.yaml`；一次性 Job 从 GitHub Environment 注入 `SWR` 凭据和 `sops-age`。
- **迁移顺序**：
  1. 用 `kubectl get -o yaml` 导出线上 `ops-oc/gateway/traefik` 实际对象；
  2. 与仓里的 `apps/` diff，把手工字段（`envFrom`、`LITELLM_API_KEY`、OCI env、PVC、kubeconfig mount）补进仓；
  3. 先 `flux` 对账到 `ops-oc` ns（不碰 gateway/traefik），确认无回退；
  4. 再接管 gateway/traefik；每步 `kubectl diff`/`flux reconcile` + 验证。
- **ops-oc**：
  - 挂 `KUBECONFIG_DEPLOY_B64` 生成的 Secret 到 `/root/.kube/config`（本 ns 写 + 全局读）。
  - 不挂 admin；诊断走 reader talosconfig。
  - 状态：优先 PVC（若后续上 Longhorn/OCI 块存储）；当前可 hostPath + 定期 OBS 同步，但要在 runbook 写明节点重建会丢本地状态。
  - 资源：limit 3Gi 偏紧，建议 6Gi；加 `startupProbe`（opencode 启动慢）；`readinessProbe` 保留；不要加 liveness（避免误杀）。
- **命名空间/策略**：`ops-oc`、`gateway`、`kube-system`；Kyverno 基线（disallow privileged、require limits、image digest）可作为 Phase 3，不阻塞 lifeboat 上线。

---

## 12. 基础设施与镜像

- **Terraform/OpenTofu**：
  - Huawei：VPC/SG/EIP/ECS（CP/未来 CP2/CP3）；导入现有资源，`lifecycle.ignore_changes` 处理 known-after-apply。
  - OCI：edge 实例/卷/镜像；`build-oci-amd64.yml` 负责 Image Factory → OCI 自定义镜像。
  - Cloudflare：`ops-oc.xieyucheng.top` DNS/Tunnel；单一源，修掉 README 与 `nodes.yaml` 的 IP 漂移。
  - state：加密后端（OBS/S3）+ locking；plan 在 PR，apply 在 environment。
- **Image Factory**：
  - `schematic.yaml` 内容哈希 = `schematic-id`；**CP 和 edge 必须使用同一 schematic（含 tailscale）**，否则跨云机器网络只有一半。
  - `build-oci-amd64.yml` 的 `SCHEMATIC` 改为 `$(cat talos/schematic-id)`（当前是 vanilla `376567...`）；edge 重新镜像/升级到该 installer 后才会出现在 tailnet。
  - 升级 installer image 必须带 schematic；否则扩展丢失（A 仓已踩）。
  - 扩展最小化：**每个装进 schematic 的扩展都必须有完整 `ExtensionServiceConfig` 和 CI 断言**；tailscale 是跨云统一机器网络，不是可删项。

---

## 13. 观测与告警

- **最小集**（不引入 Prometheus 栈）：
  - GitHub Actions cron：`talos-node-stats` + `talos-verify` + `etcd-backup`。
  - 输出到 job summary + 邮件/Feishu；失败即告警。
- **指标**：节点 CPU/内存/load、etcd member/leader、KubeSpan peer、扩展状态、`machinestatus.stage`、Pod 非 Running 数、ops-oc 重启次数。
- **日志**：Talos `dmesg`/`kern.log`/`machined.log` 仅在诊断时拉取；不长期集中（lifeboat 保持简单）。
- **SLO**：`stage=running` 99.9%；`talos-verify` 0 drift；ops-oc 24h 重启 0（计划内除外）。

---

## 14. 安全与变更纪律

- **分支保护**：main 只接受 PR；`.github/workflows/**`、`talos/**`、`iac/**` 加 CODEOWNERS。
- **环境**：`nodes-prod` required reviewers；apply/upgrade/rebuild/peer-keys 全走 environment；禁止 `--admin` 合并。
- **最小权限**：
  - CI admin 只在闸门 Job；日常 verify 用 reader。
  - ops-oc 用 app-deploy；不挂 admin。
  - 云 AK 最小权限；优先 OIDC。
- **密钥卫生**：
  - 不进 git、不进日志、不进 artifact；`secret-hygiene` 扫明文。
  - artifact retention 1 天；用完删。
  - 轮换：SOPS age、TS key、云 AK、peer keys 定期。
- **审计**：所有 apply/upgrade/rebuild 记录 GitHub run + 操作者 + diff；`talosctl` 命令进 job summary。

---

## 15. 方案选型

| 方案 | 适合 B？ | 优点 | 缺点 |
|---|---|---|---|
| **CI 驱动 `talosctl`（推荐）** | ✅ | 与 A/K3S 模式一致；无新控制面；完全可控；provider 无关 | 需要自己写 render/verify/upgrade 流水线 |
| **Sidero Omni** | ⚠️ 长期 | 官方声明式 cluster template；滚动更新/密钥/扩展管理完善 | 多一个控制面/SaaS 依赖；lifeboat 要独立，不适合现在引入 |
| **CAPI + CAPT** | ❌ 现在 | K8s 原生、跨云 fleet | 需要 management cluster；重；与 Omni 冲突；不适合单救生艇 |
| **Terraform Talos provider** | ⚠️ 辅助 | 基础设施 + 配置同栈；state 管理 | day-2 漂移/升级不自然；state 含敏感信息；建议只做 infra |
| **`topf` 等社区工具** | ⚠️ 观察 | 声明式 fleet、schematic/version 对比 | 生态/维护性未知；不作为唯一依赖 |

**结论**：B 用 **CI 驱动 `talosctl` + Flux OCI GitOps**；Omni 只在 A+B 扩到多集群/多节点、团队需要统一控制面时再评估；CAPI 不考虑。

---

## 16. 迁移路线图

### Phase 0：止血（约 1 小时，需人工确认）
- 给 CP 打最小 `ExtensionServiceConfig`：
  ```yaml
  apiVersion: v1alpha1
  kind: ExtensionServiceConfig
  name: tailscale
  environment:
    - TS_EXTRA_ARGS=--accept-dns=false
  ```
  `talosctl -e 192.168.1.69 -n 192.168.1.69 patch mc --mode=no-reboot -p @fix.yaml`
- 验证：`ext-tailscale Running`、`machinestatus.stage=running`、等 75 分钟不再重启。
- 同时把该 patch 进仓 + PR（避免下次重建再犯）。

### Phase 1：Talos 声明式管线（1–2 天）
- 补 `talos/patches/extension-tailscale.yaml`（**保留 tailscale**，补全 `TS_HOSTNAME`/`TS_AUTH_ONCE=true`/`TS_EXTRA_ARGS`；`TS_AUTHKEY` 由 CI 现签）。
- 把 edge 从 vanilla 升级到与 CP 同一 tailscale schematic（`build-oci-amd64` 的 `SCHEMATIC` 改为 `$(cat talos/schematic-id)`）。
- 把 `talos/nodes.yaml` 的 `tailscale_hostname` 改成规范名：`ops-hw-cn9-cp1` / `ops-oci-tky-edge1`；升级后删掉旧 `mesh-*` / `vm-proxy` 残留设备。
- 加 `secrets.sops.yaml` + `.sops.yaml` + `SOPS_AGE_KEY`。
- 改 `gen-configs.sh` 为 A 仓模式（输入生成、validate、不改现网）。
- 加 `talos-config-check`、`talos-plan`、`talos-apply`、`talos-verify`。
- 建 `nodes-prod` environment（reviewers）+ secrets（`TALOSCONFIG_B64`/`TALOS_READER_CONFIG_B64`）；`TS_API_KEY` 用 org 级 secret（all），无需复制。
- 用 `talos-verify` 把当前 CP/edge 收敛到 0 drift。

### Phase 2：Flux 与应用真值（2–3 天）
- `flux install` + `OCIRepository` + `apps.yaml`；`flux-artifact` push main。
- 导出线上 ops-oc/gateway/traefik，补进 `apps/`，先接管 ops-oc，再 gateway/traefik。
- 挂 `KUBECONFIG_DEPLOY_B64`；ops-oc 限 6Gi + startupProbe；状态备份策略落 runbook。

### Phase 3：备份/升级/重建（3–5 天）
- `etcd-backup` + OBS；`restore-drill` 月度；`talos-upgrade` 串行；`talos-rebuild` confirm。
- `peer-keys-export` + 轮换；`talos-node-stats` + 告警。
- 写 `docs/runbooks/rebuild.md` / `restore.md` / `peer-keys.md`，演练一次。

### Phase 4：加固/可选（1 周+）
- 单 CP 重建演练常态化（季度）；QEMU/`talosctl cluster create` 启动冒烟；Kyverno 基线；Renovate；不引入 Omni/CAPI（lifeboat 保持独立）。

---

## 17. 验收标准

- `talos-verify` 连续 7 天：0 drift、`stage=running`、所有节点 Ready、KubeSpan up、etcd 健康。
- **跨云机器网络**：CP 和 edge 都在 tailnet 在线，名字为 `ops-hw-cn9-cp1` / `ops-oci-tky-edge1`；`ext-tailscale` `Running`、`BackendState=Running`；A/B 节点可经 tailnet 互达。
- CP 连续 7 天无 70 分钟重启；`dashboard.log` 不再出现 70m28s 周期。
- ops-oc 连续 7 天 `RESTARTS` 不增长（计划内除外）；容器内 `kubectl auth can-i list nodes` = yes（app-deploy 生效）。
- 单 CP 明确非 HA：RTO ≤ 30m、RPO ≤ 1h；季度重建演练通过。
- 从零重建 B（Terraform + Talos + Flux）≤ 30 分钟（不含云资源创建等待），所有应用 Running。
- `restore-drill` 通过，RTO/RPO 有记录。
- 仓内无明文密钥；日志/artifact 无密钥；`secret-hygiene` 绿。
- 所有 Talos/应用变更均有 PR + environment 审批 + 可回滚记录。

---

## 18. 参考

- Talos Production Notes: https://docs.siderolabs.com/talos/v1.14/getting-started/prodnotes
- Talos Image Factory: https://docs.siderolabs.com/talos/v1.14/learn-more/image-factory
- Talos Upgrading: https://docs.siderolabs.com/talos/v1.14/configure-your-talos-cluster/lifecycle-management/upgrading-talos
- Talos discussion #10612（只存输入，不存生成配置）: https://github.com/siderolabs/talos/discussions/10612
- Omni cluster templates: https://docs.siderolabs.com/omni/reference/cluster-templates
- Omni 配置模型: https://docs.siderolabs.com/omni/omni-cluster-setup/how-configuration-works-in-omni
- Sidero Omni + Talos reference architecture: https://www.siderolabs.com/site-assets/uploads/2025/08/Kubernetes-Cluster-Data-Center-Reference-Architecture-with-Omni-and-Talos-Linux-for-2025-06.pdf
- VSHN Talos backup/restore: https://kb.vshn.ch/talos/how-tos/backup-restore.html
- A 仓 `docs/talos-codify.md`（漂移收敛经验）
- infra 仓 README（K3S 声明式管理映射）
