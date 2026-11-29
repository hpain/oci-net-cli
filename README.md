# oci-net-cli

专为低内存 Linux 服务器设计的 **Xray-core + sing-box 双内核无 Web UI 命令行网络节点管理工具**。

## 特性
- **零 Web 面板常驻内存**：仅运行原生二进制内核与 `systemd` 内存硬限制（`MemoryMax=320M`），CLI 交互菜单退出即释放资源。
- **双内核并行**：同时管理 `Xray-core` 与 `sing-box` 多协议入站节点。
- **完整控制台能力**：多节点增删改查、SNI 伪装域名修改、实时流量统计、二维码生成、双内核一键升级、脚本从 GitHub 自更新与一键卸载。

## 一键部署
```bash
sudo bash -c "$(curl -fsSL [https://raw.githubusercontent.com/YOUR_GITHUB_USER/oci-net-cli/main/install.sh](https://raw.githubusercontent.com/YOUR_GITHUB_USER/oci-net-cli/main/install.sh))"
