#!/bin/sh
# luci-app-kiri 卸载脚本
#   sh scripts/uninstall.sh          # 仅移除插件与 Kiri 程序
#   sh scripts/uninstall.sh --purge  # 同时删除 /overlay/kiri 下的镜像与容器

set -e

PURGE=0
[ "$1" = "--purge" ] && PURGE=1

info() { printf '\033[32m[kiri]\033[0m %s\n' "$*"; }

[ "$(id -u)" = 0 ] || { echo "请用 root 运行"; exit 1; }

info "停止服务…"
/etc/init.d/kiri stop 2>/dev/null || true
/etc/init.d/kiri disable 2>/dev/null || true

info "移除 LuCI 管理页…"
rm -f /usr/lib/lua/luci/controller/kiri.lua
rm -f /usr/lib/lua/luci/model/kiri.lua
rm -rf /usr/lib/lua/luci/view/kiri
rm -f /usr/share/rpcd/acl.d/luci-app-kiri.json

info "移除 Kiri 程序…"
rm -f /etc/init.d/kiri
rm -rf /usr/libexec/kiri
rm -f /usr/bin/kiri /usr/bin/kiri-init /usr/bin/kfg /usr/bin/kiri-forge
[ -L /usr/bin/docker ] && rm -f /usr/bin/docker || true
rm -f /usr/lib/docker/cli-plugins/docker-compose /usr/lib/docker/cli-plugins/docker-buildx
rm -f /etc/rc.d/S95kiri /etc/rc.d/K10kiri 2>/dev/null || true

if [ "$PURGE" = 1 ]; then
	info "删除数据目录 /overlay/kiri …"
	rm -rf /overlay/kiri
else
	info "保留数据目录 /overlay/kiri（需要时加 --purge 删除）"
fi

rm -f /tmp/luci-indexcache /tmp/luci-indexcache.* 2>/dev/null || true
rm -rf /tmp/luci-modulecache 2>/dev/null || true

info "已卸载。建议重启路由器以释放 cgroup 与网络命名空间。"
