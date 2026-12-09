# talos-ops — B 集群（独立生产仓）

与 A 仓 `talos-poc` 完全独立：不共仓、不共 Flux、不共 Secret、不共 CA/etcd。

## 节点
- `talos-ops-cp-01` = hw69（华为 cn-north-9 IES，192.168.1.69 / 121.37.127.185）
- `talos-ops-edge-01` = OCI ap-tokyo-1 实例 `vm-proxy`（10.0.0.3 / 155.248.188.63）
  - 旧文档里的 `10.0.0.4 / 168.110.36.240` 已退役；以 `nodes.yaml` 和实际 DNS 为准。

## 入口
- 唯一入口：`ops-oc.xieyucheng.top` → `155.248.188.63:443` → B Traefik → `ops-oc` Service:4097
- 不经过 A 的任何节点；A 故障时 B 仍可进入。

## 密钥模型（2026-12-07）
- 日常：受限 `app-deploy` kubeconfig（自己命名空间写 + 全局只读）。
- 逃生：互持对方最高权限 `talosconfig` + `kubeconfig` 冷备（GitHub Secrets，不进 git）。
- 真值只活 GitHub Secrets + 目标机 `.env`，日志不打印。
- `TS_API_KEY` 是 org 级 secret（visibility=all），B 仓直接用，不需要复制；节点 auth key 在 apply/rebuild 时现签，不落仓。

## 跨集群注意事项（2026-12-09）
- OCI 实例 `vm-proxy` 现在就是 B edge `talos-ops-edge-01`；A 的旧 K3S egress 已退役。
- A 的 `litellm-prod` 仍把 `HTTPS_PROXY` 指向 `100.73.221.121:3128`（旧 `mesh-oci-proxy`，离线），但实测 24h **0 次模型请求**（仅健康检查）；A 当前活跃模型网关是 `opencode-go-policy`。
- A 的 `opencode-team` 仍把 `LITELLM_BASE_URL` 指向旧 tailnet `http://100.127.163.22:4000`（离线）；如该实例要用模型，需 A 侧单独修。
- **动 B edge 前先确认 A litellm 去留**；`mesh-oci-proxy` 在确认前不要从 tailnet 删除。
