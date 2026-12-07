# talos-ops — B 集群（独立生产仓）

独立 Talos + K8s + GitOps 集群仓，与 A 仓完全独立：不共仓、不共 Flux、不共 Secret、不共 CA/etcd。

## 钥匙模型（2026-12-07 定稿）

- 日常：自持一把 `self-kubeconfig`（受限 SA，只管自己 ns + 全局只读），毁不掉自己。
- 逃生：互持 peer 两把 `peer-talosconfig + peer-kubeconfig`，冷备 Secret，不常驻挂载，救命起一次性 Job，用完即删。
- `talosconfig`（Talos API :50000，OS/etcd）≠ `kubeconfig`（K8s API :6443，RBAC）；单向派生：前者能生后者。
- 真值只活 GitHub Secrets + 目标机 `.env`，git 永不见明文，日志永不打印值。

## 现状

- B 集群待建（落点/节点数/bootstrap 待定）。
- A 集群旧节点重建在 A 仓按官方 staged 流程进行（拆→建两步，需 nodes-prod 审批）。

## 约束

- 国内优先灰云直连；DNS 变更单独确认；节点 SSH 写操作逐项确认；`--admin` 合并单次授权。
