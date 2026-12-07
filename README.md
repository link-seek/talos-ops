# talos-ops — B 集群（独立生产仓）

与 A 仓 `talos-poc` 完全独立：不共仓、不共 Flux、不共 Secret、不共 CA/etcd。

## 节点
- `talos-ops-cp-01` = hw69（华为 cn-north-9 IES，192.168.1.69 / 121.37.127.185）
- `talos-ops-edge-01` = vm-proxy（OCI ap-tokyo-1，10.0.0.4 / 168.110.36.240）

## 入口
- 唯一入口：`ops-oc.xieyucheng.top` → 168.110.36.240:443 → B Traefik → `ops-oc` Service:4097
- 不经过 A 的任何节点；A 故障时 B 仍可进入。

## 密钥模型（2026-12-07）
- 日常：受限 `app-deploy` kubeconfig（自己命名空间写 + 全局只读）。
- 逃生：互持对方最高权限 `talosconfig` + `kubeconfig` 冷备（GitHub Secrets，不进 git）。
- 真值只活 GitHub Secrets + 目标机 `.env`，日志不打印。
