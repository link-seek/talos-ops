# B 集群搭建（talos-ops）

- CP：hw69（华为 cn-north-9 IES，4C/16G，/dev/vda 安装，/dev/vdb 保留）
- edge：vm-proxy（OCI ap-tokyo-1，1C/1G，/dev/sda 安装）
- Talos v1.14.7 / K8s 1.37.1；schematic 见 talos/schematic-id
- CP 安装：IMS 镜像 `41f7f2bd-9c83-4e08-8f75-fc871cf90121`（talos-1.14.7-hw2）→ apply-config → bootstrap
- edge 安装：kexec 受 1GB 内存限制；改用 OCI amd64 自定义镜像 + boot volume 替换
- 数据：k3s etcd 快照 + PV tar 已备份到 hw69 `/data/k3s-final-20261207/`
