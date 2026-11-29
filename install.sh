#!/bin/bash
set -e

REPO_PATH="hpain/oci-net-cli"
BRANCH="main"
REPO_RAW="https://raw.githubusercontent.com/${REPO_PATH}/${BRANCH}"

if [ "$EUID" -ne 0 ]; then
  echo "请使用 root 权限运行: sudo bash $0"
  exit 1
fi

echo ">>> [1/5] 初始化环境与开启 BBR..."
apt-get update -qq
apt-get install -y -qq curl jq openssl qrencode tar unzip python3

if ! sysctl net.ipv4.tcp_congestion_control | grep -q bbr; then
  echo "net.core.default_qdisc=fq" >> /etc/sysctl.conf
  echo "net.ipv4.tcp_congestion_control=bbr" >> /etc/sysctl.conf
  sysctl -p >/dev/null
fi

ARCH=$(uname -m)
case "$ARCH" in
  x86_64)  SB_ARCH="amd64"; XR_ARCH="64" ;;
  aarch64) SB_ARCH="arm64"; XR_ARCH="arm64-v8a" ;;
  *) echo "不支持的架构: $ARCH"; exit 1 ;;
esac

mkdir -p /etc/netctl /etc/xray /etc/sing-box
echo "$REPO_RAW" > /etc/netctl/repo_url

cat > /etc/netctl/core_updater.sh << EOF
#!/bin/bash
update_xray() {
  echo "正在获取 Xray-core 最新版本..."
  XR_TAG=\$(curl -s https://api.github.com/repos/XTLS/Xray-core/releases/latest | jq -r .tag_name)
  [ -z "\$XR_TAG" ] || [ "\$XR_TAG" == "null" ] && { echo "获取版本失败"; return 1; }
  curl -sL "https://github.com/XTLS/Xray-core/releases/download/\${XR_TAG}/Xray-linux-${XR_ARCH}.zip" -o /tmp/xray.zip
  unzip -qo /tmp/xray.zip -d /tmp/xray_tmp
  install -m 755 /tmp/xray_tmp/xray /usr/local/bin/xray
  mkdir -p /usr/local/share/xray
  cp -f /tmp/xray_tmp/*.dat /usr/local/share/xray/ 2>/dev/null || true
  rm -rf /tmp/xray.zip /tmp/xray_tmp
  echo "\$XR_TAG" > /etc/netctl/xray.ver
  systemctl restart xray 2>/dev/null || true
  echo "Xray-core 已更新至: \$XR_TAG"
}

update_singbox() {
  echo "正在获取 sing-box 最新版本..."
  SB_TAG=\$(curl -s https://api.github.com/repos/SagerNet/sing-box/releases/latest | jq -r .tag_name)
  [ -z "\$SB_TAG" ] || [ "\$SB_TAG" == "null" ] && { echo "获取版本失败"; return 1; }
  SB_VER=\${SB_TAG#v}
  curl -sL "https://github.com/SagerNet/sing-box/releases/download/\${SB_TAG}/sing-box-\${SB_VER}-linux-${SB_ARCH}.tar.gz" -o /tmp/sb.tar.gz
  tar -xzf /tmp/sb.tar.gz -C /tmp
  install -m 755 "/tmp/sing-box-\${SB_VER}-linux-${SB_ARCH}/sing-box" /usr/local/bin/sing-box
  rm -rf /tmp/sb.tar.gz "/tmp/sing-box-\${SB_VER}-linux-${SB_ARCH}"
  echo "\$SB_TAG" > /etc/netctl/singbox.ver
  systemctl restart sing-box 2>/dev/null || true
  echo "sing-box 已更新至: \$SB_TAG"
}
EOF
chmod +x /etc/netctl/core_updater.sh
source /etc/netctl/core_updater.sh

echo ">>> [2/5] 安装 Xray-core 与 sing-box 双内核..."
update_xray
update_singbox

openssl req -x509 -nodes -newkey ec:<(openssl ecparam -name prime256v1) \
  -keyout /etc/netctl/self.key -out /etc/netctl/self.crt \
  -subj "/CN=www.bing.com" -days 3650 >/dev/null 2>&1

echo ">>> [3/5] 部署配置引擎与 CLI 管理控制台..."
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -f "${SCRIPT_DIR}/engine.py" ] && [ -f "${SCRIPT_DIR}/netctl.sh" ]; then
  cp "${SCRIPT_DIR}/engine.py" /etc/netctl/engine.py
  cp "${SCRIPT_DIR}/netctl.sh" /usr/local/bin/netctl
else
  curl -fsSL "${REPO_RAW}/engine.py" -o /etc/netctl/engine.py
  curl -fsSL "${REPO_RAW}/netctl.sh" -o /usr/local/bin/netctl
fi
chmod +x /usr/local/bin/netctl

SERVER_IP=$(curl -s4 ifconfig.me || curl -s4 api.ipify.org)
echo "$SERVER_IP" > /etc/netctl/server_ip
[ ! -f /etc/netctl/nodes.json ] && echo '{"nodes":[]}' > /etc/netctl/nodes.json

echo ">>> [4/5] 配置低内存限制的 systemd 守护进程..."
cat > /etc/systemd/system/xray.service << 'EOF'
[Unit]
Description=Xray Service
After=network.target nss-lookup.target

[Service]
ExecStart=/usr/local/bin/xray run -c /etc/xray/config.json
Restart=on-failure
RestartSec=5s
LimitNOFILE=infinity
MemoryHigh=250M
MemoryMax=320M

[Install]
WantedBy=multi-user.target
EOF

cat > /etc/systemd/system/sing-box.service << 'EOF'
[Unit]
Description=sing-box Service
After=network.target nss-lookup.target

[Service]
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
ExecStart=/usr/local/bin/sing-box run -c /etc/sing-box/config.json
Restart=on-failure
RestartSec=5s
LimitNOFILE=infinity
MemoryHigh=250M
MemoryMax=320M

[Install]
WantedBy=multi-user.target
EOF

echo ">>> [5/5] 启动双内核服务并检测 BBR 状态..."
python3 /etc/netctl/engine.py rebuild
systemctl daemon-reload
systemctl enable --now xray sing-box

CC_ALGO=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)
QDISC_ALGO=$(sysctl -n net.core.default_qdisc 2>/dev/null)
if [ "$CC_ALGO" = "bbr" ] && [ "$QDISC_ALGO" = "fq" ]; then
  BBR_STATUS="\033[32m已开启 (算法: ${CC_ALGO}, 队列: ${QDISC_ALGO})\033[0m"
else
  BBR_STATUS="\033[31m未完整开启 (算法: ${CC_ALGO:-未知}, 队列: ${QDISC_ALGO:-未知})\033[0m"
fi

echo "=========================================================="
echo -e " BBR 加速状态: ${BBR_STATUS}"
echo " 安装成功！随时在终端输入 netctl 进入管理界面"
echo "=========================================================="
