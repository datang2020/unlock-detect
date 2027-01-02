#!/bin/bash
# unlock-detect-install.sh — v9.0
set -e
if [ -n "$DEBUG_INSTALL" ]; then
	set -x
fi

warning() { echo -e "\033[31m\033[01m$*\033[0m"; }
error()   { echo -e "\033[31m\033[01m$*\033[0m" && exit 1; }
info()    { echo -e "\033[32m\033[01m$*\033[0m"; }
hint()    { echo -e "\033[33m\033[01m$*\033[0m"; }

APT_UPDATED=0

apt_install() {
  if [ "$APT_UPDATED" -eq 0 ]; then
    apt-get update -qq
    APT_UPDATED=1
  fi
  apt-get install -y "$@"
}

if [ "$EUID" -ne 0 ]; then
	error "请用 root 权限运行"
fi

#### 服务名（支持静默安装 S=xxx）

if [ -z "$S" ]; then
	read -p "请输入服务名 [默认 unlock-detect] : " service_name || true
	service_name=${service_name:-unlock-detect}
	if [[ ! "$service_name" =~ ^[a-zA-Z0-9_-]+$ ]]; then
		error "服务名不符合规则，只接受英文和数字。"
	fi
else
	service_name="$S"
fi

INSTALL_DIR="/opt/${service_name}"

# 节点写法：类型:ID，多个用逗号分隔，如 v2node:5,vless:3；也兼容只写 ID + NODE_TYPE
norm_nodes() { printf '%s' "$1" | sed 's/，/,/g; s/：/:/g' | tr -d '[:space:]' | tr 'A-Z' 'a-z'; }
valid_nodes() { [[ "$1" =~ ^([a-z0-9_-]+:)?[0-9]+(,([a-z0-9_-]+:)?[0-9]+)*$ ]]; }
need_type() { [[ ",$1" =~ ,[0-9]+(,|$) ]]; }   # 有没写类型的 ID
if [ -n "$CHECK_DNS" ] && [ "$CHECK_DNS" != "off" ] \
	&& [[ ! "$CHECK_DNS" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}(,[0-9]{1,3}(\.[0-9]{1,3}){3})*$ ]]; then
	error "CHECK_DNS 只能填 IPv4 地址，多个用逗号分隔，如 1.2.3.4；取消用 CHECK_DNS=off"
fi
if [ -n "$NODE_ID" ]; then
	NODE_ID=$(norm_nodes "$NODE_ID")
	valid_nodes "$NODE_ID" || error "NODE_ID 格式错误，正确写法如 v2node:5,vless:3,anytls:2"
fi

echo_uninstall() {
	echo "systemctl disable --now $1 ; rm -f /etc/systemd/system/$1.service ; rm -rf /opt/$1"
}

if [ -f "/etc/systemd/system/${service_name}.service" ]; then
	if [ "$UPGRADE" = "1" ]; then
		reinstall=u
	else
		hint "该服务已存在，请选择操作："
		echo "  [u] 仅升级程序（保留现有 token/配置，推荐）"
		echo "  [r] 彻底重装（清空所有配置，重新填写 token 等）"
		echo "  其他键退出"
		read -p "请选择 [u/r]: " reinstall || true
	fi
	if [ "${reinstall,,}" == "u" ]; then
		info "升级模式：将只更新 app.py，保留现有配置..."
		# 只更新 app.py，跳过 config.json / 依赖安装部分
		UPGRADE_ONLY=1
	elif [ "${reinstall,,}" == "r" ]; then
		rm -rf "$INSTALL_DIR"
		UPGRADE_ONLY=0
	else
		exit
	fi
else
	UPGRADE_ONLY=0
fi
mkdir -p "$INSTALL_DIR"

command -v python3 >/dev/null 2>&1 || { info "安装 python3..."; apt_install python3; }
command -v curl    >/dev/null 2>&1 || { info "安装 curl...";    apt_install curl; }

if [ "$UPGRADE_ONLY" -eq 0 ]; then
# PORT 支持环境变量或首参数，默认 3000
# INTERVAL 支持环境变量，默认 1800（秒），即每 30 分钟自动检测一次
# NODE_ID / PANEL_URL / PANEL_TOKEN 支持环境变量
PORT="${PORT:-${1:-3000}}"
INTERVAL="${INTERVAL:-1800}"

if [ -z "$NODE_ID" ]; then
	echo "节点写法为 类型:ID，多个用逗号分隔，如 v2node:5,vless:3,anytls:2"
	echo "类型看节点在哪张表：v2_server_v2node 就写 v2node，v2_server_vless 就写 vless"
	read -p "请输入节点（必填）: " NODE_ID || true
	NODE_ID=$(norm_nodes "$NODE_ID")
	valid_nodes "$NODE_ID" || error "节点格式错误，正确写法如 v2node:5,vless:3,anytls:2"
fi

if need_type "$NODE_ID" && [ -z "$NODE_TYPE" ]; then
	read -p "有 ID 没写类型，请输入这些 ID 的协议类型（如 v2node/vless/anytls，必填）: " NODE_TYPE || true
	[ -n "$NODE_TYPE" ] || error "节点协议类型不能为空"
fi

if [ -z "$PANEL_URL" ]; then
	read -p "请输入面板地址（如 https://panel.example.com，可直接回车跳过）: " PANEL_URL || true
fi
PANEL_URL="${PANEL_URL%/}"

if [ -z "$PANEL_TOKEN" ]; then
	read -p "请输入面板 server_token（v2board 配置中的 server_token，可直接回车跳过）: " PANEL_TOKEN || true
fi

CONFIG_PATH="${INSTALL_DIR}/config.json"
if [ ! -f "$CONFIG_PATH" ]; then
	SHOW_TOKEN=$(cat /dev/urandom | tr -dc 'a-f0-9' | head -c 16 2>/dev/null \
	  || python3 -c 'import secrets; print(secrets.token_hex(8))' 2>/dev/null \
	  || date +%s%N | md5sum | head -c 16)
	cat > "$CONFIG_PATH" <<EOF
{
  "show_token": "${SHOW_TOKEN}",
  "port": ${PORT},
  "check_interval": ${INTERVAL},
  "node_id": "${NODE_ID}",
  "node_type": "${NODE_TYPE}",
  "panel_url": "${PANEL_URL}",
  "panel_token": "${PANEL_TOKEN}"
}
EOF
	chmod 600 "$CONFIG_PATH"
else
	info "检测到已有配置，复用现有 token"
fi
fi # end UPGRADE_ONLY==0

# 升级时发现面板信息没填，补问一次（可回车跳过）
if [ "$UPGRADE_ONLY" -eq 1 ] && [ -t 0 ]; then
	_has() { python3 -c "import json,sys; sys.exit(0 if json.load(open(sys.argv[1])).get(sys.argv[2]) else 1)" "${INSTALL_DIR}/config.json" "$1"; }
	[ -n "$PANEL_URL" ] || _has panel_url || read -p "没填面板地址，请输入（可回车跳过）: " PANEL_URL || true
	[ -n "$PANEL_TOKEN" ] || _has panel_token || read -p "没填面板 server_token，请输入（可回车跳过）: " PANEL_TOKEN || true
	PANEL_URL="${PANEL_URL%/}"
fi

# 创建虚拟环境（每次重建，避免残留缓存问题）
VENV="${INSTALL_DIR}/venv"
rm -rf "$VENV"
_venv_ok=0

info "创建 Python 虚拟环境（请稍候）..."
# 确保 python3-venv 已安装，再尝试创建 venv
python3 -m venv --help >/dev/null 2>&1 || apt_install python3-venv >/dev/null 2>&1 || true
python3 -m venv "$VENV" >/dev/null 2>&1 && _venv_ok=1 || true

# python3 本体损坏（如 ensurepip segfault）时的降级链，静默执行
if [ "$_venv_ok" -eq 0 ]; then
  DEBIAN_FRONTEND=noninteractive apt-get install --reinstall -y python3 >/dev/null 2>&1 || true
  apt_install python3-full >/dev/null 2>&1 || true
  python3 -m venv "$VENV" >/dev/null 2>&1 && _venv_ok=1 || true
fi

if [ "$_venv_ok" -eq 0 ]; then
  rm -rf "$VENV"
  python3 -m venv --without-pip "$VENV" >/dev/null 2>&1 && _venv_ok=1 || true
fi

if [ "$_venv_ok" -eq 0 ]; then
  apt_install python3-virtualenv >/dev/null 2>&1 || true
  command -v virtualenv >/dev/null 2>&1 && virtualenv "$VENV" >/dev/null 2>&1 && _venv_ok=1 || true
fi

[ "$_venv_ok" -eq 0 ] && error "无法创建 Python 虚拟环境，python3 已损坏，请手动修复：apt-get install --reinstall python3 python3-venv"

# --without-pip 模式下没有 pip 时，用 get-pip.py 引导
if [ ! -f "${VENV}/bin/pip" ] && [ ! -f "${VENV}/bin/pip3" ]; then
  curl -fsSL https://bootstrap.pypa.io/get-pip.py | "${VENV}/bin/python3" >/dev/null 2>&1 \
    || error "pip 引导安装失败，请检查网络连接"
fi
info "安装依赖 flask / requests（请稍候）..."
"${VENV}/bin/pip" install flask requests PySocks dnspython --timeout 60 >/dev/null 2>&1 \
  || "${VENV}/bin/pip" install flask requests PySocks dnspython --timeout 60 --index-url https://mirrors.aliyun.com/pypi/simple/ >/dev/null 2>&1 \
  || error "依赖安装失败，请检查网络连接或手动执行: ${VENV}/bin/pip install flask requests PySocks dnspython"
PYTHON="${VENV}/bin/python3"

# ── AI 真实浏览器检测（USE_BROWSER=auto|1|0，auto 时内存 >= 900MB 且磁盘 >= 2GB 才装）──
CONFIG_PATH="${INSTALL_DIR}/config.json"
if [ -z "$USE_BROWSER" ] && [ "$UPGRADE_ONLY" -eq 1 ]; then
  USE_BROWSER=$("$PYTHON" -c "import json,sys; v=json.load(open(sys.argv[1])).get('use_browser'); print('' if v is None else int(bool(v)))" "$CONFIG_PATH")
fi
USE_BROWSER="${USE_BROWSER:-auto}"
if [ "$USE_BROWSER" = "auto" ]; then
  _mem=$(awk '/MemTotal/{print int($2/1024)}' /proc/meminfo)
  _disk=$(df -Pm "$INSTALL_DIR" | awk 'NR==2{print $4}')
  if [ "$_mem" -ge 900 ] && [ "$_disk" -ge 2048 ]; then USE_BROWSER=1; else
    USE_BROWSER=0
    hint "内存或磁盘不足，跳过浏览器检测（可用 USE_BROWSER=1 强制开启）"
  fi
fi
if [ "$USE_BROWSER" = "1" ]; then
  info "安装 Chromium（约几百 MB，请稍候）..."
  export PLAYWRIGHT_BROWSERS_PATH="${INSTALL_DIR}/browsers"
  _blog="${INSTALL_DIR}/browser-install.log"
  # 真正启动一次才算装好
  browser_ok() { timeout 60 "$PYTHON" -c "
from playwright.sync_api import sync_playwright
with sync_playwright() as p:
    p.chromium.launch().close()" >>"$_blog" 2>&1; }
  install_browser() {
    "${VENV}/bin/pip" install playwright --timeout 60 >"$_blog" 2>&1 || return 1
    browser_ok && return 0
    "${VENV}/bin/playwright" install --with-deps --only-shell chromium >>"$_blog" 2>&1 && browser_ok && return 0
    # 老系统源里缺 xvfb 之类的包会让整批依赖失败；无界面模式用不到它，改为逐个装必需库
    echo "== 改用精简依赖重试 ==" >>"$_blog"
    apt-get update >>"$_blog" 2>&1 || true
    for _p in libasound2 libatk-bridge2.0-0 libatk1.0-0 libatspi2.0-0 libcairo2 libcups2 libdbus-1-3 \
              libdrm2 libgbm1 libglib2.0-0 libnspr4 libnss3 libpango-1.0-0 libx11-6 libxcb1 libxcomposite1 \
              libxdamage1 libxext6 libxfixes3 libxkbcommon0 libxrandr2 fonts-liberation; do
      DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "$_p" >>"$_blog" 2>&1 || true
    done
    "${VENV}/bin/playwright" install --only-shell chromium >>"$_blog" 2>&1 && browser_ok
  }
  if install_browser; then
    info "Chromium 安装完成"
  else
    USE_BROWSER=0
    warning "Chromium 安装失败，本次降级为网络层检测，日志: ${INSTALL_DIR}/browser-install.log"
  fi
fi

# 不同协议的节点 ID 会重复，必须带协议类型；老配置里没有就补问一次
if [ "$UPGRADE_ONLY" -eq 1 ]; then
  _old_type=$("$PYTHON" -c "import json,sys; print(json.load(open(sys.argv[1])).get('node_type') or '')" "$CONFIG_PATH")
  _nodes="$NODE_ID"
  [ -n "$_nodes" ] || _nodes=$("$PYTHON" -c "import json,sys; print(json.load(open(sys.argv[1])).get('node_id') or '')" "$CONFIG_PATH")
  if need_type "$_nodes" && [ -z "$NODE_TYPE" ] && [ -z "$_old_type" ]; then
    read -p "旧配置缺少节点协议类型，请输入（如 vmess/vless/trojan/shadowsocks/tuic/hysteria/anytls/v2node，必填）: " NODE_TYPE || true
    [ -n "$NODE_TYPE" ] || error "节点协议类型不能为空"
  fi
fi

# 合并新配置项：传了环境变量才覆盖，升级时原配置不动
CHECK_DNS="$CHECK_DNS" PANEL_URL="$PANEL_URL" PANEL_TOKEN="$PANEL_TOKEN" NODE_ID="$NODE_ID" NODE_TYPE="$NODE_TYPE" CHECK_PROXY="$CHECK_PROXY" IP_FAMILY="$IP_FAMILY" STRICT="$STRICT" GEMINI_API_KEY="$GEMINI_API_KEY" \
USE_BROWSER="$USE_BROWSER" "$PYTHON" - "$CONFIG_PATH" <<'CFGEOF'
import json, os, sys
p = sys.argv[1]
with open(p) as f:
    c = json.load(f)
for env, key, default in (("CHECK_PROXY", "check_proxy", ""), ("IP_FAMILY", "ip_family", "auto"),
                          ("GEMINI_API_KEY", "gemini_api_key", ""), ("NODE_TYPE", "node_type", ""), ("NODE_ID", "node_id", ""),
                          ("CHECK_DNS", "check_dns", ""),
                          ("PANEL_URL", "panel_url", ""), ("PANEL_TOKEN", "panel_token", "")):
    v = os.environ.get(env, "")
    c[key] = default if v == "off" else v if v else c.get(key, default)
for old in ("sub_url", "node_name"):
    c.pop(old, None)
c["use_browser"] = os.environ["USE_BROWSER"] == "1"
c["strict"] = os.environ["STRICT"] == "1" if os.environ.get("STRICT") else c.get("strict", False)
with open(p, "w") as f:
    json.dump(c, f, ensure_ascii=False, indent=2)
CFGEOF
chmod 600 "$CONFIG_PATH"

# 清理旧版的订阅检测文件
rm -f "${INSTALL_DIR}/mihomo" "${INSTALL_DIR}/mihomo.ver" "${INSTALL_DIR}/sub.json"

cat > "${INSTALL_DIR}/app.py" <<'PYEOF'
import os, sys, json, time, threading, re, logging, concurrent.futures
import base64, signal, socket, subprocess, tempfile
import requests
from flask import Flask, jsonify, request

logging.basicConfig(level=logging.INFO, format='%(asctime)s %(levelname)s %(message)s')
log = logging.getLogger(__name__)

app = Flask(__name__)
BASE = os.path.dirname(os.path.abspath(__file__))

with open(os.path.join(BASE, 'config.json')) as f:
    cfg = json.load(f)

SHOW_TOKEN     = cfg["show_token"]
PORT           = cfg.get("port", 8080)
CHECK_INTERVAL = cfg.get("check_interval", 1800)
NODE_ID        = cfg.get("node_id", "")
NODE_TYPE      = cfg.get("node_type", "")
PANEL_URL      = cfg.get("panel_url", "").strip().rstrip("/")
# 粘贴时常见的错误：前面多了 = 或引号、漏写协议，自动修正
PANEL_URL = re.sub(r'^.*(?=https?://)', '', PANEL_URL).strip('=\'" ')
if PANEL_URL and "://" not in PANEL_URL:
    PANEL_URL = "https://" + PANEL_URL
PANEL_TOKEN    = cfg.get("panel_token", "").strip('\'" ').lstrip("=")
RESULT_PATH    = os.path.join(BASE, 'result.json')
# 检测流量走节点本机的 socks/http 入站，出口、DNS 解锁、分流才和用户一致
CHECK_PROXY    = cfg.get("check_proxy", "").replace('socks5://', 'socks5h://')
# 只影响检测流量的 DNS，不动系统设置；空 = 用系统 DNS
CHECK_DNS      = [x.strip() for x in cfg.get("check_dns", "").split(",") if x.strip()]
IP_FAMILY      = str(cfg.get("ip_family", "auto"))
USE_BROWSER    = bool(cfg.get("use_browser", False))
STRICT         = bool(cfg.get("strict", False))
GEMINI_API_KEY = cfg.get("gemini_api_key", "")

os.environ.setdefault('PLAYWRIGHT_BROWSERS_PATH', os.path.join(BASE, 'browsers'))
if CHECK_PROXY:
    for _k in ('HTTP_PROXY', 'HTTPS_PROXY', 'http_proxy', 'https_proxy'):
        os.environ[_k] = CHECK_PROXY
elif IP_FAMILY in ('4', '6') and not CHECK_DNS:
    import urllib3.util.connection as _u3
    _u3.allowed_gai_family = lambda: socket.AF_INET if IP_FAMILY == '4' else socket.AF_INET6

TIMEOUT = 12
UA = (
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
    'AppleWebKit/537.36 (KHTML, like Gecko) '
    'Chrome/141.0.0.0 Safari/537.36'
)
HEADERS = {
    'User-Agent': UA,
    'Accept-Language': 'en-US,en;q=0.9',
}

# ─── 工具函数 ────────────────────────────────────────────────

def _err(e):
    """完整异常只进日志；detail 会展示给用户，不能带代理地址等内部信息"""
    log.warning(f"检测异常: {type(e).__name__}: {e}")
    timeout = isinstance(e, requests.exceptions.Timeout)
    return {"status": "error", "detail": "检测失败 · " + ("连接超时" if timeout else "连接或解析异常")}


def _retry(fn):
    """error 会覆盖面板上的旧结果，偶发失败先重试一次"""
    r = fn()
    if r.get("status") == "error":
        time.sleep(3)
        r = fn()
    return r


def _norm(region):
    v = str(region or '').strip().upper()
    return v if re.fullmatch(r'[A-Z]{2,3}', v) else ''

# ─── 各平台检测函数 ──────────────────────────────────────────

def check_exit_ip():
    try:
        r = requests.get('https://api.ip.sb/geoip', headers={'User-Agent': UA}, timeout=TIMEOUT)
        d = r.json()
        region = _norm(d.get('country_code'))
        place  = ' · '.join(filter(None, [d.get('country'), d.get('city')]))
        network = ' · '.join(filter(None, [d.get('isp'), d.get('ip')]))
        return {
            "status": "available",
            "region": region,
            "detail": '\n'.join(filter(None, [place, network])) or '已获取出口信息',
            "ip": d.get('ip'),
        }
    except Exception as e:
        return _err(e)


def check_youtube():
    try:
        r = requests.get(
            'https://www.youtube.com/premium',
            headers={**HEADERS}, timeout=TIMEOUT
        )
        body = r.text
        m = (re.search(r'"INNERTUBE_CONTEXT_GL"\s*:\s*"([A-Z]{2})"', body)
             or re.search(r'"GL"\s*:\s*"([A-Z]{2})"', body))
        region = m.group(1) if m else ''
        if 'www.google.cn' in body or re.search(r'Premium is not available in your country', body, re.I):
            return {"status": "unavailable", "detail": "当前地区不可用", "region": region}
        if r.status_code == 200 and (re.search(r'ad-free', body, re.I) or m):
            return {"status": "available", "detail": "完整可用", "region": region}
        return {"status": "error", "detail": f"检测失败 · HTTP {r.status_code}", "region": region}
    except Exception as e:
        return _err(e)


def _netflix_title(title, exit_region):
    try:
        r = requests.get(
            f'https://www.netflix.com/title/{title}',
            headers={
                **HEADERS,
                'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8',
                'sec-ch-ua': '"Chromium";v="141", "Google Chrome";v="141", "Not_A Brand";v="99"',
                'sec-ch-ua-mobile': '?0',
                'sec-ch-ua-platform': '"Windows"',
            },
            timeout=TIMEOUT, allow_redirects=True
        )
        body = r.text
        m = (re.search(r'"id":"([A-Z]{2})","countryName":', body)
             or re.search(r'netflix\.com/([a-z]{2})/', str(r.url), re.I))
        region = _norm(m.group(1)) if m else exit_region
        if r.status_code == 403:
            return {"status": "unavailable", "detail": "该节点暂不可用", "region": region}
        if r.status_code == 404 or re.search(r'Oh no!', body, re.I):
            return {"status": "partial", "detail": "仅自制内容", "region": region}
        if re.search(r'unsupportedbrowser', body, re.I):
            return {"status": "warning", "detail": "页面要求更新浏览器，无法确认", "region": region}
        if r.status_code == 200:
            return {"status": "available", "detail": "完整解锁", "region": region}
        return {"status": "error", "detail": f"检测失败 · HTTP {r.status_code}", "region": region}
    except Exception as e:
        return _err(e)


def check_netflix(exit_region=''):
    """两部非自制剧，任意一部能打开就算解锁，避免单片下架造成误报"""
    r = _netflix_title('81280792', exit_region)
    if r['status'] == 'partial':
        r2 = _netflix_title('70143836', exit_region)
        if r2['status'] == 'available':
            return r2
    return r


def check_disney(exit_region=''):
    try:
        r = requests.post(
            'https://disney.api.edge.bamgrid.com/graph/v1/device/graphql',
            headers={
                'Accept-Language': 'en',
                'Authorization': 'ZGlzbmV5JmJyb3dzZXImMS4wLjA.Cu56AgSfBTDag5NiRA81oLHkDZfu5L3CKadnefEAY84',
                'Content-Type': 'application/json',
                'User-Agent': UA,
            },
            json={
                "query": "mutation registerDevice($input: RegisterDeviceInput!) { registerDevice(registerDevice: $input) { grant { grantType assertion } } }",
                "variables": {"input": {
                    "applicationRuntime": "chrome",
                    "attributes": {
                        "browserName": "chrome", "browserVersion": "141",
                        "manufacturer": "microsoft", "model": None,
                        "operatingSystem": "windows", "operatingSystemVersion": "10",
                        "osDeviceIds": []
                    },
                    "deviceFamily": "browser",
                    "deviceLanguage": "en",
                    "deviceProfile": "windows",
                }}
            },
            timeout=TIMEOUT,
        )
        if r.status_code == 429 or r.status_code >= 500:
            return {"status": "error", "detail": f"检测失败 · HTTP {r.status_code}", "region": exit_region}
        if r.status_code != 200:
            return {"status": "unavailable", "detail": "该节点暂不可用", "region": exit_region}
        d = r.json()
        sdk     = (d.get('extensions') or {}).get('sdk') or {}
        session = sdk.get('session') or {}
        loc     = session.get('location') or {}
        region  = _norm(loc.get('countryCode')) or exit_region
        supported = (session.get('inSupportedLocation') is True
                     or str(session.get('inSupportedLocation')).lower() == 'true')
        return {
            "status": "available" if supported else "unavailable",
            "detail": "完整可用" if supported else "当前地区不可用",
            "region": region,
        }
    except Exception as e:
        return _err(e)


def check_prime(exit_region=''):
    try:
        r = requests.get(
            'https://www.primevideo.com/',
            headers={**HEADERS}, timeout=TIMEOUT
        )
        body = r.text
        m = re.search(r'"currentTerritory":"([A-Z]{2})"', body)
        region = m.group(1) if m else exit_region
        if re.search(r'isServiceRestricted', body, re.I):
            return {"status": "unavailable", "detail": "服务受地区限制", "region": region}
        if r.status_code == 200 and m:
            return {"status": "available", "detail": "完整可用", "region": region}
        return {"status": "error", "detail": "无法确认服务地区", "region": region}
    except Exception as e:
        return _err(e)


def check_tiktok(exit_region=''):
    headers = {
        'User-Agent': UA,
        'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8',
        'Accept-Language': 'en-US,en;q=0.9',
    }
    def _parse(r):
        body = r.text
        code = r.status_code
        final_url = str(r.url)
        src = body.replace('&quot;', '"')
        m = re.search(r'["\'](?:region|regionCode)["\']\s*:\s*["\']([A-Z]{2})["\']', src, re.I)
        region = _norm(m.group(1)) if m else ''
        if code == 451 or '/notfound' in final_url:
            return {"status": "unavailable", "detail": "当前地区不受支持", "region": region or exit_region}
        if re.search(r'unsupported[-_/]?(?:country|region)|not[-_/]?available[-_/]?(?:country|region)', final_url, re.I):
            return {"status": "unavailable", "detail": "当前地区不受支持", "region": region or exit_region}
        if re.search(r'(?:our services|this service|tiktok)\s+(?:are|is|isn\'t)?\s*(?:currently\s+)?not available\s+in\s+(?:your\s+)?(?:country|region)', body, re.I):
            return {"status": "unavailable", "detail": "当前地区不受支持", "region": region or exit_region}
        # 这些地区首页能打开，但 TikTok 不提供服务
        if (region or exit_region) in ('HK', 'CN', 'IN'):
            return {"status": "unavailable", "detail": "当前地区不受支持", "region": region or exit_region}
        if code == 200 and region:
            return {"status": "available", "detail": "完整可用", "region": region}
        if code in (403, 429):
            return {"status": "warning", "detail": "请求被拒绝，可能触发风控", "region": region or exit_region}
        if code == 200 and re.search(r'TikTok|SIGI_STATE|__UNIVERSAL_DATA_FOR_REHYDRATION__', body, re.I):
            return {"status": "available", "detail": "页面可访问，未能解析地区", "region": region or exit_region}
        if 200 <= code < 400:
            return {"status": "available", "detail": "入口可访问，状态待确认", "region": region or exit_region}
        return {"status": "error", "detail": f"检测失败 · HTTP {code}", "region": region or exit_region}
    try:
        r1 = requests.get('https://www.tiktok.com/', headers=headers, timeout=TIMEOUT, allow_redirects=True)
        res = _parse(r1)
        if res['status'] in ('available', 'unavailable'):
            return res
        try:
            r2 = requests.get('https://www.tiktok.com/explore', headers=headers, timeout=TIMEOUT, allow_redirects=True)
            res2 = _parse(r2)
            return res2 if res2['status'] != 'error' else res
        except Exception:
            return res
    except Exception as e:
        return _err(e)


def check_bbc(exit_region=''):
    try:
        r = requests.get(
            'https://open.live.bbc.co.uk/mediaselector/6/select/version/2.0/mediaset/pc/vpid/bbc_one_london/format/json/jsfunc/JS_callbacks0',
            headers={'User-Agent': UA}, timeout=TIMEOUT
        )
        body = r.text
        if re.search(r'geolocation', body, re.I):
            return {"status": "unavailable", "detail": "仅限英国地区", "region": exit_region}
        if re.search(r'vs-hls-push-uk', body, re.I):
            return {"status": "available", "detail": "英国内容可播放", "region": "GB"}
        return {"status": "error", "detail": "无法确认播放权限", "region": exit_region}
    except Exception as e:
        return _err(e)


def check_abema(exit_region=''):
    try:
        r = requests.get(
            'https://api.abema.io/v1/ip/check?device=android',
            headers={'User-Agent': 'Dalvik/2.1.0 (Linux; U; Android 14)'}, timeout=TIMEOUT
        )
        d = r.json()
        region = _norm(d.get('isoCountryCode')) or exit_region
        if not d.get('isoCountryCode'):
            return {"status": "unavailable", "detail": "该节点暂不可用", "region": region}
        if region == 'JP':
            return {"status": "available", "detail": "日本版完整可用", "region": region}
        return {"status": "partial", "detail": "仅海外版内容", "region": region}
    except Exception as e:
        return _err(e)



def check_bilibili(exit_region=''):
    try:
        r = requests.get(
            'https://api.bilibili.com/pgc/player/web/playurl?avid=18281381&cid=29892777&qn=0&type=&otype=json&ep_id=183799&fourk=1&fnver=0&fnval=16&module=bangumi',
            headers={'User-Agent': UA}, timeout=TIMEOUT
        )
        d = r.json()
        code = int(d.get('code', -1))
        if code == 0:
            return {"status": "available", "detail": "地区限定内容可播放", "region": exit_region}
        if code == -10403:
            return {"status": "unavailable", "detail": "地区限定内容不可用", "region": exit_region}
        return {"status": "error", "detail": f"检测失败 · code {code}", "region": exit_region}
    except Exception as e:
        return _err(e)


def check_googleplay(exit_region=''):
    try:
        r = requests.get(
            'https://play.google.com/',
            headers={**HEADERS, 'Accept-Language': 'en-US;q=0.9'}, timeout=TIMEOUT
        )
        body = r.text
        m = re.search(r'<div class="yVZQTb">\s*([^<(]+)', body)
        place = m.group(1).strip() if m else ''
        if r.status_code == 200 and place:
            return {"status": "info", "detail": f"Google Play 识别为 {place}", "region": exit_region, "region_name": place}
        if r.status_code == 200:
            return {"status": "available", "detail": "页面可访问，未能解析地区", "region": exit_region}
        return {"status": "error", "detail": f"检测失败 · HTTP {r.status_code}", "region": exit_region}
    except Exception as e:
        return _err(e)


_CLAUDE_SUPPORTED = (
    ',AL,DZ,AD,AO,AG,AR,AM,AU,AT,AZ,BS,BH,BD,BB,BE,BZ,BJ,BT,BO,BA,BW,BR,BN,BG,BF,BI,'
    'CV,KH,CM,CA,CF,TD,CL,CO,KM,CG,CR,CI,HR,CY,CZ,DK,DJ,DM,DO,EC,EG,SV,GQ,ER,EE,SZ,'
    'ET,FJ,FI,FR,GA,GM,GE,DE,GH,GR,GD,GT,GN,GW,GY,HT,HN,HU,IS,IN,ID,IQ,IE,IL,IT,JM,'
    'JP,JO,KZ,KE,KI,KW,KG,LA,LV,LB,LS,LR,LY,LI,LT,LU,MG,MW,MY,MV,ML,MT,MH,MR,MU,MX,'
    'FM,MD,MC,MN,ME,MA,MZ,NA,NR,NP,NL,NZ,NI,NE,NG,MK,NO,OM,PK,PW,PS,PA,PG,PY,PE,PH,'
    'PL,PT,QA,RO,RW,KN,LC,VC,WS,SM,ST,SA,SN,RS,SC,SL,SG,SK,SI,SO,SB,ZA,KR,SS,ES,LK,'
    'SD,SR,SE,CH,TW,TJ,TZ,TH,TL,TG,TO,TT,TN,TR,TM,TV,UG,UA,AE,GB,US,UY,UZ,VU,VA,VN,'
    'ZM,ZW,'
)


# ─── AI 服务检测 ─────────────────────────────────────────────
# 三层证据，任何一层明确拒绝就不会报"可用"：
#   1. API 层：不带 key 请求官方 API，地区封锁先于鉴权返回（401 = 地区放行）
#   2. 网页层：区分 地区拒绝 / IP 被封 / 人机验证，而不是只看能否连上
#   3. 浏览器层：真实 Chromium 打开页面，确认输入框或登录框真的出现
# 状态: ok / region / blocked / challenge / timeout / unknown

AI_KEYS = ('chatgpt', 'claude', 'gemini')
AI_WEB = {
    'chatgpt': 'https://chatgpt.com/',
    'claude':  'https://claude.ai/login',
    'gemini':  'https://gemini.google.com/app',
}
AI_READY = {
    'chatgpt': '#prompt-textarea, textarea, [contenteditable="true"]',
    'claude':  'input[type="email"], [data-testid="email"]',
    'gemini':  'rich-textarea, textarea, [contenteditable="true"]',
}

# Gemini 不支持的地区（香港、澳门已在谷歌官方支持列表里）。
# 输入框可能照常显示，发消息才报 1060，所以不能只看输入框
_GEMINI_UNSUPPORTED = ('CN', 'RU', 'BY', 'IR', 'KP', 'SY', 'CU')
_ISO3 = {'HKG': 'HK', 'MAC': 'MO', 'CHN': 'CN', 'RUS': 'RU', 'BLR': 'BY', 'IRN': 'IR', 'PRK': 'KP',
         'SYR': 'SY', 'CUB': 'CU', 'SGP': 'SG', 'JPN': 'JP', 'TWN': 'TW', 'KOR': 'KR', 'VNM': 'VN',
         'USA': 'US', 'GBR': 'GB', 'DEU': 'DE', 'FRA': 'FR', 'NLD': 'NL', 'MYS': 'MY', 'THA': 'TH',
         'IDN': 'ID', 'PHL': 'PH', 'IND': 'IN', 'AUS': 'AU', 'CAN': 'CA',
         'BRA': 'BR', 'TUR': 'TR', 'ITA': 'IT', 'ESP': 'ES', 'POL': 'PL', 'SWE': 'SE', 'CHE': 'CH',
         'FIN': 'FI', 'NOR': 'NO', 'IRL': 'IE', 'AUT': 'AT', 'BEL': 'BE', 'DNK': 'DK', 'UKR': 'UA',
         'KAZ': 'KZ', 'ARE': 'AE', 'ZAF': 'ZA', 'MEX': 'MX', 'ARG': 'AR', 'CHL': 'CL', 'COL': 'CO',
         'PER': 'PE', 'NZL': 'NZ', 'ISR': 'IL', 'NGA': 'NG', 'EGY': 'EG', 'SAU': 'SA', 'PAK': 'PK',
         'BGD': 'BD', 'KHM': 'KH', 'LAO': 'LA', 'MMR': 'MM', 'MNG': 'MN', 'ROU': 'RO', 'BGR': 'BG',
         'CZE': 'CZ', 'HUN': 'HU', 'PRT': 'PT', 'GRC': 'GR', 'LUX': 'LU', 'EST': 'EE', 'LVA': 'LV',
         'LTU': 'LT', 'ISL': 'IS', 'MDA': 'MD'}

_RE_REGION_URL = re.compile(r'unavailable-in-region|unsupported[-_]?(?:country|region)', re.I)
_RE_REGION_TEXT = re.compile(
    r"unsupported_country"
    r"|(?:not|isn.t)\s+(?:currently\s+|yet\s+)?(?:supported|available)\s+in\s+(?:your|this)\s+(?:country|region|location)"
    r"|only available in certain regions"
    r"|尚未在你所在的(?:地区|国家)|(?:在|於|在您|在你)所在的?(?:地区|地區|国家|國家).{0,8}(?:不可用|不支持|無法使用)"
    r"|[（(]1060[）)]"
    r"|country, region, or territory not supported", re.I)
_RE_BLOCKED = re.compile(
    r'sorry, you have been blocked|you have been blocked|error code:?\s*10(?:05|06|07|08|09|10|12|20)\b', re.I)
_RE_CHALLENGE = re.compile(
    r'just a moment\.\.\.|verify you are human|verifying you are human|performing security verification'
    r'|unusual traffic from your computer', re.I)


def _lookup(host, port, family):
    if not CHECK_DNS or re.fullmatch(r'[\d.]+|[0-9a-fA-F:]+:[0-9a-fA-F:.]*', host):
        return socket.getaddrinfo(host, port, family, socket.SOCK_STREAM)
    import dns.resolver
    rs = dns.resolver.Resolver(configure=False)
    rs.nameservers, rs.lifetime = CHECK_DNS, 6
    out = []
    # 和系统习惯一致，有 IPv6 时优先
    for fam, rtype in ((socket.AF_INET6, 'AAAA'), (socket.AF_INET, 'A')):
        if family not in (socket.AF_UNSPEC, fam) or (fam == socket.AF_INET6 and not _has_v6()):
            continue
        try:
            for r in rs.resolve(host, rtype):
                out += socket.getaddrinfo(r.address, port, fam, socket.SOCK_STREAM)
        except dns.resolver.NoAnswer:
            pass
    return out


class _FamilyProxy:
    """只监听 127.0.0.1 的转发器：控制 IPv4/IPv6，并可用 CHECK_DNS 解析域名"""
    def __init__(self, family):
        self.family = family
        self.srv = socket.create_server(('127.0.0.1', 0))
        self.url = 'http://127.0.0.1:%d' % self.srv.getsockname()[1]
        threading.Thread(target=self._accept, daemon=True).start()

    def _accept(self):
        while True:
            c, _ = self.srv.accept()
            threading.Thread(target=self._serve, args=(c,), daemon=True).start()

    def _serve(self, c):
        u = None
        try:
            c.settimeout(20)
            buf = b''
            while b'\r\n\r\n' not in buf and len(buf) < 65536:
                chunk = c.recv(4096)
                if not chunk:
                    return
                buf += chunk
            method, target = buf.split(b' ', 2)[:2]
            if method != b'CONNECT':
                c.sendall(b'HTTP/1.1 405 Method Not Allowed\r\n\r\n')
                return
            host, _, port = target.decode().rpartition(':')
            for ai in _lookup(host.strip('[]'), int(port), self.family):
                try:
                    u = socket.socket(ai[0], ai[1])
                    u.settimeout(8)
                    u.connect(ai[4])
                    break
                except OSError:
                    u.close()
                    u = None
            if u is None:
                c.sendall(b'HTTP/1.1 502 Bad Gateway\r\n\r\n')
                return
            c.sendall(b'HTTP/1.1 200 OK\r\n\r\n')
            for s in (c, u):
                s.settimeout(60)
            t = threading.Thread(target=self._pipe, args=(u, c), daemon=True)
            t.start()
            self._pipe(c, u)
            t.join()
        except Exception:
            pass
        finally:
            c.close()
            if u:
                u.close()

    @staticmethod
    def _pipe(a, b):
        try:
            while True:
                data = a.recv(65536)
                if not data:
                    break
                b.sendall(data)
        except OSError:
            pass
        try:
            b.shutdown(socket.SHUT_WR)
        except OSError:
            pass


_dns_proxies = {}
_dns_lock = threading.Lock()


def _dns_proxy(fam=''):
    fam = fam or (IP_FAMILY if IP_FAMILY in ('4', '6') else '')
    with _dns_lock:
        if fam not in _dns_proxies:
            _dns_proxies[fam] = _FamilyProxy(
                {'4': socket.AF_INET, '6': socket.AF_INET6}.get(fam, socket.AF_UNSPEC))
        return _dns_proxies[fam].url


def _curl(url, fam=None, headers=None):
    """用 curl 请求，可强制 IPv4/IPv6；敏感头走 stdin，不出现在进程列表里"""
    with tempfile.TemporaryDirectory() as td:
        hp, bp = os.path.join(td, 'h'), os.path.join(td, 'b')
        cmd = ['curl', '-s', '-L', '--max-redirs', '5', '--compressed', '-m', str(TIMEOUT),
               '-A', UA, '-H', '@-', '-D', hp, '-o', bp, '-w', '%{http_code} %{url_effective}']
        if CHECK_PROXY:
            cmd += ['-x', CHECK_PROXY]
        elif CHECK_DNS:
            cmd += ['-x', _dns_proxy(fam)]     # 协议族由本地转发器控制
        elif fam:
            cmd.append('-' + fam)
        hdr = {'Accept-Language': 'en-US,en;q=0.9'}
        hdr.update(headers or {})
        try:
            p = subprocess.run(cmd + [url], input='\n'.join(f'{k}: {v}' for k, v in hdr.items()),
                               capture_output=True, text=True, timeout=TIMEOUT + 5)
        except Exception:
            return None
        code, _, final = p.stdout.partition(' ')
        if p.returncode != 0 or not code.isdigit() or int(code) == 0:
            return None

        def rd(path):
            try:
                with open(path, encoding='utf-8', errors='replace') as f:
                    return f.read()
            except OSError:
                return ''
        return {'code': int(code), 'url': final, 'headers': rd(hp), 'body': rd(bp)}


def _curl2(*a, **kw):
    return _curl(*a, **kw) or _curl(*a, **kw)   # 偶发超时重试一次


def _classify_web(name, r):
    if r is None:
        return 'timeout'
    body = r['body']
    if _RE_REGION_URL.search(r['url']) or 'unsupported_country' in body:
        return 'region'
    if re.search(r'^cf-mitigated:\s*challenge', r['headers'], re.I | re.M) or '/sorry/' in r['url']:
        return 'challenge'
    if _RE_BLOCKED.search(body):
        return 'blocked'
    if name == 'gemini':
        # Gemini 是前端渲染，200 不代表能用，只认页面里的功能开关
        if '45631641,null,true' in body:
            return 'ok'
        if '45631641,null,false' in body:
            return 'region'
        return 'unknown'
    return 'ok' if r['code'] == 200 else 'unknown'


def _classify_api(name, r):
    if r is None:
        return 'timeout'
    code, body = r['code'], r['body']
    if name == 'chatgpt' and 'unsupported_country' in body:
        return 'region'
    if name == 'claude' and code == 403 and 'Request not allowed' in body:
        return 'region'
    if name == 'gemini':
        if 'User location is not supported' in body:
            return 'region'
        return 'ok' if code == 200 else 'unknown'
    if code == 401:
        return 'ok'
    return 'blocked' if _RE_BLOCKED.search(body) else 'unknown'


def _has_v6():
    try:
        s = socket.socket(socket.AF_INET6, socket.SOCK_DGRAM)
        try:
            s.connect(('2606:4700:4700::1111', 53))
            return True
        finally:
            s.close()
    except OSError:
        return False


def _families():
    if CHECK_PROXY:
        return ['']          # 走代理时由代理内核决定 v4/v6，和用户一致
    if IP_FAMILY in ('4', '6'):
        return [IP_FAMILY]
    return ['4', '6'] if _has_v6() else ['4']


def probe_ai_net(name):
    out = {}
    for fam in _families():
        page = _curl2(AI_WEB[name], fam)
        d = {'web': _classify_web(name, page), 'api': None, 'loc': '', 'ip': ''}
        if name == 'gemini' and page:
            m = re.search(r',2,1,200,"([A-Z]{3})"', page['body'])   # 谷歌自己识别的地区
            d['gcode'] = m.group(1) if m else ''
            d['loc'] = _ISO3.get(d['gcode'], '')
        if name == 'chatgpt':
            d['api'] = _classify_api(name, _curl2('https://api.openai.com/v1/models', fam))
        elif name == 'claude':
            d['api'] = _classify_api(name, _curl2('https://api.anthropic.com/v1/models', fam,
                                                  {'anthropic-version': '2023-06-01'}))
        elif GEMINI_API_KEY:
            d['api'] = _classify_api(name, _curl2(
                'https://generativelanguage.googleapis.com/v1beta/models', fam,
                {'x-goog-api-key': GEMINI_API_KEY}))
        if name != 'gemini':
            host = 'chatgpt.com' if name == 'chatgpt' else 'claude.ai'
            t = _curl2(f'https://{host}/cdn-cgi/trace', fam)
            for line in (t['body'].splitlines() if t else []):
                if line.startswith('loc='):
                    d['loc'] = _norm(line[4:])
                elif line.startswith('ip='):
                    d['ip'] = line[3:].strip()
        out[fam] = d
    return out


def _family_verdict(name, d):
    # Gemini 的 API 封锁和网页是两套规则，API 被拒不代表网页不能用
    states = [d['web']] if name == 'gemini' else [d['web'], d['api']]
    if name == 'claude' and d['loc'] and f",{d['loc']}," not in _CLAUDE_SUPPORTED:
        return 'region'
    if name == 'gemini':
        if d['loc'] in _GEMINI_UNSUPPORTED:
            return 'region'
        # 谷歌给出了支持的地区（且和出口一致，见 judge_ai）就算放行，不依赖浏览器。
        # 港澳虽在官方列表，但实测会报 1060，仍要浏览器确认
        if d['web'] == 'unknown' and d.get('gcode') and d['loc'] not in ('HK', 'MO'):
            return 'ok'
    for bad in ('region', 'blocked'):
        if bad in states:
            return bad
    if all(s == 'timeout' for s in states):
        return 'timeout'
    if name != 'gemini' and d['api'] == 'timeout':
        return 'unknown'
    return 'ok' if 'ok' in states else 'unknown'


# detail 会直接展示给用户，用大白话；技术依据只写日志（unlock-detect test 可看）
_BAD_TEXT = {'region': '该地区不支持', 'blocked': '该节点暂不可用', 'timeout': '连接超时'}


def judge_ai(name, nets, browser, exit_region=''):
    """综合判定。browser 为 None 表示没有启用/没跑成浏览器检测"""
    # Gemini 以 IPv4 为准：常见 IPv6 段被谷歌误标成中国，而用户实际走 IPv4、能正常使用
    if name == 'gemini' and nets.get('4', {}).get('web', 'timeout') != 'timeout':
        nets = {'4': nets['4']}
    region = next((d['loc'] for d in nets.values() if d['loc']), '') or exit_region

    def res(status, detail):
        return {'status': status, 'detail': detail, 'region': region}

    # 页面没给出地区时按出口判断；Gemini 单独解锁到别的地区时以页面识别的为准
    if name == 'gemini' and region in _GEMINI_UNSUPPORTED:
        return res('unavailable', _BAD_TEXT['region'])

    # 页面地区和机器出口不一致 = 靠 DNS 解锁换来的地区。页面能打开，但对话仍可能报 1060，
    # 输入框正常也不能说明问题，所以不算可用
    if name == 'gemini' and exit_region and any(d['loc'] and d['loc'] != exit_region for d in nets.values()):
        return res('unavailable', '页面地区与出口不一致，对话不可用')

    verdicts = {f: _family_verdict(name, d) for f, d in nets.items()}
    # 双栈时一个协议族纯超时，浏览器会自动回落到另一个，不算故障
    live = {f: v for f, v in verdicts.items() if v != 'timeout'} or verdicts
    bad = {f: v for f, v in live.items() if v in _BAD_TEXT}
    api_note = ''
    if name == 'gemini' and any(d['api'] == 'region' for d in nets.values()):
        api_note = '，API 不可用'

    if all(v == 'timeout' for v in live.values()):
        return res('error', '检测失败 · 连接超时')   # 连不上不等于明确受限
    if bad and len(bad) == len(live):
        return res('unavailable', _BAD_TEXT[next(iter(bad.values()))])
    if browser in ('region', 'blocked'):
        return res('unavailable', _BAD_TEXT[browser])
    if bad:
        return res('unavailable', '部分网络下不可用')   # IPv4/IPv6 其中一个被拦
    if browser == 'ok':
        return res('available', '网页可用' + api_note)

    passed = all(v == 'ok' for v in live.values())
    if not passed:
        why = '页面打不开' if browser == 'timeout' else '无法确认能否使用'
        return res('warning', why + api_note)
    if browser is None and all(nets[f]['web'] == 'ok' for f in live):
        return res('available', '网页可用' + api_note)
    challenged = browser == 'challenge' or any(nets[f]['web'] == 'challenge' for f in live)
    why = '可能需要人机验证' if challenged else '部分功能可能受限'
    return res('warning' if STRICT else 'partial', '地区支持，' + why + api_note)


# ── 其他 AI：官方入口能正常响应、没有被地区或 IP 拦截 ──
# key: (名称, 检测地址, Cloudflare trace 域名)
EXTRA_AI = {
    'copilot':        ('Microsoft Copilot', 'https://copilot.microsoft.com/', ''),
    'grok':           ('Grok', 'https://grok.com/', 'grok.com'),
    'perplexity':     ('Perplexity', 'https://www.perplexity.ai/', 'www.perplexity.ai'),
    'cursor':         ('Cursor', 'https://cursor.com/', ''),
    'github_copilot': ('GitHub Copilot', 'https://api.githubcopilot.com/models', ''),
    'groq':           ('Groq', 'https://api.groq.com/openai/v1/models', 'api.groq.com'),
    'huggingface':    ('Hugging Face', 'https://huggingface.co/api/models?limit=1', ''),
    'poe':            ('Poe', 'https://poe.com/', 'poe.com'),
}


def _extra_state(r):
    if r is None:
        return 'timeout'
    if r['code'] == 451 or _RE_REGION_URL.search(r['url']) or 'unsupported_country' in r['body']:
        return 'region'
    if re.search(r'^cf-mitigated:\s*challenge', r['headers'], re.I | re.M):
        return 'challenge'
    if _RE_BLOCKED.search(r['body']) or r['code'] == 403:
        return 'blocked'
    # 接口不带 key 返回 400/401 = 已经放行到鉴权这一步
    return 'ok' if r['code'] < 400 or r['code'] in (400, 401) else 'unknown'


def check_extra_ai(key, exit_region=''):
    _, url, trace = EXTRA_AI[key]
    states = {f: _extra_state(_curl2(url, f)) for f in _families()}
    region = ''
    if trace:
        for f in states:
            t = _curl2(f'https://{trace}/cdn-cgi/trace', f)
            m = re.search(r'^loc=([A-Z]{2})', t['body'], re.M) if t else None
            if m:
                region = m.group(1)
                break
    live = [v for v in states.values() if v != 'timeout']
    good = ('ok',) if STRICT else ('ok', 'challenge')
    if not live:
        status = 'error'
    else:
        status = 'available' if all(v in good for v in live) else 'unavailable'
    return {'status': status, 'detail': json.dumps(states), 'region': region or exit_region}


# ── 浏览器层（独立子进程，跑完即释放内存，卡死可整组杀掉）──

def _page_state(page, name):
    """看渲染后用户真正看到的内容"""
    text = page.evaluate("document.title + '\\n' + (document.body ? document.body.innerText : '')")
    if _RE_REGION_URL.search(page.url) or _RE_REGION_TEXT.search(text):
        return 'region'
    if _RE_BLOCKED.search(text):
        return 'blocked'
    if _RE_CHALLENGE.search(text) or '/sorry/' in page.url:
        return 'challenge'
    if page.locator(AI_READY[name]).locator('visible=true').count():
        return 'ok'
    return 'unknown'


def browser_main():
    from playwright.sync_api import sync_playwright
    opts = {'headless': True, 'args': ['--disable-dev-shm-usage']}
    if CHECK_PROXY:
        opts['proxy'] = {'server': CHECK_PROXY.replace('socks5h://', 'socks5://')}
    elif CHECK_DNS:
        opts['proxy'] = {'server': _dns_proxy()}
    elif IP_FAMILY in ('4', '6'):
        opts['proxy'] = {'server': _FamilyProxy(
            socket.AF_INET if IP_FAMILY == '4' else socket.AF_INET6).url}
    out = {}
    with sync_playwright() as p:
        b = p.chromium.launch(**opts)
        for name in AI_KEYS:
            ctx = b.new_context(locale='en-US')
            state = 'unknown'
            try:
                page = ctx.new_page()
                try:
                    page.goto(AI_WEB[name], wait_until='domcontentloaded', timeout=30000)
                except Exception:
                    state = 'timeout'
                if state != 'timeout':
                    end, ok_seen = time.time() + 25, 0
                    while time.time() < end:
                        try:
                            state = _page_state(page, name)
                        except Exception:       # 页面跳转瞬间
                            state = 'unknown'
                        if state in ('region', 'blocked'):
                            break
                        # 连续三次看到输入框才算，防止加载后又弹出地区提示
                        ok_seen = ok_seen + 1 if state == 'ok' else 0
                        if ok_seen >= 3:
                            break
                        page.wait_for_timeout(1000)
            except Exception as e:
                log.warning(f"浏览器检测 {name} 异常: {e}")
            finally:
                ctx.close()
            out[name] = state
            print('@@' + json.dumps(out), flush=True)
        b.close()


def probe_ai_browser():
    if not USE_BROWSER:
        return {}
    p = subprocess.Popen([sys.executable, os.path.abspath(__file__), '--browser'],
                         stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, start_new_session=True)
    try:
        so, se = p.communicate(timeout=210)
    except subprocess.TimeoutExpired:
        os.killpg(p.pid, signal.SIGKILL)
        so, se = p.communicate()
        log.warning("浏览器检测超时，已终止")
    lines = [x[2:] for x in so.splitlines() if x.startswith('@@')]
    if not lines:
        log.warning(f"浏览器检测未成功: {se.strip()[-300:]}")
        return {}
    return json.loads(lines[-1])


def parse_nodes(ids, default_type):
    """'v2node:5,vless:3,7' -> [('v2node', 5), ('vless', 3), (default_type, 7)]，去重"""
    out = []
    for item in str(ids).split(','):
        t, _, nid = item.strip().rpartition(':')
        if nid.isdigit() and (t or default_type, int(nid)) not in out:
            out.append((t or default_type, int(nid)))
    return out


# ─── 上报面板 ────────────────────────────────────────────────

_REPORT_PLATFORMS = {
    'youtube_premium', 'netflix', 'disney_plus', 'prime_video', 'tiktok',
    'bbc_iplayer', 'abema', 'bilibili_intl', 'google_play',
    'chatgpt', 'claude', 'gemini',
} | set(EXTRA_AI)
_STATUSES = {'available', 'unavailable'}


def _binary(key, info):
    """对外只有 可用 / 不支持；细分原因只进日志"""
    st = info.get('status')
    ok = st in ('available', 'info')
    if key in AI_KEYS and st == 'partial':
        ok = True       # 地区和 IP 都放行，只差人机验证，真人能过
    log.info(f"{key}: {'可用' if ok else '不支持'}（{st} {info.get('detail', '')}）")
    return {'status': 'available' if ok else 'unavailable', 'detail': '',
            'region': info.get('region', ''), 'checked_at': info.get('checked_at') or int(time.time())}


def report_to_panel(results):
    missing = [n for n, v in (("面板地址", PANEL_URL), ("面板 token", PANEL_TOKEN),
                              ("节点", parse_nodes(NODE_ID, NODE_TYPE))) if not v]
    if missing:
        log.warning(f"未上报面板：没填{'、'.join(missing)}")
        return
    # 通用 payload，节点类型和 ID 在下面逐个填
    base_payload = {}
    exit_info = results.get("exit", {})
    if exit_info.get("ip") or exit_info.get("region"):
        base_payload["exit"] = {
            "ip":     exit_info.get("ip", ""),
            "region": exit_info.get("region", ""),
        }
    for key, info in results.items():
        if key not in _REPORT_PLATFORMS:
            continue
        if not isinstance(info, dict):
            continue
        if info.get("status") not in _STATUSES:
            continue
        entry = {"status": info["status"], "checked_at": info.get("checked_at") or int(time.time())}
        if info.get("region"):
            entry["region"] = info["region"]
        if info.get("detail"):
            entry["detail"] = str(info["detail"])[:200]
        base_payload[key] = entry
    url = PANEL_URL + "/api/v1/server/xmnUnlock/unlock"
    # 只检测一次，对每个节点分别上报，失败重试，避免漏报一次就在面板上过期
    # 所有平台放在同一次请求里：有的面板每次上报会先清空该节点旧结果，分开发会互相清掉
    count = len(base_payload) - ("exit" in base_payload)
    for ntype, nid in parse_nodes(NODE_ID, NODE_TYPE):
        payload = dict(base_payload, node_id=nid)
        payload["node-type"] = ntype
        for attempt in range(3):
            if attempt:
                time.sleep(5 * attempt)
            try:
                with requests.Session() as sess:
                    sess.trust_env = not (CHECK_PROXY or CHECK_DNS)   # 上报直连面板，不走检测线路
                    r = sess.post(url, json=payload, params={"token": PANEL_TOKEN}, timeout=15)
                if r.status_code == 200:
                    log.info(f"上报面板成功 {ntype}:{nid}（{count} 项）: {r.text[:200]}")
                    break
                log.warning(f"上报面板失败 {ntype}:{nid}: HTTP {r.status_code} {r.text[:200]}")
                if 400 <= r.status_code < 500 and r.status_code != 429:
                    break       # 参数或 token 错误，重试无意义
            except Exception as e:
                # 异常文本里带 URL，去掉 token 再写日志
                log.error(f"上报面板异常 {ntype}:{nid}: {str(e).replace(PANEL_TOKEN, '***')}")


# ─── 调度 & 缓存 ─────────────────────────────────────────────

_cache = {}
_lock  = threading.Lock()


_run_lock = threading.Lock()


def run_all_checks(report=True):
    if not _run_lock.acquire(blocking=False):
        log.info("已有检测在运行，跳过本次触发")
        return None
    try:
        return _run_all_checks(report)
    finally:
        _run_lock.release()


def _run_all_checks(report):
    if CHECK_DNS and not CHECK_PROXY:
        for k in ('HTTP_PROXY', 'HTTPS_PROXY', 'http_proxy', 'https_proxy'):
            os.environ[k] = _dns_proxy()
        log.info(f"检测使用指定 DNS: {', '.join(CHECK_DNS)}")
        try:
            _lookup('www.google.com', 443, socket.AF_INET)
        except Exception as e:
            log.warning(f"指定的 DNS 无法解析（{type(e).__name__}），本次结果会大面积显示不支持，请检查 CHECK_DNS")
    log.info("开始流媒体解锁检测...")

    exit_info = check_exit_ip()
    er = exit_info.get('region', '')

    tasks = {
        'youtube_premium': lambda: check_youtube(),
        'netflix':         lambda: check_netflix(er),
        'disney_plus':     lambda: check_disney(er),
        'prime_video':     lambda: check_prime(er),
        'tiktok':          lambda: check_tiktok(er),
        'bbc_iplayer':     lambda: check_bbc(er),
        'abema':           lambda: check_abema(er),
        'bilibili_intl':   lambda: check_bilibili(er),
        'google_play':     lambda: check_googleplay(er),
    }
    for k in AI_KEYS:
        tasks[k] = lambda k=k: probe_ai_net(k)
    for k in EXTRA_AI:
        tasks[k] = lambda k=k: check_extra_ai(k, er)

    results = {'exit': exit_info, 'check_mode': 'proxy' if CHECK_PROXY else 'dns' if CHECK_DNS else 'direct'}
    with concurrent.futures.ThreadPoolExecutor(max_workers=10) as pool:
        futures = {pool.submit(fn if key in AI_KEYS else (lambda fn=fn: _retry(fn))): key
                   for key, fn in tasks.items()}
        for fut in concurrent.futures.as_completed(futures):
            key = futures[fut]
            try:
                results[key] = fut.result()
            except Exception as e:
                results[key] = _err(e)
            results[key]['checked_at'] = int(time.time())

    try:
        browser = probe_ai_browser()
    except Exception as e:
        log.warning(f"浏览器检测异常: {e}")
        browser = {}
    for k in AI_KEYS:
        nets = results[k]
        checked = nets.pop('checked_at')
        if 'status' in nets:      # 网络层抛异常
            nets['checked_at'] = checked
            continue
        results[k] = judge_ai(k, nets, browser.get(k), er)
        # 有浏览器结果时以综合判定完成的时刻为准
        results[k]['checked_at'] = int(time.time()) if k in browser else checked
        log.info(f"{k}: 网络={json.dumps(nets)} 浏览器={browser.get(k)} => "
                 f"{results[k]['status']} {results[k]['detail']}")

    for k in _REPORT_PLATFORMS:
        results[k] = _binary(k, results[k])

    results['updated_at'] = int(time.time())
    if not report:
        return results

    with _lock:
        _cache.clear()
        _cache.update(results)
    try:
        with open(RESULT_PATH, 'w') as f:
            json.dump(results, f, ensure_ascii=False, indent=2)
    except Exception:
        pass
    try:
        report_to_panel(results)
    except Exception as e:
        log.error(f"上报面板异常: {e}")
    log.info("检测完成")
    return results


def _load_cache():
    if os.path.exists(RESULT_PATH):
        try:
            with open(RESULT_PATH) as f:
                _cache.update(json.load(f))
        except Exception:
            pass


def _loop():
    while True:
        try:
            run_all_checks()
        except Exception as e:
            log.error(f"检测异常: {e}")
        time.sleep(CHECK_INTERVAL)


# ─── Flask 路由 ──────────────────────────────────────────────

@app.route(f'/status/{SHOW_TOKEN}')
def get_status():
    with _lock:
        if not _cache:
            return jsonify({"error": "尚未完成首次检测，请稍候..."}), 503
        result = dict(_cache)
        if NODE_ID:
            result["node_id"] = NODE_ID
        return jsonify(result)


# 图标取自开源图标库 @lobehub/icons-static-svg 1.107.0（MIT），直接内置，不需要下载
_ICONS = {
    'copilot': '<svg height="1em" style="flex:none;line-height:1" viewBox="0 0 24 24" width="1em" xmlns="http://www.w3.org/2000/svg"><title>Copilot</title><path d="M16.295 5.29l-0.242 0.986h-2.32c-1.721 0-3.22 1.197-3.638 2.902l-2.101 8.593H3.798c-2.44 0-4.229-2.342-3.637-4.761l2.106-8.612c0.557-2.274 2.556-3.87 4.85-3.87h5.54c2.44 0 4.23 2.343 3.638 4.761" fill="url(#lobe-icons-copilot-0-_R_0_)"></path><path d="M16.295 5.29l-0.242 0.986h-2.32c-1.721 0-3.22 1.197-3.638 2.902l-2.101 8.593H3.798c-2.44 0-4.229-2.342-3.637-4.761l2.106-8.612c0.557-2.274 2.556-3.87 4.85-3.87h5.54c2.44 0 4.23 2.343 3.638 4.761" fill="url(#lobe-icons-copilot-1-_R_0_)"></path><path d="M7.752 18.758l0.242-0.986h2.321c1.72 0 3.22-1.197 3.637-2.903l2.102-8.593h4.196c2.439 0 4.228 2.343 3.637 4.762l-2.107 8.611c-0.556 2.274-2.555 3.87-4.85 3.87h-5.54c-2.44 0-4.229-2.342-3.638-4.761" fill="url(#lobe-icons-copilot-2-_R_0_)"></path><path d="M7.752 18.758l0.242-0.986h2.321c1.72 0 3.22-1.197 3.637-2.903l2.102-8.593h4.196c2.439 0 4.228 2.343 3.637 4.762l-2.107 8.611c-0.556 2.274-2.555 3.87-4.85 3.87h-5.54c-2.44 0-4.229-2.342-3.638-4.761" fill="url(#lobe-icons-copilot-3-_R_0_)"></path><defs><radialGradient cx="0" cy="0" gradientTransform="matrix(-9.77133 19.8405 38.9403 15.7727 12.674 0.587)" gradientUnits="userSpaceOnUse" id="lobe-icons-copilot-0-_R_0_" r="1"><stop offset=".25" stop-color="#109df2"></stop><stop offset=".72" stop-color="#aad445"></stop><stop offset=".97" stop-color="#ffd400"></stop></radialGradient><radialGradient cx="0" cy="0" gradientTransform="matrix(-9.94414 20.7959 24.6537 12.5336 21.948 4.756)" gradientUnits="userSpaceOnUse" id="lobe-icons-copilot-2-_R_0_" r="1"><stop offset=".07" stop-color="#8c48ff"></stop><stop offset=".5" stop-color="#f2598a"></stop><stop offset=".9" stop-color="#ffb152"></stop></radialGradient><linearGradient gradientUnits="userSpaceOnUse" id="lobe-icons-copilot-1-_R_0_" x1="8.275" x2="8.177" y1="0.534" y2="17.776"><stop stop-color="#3dcbff"></stop><stop offset=".25" stop-color="#0588f7" stop-opacity="0"></stop></linearGradient><linearGradient gradientUnits="userSpaceOnUse" id="lobe-icons-copilot-3-_R_0_" x1="15.839" x2="15.829" y1="5.211" y2="9.907"><stop offset=".06" stop-color="#f8adfa"></stop><stop offset=".71" stop-color="#a86edd" stop-opacity="0"></stop></linearGradient></defs></svg>',
    'grok': '<svg fill="currentColor" fill-rule="evenodd" height="1em" style="flex:none;line-height:1" viewBox="0 0 24 24" width="1em" xmlns="http://www.w3.org/2000/svg"><title>Grok</title><path d="M9.27 15.29l7.978-5.897c.391-.29.95-.177 1.137.272.98 2.369.542 5.215-1.41 7.169-1.951 1.954-4.667 2.382-7.149 1.406l-2.711 1.257c3.889 2.661 8.611 2.003 11.562-.953 2.341-2.344 3.066-5.539 2.388-8.42l.006.007c-.983-4.232.242-5.924 2.75-9.383.06-.082.12-.164.179-.248l-3.301 3.305v-.01L9.267 15.292M7.623 16.723c-2.792-2.67-2.31-6.801.071-9.184 1.761-1.763 4.647-2.483 7.166-1.425l2.705-1.25a7.808 7.808 0 00-1.829-1A8.975 8.975 0 005.984 5.83c-2.533 2.536-3.33 6.436-1.962 9.764 1.022 2.487-.653 4.246-2.34 6.022-.599.63-1.199 1.259-1.682 1.925l7.62-6.815"></path></svg>',
    'perplexity': '<svg height="1em" style="flex:none;line-height:1" viewBox="0 0 24 24" width="1em" xmlns="http://www.w3.org/2000/svg"><title>Perplexity</title><path d="M19.785 0v7.272H22.5V17.62h-2.935V24l-7.037-6.194v6.145h-1.091v-6.152L4.392 24v-6.465H1.5V7.188h2.884V0l7.053 6.494V.19h1.09v6.49L19.786 0zm-7.257 9.044v7.319l5.946 5.234V14.44l-5.946-5.397zm-1.099-.08l-5.946 5.398v7.235l5.946-5.234V8.965zm8.136 7.58h1.844V8.349H13.46l6.105 5.54v2.655zm-8.982-8.28H2.59v8.195h1.8v-2.576l6.192-5.62zM5.475 2.476v4.71h5.115l-5.115-4.71zm13.219 0l-5.115 4.71h5.115v-4.71z" fill="#22B8CD" fill-rule="nonzero"></path></svg>',
    'cursor': '<svg fill="currentColor" fill-rule="evenodd" height="1em" style="flex:none;line-height:1" viewBox="0 0 24 24" width="1em" xmlns="http://www.w3.org/2000/svg"><title>Cursor</title><path d="M22.106 5.68L12.5.135a.998.998 0 00-.998 0L1.893 5.68a.84.84 0 00-.419.726v11.186c0 .3.16.577.42.727l9.607 5.547a.999.999 0 00.998 0l9.608-5.547a.84.84 0 00.42-.727V6.407a.84.84 0 00-.42-.726zm-.603 1.176L12.228 22.92c-.063.108-.228.064-.228-.061V12.34a.59.59 0 00-.295-.51l-9.11-5.26c-.107-.062-.063-.228.062-.228h18.55c.264 0 .428.286.296.514z"></path></svg>',
    'github_copilot': '<svg fill="currentColor" fill-rule="evenodd" height="1em" style="flex:none;line-height:1" viewBox="0 0 24 24" width="1em" xmlns="http://www.w3.org/2000/svg"><title>GithubCopilot</title><path d="M19.245 5.364c1.322 1.36 1.877 3.216 2.11 5.817.622 0 1.2.135 1.592.654l.73.964c.21.278.323.61.323.955v2.62c0 .339-.173.669-.453.868C20.239 19.602 16.157 21.5 12 21.5c-4.6 0-9.205-2.583-11.547-4.258-.28-.2-.452-.53-.453-.868v-2.62c0-.345.113-.679.321-.956l.73-.963c.392-.517.974-.654 1.593-.654l.029-.297c.25-2.446.81-4.213 2.082-5.52 2.461-2.54 5.71-2.851 7.146-2.864h.198c1.436.013 4.685.323 7.146 2.864zm-7.244 4.328c-.284 0-.613.016-.962.05-.123.447-.305.85-.57 1.108-1.05 1.023-2.316 1.18-2.994 1.18-.638 0-1.306-.13-1.851-.464-.516.165-1.012.403-1.044.996a65.882 65.882 0 00-.063 2.884l-.002.48c-.002.563-.005 1.126-.013 1.69.002.326.204.63.51.765 2.482 1.102 4.83 1.657 6.99 1.657 2.156 0 4.504-.555 6.985-1.657a.854.854 0 00.51-.766c.03-1.682.006-3.372-.076-5.053-.031-.596-.528-.83-1.046-.996-.546.333-1.212.464-1.85.464-.677 0-1.942-.157-2.993-1.18-.266-.258-.447-.661-.57-1.108-.32-.032-.64-.049-.96-.05zm-2.525 4.013c.539 0 .976.426.976.95v1.753c0 .525-.437.95-.976.95a.964.964 0 01-.976-.95v-1.752c0-.525.437-.951.976-.951zm5 0c.539 0 .976.426.976.95v1.753c0 .525-.437.95-.976.95a.964.964 0 01-.976-.95v-1.752c0-.525.437-.951.976-.951zM7.635 5.087c-1.05.102-1.935.438-2.385.906-.975 1.037-.765 3.668-.21 4.224.405.394 1.17.657 1.995.657h.09c.649-.013 1.785-.176 2.73-1.11.435-.41.705-1.433.675-2.47-.03-.834-.27-1.52-.63-1.813-.39-.336-1.275-.482-2.265-.394zm6.465.394c-.36.292-.6.98-.63 1.813-.03 1.037.24 2.06.675 2.47.968.957 2.136 1.104 2.776 1.11h.044c.825 0 1.59-.263 1.995-.657.555-.556.765-3.187-.21-4.224-.45-.468-1.335-.804-2.385-.906-.99-.088-1.875.058-2.265.394zM12 7.615c-.24 0-.525.015-.84.044.03.16.045.336.06.526l-.001.159a2.94 2.94 0 01-.014.25c.225-.022.425-.027.612-.028h.366c.187 0 .387.006.612.028-.015-.146-.015-.277-.015-.409.015-.19.03-.365.06-.526a9.29 9.29 0 00-.84-.044z"></path></svg>',
    'groq': '<svg fill="currentColor" fill-rule="evenodd" height="1em" style="flex:none;line-height:1" viewBox="0 0 24 24" width="1em" xmlns="http://www.w3.org/2000/svg"><title>Groq</title><path d="M12.036 2c-3.853-.035-7 3-7.036 6.781-.035 3.782 3.055 6.872 6.908 6.907h2.42v-2.566h-2.292c-2.407.028-4.38-1.866-4.408-4.23-.029-2.362 1.901-4.298 4.308-4.326h.1c2.407 0 4.358 1.915 4.365 4.278v6.305c0 2.342-1.944 4.25-4.323 4.279a4.375 4.375 0 01-3.033-1.252l-1.851 1.818A7 7 0 0012.029 22h.092c3.803-.056 6.858-3.083 6.879-6.816v-6.5C18.907 4.963 15.817 2 12.036 2z"></path></svg>',
    'huggingface': '<svg height="1em" style="flex:none;line-height:1" viewBox="0 0 24 24" width="1em" xmlns="http://www.w3.org/2000/svg"><title>HuggingFace</title><path d="M2.25 11.535c0-3.407 1.847-6.554 4.844-8.258a9.822 9.822 0 019.687 0c2.997 1.704 4.844 4.851 4.844 8.258 0 5.266-4.337 9.535-9.687 9.535S2.25 16.8 2.25 11.535z" fill="#FF9D0B"></path><path d="M11.938 20.086c4.797 0 8.687-3.829 8.687-8.551 0-4.722-3.89-8.55-8.687-8.55-4.798 0-8.688 3.828-8.688 8.55 0 4.722 3.89 8.55 8.688 8.55z" fill="#FFD21E"></path><path d="M11.875 15.113c2.457 0 3.25-2.156 3.25-3.263 0-.576-.393-.394-1.023-.089-.582.283-1.365.675-2.224.675-1.798 0-3.25-1.693-3.25-.586 0 1.107.79 3.263 3.25 3.263h-.003z" fill="#FF323D"></path><path d="M14.76 9.21c.32.108.445.753.767.585.447-.233.707-.708.659-1.204a1.235 1.235 0 00-.879-1.059 1.262 1.262 0 00-1.33.394c-.322.384-.377.92-.14 1.36.153.283.638-.177.925-.079l-.002.003zm-5.887 0c-.32.108-.448.753-.768.585a1.226 1.226 0 01-.658-1.204c.048-.495.395-.913.878-1.059a1.262 1.262 0 011.33.394c.322.384.377.92.14 1.36-.152.283-.64-.177-.925-.079l.003.003zm1.12 5.34a2.166 2.166 0 011.325-1.106c.07-.02.144.06.219.171l.192.306c.069.1.139.175.209.175.074 0 .15-.074.223-.172l.205-.302c.08-.11.157-.188.234-.165.537.168.986.536 1.25 1.026.932-.724 1.275-1.905 1.275-2.633 0-.508-.306-.426-.81-.19l-.616.296c-.52.24-1.148.48-1.824.48-.676 0-1.302-.24-1.823-.48l-.589-.283c-.52-.248-.838-.342-.838.177 0 .703.32 1.831 1.187 2.56l.18.14z" fill="#3A3B45"></path><path d="M17.812 10.366a.806.806 0 00.813-.8c0-.441-.364-.8-.813-.8a.806.806 0 00-.812.8c0 .442.364.8.812.8zm-11.624 0a.806.806 0 00.812-.8c0-.441-.364-.8-.812-.8a.806.806 0 00-.813.8c0 .442.364.8.813.8zM4.515 13.073c-.405 0-.765.162-1.017.46a1.455 1.455 0 00-.333.925 1.801 1.801 0 00-.485-.074c-.387 0-.737.146-.985.409a1.41 1.41 0 00-.2 1.722 1.302 1.302 0 00-.447.694c-.06.222-.12.69.2 1.166a1.267 1.267 0 00-.093 1.236c.238.533.81.958 1.89 1.405l.24.096c.768.3 1.473.492 1.478.494.89.243 1.808.375 2.732.394 1.465 0 2.513-.443 3.115-1.314.93-1.342.842-2.575-.274-3.763l-.151-.154c-.692-.684-1.155-1.69-1.25-1.912-.195-.655-.71-1.383-1.562-1.383-.46.007-.889.233-1.15.605-.25-.31-.495-.553-.715-.694a1.87 1.87 0 00-.993-.312zm14.97 0c.405 0 .767.162 1.017.46.216.262.333.588.333.925.158-.047.322-.071.487-.074.388 0 .738.146.985.409a1.41 1.41 0 01.2 1.722c.22.178.377.422.445.694.06.222.12.69-.2 1.166.244.37.279.836.093 1.236-.238.533-.81.958-1.889 1.405l-.239.096c-.77.3-1.475.492-1.48.494-.89.243-1.808.375-2.732.394-1.465 0-2.513-.443-3.115-1.314-.93-1.342-.842-2.575.274-3.763l.151-.154c.695-.684 1.157-1.69 1.252-1.912.195-.655.708-1.383 1.56-1.383.46.007.889.233 1.15.605.25-.31.495-.553.718-.694.244-.162.523-.265.814-.3l.176-.012z" fill="#FF9D0B"></path><path d="M9.785 20.132c.688-.994.638-1.74-.305-2.667-.945-.928-1.495-2.288-1.495-2.288s-.205-.788-.672-.714c-.468.074-.81 1.25.17 1.971.977.721-.195 1.21-.573.534-.375-.677-1.405-2.416-1.94-2.751-.532-.332-.907-.148-.782.541.125.687 2.357 2.35 2.14 2.707-.218.362-.983-.42-.983-.42S2.953 14.9 2.43 15.46c-.52.558.398 1.026 1.7 1.803 1.308.778 1.41.985 1.225 1.28-.187.295-3.07-2.1-3.34-1.083-.27 1.011 2.943 1.304 2.745 2.006-.2.7-2.265-1.324-2.685-.537-.425.79 2.913 1.718 2.94 1.725 1.075.276 3.813.859 4.77-.522zm4.432 0c-.687-.994-.64-1.74.305-2.667.943-.928 1.493-2.288 1.493-2.288s.205-.788.675-.714c.465.074.807 1.25-.17 1.971-.98.721.195 1.21.57.534.377-.677 1.407-2.416 1.94-2.751.532-.332.91-.148.782.541-.125.687-2.355 2.35-2.137 2.707.215.362.98-.42.98-.42S21.05 14.9 21.57 15.46c.52.558-.395 1.026-1.7 1.803-1.308.778-1.408.985-1.225 1.28.187.295 3.07-2.1 3.34-1.083.27 1.011-2.94 1.304-2.743 2.006.2.7 2.263-1.324 2.685-.537.423.79-2.912 1.718-2.94 1.725-1.077.276-3.815.859-4.77-.522z" fill="#FFD21E"></path></svg>',
    'poe': '<svg fill="currentColor" fill-rule="evenodd" height="1em" style="flex:none;line-height:1" viewBox="0 0 24 24" width="1em" xmlns="http://www.w3.org/2000/svg"><title>Poe</title><path d="M20.708 6.876a1.412 1.412 0 00-1.029-.415h-.006a2.019 2.019 0 01-2.02-2.023A1.415 1.415 0 0016.254 3H4.871A1.412 1.412 0 003.47 4.434a2.026 2.026 0 01-2.025 2.025v.002A1.414 1.414 0 000 7.883v3.642a1.414 1.414 0 001.444 1.42 2.025 2.025 0 012.025 2.02v3.693a.5.5 0 00.89.313l2.051-2.567h9.843a1.412 1.412 0 001.4-1.434v-.002c0-1.12.904-2.025 2.026-2.025a1.412 1.412 0 001.446-1.42V7.88c0-.363-.14-.727-.417-1.005zm-2.42 4.687a2.025 2.025 0 01-2.025 2.005H4.861a2.025 2.025 0 01-2.025-2.005v-3.72A2.026 2.026 0 014.86 5.838h11.4a2.026 2.026 0 012.026 2.005v3.72h.002z"></path><path d="M7.413 7.57A1.422 1.422 0 005.99 8.99v1.422a1.422 1.422 0 102.844 0V8.99c0-.784-.636-1.422-1.422-1.422zm6.297 0a1.422 1.422 0 00-1.422 1.421v1.422a1.422 1.422 0 102.844 0V8.99c0-.784-.636-1.422-1.422-1.422z"></path><path d="M7.292 22.643l1.993-2.492h9.844a1.413 1.413 0 001.4-1.434 2.025 2.025 0 012.017-2.027h.01A1.409 1.409 0 0024 15.27v-3.594c0-.344-.113-.68-.324-.951l-.397-.519v4.127a1.415 1.415 0 01-1.444 1.42h-.007a2.026 2.026 0 00-2.018 2.025 1.415 1.415 0 01-1.402 1.436H8.565l-2.169 2.712a.574.574 0 00.896.715v.002z" fill="url(#lobe-icons-poe-0-_R_0_)"></path><path d="M5.004 19.992l2.12-2.65h9.844a1.414 1.414 0 001.402-1.437c0-1.116.9-2.021 2.014-2.025h.012a1.413 1.413 0 001.443-1.422v-4.13l.52.68c.21.273.324.607.324.95v3.594a1.416 1.416 0 01-1.443 1.42h-.01a2.026 2.026 0 00-2.016 2.026 1.414 1.414 0 01-1.402 1.435H7.97l-1.916 2.4a.671.671 0 01-1.049-.839v-.002z" fill="url(#lobe-icons-poe-1-_R_0_)"></path><defs><linearGradient gradientUnits="userSpaceOnUse" id="lobe-icons-poe-0-_R_0_" x1="34.01" x2="1.086" y1="7.303" y2="27.715"><stop stop-color="#46A6F7"></stop><stop offset="1" stop-color="#8364FF"></stop></linearGradient><linearGradient gradientUnits="userSpaceOnUse" id="lobe-icons-poe-1-_R_0_" x1="4.915" x2="24.34" y1="23.511" y2="9.464"><stop stop-color="#FF44D3"></stop><stop offset="1" stop-color="#CF4BFF"></stop></linearGradient></defs></svg>',
}


def _icon_html(key, name):
    if key in _ICONS:
        src = 'data:image/svg+xml;base64,' + base64.b64encode(_ICONS[key].encode()).decode()
        return f'<span class="icon-box"><img src="{src}" alt=""></span>'
    return f'<span class="icon-box icon-letter">{name[0]}</span>'


@app.route(f'/ui/{SHOW_TOKEN}')
def ui():
    with _lock:
        data = dict(_cache)

    # txt_color, badge_bg, card_bg, label, icon
    STATUS_META = {
        "available":   ("#15803d", "#dcfce7", "#f0fdf4", "可用",  "✓"),
        "partial":     ("#92400e", "#fef3c7", "#fffbeb", "部分",  "~"),
        "unavailable": ("#b91c1c", "#fee2e2", "#fff1f2", "不支持",  "✕"),
        "warning":     ("#92400e", "#fef3c7", "#fffbeb", "警告",  "!"),
        "error":       ("#374151", "#f3f4f6", "#f9fafb", "失败",  "!"),
        "info":        ("#1d4ed8", "#dbeafe", "#eff6ff", "信息",  "i"),
    }
    SERVICES = {
        "youtube_premium": ("YouTube Premium", "#FF0000",
            '<svg viewBox="0 0 40 40" xmlns="http://www.w3.org/2000/svg"><rect width="40" height="40" rx="10" fill="#fff"/><svg x="2" y="8" width="36" height="24" viewBox="0 0 256 180" preserveAspectRatio="xMidYMid meet"><path fill="red" d="M250.346 28.075A32.18 32.18 0 0 0 227.69 5.418C207.824 0 127.87 0 127.87 0S47.912.164 28.046 5.582A32.18 32.18 0 0 0 5.39 28.24c-6.009 35.298-8.34 89.084.165 122.97a32.18 32.18 0 0 0 22.656 22.657c19.866 5.418 99.822 5.418 99.822 5.418s79.955 0 99.82-5.418a32.18 32.18 0 0 0 22.657-22.657c6.338-35.348 8.291-89.1-.164-123.134Z"/><path fill="#FFF" d="m102.421 128.06 66.328-38.418-66.328-38.418z"/></svg></svg>'),
        "netflix": ("Netflix", "#E50914",
            '<svg viewBox="0 0 40 40" xmlns="http://www.w3.org/2000/svg"><rect width="40" height="40" rx="10" fill="#fff"/><svg x="3" y="13" width="34" height="14" viewBox="0 0 512 138" preserveAspectRatio="xMidYMid meet"><path fill="#db202c" d="M340.657 0v100.203q18.54.861 36.98 2.09v21.245a1822 1822 0 0 0-58.542-2.959V0zM512 .012l-28.077 65.094l28.07 72.438l-.031.013a1789 1789 0 0 0-24.576-3.323l-15.763-40.656l-15.913 36.882a1816 1816 0 0 0-22.662-2.36l27.371-63.43L435.352.013h23.325l14.035 36.184L488.318.012zM245.093 119.526V.011h60.19v21.436h-38.628v27.78h29.227v21.245h-29.227v49.05zM164.58 21.448V.01h66.69v21.437h-22.565v98.66c-7.197.19-14.386.412-21.56.683V21.448zM90.868 126.966V.014h59.89v21.435h-38.331v29.036c8.806-.113 21.327-.24 29.117-.222V71.51c-9.751-.12-20.758.134-29.117.217v32.164a1848 1848 0 0 1 38.331-2.62v21.247a1816 1816 0 0 0-59.89 4.45M48.571 77.854L48.57.01h21.562v128.96q-11.823 1.216-23.603 2.584L21.56 59.824v74.802q-10.8 1.406-21.56 2.936V.012h20.491zm346.854 46.965V.012h21.563V126.6c-7.179-.64-14.364-1.23-21.563-1.78"/></svg></svg>'),
        "disney_plus": ("Disney+", "#0063E5",
            '<svg viewBox="0 0 40 40" xmlns="http://www.w3.org/2000/svg"><rect width="40" height="40" rx="10" fill="#fff"/><svg x="1" y="5" width="38" height="30" viewBox="0 0 1041 565" preserveAspectRatio="xMidYMid meet"><path d="M735.8 365.7 C721.4 369 683.5 370.9 683.5 370.9 L678.7 385.9 C678.7 385.9 697.6 384.3 711.4 385.7 711.4 385.7 715.9 385.2 716.4 390.8 716.6 396 716 401.6 716 401.6 716 401.6 715.7 405 710.9 405.8 705.7 406.7 670.1 408 670.1 408 L664.3 427.5 C664.3 427.5 662.2 432 667 430.7 671.5 429.5 708.8 422.5 713.7 423.5 718.9 424.8 724.7 431.7 723 438.1 721 445.9 683.8 469.7 661.1 468 661.1 468 649.2 468.8 639.1 452.7 629.7 437.4 642.7 408.3 642.7 408.3 642.7 408.3 636.8 394.7 641.1 390.2 641.1 390.2 643.7 387.9 651.1 387.3 L660.2 368.4 C660.2 368.4 649.8 369.1 643.6 361.5 637.8 354.2 637.4 350.9 641.8 348.9 646.5 346.6 689.8 338.7 719.6 339.7 719.6 339.7 730 338.7 738.9 356.7 738.8 356.7 743.2 364 735.8 365.7 Z M623.7 438.3 C619.9 447.3 609.8 456.9 597.3 450.9 584.9 444.9 565.2 404.6 565.2 404.6 565.2 404.6 557.7 389.6 556.3 389.9 556.3 389.9 554.7 387 553.7 403.4 552.7 419.8 553.9 451.7 547.4 456.7 541.2 461.7 533.7 459.7 529.8 453.8 526.3 448 524.8 434.2 526.7 410 529 385.8 534.6 360 541.8 351.9 549 343.9 554.8 349.7 557 351.8 557 351.8 566.6 360.5 582.5 386.1 L585.3 390.8 C585.3 390.8 599.7 415 601.2 414.9 601.2 414.9 602.4 416 603.4 415.2 604.9 414.8 604.3 407 604.3 407 604.3 407 601.3 380.7 588.2 336.1 588.2 336.1 586.2 330.5 587.6 325.3 588.9 320 594.2 322.5 594.2 322.5 594.2 322.5 614.6 332.7 624.4 365.9 634.1 399.4 627.5 429.3 623.7 438.3 Z M523.5 353 C521.8 356.4 520.8 361.3 512.2 362.6 512.2 362.6 429.9 368.2 426 374 426 374 423.1 377.4 427.6 378.4 432.1 379.3 450.7 381.8 459.7 382.3 469.3 382.4 501.7 382.7 513.3 397.2 513.3 397.2 520.2 404.1 519.9 419.7 519.6 435.7 516.8 441.3 510.6 447.1 504.1 452.5 448.3 477.5 412.3 439.1 412.3 439.1 395.7 420.6 418 406.6 418 406.6 434.1 396.9 475 408.3 475 408.3 487.4 412.8 486.8 417.3 486.1 422.1 476.6 427.2 462.8 426.9 449.4 426.5 439.6 420.1 441.5 421.1 443.3 421.8 427.1 413.3 422.1 419.1 417.1 424.4 418.3 427.7 423.2 431 435.7 438.1 484 435.6 498.4 419.6 498.4 419.6 504.1 413.1 495.4 407.8 486.7 402.8 461.8 399.8 452.1 399.3 442.8 398.8 408.2 399.4 403.2 390.2 403.2 390.2 398.2 384 403.7 366.4 409.5 348 449.8 340.9 467.2 339.3 467.2 339.3 515.1 337.6 523.9 347.4 523.8 347.4 525 349.7 523.5 353 Z M387.5 460.9 C381.7 465.2 369.4 463.3 365.9 458.5 362.4 454.2 361.2 437.1 361.9 410.3 362.6 383.2 363.2 349.6 369 344.3 375.2 338.9 379 343.6 381.4 347.3 384 350.9 387.1 354.9 387.8 363.4 388.4 371.9 390.4 416.5 390.4 416.5 390.4 416.5 393 456.7 387.5 460.9 Z M400 317.1 C383.1 322.7 371.5 320.8 361.7 316.6 357.4 324.1 354.9 326.4 351.6 326.9 346.8 327.4 342.5 319.7 341.7 317.2 340.9 315.3 338.6 312.1 341.4 304.5 331.8 295.9 331.1 284.3 332.7 276.5 335.1 267.5 351.3 233.3 400.6 229.3 400.6 229.3 424.7 227.5 428.8 240.4 L429.5 240.4 C429.5 240.4 452.9 240.5 452.4 261.3 452.1 282.2 426.4 308.2 400 317.1 Z M354 270.8 C349 278.8 348.8 283.6 351.1 286.9 356.8 278.2 367.2 264.5 382.5 254.1 370.7 255.1 360.8 260.2 354 270.8 Z M422.1 257.4 C406.6 259.7 382.6 280.5 371.2 297.5 388.7 300.7 419.6 299.5 433.3 271.6 433.2 271.6 439.8 254.3 422.1 257.4 Z M842.9 418.5 C833.6 434.7 807.5 468.5 772.7 460.6 761.2 488.5 751.6 516.6 746.1 558.8 746.1 558.8 744.9 567 738.1 564.1 731.4 561.7 720.2 550.5 718 535 715.6 514.6 724.7 480.1 743.2 440.6 737.8 431.8 734.1 419.2 737.3 401.3 737.3 401.3 742 368.1 775.3 338.1 775.3 338.1 779.3 334.6 781.6 335.7 784.2 336.8 783 347.6 780.9 352.8 778.8 358 763.9 383.8 763.9 383.8 763.9 383.8 754.6 401.2 757.2 414.9 774.7 388 814.5 333.7 839.2 350.8 847.5 356.7 851.3 369.6 851.3 383.5 851.2 395.8 848.3 408.8 842.9 418.5 Z M835.7 375.9 C835.7 375.9 834.3 365.2 823.9 377 814.9 386.9 798.7 405.6 785.6 430.9 799.3 429.4 812.5 421.9 816.5 418.1 823 412.3 838.1 396.7 835.7 375.9 Z M350.2 389.5 C348.3 413.7 339 454.4 273.1 474.5 229.6 487.6 188.5 481.3 166.1 475.6 165.6 484.5 164.6 488.3 163.2 489.8 161.3 491.7 147.1 499.9 139.3 488.3 135.8 482.8 134 472.8 133 463.9 82.6 440.7 59.4 407.3 58.5 405.8 57.4 404.7 45.9 392.7 57.4 378 68.2 364.7 103.5 351.4 135.3 346 136.4 318.8 139.6 298.3 143.4 288.9 148 278 153.8 287.8 158.8 295.2 163 300.7 165.5 324.4 165.7 343.3 186.5 342.3 198.8 343.8 222 348 252.2 353.5 272.4 368.9 270.6 386.4 269.3 403.6 253.5 410.7 247.5 411.2 241.2 411.7 231.4 407.2 231.4 407.2 224.7 404 230.9 401.2 239 397.7 247.8 393.4 245.8 389 245.8 389 242.5 379.4 203.3 372.7 164.3 372.7 164.1 394.2 165.2 429.9 165.7 450.7 193 455.9 213.4 454.9 213.4 454.9 213.4 454.9 313 452.1 316 388.5 319.1 324.8 216.7 263.7 141 244.3 65.4 224.5 22.6 238.3 18.9 240.2 14.9 242.2 18.6 242.8 18.6 242.8 18.6 242.8 22.7 243.4 29.8 245.8 37.3 248.2 31.5 252.1 31.5 252.1 18.6 256.2 4.1 253.6 1.3 247.7 -1.5 241.8 3.2 236.5 8.6 228.9 14 220.9 19.9 221.2 19.9 221.2 113.4 188.8 227.3 247.4 227.3 247.4 334 301.5 352.2 364.9 350.2 389.5 Z M68 386.2 C57.4 391.4 64.7 398.9 64.7 398.9 84.6 420.3 109.1 433.7 132.4 442 135.1 405.1 134.7 392.1 135 373.5 98.6 376 77.6 381.8 68 386.2 Z" fill="#01147c"/><path d="M1040.9 378.6 L1040.9 391.8 C1040.9 394.7 1038.6 397 1035.7 397 L972.8 397 C972.8 400.3 972.9 403.2 972.9 405.9 972.9 425.4 972.1 441.3 970.2 459.2 969.9 461.9 967.7 463.9 965.1 463.9 L951.5 463.9 C950.1 463.9 948.8 463.3 947.9 462.3 947 461.3 946.5 459.9 946.7 458.5 948.6 440.7 949.5 425 949.5 405.9 949.5 403.1 949.5 400.2 949.4 397 L887.2 397 C884.3 397 882 394.7 882 391.8 L882 378.6 C882 375.7 884.3 373.4 887.2 373.4 L948.5 373.4 C947.2 351.9 944.6 331.2 940.4 310.2 940.2 308.9 940.5 307.6 941.3 306.6 942.1 305.6 943.3 305 944.6 305 L959.3 305 C961.6 305 963.5 306.6 964 308.9 968.1 330.6 970.7 351.7 972 373.4 L1035.7 373.4 C1038.5 373.4 1040.9 375.8 1040.9 378.6 Z" fill="#01147c"/><defs><radialGradient id="rdg" gradientUnits="userSpaceOnUse" cx="942.524" cy="279.896" r="760.124"><stop offset="0.007" stop-color="#021192"/><stop offset="0.191" stop-color="#0000fe"/><stop offset="1" stop-color="#00ffff" stop-opacity="0"/></radialGradient></defs><path d="M955.3 273.9 C922.8 194 867.9 125.9 796.5 76.9 723.4 26.8 637.7 0.3 548.7 0.3 401.5 0.3 264.9 73.4 183.4 195.9 182.5 197.2 182.3 198.9 182.8 200.4 183.3 202 184.5 203.1 186 203.6 L197.4 207.5 C198.1 207.7 198.8 207.8 199.4 207.8 201.5 207.8 203.5 206.7 204.7 205 242.1 150 292.7 104.3 351.1 72.7 411.4 40.1 479.7 22.8 548.6 22.8 631.9 22.8 712.2 47.4 781 93.8 848.1 139.1 900.2 202.4 931.7 276.7 932.6 278.9 934.8 280.4 937.2 280.4 L950.8 280.4 C952.4 280.4 953.9 279.6 954.7 278.3 955.7 277 955.9 275.4 955.3 273.9 Z" fill="url(#rdg)"/></svg></svg>'),
        "prime_video": ("Prime Video", "#00A8E1",
            '<svg viewBox="0 0 40 40" xmlns="http://www.w3.org/2000/svg"><rect width="40" height="40" rx="10" fill="#fff"/><svg x="2" y="9" width="36" height="22" viewBox="0 0 4605.7 2723.6" preserveAspectRatio="xMidYMid meet"><path fill="#0779ff" d="M2246 2723.1a2591.3 2591.3 0 0 1-591.4-83.5 2159.7 2159.7 0 0 1-516.8-208.3A1728.5 1728.5 0 0 1 679.1 2060c-55.6-63.6-86-106.3-101-141.4a93 93 0 0 1-9-35.5c-1.2-22.7 6-36.6 23.6-45.2 6.3-3.2 7-3.3 18.6-3.3a51 51 0 0 1 19 2.3c20.3 6.6 46.1 22.7 79.5 49.4a2069.6 2069.6 0 0 0 372.5 240.3c147.7 74.5 292.3 128.2 473.7 176a3157 3157 0 0 0 627.8 98.4c72.8 4.1 93.8 4.6 189.5 4.6 105.9 0 154.2-1.5 242-7.5 361.5-24.8 718.7-108.9 984.8-231.8a2156 2156 0 0 0 63-31c45.1-22.7 57-28.2 75.7-35 26.3-9.4 44.4-6.3 59.7 10.2a50.4 50.4 0 0 1 14.8 38.5c-5.1 41.5-59 100.4-163.7 179.3-249.6 188-594.4 319.3-974.8 371.2a2718 2718 0 0 1-263.5 22.6 3806 3806 0 0 1-165.4 1zm1615-239.4a51.1 51.1 0 0 1-26.8-24c-7.7-16.8-5.3-31.5 10.4-64.1a572 572 0 0 1 31.9-56.5c41.2-68.3 82.6-159.4 102.1-224.6 19.6-65.4 22-102.6 8-123.8-12-18.2-50.5-29.6-113.2-33.7-24.5-1.6-103.2-.6-126.7 1.5-52.5 4.9-89 10.2-138 20.1-35 7.1-41.8 8-66.5 8-23.9 0-28.8-.7-38.5-5.5a41 41 0 0 1-21-41.6c2.5-13.7 11.4-26.6 27.8-40.3 41.9-35 107.4-69 178.7-92.6a654.9 654.9 0 0 1 232.5-33.3 596 596 0 0 1 133 19.4c71.2 18.4 114.3 42 129.3 71 11.5 22.3 15.8 44.9 15.7 83.6a617 617 0 0 1-33.6 195.2 608 608 0 0 1-156.5 249.2c-53 52.3-89.7 80-119.5 90a57.3 57.3 0 0 1-29 2zm-3838.6-729a39.2 39.2 0 0 1-19.9-17.9l-2.3-4.2-.2-656.5c-.2-594.8-.1-657 1.3-661.9 2-6.9 10.3-16 18.3-19.8l5.6-2.8h181l4.7 2.2a34.4 34.4 0 0 1 16.7 17.1c3.6 7.7 4.7 12.9 19.3 84.5l10.3 50.7h10l4.5-9.7a318.5 318.5 0 0 1 38.7-63.3 322 322 0 0 1 65.6-59.3 278.7 278.7 0 0 1 218.2-40.6c76.2 16.7 145 67.4 195 143.7 48.3 73.8 82.2 179.6 93 290.7 3.2 33 3.7 42.2 4.2 89.7a905 905 0 0 1-6.7 140.3c-16 127.7-59.3 238.2-122 311a470 470 0 0 1-46 44.7 285.6 285.6 0 0 1-137 60c-19.6 3-66.8 3.3-85.5.5-72.7-10.9-127.5-44.7-175.8-108.5a491.5 491.5 0 0 1-36-56.4c-2.7-4.7-2.8-4.8-7.7-4.8h-5l-.2 224.3-.3 224.2-3 5.3a40.6 40.6 0 0 1-18.1 16.6c-4.2 1.4-16 1.6-110.8 1.6-86.6 0-106.8-.3-109.9-1.4M466 1231c38-7.3 68.2-28.8 92-65.5 30-46 47.6-113 52.9-201.8 1.6-26.5.7-105.1-1.5-127.7-4.6-48-12.1-87-23-118.7-25.2-73.5-64.5-114.7-120.4-126a222 222 0 0 0-57.3 0c-45.8 9.2-80.6 38.3-106.3 88.7a346 346 0 0 0-31 94c-12.9 65.2-15.2 163.8-5.5 239.4 8.2 64.1 25.4 116.1 50.7 153.6 27 39.7 60.5 60.9 104.7 66 10.8 1.3 32.9.3 44.7-2m3677.3 224.4-15.5-1.5a408 408 0 0 1-207.3-78.7 477 477 0 0 1-78.6-75.9c-64-80.8-103.7-183.6-115.5-299.8-3.1-30.9-3.8-50-3.3-92.7a661 661 0 0 1 10.3-120.8c37.3-212.7 172.2-371.6 348-409.8 32.2-7 57.7-9.6 94.4-9.6a382 382 0 0 1 144.5 26.1 505 505 0 0 1 51.3 24.9 426.6 426.6 0 0 1 135 127.6 588 588 0 0 1 85.6 210.8c10.3 51.4 14 96.8 13.5 167-.3 42.6-.4 43.6-2.6 47.6a31.6 31.6 0 0 1-22.1 17c-4.6 1.1-57.6 1.4-293.5 1.4h-287.8l.6 6.8c8 86.2 23.8 142.4 51.7 184.1 23.3 35 51.9 55 90 63.2 12.2 2.6 41.2 3.6 55.8 2 39.6-4.6 68.5-18 92.6-43.3 19.4-20.3 32.7-45.7 42.3-80.8 4.9-18 6-20.7 10.8-26 5.2-5.8 11-8.3 19.3-8.3 9 0 197.8 42.2 205.6 45.9a24 24 0 0 1 14 25.3c-2 15.6-24.8 68.7-42.6 99.7a387 387 0 0 1-161.5 154.2 437.6 437.6 0 0 1-148.5 41.8c-13.6 1.5-76 2.8-86.5 1.8m192.1-648.6c-1.3-14-5.7-42.5-9.1-59.7-16.1-79.3-48.4-134.1-92.4-157a133.2 133.2 0 0 0-117.6-.3 133 133 0 0 0-37.5 28.2 173.4 173.4 0 0 0-32.7 43.2c-19 34.3-33.3 80.5-41.2 133.8-1.1 7.4-2 14.7-2 16.3v2.7H4336l-.7-7.2zm-3283 621.4a39 39 0 0 1-18-18.8c-1.4-4.3-1.6-47.8-1.6-499.4 0-447.5.2-495 1.6-499.3a29.4 29.4 0 0 1 15.6-16.3l6.3-2.9 87.5-.3c91-.3 95.3-.2 103.1 3.8 5.5 2.8 12.4 11 14.8 17.7 1.2 3.2 7.8 33.5 14.6 67.3l13 63.8c.6 2 1 2.3 5.6 2l5-.3 5.3-12a330.4 330.4 0 0 1 42.2-71.5c9.5-11.9 30-32 42-41.1 46.7-35.6 96.4-52 158.3-51.9 42 0 79 7.2 113 21.8 11.2 4.8 17.3 9.7 21 16.5 2.4 4.8 2.6 6.1 2.6 16.2 0 11-.1 11.3-24.8 111-13.6 55-25.5 102-26.3 104.2-2 5.2-7.2 10.8-12.2 13a31 31 0 0 1-11.2 1.6c-8.5 0-9.2-.2-43.7-14.2-36.1-14.7-63.3-23.2-84.3-26.2a267.2 267.2 0 0 0-55 .4 142 142 0 0 0-51.7 18.9c-12 7.4-30.7 26-39.5 39.3-24.3 36.9-35.3 79.5-37.8 145.5-.5 13.5-.9 151.7-1 307 0 312.7.6 286.5-6.4 296.1a23.8 23.8 0 0 1-9.2 7.5l-5.9 2.9-108.5.3-108.5.2zm745 1.4c-9.8-3-16.1-9-19.3-18-1.7-4.9-1.8-27.7-1.8-501.1v-496l2.6-5.5c3.3-7 8-11.5 15-14.9l5.4-2.6 105.5-.3c109.3-.3 114.3-.1 122 3.8a30 30 0 0 1 11.8 12.8c1.7 3.5 1.8 30 2 500.7.2 453.3.1 497.4-1.3 502.5a23 23 0 0 1-7.3 11.1c-9.5 9.5-.6 9-123.6 8.8-83.4 0-108-.3-111-1.3m449.3 0c-8.3-3-15.6-9.5-20-17.8l-2.4-4.3v-994l2.4-5.3a28.2 28.2 0 0 1 15.1-14.1l5.5-2.6h91c84.7 0 91.4.1 95.6 1.8a32 32 0 0 1 19 19.5c1.7 4.6 10.5 46.2 27 128l1 5.2h10.5l3.5-8.8a414 414 0 0 1 25.1-49.7c40.4-64.6 98.8-104.9 169.8-117 47.2-8.1 99.7-4.2 142.8 10.6 56.5 19.4 103.7 58 138.5 113.4a432 432 0 0 1 23.4 44.8l2.9 6.7h10l8-12.2c35.9-55 80.4-100.5 124.5-127.2a295 295 0 0 1 194.4-37 258.8 258.8 0 0 1 171.2 103c12 16 21.3 31.3 31.4 51.9 25.9 52.6 42 112.8 48.5 181.7 3.4 35.7 3.7 63.6 3.3 384.3l-.3 317-2.6 5.5a27.7 27.7 0 0 1-14.1 15.1l-5.3 2.4h-219l-4.3-2.3a41.3 41.3 0 0 1-15.7-15.4l-3-5.3-.5-320c-.6-340.2-.4-324.1-5-351-9.7-57.3-35.1-97.2-73.5-115.6-19-9.1-37.6-12.5-63.8-11.6-37 1.3-64.6 12.7-88.1 36.2-28.2 28.1-44.5 69.5-52.3 132.5-1.5 12.3-1.7 42-2.2 321.5l-.6 308-2.6 5.5a27.7 27.7 0 0 1-14.1 15.1l-5.3 2.4h-219l-5.2-3a40.5 40.5 0 0 1-15.4-15.6l-2.4-4.4-.5-320c-.6-340.2-.4-324.1-5-351-9.7-57.3-35.1-97.2-73.5-115.6-19-9.1-37.6-12.5-63.8-11.6-37 1.3-64.6 12.7-88.1 36.2-28.2 28.1-44.5 69.5-52.3 132.5-1.5 12.3-1.7 42-2.2 321.5l-.6 308-2.6 5.5a27.7 27.7 0 0 1-14.1 15.1l-5.3 2.4-108 .2c-86.6.2-108.7 0-111.6-1zM1887.8 309a154 154 0 0 1-94-46.7 139.7 139.7 0 0 1-37-72c-3-15-3.8-44-1.6-60.8 6-45 26.5-79 62.3-103C1869-8 1944.5-9 1995.4 24.2a154 154 0 0 1 48.3 49.5c21.5 36.4 26 93 11.1 137.5a147.5 147.5 0 0 1-85.6 88c-23.8 9.2-54 12.9-81.4 9.8"/></svg></svg>'),
        "tiktok": ("TikTok", "#010101",
            '<svg viewBox="0 0 40 40" xmlns="http://www.w3.org/2000/svg"><rect width="40" height="40" rx="10" fill="#fff"/><svg x="1" y="1" width="38" height="38" viewBox="0 0 352.28 398.67" xmlns="http://www.w3.org/2000/svg"><path d="M137.17 156.98v-15.56c-5.34-.73-10.76-1.18-16.29-1.18C54.23 140.24 0 194.47 0 261.13c0 40.9 20.43 77.09 51.61 98.97-20.12-21.6-32.46-50.53-32.46-82.31 0-65.7 52.69-119.28 118.03-120.81Z" fill="#25f4ee"/><path d="M140.02 333c29.74 0 54-23.66 55.1-53.13l.11-263.2h48.08c-1-5.41-1.55-10.97-1.55-16.67h-65.67l-.11 263.2c-1.1 29.47-25.36 53.13-55.1 53.13-9.24 0-17.95-2.31-25.61-6.34C105.3 323.9 121.6 333 140.02 333ZM333.13 106V91.37c-18.34 0-35.43-5.45-49.76-14.8 12.76 14.65 30.09 25.22 49.76 29.43Z" fill="#25f4ee"/><path d="M283.38 76.57c-13.98-16.05-22.47-37-22.47-59.91h-17.59c4.63 25.02 19.48 46.49 40.06 59.91ZM120.88 205.92c-30.44 0-55.21 24.77-55.21 55.21 0 21.2 12.03 39.62 29.6 48.86-6.55-9.08-10.45-20.18-10.45-32.2 0-30.44 24.77-55.21 55.21-55.21 5.68 0 11.13.94 16.29 2.55v-67.05c-5.34-.73-10.76-1.18-16.29-1.18-.96 0-1.9.05-2.85.07v51.49c-5.16-1.61-10.61-2.55-16.29-2.55Z" fill="#fe2c55"/><path d="M333.13 106v51.04c-34.05 0-65.61-10.89-91.37-29.38v133.47c0 66.66-54.23 120.88-120.88 120.88-25.76 0-49.64-8.12-69.28-21.91 22.08 23.71 53.54 38.57 88.42 38.57 66.66 0 120.88-54.23 120.88-120.88V144.33c25.76 18.49 57.32 29.38 91.37 29.38v-65.68c-6.57 0-12.97-.71-19.14-2.03Z" fill="#fe2c55"/><path d="M241.76 261.13V127.66c25.76 18.49 57.32 29.38 91.37 29.38V106c-19.67-4.21-37-14.77-49.76-29.43-20.58-13.42-35.43-34.88-40.06-59.91h-48.08l-.11 263.2c-1.1 29.47-25.36 53.13-55.1 53.13-18.42 0-34.72-9.1-44.75-23.01-17.57-9.25-29.6-27.67-29.6-48.86 0-30.44 24.77-55.21 55.21-55.21 5.68 0 11.13.94 16.29 2.55v-51.49C71.83 158.5 19.14 212.08 19.14 277.78c0 31.78 12.34 60.71 32.46 82.31C71.23 373.87 95.12 382 120.88 382c66.65 0 120.88-54.23 120.88-120.88Z" fill="#010101"/></svg></svg>'),
        "bbc_iplayer": ("BBC iPlayer", "#C0002A",
            '<svg viewBox="0 0 40 40" xmlns="http://www.w3.org/2000/svg"><rect width="40" height="40" rx="10" fill="#fff"/><svg x="4" y="4" width="32" height="32" viewBox="0 0 24 24" xmlns="http://www.w3.org/2000/svg"><path fill="#000000" fill-rule="evenodd" d="M5 1a4 4 0 0 0 -4 4v14a4 4 0 0 0 4 4h14a4 4 0 0 0 4 -4V5a4 4 0 0 0 -4 -4H5Zm1.124 4.09c0 -0.602 0.488 -1.09 1.09 -1.09h3.355c0.272 0 0.535 0.102 0.736 0.285l6.979 6.372c0.79 0.721 0.79 1.965 0 2.686l-6.98 6.372a1.091 1.091 0 0 1 -0.735 0.285H7.215a1.09 1.09 0 0 1 -1.091 -1.09v-8.364h4.364v5.297c0 0.313 0.37 0.48 0.604 0.273l4.355 -3.843a0.364 0.364 0 0 0 0 -0.546l-4.355 -3.843a0.364 0.364 0 0 0 -0.604 0.273v0.57H6.124V5.091Z" clip-rule="evenodd"/></svg></svg>'),
        "abema": ("ABEMA", "#7C3AED",
            '<svg viewBox="0 0 40 40" xmlns="http://www.w3.org/2000/svg"><rect width="40" height="40" rx="10" fill="#fff"/><svg x="0" y="12" width="40" height="16" viewBox="-.093 -2.981 676.01 159.772" preserveAspectRatio="xMidYMid meet" xmlns="http://www.w3.org/2000/svg"><path fill="#000" d="m11.401 153.12c-5.069-.843-10.201-5.815-11.129-10.784-.365-1.955-.362-89.338.003-93.296 1.069-11.58 4.35-20.115 10.984-28.575 1.918-2.445 6.098-6.636 8.591-8.612 7.254-5.75 16.24-9.67 25.83-11.272 4.26-.71 12.842-.641 17.15.139 11.248 2.038 20.816 6.857 28.686 14.446 9.568 9.227 14.912 20.615 15.898 33.875.175 2.355.274 19.753.272 47.758-.003 37.246-.062 44.33-.383 45.844-2.213 10.443-15.832 14.148-23.556 6.407-1.76-1.764-2.788-3.479-3.497-5.837-.43-1.43-.471-2.99-.471-17.707 0-8.877-.097-16.288-.215-16.47-.169-.261-5.626-.331-25.823-.331h-25.608l-.173 2.82c-.095 1.55-.172 8.866-.172 16.258 0 8.762-.102 13.928-.292 14.842-1.072 5.159-5.681 9.412-11.281 10.41-2.314.412-2.785.42-4.814.084zm68.094-72.083c.367-.367.415-2.024.415-14.228 0-7.91-.117-14.771-.274-16.055-1.76-14.394-14.124-24.603-28.168-23.256-11.028 1.058-19.833 8.66-22.806 19.691l-.713 2.646-.1 15.374c-.09 13.988-.06 15.414.336 15.81s2.62.434 25.664.434c22.583 0 25.273-.044 25.646-.416zm443.46 72.106c-5.622-.739-10.014-4.58-11.705-10.236-.423-1.414-.466-5.225-.593-51.93-.131-48.211-.158-50.46-.627-51.725-1.744-4.711-4.691-8.041-9.035-10.209-3.777-1.885-7.739-2.216-11.77-.982-5.867 1.795-9.89 5.883-11.67 11.857-.584 1.957-.593 2.25-.795 25.13-.112 12.734-.2 34.998-.194 49.478.008 19.235-.074 26.789-.304 28.046-.656 3.586-3.306 7.22-6.495 8.904-2.356 1.244-4.135 1.68-6.854 1.676-4.16-.005-7.104-1.154-9.84-3.836-1.981-1.943-3.377-4.623-3.787-7.274-.167-1.079-.319-19.822-.408-50.324-.16-54.256-.036-50.926-2.027-54.98-3.435-6.996-12.164-10.966-19.269-8.764-6.575 2.038-10.5 5.932-12.256 12.163l-.572 2.025-.139 50.403-.139 50.403-.614 1.456c-1.802 4.268-5.106 7.263-9.185 8.325-1.996.52-5.658.52-7.654 0-5.256-1.369-9.235-5.98-9.918-11.493-.38-3.063-.384-97.169-.004-101.21.844-8.996 4.782-18.008 10.899-24.946 6.445-7.31 15.395-12.376 25.457-14.41 2.506-.507 3.74-.59 8.614-.58 4.873.01 6.086.098 8.467.609 7.582 1.627 13.958 4.705 20.09 9.696l2.076 1.69 1.815-1.459c11.119-8.93 23.71-12.267 37.408-9.914 15.894 2.73 29.415 14.357 34.49 29.657 2.037 6.14 1.856.663 1.946 59.115.073 47.475.04 52.505-.345 53.832-1.901 6.54-8.288 10.699-15.063 9.808zm56.224-.005c-.8-.137-2.348-.685-3.44-1.219-3.297-1.611-5.704-4.531-7.05-8.554-.464-1.385-.492-3.513-.57-44.185-.082-43.267.016-49.321.892-55.154 2.11-14.045 10.595-26.932 23.133-35.13 17.168-11.228 39.491-11.877 57.013-1.66 9.275 5.409 16.715 13.354 21.288 22.734 2.527 5.184 4.069 10.194 4.81 15.632.447 3.287.662 93.899.228 96.44-.87 5.101-4.84 9.382-9.928 10.708-1.977.514-5.39.52-7.344.01-4.54-1.182-7.786-4.173-9.525-8.778-.573-1.516-.585-1.832-.715-18.344l-.132-16.8-25.649-.068c-20.343-.054-25.691 0-25.859.264-.116.183-.212 7.421-.214 16.085-.003 13.226-.07 16.007-.407 17.33-1.271 4.98-4.977 8.838-9.866 10.274-1.84.54-4.844.728-6.665.415zm68.66-87.693c0-15.309-.012-15.655-.594-17.94-2.044-8.018-7.175-14.348-14.418-17.788-4.789-2.274-11.349-2.971-16.423-1.746-4.956 1.196-9.376 3.696-12.77 7.22-3.347 3.477-5.382 7.084-6.675 11.834l-.693 2.545-.092 15.446c-.051 8.494-.03 15.609.047 15.81.118.307 4.196.354 25.879.297l25.739-.067zm-485.246 85.965c-4.81-.437-7.728-1.22-11.431-3.072-8.862-4.43-14.194-11.971-15.396-21.774-.203-1.655-.291-16.943-.291-50.138 0-52.435-.066-50.147 1.59-55.09 1.387-4.139 3.015-6.872 5.916-9.93 4.103-4.328 9.795-7.474 15.908-8.794 2.552-.552 3.227-.572 19.05-.569 15.626.003 16.54.03 19.282.564 18.095 3.527 32.33 17.437 36.152 35.322.887 4.151 1.018 11.185.29 15.452-.942 5.513-3.19 11.37-6.179 16.103-.585.927-.96 1.778-.831 1.89.128.113 1.138.876 2.244 1.696 2.896 2.147 6.993 6.523 9.209 9.837 8.991 13.446 10.116 29.658 3.047 43.922-4.41 8.899-12.015 16.371-21.146 20.778-4.981 2.404-8.233 3.246-14.816 3.835-5.783.518-36.796.494-42.598-.032zm34.131-27.077c7.636-.216 7.683-.221 9.828-1.015 5.183-1.919 9.278-6.292 10.833-11.57.678-2.3.608-6.312-.15-8.732-1.543-4.917-5.239-9.05-9.96-11.138-3.088-1.365-4.448-1.44-24.97-1.366l-18.919.069v15.478c0 14.697.026 15.52.5 16.302.691 1.143 1.837 1.748 3.718 1.963 2.274.26 20.026.266 29.12.009zm-8.731-61.135c4.335-.3 6.16-.717 8.834-2.023 2.334-1.14 5.536-4.07 6.876-6.29 2.925-4.852 3.195-10.795.721-15.925-2.353-4.88-5.767-7.676-11.163-9.14-1.942-.526-2.892-.576-13.157-.69-6.085-.066-11.705-.041-12.488.057-1.633.204-2.895.955-3.76 2.239l-.602.893v15.394c0 8.468.08 15.475.177 15.572.272.272 20.388.2 24.562-.087zm108.082 88.357c-11.995-1.166-21.227-7.677-25.388-17.907-1.061-2.61-1.597-4.995-1.875-8.35-.354-4.282-.327-93.18.03-96.987.497-5.313 1.849-9.294 4.502-13.26 4.284-6.406 9.951-10.138 18.878-12.433 2.05-.527 2.776-.54 29.936-.54 31.797 0 29.507-.165 33.13 2.379 3.18 2.233 5.107 5.356 5.657 9.166.912 6.322-2.861 12.15-9.617 14.85-1.05.42-3.272.47-26.546.591-24.947.131-25.416.143-26.316.672-.505.296-1.16.951-1.456 1.455-.525.894-.538 1.303-.538 16.527v15.61l22.093.15c16.314.111 22.4.236 23.271.477 5.472 1.517 9.547 6.899 9.533 12.592-.015 6.172-4.238 11.783-10.098 13.415-.827.23-7.18.36-22.971.469l-21.828.15v15.346c0 14.51.027 15.4.5 16.35.317.64.895 1.218 1.587 1.588l1.088.583 25.268.132 25.267.132 1.789.717c3.573 1.432 6 3.647 7.62 6.956 1.922 3.921 1.96 7.813.114 11.723-1.63 3.457-5.296 6.322-9.258 7.238-1.587.367-50.798.556-54.372.209z"/></svg></svg>'),
        "bilibili_intl": ("哔哩哔哩港澳台", "#FB7299",
            '<svg viewBox="0 0 40 40" xmlns="http://www.w3.org/2000/svg"><rect width="40" height="40" rx="10" fill="#fff"/><svg x="4" y="4" width="32" height="32" viewBox="51.2 51.2 921.6 921.6" xmlns="http://www.w3.org/2000/svg"><path fill="#f16c8d" d="m729.329 373.95c-9.795-5.945-19.062-6.785-19.144-6.785l-1.065-.05c-57.2-3.866-121.165-5.832-190.126-5.832l-13.988.005c-68.956 0-132.925 1.96-190.12 5.831l-1.066.052c-.082 0-9.349.84-19.144 6.784-15.047 9.129-24.273 25.948-27.417 49.97-10.071 76.913-4.383 173.65.19 251.393 2.938 49.966 33.407 62.459 85.048 67.149 10.782.988 69.089 5.867 159.508 5.893v-.005c90.42-.02 148.726-4.905 159.514-5.888 51.64-4.69 82.11-17.183 85.043-67.15 4.577-77.741 10.26-174.479.19-251.391-3.15-24.028-12.376-40.848-27.423-49.977zm-390.99 172.718a23.65 23.65 0 0 1 -31.687-10.845 23.68 23.68 0 0 1 10.844-31.687c2.038-1.004 50.693-24.725 110.541-43.065a23.68 23.68 0 1 1 13.88 45.292c-56.294 17.25-103.111 40.074-103.577 40.305zm268.898 35.886c-.44 2.232-11.269 54.64-50.939 54.64-21.442 0-36.1-14.049-44.984-26.772-8.694 12.708-22.805 26.772-42.655 26.772-35.533 0-50.135-48.266-51.681-53.77a11.366 11.366 0 0 1 21.878-6.17c2.75 9.652 14.13 37.202 29.798 37.202 16.374 0 28.892-23.644 31.985-31.928a11.372 11.372 0 0 1 10.65-7.388h.06a11.376 11.376 0 0 1 10.63 7.506c.107.286 11.965 31.815 34.314 31.815 20.864 0 28.565-35.952 28.641-36.32a11.346 11.346 0 0 1 13.358-8.94 11.361 11.361 0 0 1 8.945 13.353zm110.116-46.736a23.68 23.68 0 0 1 -31.683 10.844c-.47-.23-47.472-23.116-103.572-40.31a23.69 23.69 0 0 1 -15.708-29.583 23.67 23.67 0 0 1 29.578-15.703c59.848 18.34 108.498 42.061 110.551 43.065a23.68 23.68 0 0 1 10.834 31.687z"/><path fill="#f16c8d" d="m849.92 51.2h-675.84c-67.866 0-122.88 55.014-122.88 122.88v675.84c0 67.87 55.014 122.88 122.88 122.88h675.84c67.87 0 122.88-55.01 122.88-122.88v-675.84c0-67.86-55.01-122.88-122.88-122.88zm-36.603 627.45c-2.626 44.58-21.821 78.634-55.516 98.49-25.682 15.134-54.175 19.486-81.137 21.938-32.455 2.95-92.718 6.098-164.664 6.119-71.941-.02-132.209-3.164-164.664-6.119-26.962-2.452-55.455-6.804-81.132-21.939-33.695-19.855-52.89-53.903-55.51-98.483-4.706-80.133-10.574-179.855.194-262.108 10.654-81.383 70.102-104.976 100.612-106.168a2482.642 2482.642 0 0 1 81.423-4.086c-7.536-8.535-19.88-23.322-28.815-38.114-13.737-22.737 8.53-41.687 8.53-41.687s23.68-20.367 44.528 5.213c15.698 19.266 38.38 55.997 48.62 72.954l53.207-.215c13.26 0 26.332.072 39.22.215 10.24-16.957 32.92-53.683 48.619-72.954 20.843-25.58 44.528-5.213 44.528-5.213s22.262 18.95 8.525 41.687c-8.934 14.792-21.279 29.579-28.815 38.114 28.36.978 55.562 2.34 81.423 4.08 30.515 1.198 89.958 24.791 100.613 106.174 10.778 82.248 4.915 181.97.21 262.103z"/></svg></svg>'),
        "google_play": ("Google Play 地区", "#4285F4",
            '<svg viewBox="0 0 40 40" xmlns="http://www.w3.org/2000/svg"><rect width="40" height="40" rx="10" fill="#fff"/><svg x="4" y="4" width="32" height="32" viewBox="0 0 466 511.98" xmlns="http://www.w3.org/2000/svg"><path fill="#EA4335" d="M199.9 237.8 1.4 470.17c7.22 24.57 30.16 41.81 55.8 41.81 11.16 0 20.93-2.79 29.3-8.37l244.16-139.46L199.9 237.8z"/><path fill="#FBBC04" d="m433.91 205.1-104.65-60-111.61 110.22 113.01 108.83 104.64-58.6c18.14-9.77 30.7-29.3 30.7-50.23-1.4-20.93-13.95-40.46-32.09-50.22z"/><path fill="#34A853" d="M199.42 273.45 329.27 145.1 87.9 8.37C79.53 2.79 68.36 0 57.2 0 30.7 0 6.98 18.14 1.4 41.86l198.02 231.59z"/><path fill="#4285F4" d="M1.39 41.86C0 46.04 0 51.63 0 57.2v397.64c0 5.57 0 9.76 1.4 15.34l216.27-214.86L1.39 41.86z"/></svg></svg>'),
        "chatgpt": ("ChatGPT", "#000000",
            '<svg viewBox="0 0 40 40" xmlns="http://www.w3.org/2000/svg"><rect width="40" height="40" rx="10" fill="#fff"/><svg x="4" y="4" width="32" height="32" viewBox="0 0 24 24" xmlns="http://www.w3.org/2000/svg"><path d="M9.205 8.658v-2.26c0-.19.072-.333.238-.428l4.543-2.616c.619-.357 1.356-.523 2.117-.523 2.854 0 4.662 2.212 4.662 4.566 0 .167 0 .357-.024.547l-4.71-2.759a.797.797 0 00-.856 0l-5.97 3.473zm10.609 8.8V12.06c0-.333-.143-.57-.429-.737l-5.97-3.473 1.95-1.118a.433.433 0 01.476 0l4.543 2.617c1.309.76 2.189 2.378 2.189 3.948 0 1.808-1.07 3.473-2.76 4.163zM7.802 12.703l-1.95-1.142c-.167-.095-.239-.238-.239-.428V5.899c0-2.545 1.95-4.472 4.591-4.472 1 0 1.927.333 2.712.928L8.23 5.067c-.285.166-.428.404-.428.737v6.898zM12 15.128l-2.795-1.57v-3.33L12 8.658l2.795 1.57v3.33L12 15.128zm1.796 7.23c-1 0-1.927-.332-2.712-.927l4.686-2.712c.285-.166.428-.404.428-.737v-6.898l1.974 1.142c.167.095.238.238.238.428v5.233c0 2.545-1.974 4.472-4.614 4.472zm-5.637-5.303l-4.544-2.617c-1.308-.761-2.188-2.378-2.188-3.948A4.482 4.482 0 014.21 6.327v5.423c0 .333.143.571.428.738l5.947 3.449-1.95 1.118a.432.432 0 01-.476 0zm-.262 3.9c-2.688 0-4.662-2.021-4.662-4.519 0-.19.024-.38.047-.57l4.686 2.71c.286.167.571.167.856 0l5.97-3.448v2.26c0 .19-.07.333-.237.428l-4.543 2.616c-.619.357-1.356.523-2.117.523zm5.899 2.83a5.947 5.947 0 005.827-4.756C22.287 18.339 24 15.84 24 13.296c0-1.665-.713-3.282-1.998-4.448.119-.5.19-.999.19-1.498 0-3.401-2.759-5.947-5.946-5.947-.642 0-1.26.095-1.88.31A5.962 5.962 0 0010.205 0a5.947 5.947 0 00-5.827 4.757C1.713 5.447 0 7.945 0 10.49c0 1.666.713 3.283 1.998 4.448-.119.5-.19 1-.19 1.499 0 3.401 2.759 5.946 5.946 5.946.642 0 1.26-.095 1.88-.309a5.96 5.96 0 004.162 1.713z" fill="#000"/></svg></svg>'),
        "claude": ("Claude", "#D97757",
            '<svg viewBox="0 0 40 40" xmlns="http://www.w3.org/2000/svg"><rect width="40" height="40" rx="10" fill="#fff"/><svg x="4" y="4" width="32" height="32" viewBox="0 0 24 24" xmlns="http://www.w3.org/2000/svg"><path d="m4.7144 15.9555 4.7174-2.6471.079-.2307-.079-.1275h-.2307l-.7893-.0486-2.6956-.0729-2.3375-.0971-2.2646-.1214-.5707-.1215-.5343-.7042.0546-.3522.4797-.3218.686.0608 1.5179.1032 2.2767.1578 1.6514.0972 2.4468.255h.3886l.0546-.1579-.1336-.0971-.1032-.0972L6.973 9.8356l-2.55-1.6879-1.3356-.9714-.7225-.4918-.3643-.4614-.1578-1.0078.6557-.7225.8803.0607.2246.0607.8925.686 1.9064 1.4754 2.4893 1.8336.3643.3035.1457-.1032.0182-.0728-.164-.2733-1.3539-2.4467-1.445-2.4893-.6435-1.032-.17-.6194c-.0607-.255-.1032-.4674-.1032-.7285L6.287.1335 6.6997 0l.9957.1336.419.3642.6192 1.4147 1.0018 2.2282 1.5543 3.0296.4553.8985.2429.8318.091.255h.1579v-.1457l.1275-1.706.2368-2.0947.2307-2.6957.0789-.7589.3764-.9107.7468-.4918.5828.2793.4797.686-.0668.4433-.2853 1.8517-.5586 2.9021-.3643 1.9429h.2125l.2429-.2429.9835-1.3053 1.6514-2.0643.7286-.8196.85-.9046.5464-.4311h1.0321l.759 1.1293-.34 1.1657-1.0625 1.3478-.8804 1.1414-1.2628 1.7-.7893 1.36.0729.1093.1882-.0183 2.8535-.607 1.5421-.2794 1.8396-.3157.8318.3886.091.3946-.3278.8075-1.967.4857-2.3072.4614-3.4364.8136-.0425.0304.0486.0607 1.5482.1457.6618.0364h1.621l3.0175.2247.7892.522.4736.6376-.079.4857-1.2142.6193-1.6393-.3886-3.825-.9107-1.3113-.3279h-.1822v.1093l1.0929 1.0686 2.0035 1.8092 2.5075 2.3314.1275.5768-.3218.4554-.34-.0486-2.2039-1.6575-.85-.7468-1.9246-1.621h-.1275v.17l.4432.6496 2.3436 3.5214.1214 1.0807-.17.3521-.6071.2125-.6679-.1214-1.3721-1.9246L14.38 17.959l-1.1414-1.9428-.1397.079-.674 7.2552-.3156.3703-.7286.2793-.6071-.4614-.3218-.7468.3218-1.4753.3886-1.9246.3157-1.53.2853-1.9004.17-.6314-.0121-.0425-.1397.0182-1.4328 1.9672-2.1796 2.9446-1.7243 1.8456-.4128.164-.7164-.3704.0667-.6618.4008-.5889 2.386-3.0357 1.4389-1.882.929-1.0868-.0062-.1579h-.0546l-6.3385 4.1164-1.1293.1457-.4857-.4554.0608-.7467.2307-.2429 1.9064-1.3114Z" fill="#D97757"/></svg></svg>'),
        "gemini": ("Gemini", "#4E82EE",
            '<svg viewBox="0 0 40 40" xmlns="http://www.w3.org/2000/svg"><rect width="40" height="40" rx="10" fill="#fff"/><svg x="1" y="1" width="38" height="38" viewBox="0 0 296 298" xmlns="http://www.w3.org/2000/svg"><mask id="gmia" width="296" height="298" x="0" y="0" maskUnits="userSpaceOnUse" style="mask-type:alpha"><path fill="#3186FF" d="M141.201 4.886c2.282-6.17 11.042-6.071 13.184.148l5.985 17.37a184.004 184.004 0 0 0 111.257 113.049l19.304 6.997c6.143 2.227 6.156 10.91.02 13.155l-19.35 7.082a184.001 184.001 0 0 0-109.495 109.385l-7.573 20.629c-2.241 6.105-10.869 6.121-13.133.025l-7.908-21.296a184 184 0 0 0-109.02-108.658l-19.698-7.239c-6.102-2.243-6.118-10.867-.025-13.132l20.083-7.467A183.998 183.998 0 0 0 133.291 26.28l7.91-21.394Z"/></mask><g mask="url(#gmia)"><g filter="url(#gmib)"><ellipse cx="163" cy="149" fill="#3689FF" rx="196" ry="159"/></g><g filter="url(#gmic)"><ellipse cx="33.5" cy="142.5" fill="#F6C013" rx="68.5" ry="72.5"/></g><g filter="url(#gmid)"><ellipse cx="19.5" cy="148.5" fill="#F6C013" rx="68.5" ry="72.5"/></g><g filter="url(#gmie)"><path fill="#FA4340" d="M194 10.5C172 82.5 65.5 134.333 22.5 135L144-66l50 76.5Z"/></g><g filter="url(#gmif)"><path fill="#FA4340" d="M190.5-12.5C168.5 59.5 62 111.333 19 112L140.5-89l50 76.5Z"/></g><g filter="url(#gmig)"><path fill="#14BB69" d="M194.5 279.5C172.5 207.5 66 155.667 23 155l121.5 201 50-76.5Z"/></g><g filter="url(#gmih)"><path fill="#14BB69" d="M196.5 320.5C174.5 248.5 68 196.667 25 196l121.5 201 50-76.5Z"/></g></g><defs><filter id="gmib" width="464" height="390" x="-69" y="-46" color-interpolation-filters="sRGB" filterUnits="userSpaceOnUse"><feFlood flood-opacity="0" result="BackgroundImageFix"/><feBlend in="SourceGraphic" in2="BackgroundImageFix" result="shape"/><feGaussianBlur result="effect1_foregroundBlur_69_17998" stdDeviation="18"/></filter><filter id="gmic" width="265" height="273" x="-99" y="6" color-interpolation-filters="sRGB" filterUnits="userSpaceOnUse"><feFlood flood-opacity="0" result="BackgroundImageFix"/><feBlend in="SourceGraphic" in2="BackgroundImageFix" result="shape"/><feGaussianBlur result="effect1_foregroundBlur_69_17998" stdDeviation="32"/></filter><filter id="gmid" width="265" height="273" x="-113" y="12" color-interpolation-filters="sRGB" filterUnits="userSpaceOnUse"><feFlood flood-opacity="0" result="BackgroundImageFix"/><feBlend in="SourceGraphic" in2="BackgroundImageFix" result="shape"/><feGaussianBlur result="effect1_foregroundBlur_69_17998" stdDeviation="32"/></filter><filter id="gmie" width="299.5" height="329" x="-41.5" y="-130" color-interpolation-filters="sRGB" filterUnits="userSpaceOnUse"><feFlood flood-opacity="0" result="BackgroundImageFix"/><feBlend in="SourceGraphic" in2="BackgroundImageFix" result="shape"/><feGaussianBlur result="effect1_foregroundBlur_69_17998" stdDeviation="32"/></filter><filter id="gmif" width="299.5" height="329" x="-45" y="-153" color-interpolation-filters="sRGB" filterUnits="userSpaceOnUse"><feFlood flood-opacity="0" result="BackgroundImageFix"/><feBlend in="SourceGraphic" in2="BackgroundImageFix" result="shape"/><feGaussianBlur result="effect1_foregroundBlur_69_17998" stdDeviation="32"/></filter><filter id="gmig" width="299.5" height="329" x="-41" y="91" color-interpolation-filters="sRGB" filterUnits="userSpaceOnUse"><feFlood flood-opacity="0" result="BackgroundImageFix"/><feBlend in="SourceGraphic" in2="BackgroundImageFix" result="shape"/><feGaussianBlur result="effect1_foregroundBlur_69_17998" stdDeviation="32"/></filter><filter id="gmih" width="299.5" height="329" x="-39" y="132" color-interpolation-filters="sRGB" filterUnits="userSpaceOnUse"><feFlood flood-opacity="0" result="BackgroundImageFix"/><feBlend in="SourceGraphic" in2="BackgroundImageFix" result="shape"/><feGaussianBlur result="effect1_foregroundBlur_69_17998" stdDeviation="32"/></filter></defs></svg></svg>'),
    }

    for _k, (_name, _, _) in EXTRA_AI.items():
        SERVICES[_k] = (_name, "#475569", _icon_html(_k, _name))

    def flag(cc):
        cc = (cc or "").upper()
        if len(cc) != 2: return ""
        return chr(ord(cc[0]) + 127397) + chr(ord(cc[1]) + 127397)

    def render_card(key, info):
        name, brand_color, svg = SERVICES[key]
        st = info.get("status", "error")
        txt_color, badge_bg, card_bg, label, badge_icon = STATUS_META.get(st, ("#374151", "#f3f4f6", "#f9fafb", st, "?"))
        region = info.get("region", "")
        detail = info.get("detail", "")
        region_html = f'<span class="flag-chip">{region}</span>' if region else ""
        return f'''<div class="card" style="background:{card_bg}">
  <div class="card-icon">{svg}</div>
  <div class="card-body">
    <div class="card-title">{name}&nbsp;{region_html}</div>
    <div class="card-detail">{detail}</div>
  </div>
  <div class="badge" style="color:{txt_color};background:{badge_bg}">
    <span class="badge-icon">{badge_icon}</span>{label}
  </div>
</div>'''

    exit_info   = data.get("exit", {})
    exit_ip     = exit_info.get("ip", "—")
    exit_rgn    = exit_info.get("region", "")
    exit_detail = (exit_info.get("detail") or "").split("\n")
    exit_place  = exit_detail[0] if exit_detail else ""
    exit_isp    = exit_detail[1] if len(exit_detail) > 1 else ""
    updated_at  = data.get("updated_at")
    updated_str = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(updated_at)) if updated_at else "—"

    mode_str = {"proxy": "本机代理", "dns": "指定 DNS"}.get(data.get("check_mode"), "服务器直连")

    streaming_keys = ["youtube_premium","netflix","disney_plus","prime_video","tiktok","bbc_iplayer","abema","bilibili_intl"]
    ai_keys        = ["chatgpt", "claude", "gemini", *EXTRA_AI, "google_play"]

    _empty = {"status": "unavailable", "detail": ""}

    def section(title, keys):
        cards = "".join(render_card(k, data.get(k, _empty)) for k in keys)
        return f'<div class="section"><div class="section-label">{title}</div><div class="card-list">{cards}</div></div>'

    streaming_html = section("流媒体", streaming_keys)
    ai_html        = section("AI 服务", ai_keys)

    html = f'''<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>综合解锁检测</title>
<style>
*{{box-sizing:border-box;margin:0;padding:0}}
body{{
  font-family:"Segoe UI Variable","Segoe UI",-apple-system,BlinkMacSystemFont,"PingFang SC",sans-serif;
  background:linear-gradient(135deg,#e8eaf0 0%,#dde3ee 100%);
  min-height:100vh;
  color:#1a1a2e;
}}
.topbar{{
  background:rgba(255,255,255,.75);
  backdrop-filter:blur(20px) saturate(180%);
  -webkit-backdrop-filter:blur(20px) saturate(180%);
  border-bottom:1px solid rgba(0,0,0,.08);
  padding:14px 20px;
  display:flex;align-items:center;justify-content:space-between;
  position:sticky;top:0;z-index:100;
}}
.topbar-title{{font-size:1rem;font-weight:600;color:#1a1a2e;letter-spacing:-.01em}}
.topbar-btn{{
  background:#0078d4;color:#fff;border:none;border-radius:6px;
  padding:6px 16px;font-size:.82rem;font-weight:500;
  cursor:pointer;text-decoration:none;letter-spacing:.01em;
  box-shadow:0 1px 4px rgba(0,120,212,.3);
  transition:background .15s;
}}
.topbar-btn:hover{{background:#106ebe}}
.wrap{{max-width:600px;margin:0 auto;padding:16px 14px 40px}}
.exit-card{{
  background:rgba(255,255,255,.85);
  backdrop-filter:blur(12px);
  border-radius:14px;
  border:1px solid rgba(255,255,255,.9);
  box-shadow:0 2px 12px rgba(0,0,0,.08);
  padding:18px 20px;
  display:flex;align-items:center;gap:16px;
  margin-bottom:6px;
}}
.exit-flag{{font-size:2.6rem;line-height:1;filter:drop-shadow(0 1px 2px rgba(0,0,0,.15))}}
.exit-body{{flex:1;min-width:0}}
.exit-ip{{font-size:1.15rem;font-weight:700;letter-spacing:-.01em}}
.exit-sub{{font-size:.8rem;color:#666;margin-top:3px}}
.exit-time{{text-align:center;font-size:.72rem;color:#999;margin-bottom:20px;padding-top:6px}}
.section{{margin-bottom:8px}}
.section-label{{
  font-size:.72rem;font-weight:600;color:#666;
  text-transform:uppercase;letter-spacing:.08em;
  padding:14px 4px 6px;
}}
.card-list{{display:flex;flex-direction:column;gap:8px}}
.card{{
  background:rgba(255,255,255,.88);
  backdrop-filter:blur(8px);
  border:1px solid rgba(255,255,255,.95);
  border-radius:14px;
  box-shadow:0 1px 6px rgba(0,0,0,.07);
  padding:13px 16px;
  display:flex;align-items:center;gap:14px;
  transition:box-shadow .15s,transform .12s;
}}
.card:hover{{box-shadow:0 4px 16px rgba(0,0,0,.10);transform:translateY(-1px)}}
.card-icon{{
  width:44px;height:44px;
  display:flex;align-items:center;justify-content:center;
  flex-shrink:0;
}}
.card-icon svg{{width:40px;height:40px;}}
.icon-box{{width:40px;height:40px;border-radius:10px;background:#fff;display:flex;align-items:center;justify-content:center}}
.icon-box img{{width:28px;height:28px}}
.icon-letter{{background:#475569;color:#fff;font-weight:700;font-size:19px}}
.card-body{{flex:1;min-width:0}}
.card-title{{
  font-size:.92rem;font-weight:600;
  display:flex;align-items:center;gap:5px;flex-wrap:wrap;
}}
.flag-chip{{font-size:.78rem;color:#888;font-weight:400}}
.card-detail{{font-size:.77rem;color:#888;margin-top:3px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}}
.badge{{
  flex-shrink:0;display:flex;align-items:center;gap:5px;
  font-size:.8rem;font-weight:600;
  padding:5px 12px;border-radius:20px;white-space:nowrap;
}}
.badge-icon{{
  width:16px;height:16px;border-radius:50%;
  border:1.5px solid currentColor;
  display:inline-flex;align-items:center;justify-content:center;
  font-size:.65rem;font-weight:700;flex-shrink:0;
}}
.refresh-wrap{{text-align:center;padding-top:20px}}
.refresh-btn{{
  display:inline-flex;align-items:center;gap:8px;
  background:#0078d4;color:#fff;text-decoration:none;
  border-radius:8px;padding:11px 28px;
  font-size:.88rem;font-weight:500;
  box-shadow:0 2px 8px rgba(0,120,212,.3);
  transition:background .15s;
}}
.refresh-btn:hover{{background:#106ebe}}
</style>
</head>
<body>
<div class="topbar">
  <span class="topbar-title">综合解锁检测{" · " + NODE_ID if NODE_ID else ""}</span>
  <a class="topbar-btn" href="/check/{SHOW_TOKEN}?redirect=1">刷新检测</a>
</div>
<div class="wrap">
  <div class="exit-card">
    <div class="exit-flag">{flag(exit_rgn)}</div>
    <div class="exit-body">
      <div class="exit-ip">{exit_ip}</div>
      <div class="exit-sub">{exit_place}{"&nbsp;·&nbsp;" + exit_isp if exit_isp else ""}</div>
    </div>
  </div>
  <div class="exit-time">最后检测：{updated_str}　线路：{mode_str}</div>
  {streaming_html}
  {ai_html}
  <div class="refresh-wrap">
    <a class="refresh-btn" href="/check/{SHOW_TOKEN}?redirect=1">🔄&nbsp;手动重新检测</a>
  </div>
</div>
</body>
</html>'''
    if not data:
        return "<h2 style='font-family:sans-serif;padding:40px;color:#999'>尚未完成首次检测，请稍候...</h2>", 503
    return html


@app.route(f'/check/{SHOW_TOKEN}', methods=['GET'])
def trigger_check_redirect():
    threading.Thread(target=run_all_checks, daemon=True).start()
    if 'redirect' in request.args:
        return '<meta http-equiv="refresh" content="60;url=/ui/' + SHOW_TOKEN + '" /><p style="font-family:sans-serif;padding:40px">已触发检测，约 60 秒后自动跳回结果页...</p>'
    return jsonify({"message": "已触发检测，约 1-2 分钟后查询 /status/ 获取最新结果"})


if __name__ == '__main__':
    if '--browser' in sys.argv:
        browser_main()
        sys.exit(0)
    if '--once' in sys.argv:      # 手动跑一次并打印依据，不写缓存、不上报面板
        print(json.dumps(run_all_checks(report=False), ensure_ascii=False, indent=2))
        sys.exit(0)
    _load_cache()
    threading.Thread(target=_loop, daemon=True).start()
    app.run(host='0.0.0.0', port=PORT)
PYEOF

echo "[Unit]
Description=${service_name} - Streaming Unlock Detector
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
Restart=always
RestartSec=3
WorkingDirectory=${INSTALL_DIR}
ExecStart=${INSTALL_DIR}/venv/bin/python3 ${INSTALL_DIR}/app.py

[Install]
WantedBy=multi-user.target
" > /etc/systemd/system/"${service_name}".service

systemctl daemon-reload
systemctl enable "${service_name}"
systemctl restart "${service_name}"

sleep 2
SERVER_IP=$(curl -s --max-time 5 https://ipinfo.io/ip || echo "your-server-ip")
CONFIG_PATH="${INSTALL_DIR}/config.json"
SHOW_TOKEN=$(python3 -c "import json; print(json.load(open('${CONFIG_PATH}'))['show_token'])")
ACTUAL_PORT=$(python3 -c "import json; print(json.load(open('${CONFIG_PATH}'))['port'])")

# ── 写入全局管理命令 ──────────────────────────────────────────
cat > "/usr/local/bin/${service_name}" <<MGEOF
#!/bin/bash
SERVICE="${service_name}"
INSTALL_DIR="/opt/${service_name}"
CONFIG_PATH="\${INSTALL_DIR}/config.json"
SCRIPT_URL="https://raw.githubusercontent.com/datang2020/unlock-detect/main/unlock-detect-install.sh"

_read_cfg() {
  python3 -c "import json,sys; d=json.load(open('\${CONFIG_PATH}')); print(d.get(sys.argv[1],''))" "\$1" 2>/dev/null
}

show_info() {
  SERVER_IP=\$(curl -s --max-time 5 https://ipinfo.io/ip 2>/dev/null || hostname -I | awk '{print \$1}')
  TOKEN=\$(_read_cfg show_token)
  PORT=\$(_read_cfg port)
  NODE_ID=\$(_read_cfg node_id)
  PANEL_URL=\$(_read_cfg panel_url)
  echo ""
  echo "  服务名:       \${SERVICE}"
  echo "  节点:         \${NODE_ID}"
  [ -n "\$(_read_cfg node_type)" ] && echo "  默认协议类型: \$(_read_cfg node_type)"
  echo "  面板地址:     \${PANEL_URL}"
  echo "  可视化面板:   http://\${SERVER_IP}:\${PORT}/ui/\${TOKEN}"
  echo "  JSON 接口:    http://\${SERVER_IP}:\${PORT}/status/\${TOKEN}"
  echo "  手动触发检测: http://\${SERVER_IP}:\${PORT}/check/\${TOKEN}"
  echo ""
}

menu() {
  echo ""
  echo "  ┌─────────────────────────────────────┐"
  echo "  │   \${SERVICE} 管理面板               │"
  echo "  ├─────────────────────────────────────┤"
  echo "  │  [1] 查看服务状态 & 接口地址        │"
  echo "  │  [2] 升级程序（保留配置）           │"
  echo "  │  [3] 重新安装（清空配置重填）       │"
  echo "  │  [4] 重启服务                       │"
  echo "  │  [5] 查看实时日志                   │"
  echo "  │  [6] 卸载服务                       │"
  echo "  │  [0] 退出                           │"
  echo "  └─────────────────────────────────────┘"
  echo ""
  read -p "  请选择操作: " choice
  case "\$choice" in
    1)
      show_info
      systemctl status "\${SERVICE}" --no-pager -l
      ;;
    2)
      UPGRADE=1 S="\${SERVICE}" bash <(curl -fLSs "\${SCRIPT_URL}")
      ;;
    3)
      S="\${SERVICE}" bash <(curl -fLSs "\${SCRIPT_URL}")
      ;;
    4)
      systemctl restart "\${SERVICE}" && echo "已重启" || echo "重启失败"
      ;;
    5)
      journalctl -u "\${SERVICE}" -f
      ;;
    6)
      read -p "  确认卸载 \${SERVICE}？[y/N]: " confirm
      if [ "\${confirm,,}" = "y" ]; then
        systemctl disable --now "\${SERVICE}"
        rm -f "/etc/systemd/system/\${SERVICE}.service"
        rm -rf "\${INSTALL_DIR}"
        rm -f "/usr/local/bin/\${SERVICE}"
        systemctl daemon-reload
        echo "已卸载"
      else
        echo "已取消"
      fi
      ;;
    0)
      exit 0
      ;;
    *)
      echo "无效选项"
      ;;
  esac
}

if [ -z "\$1" ]; then
  menu
else
  case "\$1" in
    status)  show_info ; systemctl status "\${SERVICE}" --no-pager -l ;;
    upgrade) UPGRADE=1 S="\${SERVICE}" bash <(curl -fLSs "\${SCRIPT_URL}") ;;
    restart) systemctl restart "\${SERVICE}" && echo "已重启" ;;
    test)    "\${INSTALL_DIR}/venv/bin/python3" "\${INSTALL_DIR}/app.py" --once ;;
    log)     journalctl -u "\${SERVICE}" -f ;;
    uninstall)
      systemctl disable --now "\${SERVICE}"
      rm -f "/etc/systemd/system/\${SERVICE}.service"
      rm -rf "\${INSTALL_DIR}"
      rm -f "/usr/local/bin/\${SERVICE}"
      systemctl daemon-reload
      echo "已卸载"
      ;;
    *)
      echo "用法: \${SERVICE} [status|test|upgrade|restart|log|uninstall]"
      echo "      不带参数则进入交互菜单"
      ;;
  esac
fi
MGEOF
chmod +x "/usr/local/bin/${service_name}"

if [ "$UPGRADE_ONLY" -eq 1 ]; then
	info "升级成功（配置已保留）"
else
	info "安装成功"
fi
echo "可视化面板:   http://${SERVER_IP}:${ACTUAL_PORT}/ui/${SHOW_TOKEN}"
echo "JSON 接口:    http://${SERVER_IP}:${ACTUAL_PORT}/status/${SHOW_TOKEN}"
echo "手动触发检测: http://${SERVER_IP}:${ACTUAL_PORT}/check/${SHOW_TOKEN}"
if [ "$UPGRADE_ONLY" -eq 0 ]; then
echo "自动检测间隔: ${INTERVAL} 秒（默认每 30 分钟一次，可用 INTERVAL=xxx 环境变量修改）"
fi
echo
info "快捷管理命令："
echo "  ${service_name}            # 交互菜单"
echo "  ${service_name} status     # 查看状态"
echo "  ${service_name} test       # 立即检测一次并打印判定依据（不上报）"
echo "  ${service_name} upgrade    # 升级程序"
echo "  ${service_name} restart    # 重启服务"
echo "  ${service_name} log        # 实时日志"
echo "  ${service_name} uninstall  # 卸载服务"
echo
