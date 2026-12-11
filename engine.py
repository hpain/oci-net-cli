#!/usr/bin/env python3
import json
import sys
import os
import subprocess
import urllib.request
import base64

NODES_FILE = "/etc/netctl/nodes.json"
XRAY_CFG = "/etc/xray/config.json"
SB_CFG = "/etc/sing-box/config.json"
IP_FILE = "/etc/netctl/server_ip"


def get_server_ip():
    if os.path.exists(IP_FILE):
        return open(IP_FILE).read().strip()
    return "127.0.0.1"


def load_data():
    if not os.path.exists(NODES_FILE):
        return {"nodes": []}
    with open(NODES_FILE, "r", encoding="utf-8") as f:
        return json.load(f)


def load_nodes():
    return load_data().get("nodes", [])


def save_nodes(nodes):
    data = load_data()
    data["nodes"] = nodes
    with open(NODES_FILE, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2, ensure_ascii=False)


def apply_socks_outbounds(data, xray_cfg=None, sb_cfg=None):
    socks_list = data.get("socks_outbounds", [])
    if not socks_list:
        return
    if xray_cfg is not None:
        outs = xray_cfg.setdefault("outbounds", [])
        routing = xray_cfg.setdefault("routing", {})
        routing.setdefault("domainStrategy", "IPIfNonMatch")
        rules = routing.setdefault("rules", [])
        for s in socks_list:
            tag, addr, port, mode = s["tag"], s["address"], int(s["port"]), s.get("mode", "split")
            outs = [o for o in outs if o.get("tag") != tag]
            obj = {"tag": tag, "protocol": "socks", "settings": {"servers": [{"address": addr, "port": port}]}}
            if mode == "global":
                outs.insert(0, obj)
            else:
                outs.append(obj)
                rules = [r for r in rules if r.get("outboundTag") != tag]
                rules.insert(0, {
                    "type": "field",
                    "domain": s.get("domains", ["domain:muse.ai", "geosite:openai", "geosite:netflix", "geosite:google", "domain:ipinfo.io"]),
                    "outboundTag": tag
                })
        xray_cfg["outbounds"] = outs
        routing["rules"] = rules

    if sb_cfg is not None:
        outs = sb_cfg.setdefault("outbounds", [])
        route = sb_cfg.setdefault("route", {})
        rules = route.setdefault("rules", [])
        for s in socks_list:
            tag, addr, port, mode = s["tag"], s["address"], int(s["port"]), s.get("mode", "split")
            outs = [o for o in outs if o.get("tag") != tag]
            outs.append({"type": "socks", "tag": tag, "server": addr, "server_port": port})
            if mode == "global":
                route["final"] = tag
            else:
                rules = [r for r in rules if r.get("outbound") != tag]
                suffixes = [
                    d.replace("domain:", "")
                     .replace("geosite:openai", "openai.com")
                     .replace("geosite:netflix", "netflix.com")
                     .replace("geosite:google", "google.com")
                    for d in s.get("domains", ["muse.ai", "openai.com", "chatgpt.com", "netflix.com", "google.com", "ipinfo.io"])
                ]
                rules.insert(0, {"domain_suffix": list(dict.fromkeys(suffixes + ["chatgpt.com"])), "outbound": tag})
        sb_cfg["outbounds"] = outs
        route["rules"] = rules


def rebuild_configs():
    data = load_data()
    nodes = data.get("nodes", [])
    xray_inbounds = [{
        "listen": "127.0.0.1",
        "port": 10085,
        "protocol": "dokodemo-door",
        "settings": {"address": "127.0.0.1"},
        "tag": "api"
    }]
    xray_rules = [{"type": "field", "inboundTag": ["api"], "outboundTag": "api"}]
    sb_inbounds = []

    for n in nodes:
        if n["core"] == "xray":
            if n["proto"] == "vless-reality":
                xray_inbounds.append({
                    "tag": n["tag"],
                    "listen": "0.0.0.0",
                    "port": n["port"],
                    "protocol": "vless",
                    "settings": {
                        "clients": [{"id": n["uuid"], "flow": "xtls-rprx-vision", "email": n["tag"]}],
                        "decryption": "none"
                    },
                    "streamSettings": {
                        "network": "tcp",
                        "security": "reality",
                        "realitySettings": {
                            "show": False,
                            "dest": f"{n['sni']}:443",
                            "xver": 0,
                            "serverNames": [n["sni"]],
                            "privateKey": n["priv_key"],
                            "shortIds": [n["sid"]]
                        }
                    },
                    "sniffing": {"enabled": True, "destOverride": ["http", "tls", "quic"]}
                })
        elif n["core"] == "sing-box":
            if n["proto"] == "vless-reality":
                sb_inbounds.append({
                    "type": "vless",
                    "tag": n["tag"],
                    "listen": "::",
                    "listen_port": n["port"],
                    "users": [{"uuid": n["uuid"], "flow": "xtls-rprx-vision"}],
                    "tls": {
                        "enabled": True,
                        "server_name": n["sni"],
                        "reality": {
                            "enabled": True,
                            "handshake": {"server": n["sni"], "server_port": 443},
                            "private_key": n["priv_key"],
                            "short_id": [n["sid"]]
                        }
                    }
                })
            elif n["proto"] == "hysteria2":
                sb_inbounds.append({
                    "type": "hysteria2",
                    "tag": n["tag"],
                    "listen": "::",
                    "listen_port": n["port"],
                    "up_mbps": 100,
                    "down_mbps": 300,
                    "users": [{"name": n["tag"], "password": n["password"]}],
                    "tls": {
                        "enabled": True,
                        "certificate_path": "/etc/netctl/self.crt",
                        "key_path": "/etc/netctl/self.key"
                    }
                })
            elif n["proto"] == "ss2022":
                sb_inbounds.append({
                    "type": "shadowsocks",
                    "tag": n["tag"],
                    "listen": "::",
                    "listen_port": n["port"],
                    "method": "2022-blake3-aes-128-gcm",
                    "password": n["password"]
                })

    xray_full = {
        "log": {"loglevel": "error"},
        "stats": {},
        "api": {"tag": "api", "services": ["StatsService"]},
        "policy": {
            "levels": {"0": {"statsUserUplink": True, "statsUserDownlink": True}},
            "system": {"statsInboundUplink": True, "statsInboundDownlink": True}
        },
        "inbounds": xray_inbounds,
        "outbounds": [{"protocol": "freedom", "tag": "direct"}, {"protocol": "blackhole", "tag": "block"}],
        "routing": {"rules": xray_rules}
    }
    apply_socks_outbounds(data, xray_cfg=xray_full)
    with open(XRAY_CFG, "w", encoding="utf-8") as f:
        json.dump(xray_full, f, indent=2)

    sb_full = {
        "log": {"level": "error", "timestamp": True},
        "experimental": {"clash_api": {"external_controller": "127.0.0.1:9090"}},
        "inbounds": sb_inbounds,
        "outbounds": [{"type": "direct", "tag": "direct"}]
    }
    apply_socks_outbounds(data, sb_cfg=sb_full)
    with open(SB_CFG, "w", encoding="utf-8") as f:
        json.dump(sb_full, f, indent=2)


def make_link(n):
    ip = get_server_ip()
    if n["proto"] == "vless-reality":
        return f"vless://{n['uuid']}@{ip}:{n['port']}?encryption=none&flow=xtls-rprx-vision&security=reality&sni={n['sni']}&fp=chrome&pbk={n['pub_key']}&sid={n['sid']}&type=tcp#{n['tag']}"
    elif n["proto"] == "hysteria2":
        return f"hysteria2://{n['password']}@{ip}:{n['port']}/?insecure=1&sni=www.bing.com#{n['tag']}"
    elif n["proto"] == "ss2022":
        cred = base64.b64encode(f"2022-blake3-aes-128-gcm:{n['password']}".encode()).decode()
        return f"ss://{cred}@{ip}:{n['port']}#{n['tag']}"
    return ""


def show_stats():
    print("\n--- [Xray 节点实时流量统计] ---")
    try:
        out = subprocess.check_output(
            ["/usr/local/bin/xray", "api", "statsquery", "--server=127.0.0.1:10085"],
            stderr=subprocess.DEVNULL
        ).decode()
        data = json.loads(out).get("stat", [])
        if not data:
            print("  暂无流量记录")
        for item in data:
            val_mb = int(item.get("value", 0)) / (1024 * 1024)
            print(f"  {item['name']}: {val_mb:.2f} MB")
    except Exception:
        print("  Xray 未运行或暂无流量数据")

    print("\n--- [sing-box 全局实时流量统计] ---")
    try:
        req = urllib.request.urlopen("http://127.0.0.1:9090/connections", timeout=2)
        c = json.loads(req.read().decode())
        up_mb = c.get("uploadTotal", 0) / (1024 * 1024)
        down_mb = c.get("downloadTotal", 0) / (1024 * 1024)
        active = len(c.get("connections", []))
        print(f"  活跃连接数: {active} | 累计上行: {up_mb:.2f} MB | 累计下行: {down_mb:.2f} MB")
    except Exception:
        print("  sing-box 未运行或暂无流量数据")


if __name__ == "__main__":
    cmd = sys.argv[1]
    if cmd == "rebuild":
        rebuild_configs()
    elif cmd == "list":
        nodes = load_nodes()
        if not nodes:
            print("当前没有任何节点，请先按 2 添加节点。")
        for idx, n in enumerate(nodes, 1):
            sni_info = f" | SNI: {n['sni']}" if "sni" in n else ""
            print(f"[{idx}] {n['tag']} | 内核: {n['core']} | 协议: {n['proto']} | 端口: {n['port']}{sni_info}")
    elif cmd == "links":
        for idx, n in enumerate(load_nodes(), 1):
            print(f"\n[{idx}] {n['tag']} ({n['core']} / {n['proto']}):")
            print(make_link(n))
    elif cmd == "qr":
        idx = int(sys.argv[2]) - 1
        print(make_link(load_nodes()[idx]))
    elif cmd == "del":
        idx = int(sys.argv[2]) - 1
        nodes = load_nodes()
        removed = nodes.pop(idx)
        save_nodes(nodes)
        rebuild_configs()
        print(f"已删除节点: {removed['tag']}")
    elif cmd == "edit_sni":
        idx = int(sys.argv[2]) - 1
        new_sni = sys.argv[3].strip()
        nodes = load_nodes()
        if "sni" in nodes[idx]:
            nodes[idx]["sni"] = new_sni
            save_nodes(nodes)
            rebuild_configs()
            print(f"已将节点 [{nodes[idx]['tag']}] 的 SNI 修改为: {new_sni}")
        else:
            print("该协议不支持修改 SNI")
    elif cmd == "stats":
        show_stats()