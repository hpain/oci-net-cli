#!/bin/bash
source /etc/netctl/core_updater.sh
REPO_RAW=$(cat /etc/netctl/repo_url 2>/dev/null)

open_port() {
  local PORT=$1
  local PROTO=$2
  if command -v ufw >/dev/null 2>&1 && ufw status | grep -q "Status: active"; then
    ufw allow ${PORT}/${PROTO} >/dev/null 2>&1
  fi
  if command -v iptables >/dev/null 2>&1; then
    iptables -C INPUT -p ${PROTO} --dport ${PORT} -j ACCEPT 2>/dev/null || \
      iptables -I INPUT 1 -p ${PROTO} --dport ${PORT} -j ACCEPT 2>/dev/null || true
    if command -v netfilter-persistent >/dev/null 2>&1; then
      netfilter-persistent save >/dev/null 2>&1 || true
    elif [ -d /etc/iptables ]; then
      iptables-save > /etc/iptables/rules.v4 2>/dev/null || true
    fi
  fi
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

manage_outbound() {
  echo "----------------------------------------------------------"
  echo "SOCKS5 出站管理 (用于接入 WARP WireProxy 或外部落地代理):"
  echo "  1) 添加 / 更新 SOCKS5 出站 (默认 127.0.0.1:40000)"
  echo "  2) 查看当前已配置的 SOCKS5 出站"
  echo "  3) 删除所有 SOCKS5 出站并恢复原生直连"
  read -p "请选择 [1-3] (直接回车取消): " ob_act
  [ -z "$ob_act" ] && return

  if [ "$ob_act" == "2" ]; then
    python3 -c '
import json
data = json.load(open("/etc/netctl/nodes.json"))
outs = data.get("socks_outbounds", [])
print("当前出站列表:" if outs else "暂无自定义 SOCKS5 出站")
for o in outs:
    print("  - Tag: {} | 地址: {}:{} | 模式: {}".format(o.get("tag"), o.get("address"), o.get("port"), o.get("mode")))
'
    return
  fi

  if [ "$ob_act" == "3" ]; then
    python3 -c '
import json
data = json.load(open("/etc/netctl/nodes.json"))
data.pop("socks_outbounds", None)
json.dump(data, open("/etc/netctl/nodes.json", "w"), indent=2)
'
    python3 /etc/netctl/engine.py rebuild
    systemctl restart xray sing-box
    echo -e "\033[32m已移除自定义 SOCKS5 出站并恢复双内核原生直连！\033[0m"
    return
  fi

  if [ "$ob_act" == "1" ]; then
    read -p "出站标识 Tag (直接回车默认 warp-socks): " ob_tag
    [ -z "$ob_tag" ] && ob_tag="warp-socks"
    read -p "SOCKS5 监听地址 (直接回车默认 127.0.0.1): " ob_addr
    [ -z "$ob_addr" ] && ob_addr="127.0.0.1"
    read -p "SOCKS5 端口 (直接回车默认 40000): " ob_port
    [ -z "$ob_port" ] && ob_port="40000"
    echo "选择路由分流策略:"
    echo "  1) 按受限域名分流 (仅 muse.ai/OpenAI/Netflix/Google/ipinfo 走该出站，其余直连)"
    echo "  2) 全局接管模式 (所有代理流量默认走该出站)"
    read -p "请选择 [1-2] (直接回车默认 1): " ob_mode_num
    [ "$ob_mode_num" == "2" ] && ob_mode="global" || ob_mode="split"

    python3 - "$ob_tag" "$ob_addr" "$ob_port" "$ob_mode" << 'PYOB'
import sys, json
tag, addr, port, mode = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4]
with open("/etc/netctl/nodes.json", "r", encoding="utf-8") as f:
    data = json.load(f)

outs = [o for o in data.get("socks_outbounds", []) if o.get("tag") != tag]
outs.append({
    "tag": tag,
    "address": addr,
    "port": port,
    "mode": mode,
    "domains": ["domain:muse.ai", "geosite:openai", "geosite:netflix", "geosite:google", "domain:ipinfo.io"]
})
data["socks_outbounds"] = outs
with open("/etc/netctl/nodes.json", "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2, ensure_ascii=False)
PYOB

    python3 /etc/netctl/engine.py rebuild
    systemctl restart xray sing-box
    echo -e "\033[32mSOCKS5 出站 [${ob_tag} -> ${ob_addr}:${ob_port}] (${ob_mode}) 已添加并重启生效！\033[0m"
  fi
}

manage_bbr() {
  echo "----------------------------------------------------------"
  echo "TCP BBR 拥塞控制加速管理:"
  echo "  1) 查看当前 BBR 运行状态与内核参数"
  echo "  2) 启用 BBR 加速 (fq + bbr，持久化生效)"
  echo "  3) 禁用 BBR 加速 (恢复默认 cubic)"
  read -p "请选择 [1-3] (直接回车取消): " bbr_act
  [ -z "$bbr_act" ] && return

  case "$bbr_act" in
    1)
      local cc qdisc mod_loaded
      cc=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)
      qdisc=$(sysctl -n net.core.default_qdisc 2>/dev/null)
      mod_loaded=$(lsmod | grep -q "^tcp_bbr" && echo "已加载 (tcp_bbr)" || echo "未加载或已编译进内核")
      echo "----------------------------------------------------------"
      echo "  当前内核版本   : $(uname -r)"
      echo "  拥塞控制算法   : ${cc:-未知}"
      echo "  默认队列调度器 : ${qdisc:-未知}"
      echo "  BBR 内核模块   : ${mod_loaded}"
      if [ "$cc" == "bbr" ]; then
        echo -e "  综合状态       : \033[32mBBR 加速已启用并生效\033[0m"
      else
        echo -e "  综合状态       : \033[33mBBR 未启用 (当前为 ${cc})\033[0m"
      fi
      ;;
    2)
      modprobe tcp_bbr 2>/dev/null || true
      cat << 'BBRCONF' > /etc/sysctl.d/99-bbr.conf
net.core.default_qdisc=fq
net.ipv4.tcp_congestion_control=bbr
BBRCONF
      sed -i '/net.core.default_qdisc/d;/net.ipv4.tcp_congestion_control/d' /etc/sysctl.conf 2>/dev/null || true
      sysctl --system >/dev/null 2>&1
      if [ "$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)" == "bbr" ]; then
        echo -e "\033[32mBBR 加速已成功启用！(算法: bbr, 队列: fq，重启后依然有效)\033[0m"
      else
        echo -e "\033[31mBBR 启用失败，请检查当前 Linux 内核版本是否 >= 4.9。\033[0m"
      fi
      ;;
    3)
      rm -f /etc/sysctl.d/99-bbr.conf
      sed -i '/net.core.default_qdisc/d;/net.ipv4.tcp_congestion_control/d' /etc/sysctl.conf 2>/dev/null || true
      sysctl -w net.core.default_qdisc=pfifo_fast >/dev/null 2>&1 || true
      sysctl -w net.ipv4.tcp_congestion_control=cubic >/dev/null 2>&1 || true
      echo -e "\033[33m已禁用 BBR 加速，恢复为系统默认拥塞控制 ($(sysctl -n net.ipv4.tcp_congestion_control))。\033[0m"
      ;;
    *)
      echo "无效选择"
      ;;
  esac
}

update_self() {
  if [ -z "$REPO_RAW" ]; then
    echo "未配置 GitHub 仓库地址，跳过脚本自更新。"
    return
  fi
  echo "正在从 GitHub 仓库拉取最新控制台脚本..."
  curl -fsSL "${REPO_RAW}/engine.py" -o /etc/netctl/engine.py
  curl -fsSL "${REPO_RAW}/netctl.sh" -o /usr/local/bin/netctl
  chmod +x /usr/local/bin/netctl /etc/netctl/engine.py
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
  BBR_CC=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)
  if [ "$BBR_CC" == "bbr" ]; then
    BBR_LABEL="\033[32m已启用 (bbr)\033[0m"
  else
    BBR_LABEL="\033[33m未启用 (${BBR_CC:-unknown})\033[0m"
  fi

  echo "=========================================================="
  echo "       双核网络节点 CLI 控制台 (Xray + sing-box)"
  echo "=========================================================="
  echo -e " Xray-core (${XR_VER}): \033[32m${XR_ST}\033[0m [内存: ${XR_MEM:-0MB}]"
  echo -e " sing-box  (${SB_VER}): \033[32m${SB_ST}\033[0m [内存: ${SB_MEM:-0MB}]"
  echo -e " TCP BBR 加速状态    : ${BBR_LABEL}"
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
  echo " 11. 管理 SOCKS5 出站分流 (WARP 127.0.0.1:40000)"
  echo " 12. TCP BBR 加速管理 (查看状态 / 启用 / 禁用)"
  echo "  0. 退出控制台"
  echo "=========================================================="
  read -p "请输入操作序号 [0-12]: " choice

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
    11) manage_outbound; read -p "按回车键返回..." ;;
    12) manage_bbr; read -p "按回车键返回..." ;;
    0) exit 0 ;;
    *) echo "无效选择"; sleep 1 ;;
  esac
done
