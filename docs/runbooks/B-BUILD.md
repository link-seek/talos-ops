# B 集群搭建（单 CP lifeboat）

1. 华为 cn-north-4 建 ECS（4v8G/40G，Ubuntu 24.04，子网 44237576-adfb-4e87-983c-19a00a15fd33，EIP 按需）。
2. cloud-init kexec 装 Talos（复用 OCI worker 链路，见 A 仓 docs/backup-dr.md）。
3. `talosctl gen config`（本仓 talos/ 为唯一声明源）→ apply → bootstrap → health。
4. 签 `self-kubeconfig`（受限 SA）+ 入库 `peer-*` 冷备（见根 README 钥匙模型）。
