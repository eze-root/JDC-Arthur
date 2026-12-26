local sys = require "luci.sys"

local m = Map("singbox", translate("Sing-box 高级设置"),
	translate("核心、活动配置与运行状态均保存在挂载的 ext4 数据分区。未导入私人配置前，服务使用内置直连兜底模板。"))
local s = m:section(NamedSection, "main", "singbox", translate("核心与网络参数"))
s.addremove = false

local enabled = s:option(Flag, "enabled", translate("启用 Sing-box"))
enabled.rmempty = false

local mode = s:option(ListValue, "mode", translate("代理模式"))
mode:value("tproxy", translate("TProxy：LAN TCP/UDP 透明代理"))
mode:value("tun", translate("TUN：由私人 JSON 自行管理路由"))
mode.default = "tproxy"
mode.rmempty = false

local client_ipv6 = s:option(Flag, "client_ipv6", translate("代理客户端 IPv6"))
client_ipv6.rmempty = false
client_ipv6:depends("mode", "tproxy")
client_ipv6.description = translate("双栈固件默认开启，需配置对应的 IPv6 TProxy 入站。无论此项开关，路由器自身均保留 WAN IPv6。")

local dns_redirect = s:option(Flag, "dns_redirect", translate("自动接管 LAN DNS"))
dns_redirect.default = "1"
dns_redirect.rmempty = false
dns_redirect:depends("mode", "tproxy")
dns_redirect.description = translate("检测到 127.0.0.1:1053 监听时自动将 dnsmasq 上游切到 sing-box；使用直连兜底或停止服务时自动安全还原。")

local function path_option(key, title, default)
	local o = s:option(Value, key, translate(title))
	o.default = default
	o.rmempty = false
	function o.validate(self, value)
		if value and value:sub(1, 1) == "/" and not value:find("[\r\n]") then
			return value
		end
		return nil, translate("请填写绝对路径。")
	end
	return o
end

path_option("data_mount", "数据分区挂载点", "/mnt/mmcblk0p27")
path_option("data_root", "数据根目录", "/mnt/mmcblk0p27/sing-box")
path_option("data_device", "数据分区设备", "/dev/mmcblk0p27")
path_option("bin_path", "运行核心路径", "/mnt/mmcblk0p27/sing-box/bin/sing-box")
path_option("packaged_bin", "固件内置核心路径", "/usr/bin/sing-box")
path_option("config_path", "活动配置文件路径", "/mnt/mmcblk0p27/sing-box/config/config.json")
path_option("direct_config", "直连兜底模板路径", "/usr/share/singbox/direct-ipv4.json")
local work = path_option("sbox_dir", "工作目录与缓存", "/mnt/mmcblk0p27/sing-box/state")
work.description = translate("数据分区未正确以 ext4 读写挂载时，服务拒绝向空挂载点写入数据。")

local function number_option(key, title, default, datatype)
	local o = s:option(Value, key, translate(title))
	o.default = default
	o.datatype = datatype
	o.rmempty = false
	return o
end

number_option("tproxy_port", "IPv4 TProxy 端口", "9898", "range(1024,65535)"):depends("mode", "tproxy")
number_option("tproxy_port6", "IPv6 TProxy 端口", "9899", "range(1024,65535)"):depends("client_ipv6", "1")
number_option("fwmark", "防火墙标记 (fwmark)", "100", "range(1,65535)"):depends("mode", "tproxy")
number_option("route_table", "策略路由表号", "100", "range(1,252)"):depends("mode", "tproxy")
number_option("rule_priority", "策略规则优先级", "10000", "range(1,32765)"):depends("mode", "tproxy")
number_option("respawn_timeout", "异常重启延时（秒）", "30", "range(5,3600)")

local lan = s:option(Value, "lan_ifnames", translate("接管的 LAN 网桥"))
lan.default = "br-lan"
lan.rmempty = false
lan:depends("mode", "tproxy")
function lan.validate(self, value)
	if not value or not value:find("%S") then return nil, translate("至少需要一个 LAN 接口。") end
	for iface in value:gmatch("%S+") do
		if #iface > 15 or iface:find("[^%w_.:%-]") or iface == "lo" or iface == "wan" or iface == "wan6" then
			return nil, translate("LAN 接口名无效。")
		end
	end
	return value
end
lan.description = translate("多个网桥用空格分隔（例如 br-lan br-wifi4）。路由器本机发起的流量不会被 TProxy 劫持。")

local url = s:option(Value, "config_url", translate("HTTPS 配置链接"))
url.password = true
url.rmempty = true
function url.validate(self, value)
	if not value or value == "" or (value:match("^https://") and not value:find("[\r\n]")) then return value end
	return nil, translate("请填写 HTTPS 链接或留空。")
end
url.description = translate("私有订阅链接仅保存在本机 UCI，不随公开固件分发。")

local update_on_boot = s:option(Flag, "update_on_boot", translate("开机自动拉取配置"))
update_on_boot.rmempty = false
number_option("update_retries", "开机拉取重试次数", "6", "range(1,60)")
number_option("update_retry_delay", "重试间隔（秒）", "30", "range(5,3600)")
number_option("download_timeout", "单次下载超时（秒）", "30", "range(5,600)")
number_option("max_config_bytes", "最大配置字节数", "4194304", "range(1024,16777216)")

local check = s:option(Button, "_check", translate("校验已保存配置"))
check.inputstyle = "apply"
function check.write()
	if sys.call("/etc/init.d/sing-box check >/dev/null 2>&1") == 0 then
		m.message = translate("配置与数据卷校验通过。")
	else
		m.errmessage = translate("校验失败，请检查数据盘挂载与路径，并在终端运行 sing-box check 查看详情。")
	end
end

local update = s:option(Button, "_update", translate("立即从 HTTPS 链接更新并生效"))
update.inputstyle = "apply"
function update.write()
	if sys.call("/usr/sbin/singbox-update-config >/dev/null 2>&1") == 0 then
		m.message = translate("配置拉取、校验并重启生效成功。")
	else
		m.errmessage = translate("更新失败，已保留原配置。请检查系统日志、系统时间与上游链接。")
	end
end

local restart = s:option(Button, "_restart", translate("使用已保存设置重启服务"))
restart.inputstyle = "reload"
function restart.write()
	if sys.call("/etc/init.d/sing-box check >/dev/null 2>&1") == 0 then
		sys.call("/etc/init.d/sing-box restart >/dev/null 2>&1")
		m.message = translate("已请求重启服务，请前往「概览与配置」页确认运行状态。")
	else
		m.errmessage = translate("配置无效，未执行重启。")
	end
end

return m
