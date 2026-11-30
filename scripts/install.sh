#!/bin/sh
# luci-app-kiri 一键安装脚本 —— 在 OpenWrt 软路由上以 root 运行
#
#   wget -O /tmp/kiri.tar.gz https://github.com/<你的用户名>/luci-app-kiri/archive/refs/heads/main.tar.gz
#   tar -xzf /tmp/kiri.tar.gz -C /tmp && cd /tmp/luci-app-kiri-main
#   sh scripts/install.sh
#
# 脚本会：补齐依赖 -> 下载并安装 Kiri 引擎 -> 安装 LuCI 管理页 -> 注册开机自启 -> 启动服务

set -e

SITE="https://download.runkiri.com"
WORK="/tmp/kiri-install"

APP_DIR=$(cd "$(dirname "$0")/.." && pwd)
PKG_DIR="$APP_DIR/luci-app-kiri"
UPDATER="$PKG_DIR/root/usr/libexec/kiri/luci-update.js"

info() { printf '\033[32m[kiri]\033[0m %s\n' "$*"; }
warn() { printf '\033[33m[kiri]\033[0m %s\n' "$*"; }
die()  { printf '\033[31m[kiri]\033[0m %s\n' "$*" >&2; exit 1; }

[ "$(id -u)" = 0 ] || die "请用 root 运行"
[ -f /etc/rc.common ] || die "这看起来不是 OpenWrt 系统"
[ -f "$UPDATER" ] || die "找不到 $UPDATER，请在仓库根目录或 scripts/ 下运行"

case "$(uname -m)" in
	aarch64|arm64) DEBARCH=arm64 ;;
	x86_64|amd64)  DEBARCH=amd64 ;;
	*) die "Kiri 只提供 x86-64 与 aarch64 的 Linux 构建，当前架构：$(uname -m)" ;;
esac

command -v curl >/dev/null 2>&1 || die "缺少 curl，请先 opkg update && opkg install curl"

info "架构：$(uname -m)  ->  $DEBARCH"
info "项目目录：$APP_DIR"

mkdir -p "$WORK"

# ---------- 0. 补齐依赖 ----------
pkg_installed() { opkg list-installed 2>/dev/null | grep -q "^$1 "; }

ensure_pkg() {
	pkg_installed "$1" && return 0
	info "安装依赖 $1 …"
	opkg update >/dev/null 2>&1 || true
	opkg install "$1" >/dev/null 2>&1 || return 1
	pkg_installed "$1"
}

# 管理页是 Lua 版 LuCI：官方 24.10 镜像默认不带，需要这两个包
if [ ! -f /usr/lib/lua/luci/dispatcher.lua ]; then
	ensure_pkg luci-lua-runtime || warn "luci-lua-runtime 安装失败"
	ensure_pkg luci-compat      || warn "luci-compat 安装失败"
	[ -f /usr/lib/lua/luci/dispatcher.lua ] \
		|| die "缺少 Lua 版 LuCI 运行时（luci-lua-runtime + luci-compat），管理页无法显示"
fi

# 解包 .deb 与在线升级依赖 Node.js
HAVE_NODE=1
if ! command -v node >/dev/null 2>&1; then
	info "安装 Node.js（解包安装包与在线升级需要）…"
	if ensure_pkg node && command -v node >/dev/null 2>&1; then
		info "Node.js 已就绪：$(node -v)"
	else
		HAVE_NODE=0
		warn "Node.js 安装失败：容器功能不受影响，但无法解包安装包 / 在线升级"
	fi
fi

# ---------- 1. 安装 Kiri 引擎 ----------
if [ -x /usr/bin/kiri ]; then
	info "已检测到 Kiri：$(/usr/bin/kiri --version 2>/dev/null)"
else
	[ "$HAVE_NODE" = 1 ] || die "首次安装需要 Node.js 解包官方安装包。
  请先执行 opkg update && opkg install node，或在电脑上解包后拷贝（见 README「手动安装」）"

	info "获取最新版本清单…"
	sums=$(curl -fsSL "$SITE/SHA256SUMS-linux") || die "无法访问 $SITE"

	file=$(printf '%s\n' "$sums" | awk '{print $2}' | grep -E "^kiri_[0-9]+\.[0-9]+\.[0-9]+_$DEBARCH\.deb$" | head -1)
	[ -n "$file" ] || die "版本清单中没有 $DEBARCH 安装包"

	info "下载 $file …"
	curl -fL --progress-bar "$SITE/$file" -o "$WORK/$file" || die "下载失败"

	want=$(printf '%s\n' "$sums" | awk -v f="$file" '$2 == f { print $1 }')
	got=$(sha256sum "$WORK/$file" | awk '{print $1}')
	[ "$want" = "$got" ] || die "SHA-256 校验失败，安装包已丢弃"

	info "解包安装包…"
	rm -rf "$WORK/pkg"
	node "$UPDATER" --unpack "$WORK/$file" "$WORK/pkg" || die "解包失败"

	info "安装 Kiri 程序文件…"
	cp -a "$WORK/pkg/usr/." /usr/
	rm -rf "$WORK/pkg" "$WORK/$file"
fi

[ -x /usr/bin/kiri ] || die "Kiri 安装后仍不可执行"

# ---------- 2. 安装 LuCI 应用 ----------
info "安装 LuCI 管理页…"
mkdir -p /usr/lib/lua/luci/controller /usr/lib/lua/luci/model /usr/lib/lua/luci/view /usr/share/rpcd/acl.d
cp -a "$PKG_DIR/luasrc/." /usr/lib/lua/luci/
cp -a "$PKG_DIR/root/." /

chmod 755 /etc/init.d/kiri
[ -f /usr/libexec/kiri/luci-update.js ] && chmod 755 /usr/libexec/kiri/luci-update.js

# docker CLI 与 /var/run/docker.sock，让原有脚本无需改动
[ -e /usr/bin/docker ] || ln -sf /usr/libexec/kiri/bin/docker /usr/bin/docker
mkdir -p /usr/lib/docker/cli-plugins
for p in docker-compose docker-buildx; do
	if [ -f "/usr/libexec/kiri/cli-plugins/$p" ] && [ ! -e "/usr/lib/docker/cli-plugins/$p" ]; then
		ln -sf "/usr/libexec/kiri/cli-plugins/$p" "/usr/lib/docker/cli-plugins/$p"
	fi
done

# ---------- 3. 运行环境 ----------
info "准备运行环境…"
grep -q '^kiri:' /etc/group 2>/dev/null || echo 'kiri:x:1000:' >> /etc/group
mkdir -p /overlay/kiri && chmod 700 /overlay/kiri

/etc/init.d/kiri enable  >/dev/null 2>&1 || true
/etc/init.d/kiri restart >/dev/null 2>&1 || true
sleep 4

rm -f /tmp/luci-indexcache /tmp/luci-indexcache.* 2>/dev/null || true
rm -rf /tmp/luci-modulecache 2>/dev/null || true

# ---------- 4. 自检 ----------
version=$(/usr/bin/kiri --version 2>/dev/null || echo "未知")
if /etc/init.d/kiri status >/dev/null 2>&1; then
	info "完成：$version，服务运行中"
else
	warn "服务未运行，请查看 logread -e kiri"
fi

[ "$HAVE_NODE" = 1 ] || warn "未安装 Node.js，「检查更新 / 立即更新」不可用"

echo
echo "  管理页面： http://<路由器IP>/cgi-bin/luci/admin/kiri/containers"
echo "  命令行：   docker ps   /   kiri engine status"
echo
