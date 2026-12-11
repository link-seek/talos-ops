# B 集群搭建（talos-ops）

- CP：hw69（华为 cn-north-9 IES，4C/16G，/dev/vda 安装，/dev/vdb 保留）
- edge：vm-proxy（OCI ap-tokyo-1，1C/1G，/dev/sda 安装）
- Talos v1.14.7 / K8s 1.37.1；schematic 见 talos/schematic-id
- CP 安装：IMS 镜像 `41f7f2bd-9c83-4e08-8f75-fc871cf90121`（talos-1.14.7-hw2）→ apply-config → bootstrap
- edge 安装：kexec 受 1GB 内存限制；改用 OCI amd64 自定义镜像 + boot volume 替换
- 数据：k3s etcd 快照 + PV tar 已备份到 hw69 `/data/k3s-final-20261207/`

## edge 节点重建的影响面（2026-12-11 更新）

`talos-ops-edge-01`（OCI `vm-proxy`）**只服务 ops（B）**。

历史：2026-12-11 之前它同时是 prod（A）的模型出口（A 侧 litellm 的 `HTTPS_PROXY` 指向它）。
现在 A 已改为自有出口（节点直出、集群内 `go-proxy` 直连上游），全集群无 `HTTP(S)_PROXY` 消费者；
对外域名 `litellm.linkseek.net.cn` 也已指向 A 内部 `opencode-go-policy:14002`。

因此：

- 重建/升级该节点 → **只影响 ops**，不再需要通知 prod 侧。
- 但该节点仍是 B 的出口绑定（`hostNetwork` + `nodeSelector`），重建窗口内 B 的出网会中断，按 B 自己的维护窗口安排。
- 出口拓扑单一真源在 `k8s-platform/base/egress.md`，改动前先看那份。
