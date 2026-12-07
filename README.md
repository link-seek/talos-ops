# talos-ops — B 集群（ops 救生艇，独立仓）

与 `link-seek/talos-poc`（A=生产，poc，1CP+3W）完全独立，不共仓、不共 Flux、不共 Secret。

## 钥匙模型（2026-12-07 定稿）

- 日常：自持一把 `self-*-kubeconfig`（受限 SA），毁不掉自己。
- 逃生：互持 peer 两把 `peer-*-talosconfig + peer-*-kubeconfig`，冷备 Secret，不常驻挂载，救命起一次性 Job。
- `talosconfig`（:50000，OS/etcd）≠ `kubeconfig`（:6443，RBAC）；单向派生：前者能生后者。
- 真值只活 GitHub Secrets + 目标机 `.env`，git 永不见明文。

## 现状

- B 未建，旧 1+1（A 的 `host-192-168-1-76` + `talos-nh6-3nd`）正在 talos-poc 仓按官方 staged 流程重建（teardown 47793523788 待 nodes-prod 审批）。
- B 建簇 inputs 待定：落点/节点数/bootstrap 谁跑。

## 约束

- 国内优先灰云直连；DNS 变更单独确认；节点 SSH 写操作逐项确认；`--admin` 合并单次授权。
