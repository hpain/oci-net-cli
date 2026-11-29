#!/bin/bash
source /etc/netctl/core_updater.sh
REPO_RAW=$(cat /etc/netctl/repo_url 2>/dev/null)

open_port() {
  local PORT=$1
  local PROTO=$2
  if command -v ufw >/dev/null 2>&1 && ufw status | grep -q "Status: active"; then
    ufw allow ${PORT}/${PROTO} >/dev/null 2>&1
  fi
  iptables -I INPUT -p ${PROTO} --dport ${PORT} -j ACCEPT 2>/dev/null || true
}

add_node() {
  echo "----------------------------------------------------------"
  echo "选择要创建的节点类型 (内核 + 协议):"
  echo "  1) [Xray]     VLESS + Vision + Reality (TCP, 抗丢包主力)"
  echo "  2) [sing-box] VLESS + Vision + Reality (TCP)"
  echo "  3) [sing-box] Hysteria 2 (UDP, 晚高峰抗丢包加速)"
  echo "  4) [sing-box] Shadowsocks-2022 (TCP+UDP, 极简高速)"
  read -p "请选择 [1-4]: " ptype
  read -p "请输入端口 (直接回车随机生成): " port
  [ -z "$port" ] && port=$(shuf -i 10000-60000 -n 1)
  read -p "请输入节点备注名称 (如 Phoenix-Node): " tag
  [ -z "$tag" ] && tag="Node-${port}"

  python3 - "$ptype" "$port" "$tag" << 'PYADD'
import sys, json, subprocess, os

ptype, port, tag = sys.argv[1], int(sys.argv[2]), sys.argv[3]
with open("/etc/netctl/nodes.json") as f:
    data = json.load(f)

node = {"tag": tag, "port": port}
if ptype in ("1", "2"):
    node["core"] = "xray" if ptype == "1" else "sing-box"
    node["proto"] = "vless-reality"
    node["uuid"] = subprocess.check_output(["/usr/local/bin/sing-box", "generate", "uuid"]).decode().strip()
    kp = subprocess.check_output(["/usr/local/bin/sing-box", "generate", "reality-keypair"]).decode().splitlines()
    node["priv_key"] = kp[0].split(":")[1].strip()
    node["pub_key"] = kp[1].split(":")[1].strip()
    node["sid"] = os.urandom(4).hex()
    node["sni"] = "swdist.apple.com"
elif ptype == "3":
    node["core"] = "sing-box"
    node["proto"] = "hysteria2"
    node["password"] = os.urandom(12).hex()
elif ptype == "4":
    node["core"] = "sing-box"
    node["proto"] = "ss2022"
    node["password"] = subprocess.check_output(["/usr/local/bin/sing-box", "generate", "rand", "--base64", "16"]).decode().strip()
else:
    sys.exit(1)

data["nodes"].append(node)
with open("/etc/netctl/nodes.json", "w") as f:
    json.dump(data, f, indent=2)
PYADD

  if [ "$ptype" == "3" ]; then
    open_port "$port" "udp"
  else
    open_port "$port" "tcp"
    [ "$ptype" == "4" ] && open_port "$port" "udp"
  fi

  python3 /etc/netctl/engine.py rebuild
  systemctl restart xray sing-box
  echo -e "\033[32m节点 [${tag}] 创建成功并已生效！(端口: ${port})\033[0m"
}

update_self() {
  if [ -z "$REPO_RAW" ]; then
    echo "未配置 GitHub 仓库地址，跳过脚本自更新。"
    return
  fi
  echo "正在从 GitHub 仓库拉取最新控制台脚本..."
  curl -fsSL "${REPO_RAW}/engine.py" -o /etc/netctl/engine.py
  curl -fsSL "${REPO_RAW}/netctl.sh" -o /usr/local/bin/netctl
  chmod +x /usr/local/bin/netctl
  python3 /etc/netctl/engine.py rebuild
  systemctl restart xray sing-box
  echo -e "\033[32mCLI 管理控制台脚本已更新至仓库最新版本！\033[0m"
}

uninstall_all() {
  read -p "确认彻底卸载双内核及所有节点配置？(输入 yes 确认): " confirm
  [ "$confirm" != "yes" ] && return
  systemctl stop xray sing-box 2>/dev/null || true
  systemctl disable xray sing-box 2>/dev/null || true
  rm -f /etc/systemd/system/xray.service /etc/systemd/system/sing-box.service
  systemctl daemon-reload
  rm -rf /usr/local/bin/xray /usr/local/bin/sing-box /usr/local/bin/netctl /usr/local/share/xray
  rm -rf /etc/netctl /etc/xray /etc/sing-box
  echo "已彻底卸载清理完毕。"
  exit 0
}

while true; do
  clear
  XR_ST=$(systemctl is-active xray)
  SB_ST=$(systemctl is-active sing-box)
  XR_VER=$(cat /etc/netctl/xray.ver 2>/dev/null)
  SB_VER=$(cat /etc/netctl/singbox.ver 2>/dev/null)
  XR_MEM=$(ps -C xray -o rss= 2>/dev/null | awk '{printf "%.1fMB", $1/1024}')
  SB_MEM=$(ps -C sing-box -o rss= 2>/dev/null | awk '{printf "%.1fMB", $1/1024}')

  echo "=========================================================="
  echo "       双核网络节点 CLI 控制台 (Xray + sing-box)"
  echo "=========================================================="
  echo -e " Xray-core (${XR_VER}): \033[32m${XR_ST}\033[0m [内存: ${XR_MEM:-0MB}]"
  echo -e " sing-box  (${SB_VER}): \033[32m${SB_ST}\033[0m [内存: ${SB_MEM:-0MB}]"
  echo "----------------------------------------------------------"
  echo "  1. 查看所有已建节点列表"
  echo "  2. 新增节点 (Reality / Hysteria2 / SS-2022)"
  echo "  3. 修改 Reality 节点伪装域名 (SNI)"
  echo "  4. 删除指定节点"
  echo "  5. 导出所有节点连接配置 & 生成二维码"
  echo "  6. 查看节点与全局实时流量统计"
  echo "  7. 一键升级 Xray-core & sing-box 最新内核"
  echo "  8. 一键从 GitHub 仓库更新本 CLI 管理脚本"
  echo "  9. 重启双内核服务 / 查看最近错误日志"
  echo " 10. 彻底卸载所有组件与配置"
  echo "  0. 退出控制台"
  echo "=========================================================="
  read -p "请输入操作序号 [0-10]: " choice

  case "$choice" in
    1) python3 /etc/netctl/engine.py list; read -p "按回车键返回..." ;;
    2) add_node; read -p "按回车键返回..." ;;
    3)
      python3 /etc/netctl/engine.py list
      read -p "请输入要修改 SNI 的节点序号 (0取消): " sni_id
      if [ "$sni_id" != "0" ] && [ -n "$sni_id" ]; then
        read -p "请输入新的目标伪装域名 (如 www.icloud.com): " new_sni
        [ -n "$new_sni" ] && python3 /etc/netctl/engine.py edit_sni "$sni_id" "$new_sni" && systemctl restart xray sing-box
      fi
      read -p "按回车键返回..."
      ;;
    4)
      python3 /etc/netctl/engine.py list
      read -p "请输入要删除的节点序号 (0取消): " del_id
      if [ "$del_id" != "0" ] && [ -n "$del_id" ]; then
        python3 /etc/netctl/engine.py del "$del_id"
        systemctl restart xray sing-box
      fi
      read -p "按回车键返回..."
      ;;
    5)
      python3 /etc/netctl/engine.py links
      echo ""
      read -p "输入节点序号生成终端二维码 (直接回车跳过): " qr_id
      if [ -n "$qr_id" ]; then
        LINK=$(python3 /etc/netctl/engine.py qr "$qr_id")
        qrencode -t ANSIUTF8 "$LINK"
      fi
      read -p "按回车键返回..."
      ;;
    6) python3 /etc/netctl/engine.py stats; read -p "按回车键返回..." ;;
    7) update_xray; update_singbox; read -p "内核升级完成，按回车键返回..." ;;
    8) update_self; read -p "按回车键返回..." ;;
    9)
      systemctl restart xray sing-box
      echo "双内核已重启。最近错误日志："
      journalctl -u xray -u sing-box -n 15 --no-pager
      read -p "按回车键返回..."
      ;;
    10) uninstall_all ;;
    0) exit 0 ;;
    *) echo "无效选择"; sleep 1 ;;
  esac
done
