module("luci.controller.singbox", package.seeall)

local http = require "luci.http"
local sys = require "luci.sys"
local uci = require "luci.model.uci"
local jsonc = require "luci.jsonc"
local fs = require "nixio.fs"
local nixio = require "nixio"
local dispatcher = require "luci.dispatcher"

function index()
	if not fs.access("/etc/config/singbox") then
		return
	end

	local root = entry({"admin", "services", "singbox"},
		alias("admin", "services", "singbox", "overview"), _("Sing-box"), 60)
	root.dependent = true
	root.sysauth = "root"
	root.sysauth_authenticator = "htmlauth"

	entry({"admin", "services", "singbox", "overview"},
		template("singbox/dashboard"), _("概览与配置"), 10).leaf = true
	entry({"admin", "services", "singbox", "advanced"},
		cbi("singbox"), _("高级设置"), 20).leaf = true

	entry({"admin", "services", "singbox", "api_status"}, call("action_status")).leaf = true
	entry({"admin", "services", "singbox", "api_action"}, call("action_service")).leaf = true
	entry({"admin", "services", "singbox", "api_save_switches"}, call("action_save_switches")).leaf = true
	entry({"admin", "services", "singbox", "api_save_url"}, call("action_save_url")).leaf = true
	entry({"admin", "services", "singbox", "api_upload_config"}, call("action_upload_config")).leaf = true
	entry({"admin", "services", "singbox", "api_diagnose"}, call("action_diagnose")).leaf = true
	entry({"admin", "services", "singbox", "api_logs"}, call("action_logs")).leaf = true
end

local function write_json(payload, status_code, status_text)
	if status_code then
		http.status(status_code, status_text or "Error")
	end
	http.prepare_content("application/json")
	http.write_json(payload)
end

local function require_post()
	if http.getenv("REQUEST_METHOD") ~= "POST" then
		write_json({ ok = false, message = "仅允许 POST 请求" }, 405, "Method Not Allowed")
		return false
	end
	return true
end

local function verify_csrf(form_token)
	local expected = dispatcher.context and dispatcher.context.authtoken
	if not expected or expected == "" then
		return true
	end
	local got = http.getenv("HTTP_X_CSRF_TOKEN")
	if not got or got == "" then
		got = form_token or http.formvalue("token") or ""
	end
	if got ~= expected then
		write_json({ ok = false, message = "安全令牌校验失败，请刷新页面后重试" }, 403, "Forbidden")
		return false
	end
	return true
end

local function exec_cmd(argv)
	local res = sys.process.exec(argv, true, true)
	if not res then
		return -1, "", ""
	end
	return res.code or -1, res.stdout or "", res.stderr or ""
end

local function trim(s)
	if not s then return "" end
	return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function read_text(path)
	return fs.readfile(path)
end

local function get_profile()
	local text = trim(read_text("/etc/arthur-profile") or "")
	if text == "" then
		return "unknown"
	end
	return text
end

local function get_core_version(bin_path)
	local meta = read_text("/usr/share/singbox/core-version.txt")
	if meta then
		local rel = meta:match("release=([^\r\n]+)")
		if rel and rel ~= "" then
			return rel
		end
	end
	if bin_path and fs.access(bin_path) then
		local code, out = exec_cmd({ bin_path, "version" })
		if code == 0 and out then
			local ver = out:match("sing%-box version ([^\r\n%s]+)")
			if ver and ver ~= "" then
				if ver:sub(1, 1) ~= "v" then
					ver = "v" .. ver
				end
				return ver
			end
		end
	end
	return "unknown"
end

local function get_wan6_status()
	local info = {
		up = false,
		addresses = {},
		has_default_route = false
	}
	local code, out = exec_cmd({ "ubus", "call", "network.interface.wan6", "status" })
	if code == 0 and out ~= "" then
		local data = jsonc.parse(out)
		if type(data) == "table" then
			info.up = (data.up == true)
			if type(data["ipv6-address"]) == "table" then
				for _, item in ipairs(data["ipv6-address"]) do
					if type(item) == "table" and type(item.address) == "string" then
						local addr = item.address
						if item.mask then
							addr = addr .. "/" .. tostring(item.mask)
						end
						table.insert(info.addresses, addr)
					end
				end
			end
			if type(data.route) == "table" then
				for _, r in ipairs(data.route) do
					if type(r) == "table" and r.target == "::" and tonumber(r.mask) == 0 then
						info.has_default_route = true
					end
				end
			end
		end
	end
	if not info.has_default_route then
		local rcode, rout = exec_cmd({ "ip", "-6", "route", "show", "default" })
		if rcode == 0 and rout:find("default", 1, true) then
			info.has_default_route = true
		end
	end
	return info
end

local function check_listeners(port4, port6)
	local res = {
		listen4 = false,
		listen6 = false,
		dns1053 = false
	}
	local code, out = exec_cmd({ "ss", "-H", "-lntu" })
	if code ~= 0 or out == "" then
		return res
	end
	local p4 = ":" .. tostring(port4)
	local p6 = ":" .. tostring(port6)
	local t4_tcp, t4_udp = false, false
	local t6_tcp, t6_udp = false, false
	for line in out:gmatch("[^\r\n]+") do
		local proto, _, _, _, local_addr = line:match("^(%S+)%s+(%S+)%s+(%S+)%s+(%S+)%s+(%S+)")
		if proto and local_addr then
			local is_tcp = (proto == "tcp")
			local is_udp = (proto == "udp")
			local ends_p4 = (#local_addr >= #p4 and local_addr:sub(-#p4) == p4)
			local ends_p6 = (#local_addr >= #p6 and local_addr:sub(-#p6) == p6)
			local ends_1053 = (#local_addr >= 5 and local_addr:sub(-5) == ":1053")
			if ends_p4 then
				if is_tcp then t4_tcp = true end
				if is_udp then t4_udp = true end
			end
			if ends_p6 then
				if is_tcp then t6_tcp = true end
				if is_udp then t6_udp = true end
			end
			if ends_1053 and is_udp then
				if local_addr:match("^127%.0%.0%.1:1053$") or
				   local_addr:match("^0%.0%.0%.0:1053$") or
				   local_addr:match("^%*:1053$") then
					res.dns1053 = true
				end
			end
		end
	end
	res.listen4 = (t4_tcp and t4_udp)
	res.listen6 = (t6_tcp and t6_udp)
	return res
end

local function parse_mount_and_storage(mount_point, device, conf_path)
	local info = {
		mount_point = mount_point,
		device = device,
		mounted = false,
		free_human = "-",
		total_human = "-",
		config_type = "missing",
		config_size = 0,
		config_mtime = 0
	}
	local mounts = read_text("/proc/mounts") or ""
	for line in mounts:gmatch("[^\r\n]+") do
		local src, tgt, fstype, opts = line:match("^(%S+)%s+(%S+)%s+(%S+)%s+(%S+)")
		if src == device and tgt == mount_point and fstype == "ext4" then
			if opts and (opts == "rw" or opts:find("^rw,") or opts:find(",rw,") or opts:find(",rw$")) then
				info.mounted = true
				break
			end
		end
	end
	if info.mounted then
		local code, out = exec_cmd({ "df", "-h", mount_point })
		if code == 0 and out then
			local lines = {}
			for line in out:gmatch("[^\r\n]+") do
				table.insert(lines, line)
			end
			local last = lines[#lines]
			if last then
				local _, total, _, avail = last:match("^(%S+)%s+(%S+)%s+(%S+)%s+(%S+)")
				if total and avail then
					info.total_human = total
					info.free_human = avail
				end
			end
		end
	end

	local st = fs.stat(conf_path)
	if st and st.size and st.size > 0 then
		info.config_size = st.size
		info.config_mtime = st.mtime or 0
		local raw = read_text(conf_path)
		local d4 = read_text("/usr/share/singbox/direct-ipv4.json")
		local d6 = read_text("/usr/share/singbox/direct-dualstack.json")
		if raw and ((d4 and raw == d4) or (d6 and raw == d6)) then
			info.config_type = "fallback"
		else
			info.config_type = "custom"
		end
	end
	return info
end

local function parse_clash_api_safe(conf_path)
	local info = {
		enabled = false,
		loopback = true,
		port = 0,
		has_secret = false
	}
	local st = fs.stat(conf_path)
	if not st or not st.size or st.size <= 0 or st.size > 4194304 then
		return info
	end
	local raw = read_text(conf_path)
	if not raw then
		return info
	end
	local parsed = jsonc.parse(raw)
	if type(parsed) ~= "table" or type(parsed.experimental) ~= "table" then
		return info
	end
	local api = parsed.experimental.clash_api
	if type(api) ~= "table" then
		return info
	end
	local ctrl = api.external_controller
	if type(ctrl) ~= "string" or ctrl == "" then
		return info
	end
	local host, port_str = ctrl:match("^%[([^%]]+)%]:(%d+)$")
	if not host then
		host, port_str = ctrl:match("^([^:]*):(%d+)$")
	end
	local port = tonumber(port_str or "")
	if not port or port < 1 or port > 65535 then
		return info
	end
	info.enabled = true
	info.port = port
	info.has_secret = (type(api.secret) == "string" and api.secret ~= "")
	if host == "" or host == "0.0.0.0" or host == "::" then
		info.loopback = false
	elseif host == "127.0.0.1" or host == "::1" or host == "localhost" then
		info.loopback = true
	else
		info.loopback = false
	end
	return info
end

local function check_dnsmasq_forwarding(cursor)
	local servers = cursor:get_list("dhcp", "@dnsmasq[0]", "server")
	if type(servers) == "table" then
		for _, srv in ipairs(servers) do
			if srv == "127.0.0.1#1053" then
				return true
			end
		end
	elseif type(servers) == "string" then
		if servers == "127.0.0.1#1053" then
			return true
		end
	end
	return false
end

local function split_words(s)
	local out = {}
	if type(s) == "string" then
		for w in s:gmatch("%S+") do
			table.insert(out, w)
		end
	end
	return out
end

local function wait_for_service_ready(mode, max_wait)
	local waited = 0
	while waited < (max_wait or 6) do
		local sc = exec_cmd({ "/etc/init.d/sing-box", "status" })
		if sc == 0 then
			if mode ~= "tproxy" then
				return true
			end
			local nc = exec_cmd({ "nft", "list", "table", "inet", "singbox_tproxy" })
			if nc == 0 then
				return true
			end
		end
		nixio.nanosleep(0, 500000000)
		waited = waited + 0.5
	end
	return false
end

function action_status()
	local cur = uci.cursor()
	local enabled = (cur:get("singbox", "main", "enabled") == "1")
	local mode = cur:get("singbox", "main", "mode") or "tproxy"
	local client_ipv6 = (cur:get("singbox", "main", "client_ipv6") == "1")
	local dns_redirect = (cur:get("singbox", "main", "dns_redirect") ~= "0")
	local update_on_boot = (cur:get("singbox", "main", "update_on_boot") ~= "0")
	local config_url = cur:get("singbox", "main", "config_url") or ""
	local data_mount = cur:get("singbox", "main", "data_mount") or "/mnt/mmcblk0p27"
	local data_device = cur:get("singbox", "main", "data_device") or "/dev/mmcblk0p27"
	local bin_path = cur:get("singbox", "main", "bin_path") or "/mnt/mmcblk0p27/sing-box/bin/sing-box"
	local conf_path = cur:get("singbox", "main", "config_path") or "/mnt/mmcblk0p27/sing-box/config/config.json"
	local port4 = tonumber(cur:get("singbox", "main", "tproxy_port") or "9898") or 9898
	local port6 = tonumber(cur:get("singbox", "main", "tproxy_port6") or "9899") or 9899
	local lan_ifnames = split_words(cur:get("singbox", "main", "lan_ifnames") or "br-lan")

	local svc_code = exec_cmd({ "/etc/init.d/sing-box", "status" })
	local nft_code = exec_cmd({ "nft", "list", "table", "inet", "singbox_tproxy" })
	local listeners = check_listeners(port4, port6)
	local storage = parse_mount_and_storage(data_mount, data_device, conf_path)
	local clash_api = parse_clash_api_safe(conf_path)
	local wan6 = get_wan6_status()

	write_json({
		ok = true,
		profile = get_profile(),
		core_version = get_core_version(bin_path),
		service = {
			enabled = enabled,
			running = (svc_code == 0),
			mode = mode,
			client_ipv6 = client_ipv6,
			dns_redirect = dns_redirect,
			update_on_boot = update_on_boot,
			has_config_url = (config_url ~= "")
		},
		wan6 = wan6,
		tproxy = {
			table_active = (nft_code == 0),
			mode = mode,
			port4 = port4,
			port6 = port6,
			listen4 = listeners.listen4,
			listen6 = listeners.listen6,
			lan_ifnames = lan_ifnames
		},
		dns = {
			port_listening = listeners.dns1053,
			dnsmasq_forwarding = check_dnsmasq_forwarding(cur),
			managed = (fs.access("/var/run/singbox-dns.state") == true)
		},
		storage = storage,
		clash_api = clash_api
	})
end

function action_service()
	if not require_post() or not verify_csrf() then return end
	local act = http.formvalue("action") or ""
	local cur = uci.cursor()
	local mode = cur:get("singbox", "main", "mode") or "tproxy"

	if act == "check" then
		local code = exec_cmd({ "/etc/init.d/sing-box", "check" })
		if code == 0 then
			write_json({ ok = true, message = "当前配置与存储卷校验通过" })
		else
			write_json({ ok = false, message = "配置校验失败，请检查数据盘挂载与 JSON 格式" })
		end
		return
	elseif act == "start" then
		cur:set("singbox", "main", "enabled", "1")
		cur:commit("singbox")
		local ccode = exec_cmd({ "/etc/init.d/sing-box", "check" })
		if ccode ~= 0 then
			write_json({ ok = false, message = "配置校验未通过，未启动服务" })
			return
		end
		exec_cmd({ "/etc/init.d/sing-box", "start" })
		local ready = wait_for_service_ready(mode, 6)
		if ready then
			write_json({ ok = true, message = "Sing-box 服务已启动并就绪" })
		else
			write_json({ ok = true, message = "已请求启动服务，正在初始化中（请稍候刷新状态）" })
		end
		return
	elseif act == "stop" then
		exec_cmd({ "/etc/init.d/sing-box", "stop" })
		write_json({ ok = true, message = "Sing-box 服务已停止，透明代理与 DNS 接管已还原" })
		return
	elseif act == "restart" then
		local ccode = exec_cmd({ "/etc/init.d/sing-box", "check" })
		if ccode ~= 0 then
			write_json({ ok = false, message = "配置校验未通过，未执行重启" })
			return
		end
		cur:set("singbox", "main", "enabled", "1")
		cur:commit("singbox")
		exec_cmd({ "/etc/init.d/sing-box", "restart" })
		local ready = wait_for_service_ready(mode, 6)
		if ready then
			write_json({ ok = true, message = "Sing-box 服务已重启并就绪" })
		else
			write_json({ ok = true, message = "已请求重启服务，正在恢复规则（请稍候刷新状态）" })
		end
		return
	end

	write_json({ ok = false, message = "不支持的操作类型" }, 400, "Bad Request")
end

function action_save_switches()
	if not require_post() or not verify_csrf() then return end
	local enabled = http.formvalue("enabled")
	local client_ipv6 = http.formvalue("client_ipv6")
	local dns_redirect = http.formvalue("dns_redirect")

	if (enabled ~= "0" and enabled ~= "1") or
	   (client_ipv6 ~= "0" and client_ipv6 ~= "1") or
	   (dns_redirect ~= "0" and dns_redirect ~= "1") then
		write_json({ ok = false, message = "开关参数无效" }, 400, "Bad Request")
		return
	end

	local cur = uci.cursor()
	local mode = cur:get("singbox", "main", "mode") or "tproxy"
	cur:set("singbox", "main", "enabled", enabled)
	cur:set("singbox", "main", "client_ipv6", client_ipv6)
	cur:set("singbox", "main", "dns_redirect", dns_redirect)
	cur:commit("singbox")

	if enabled == "0" then
		exec_cmd({ "/etc/init.d/sing-box", "stop" })
		write_json({ ok = true, message = "开关已保存，服务已停止并还原直连" })
	else
		local ccode = exec_cmd({ "/etc/init.d/sing-box", "check" })
		if ccode ~= 0 then
			write_json({ ok = false, message = "开关已保存，但配置校验未通过，未能重启服务" })
			return
		end
		exec_cmd({ "/etc/init.d/sing-box", "restart" })
		wait_for_service_ready(mode, 5)
		write_json({ ok = true, message = "开关已保存并重新应用服务" })
	end
end

function action_save_url()
	if not require_post() or not verify_csrf() then return end
	local cur = uci.cursor()
	local clear = http.formvalue("clear")
	if clear == "1" then
		cur:set("singbox", "main", "config_url", "")
		cur:commit("singbox")
		write_json({ ok = true, message = "已清除保存的 HTTPS 配置链接" })
		return
	end

	local url = trim(http.formvalue("config_url") or "")
	local update_on_boot = http.formvalue("update_on_boot")
	local fetch_now = http.formvalue("fetch_now")

	if update_on_boot ~= "0" and update_on_boot ~= "1" then
		update_on_boot = "1"
	end

	if url ~= "" then
		if not url:match("^https://%S+$") or url:find("[\r\n]") then
			write_json({ ok = false, message = "仅支持不含换行或空格的 HTTPS 链接" }, 400, "Bad Request")
			return
		end
		cur:set("singbox", "main", "config_url", url)
	end
	cur:set("singbox", "main", "update_on_boot", update_on_boot)
	cur:commit("singbox")

	if fetch_now == "1" then
		local active_url = cur:get("singbox", "main", "config_url") or ""
		if active_url == "" then
			write_json({ ok = false, message = "请先填写有效的 HTTPS 配置链接" }, 400, "Bad Request")
			return
		end
		local code = exec_cmd({ "/usr/sbin/singbox-update-config" })
		if code == 0 then
			write_json({ ok = true, message = "配置已从 HTTPS 链接拉取、校验并生效" })
		else
			write_json({ ok = false, message = "拉取或校验失败，已自动保留原配置。请检查 WAN 连通性、系统时间与链接有效性。" })
		end
		return
	end

	write_json({ ok = true, message = "配置链接设置已保存" })
end

function action_upload_config()
	if not require_post() then return end

	local cur = uci.cursor()
	local max_bytes = tonumber(cur:get("singbox", "main", "max_config_bytes") or "4194304") or 4194304
	local tmp_path = nil
	local fd = nil
	local total_bytes = 0
	local too_large = false
	local write_err = false
	local mode_0600 = tonumber("600", 8)

	math.randomseed(os.time() + (nixio.getpid() or 1))

	http.setfilehandler(function(meta, chunk, eof)
		if not meta or meta.name ~= "config_file" then
			return
		end
		if not fd and not too_large and not write_err then
			for _ = 1, 8 do
				local candidate = string.format("/tmp/singbox-upload-%d-%d.json",
					nixio.getpid() or 0, math.random(100000, 999999))
				local opened = nixio.open(candidate,
					nixio.open_flags("wronly", "creat", "excl"), mode_0600)
				if opened then
					tmp_path = candidate
					fd = opened
					break
				end
			end
			if not fd then
				write_err = true
				return
			end
		end
		if chunk and #chunk > 0 and fd and not too_large and not write_err then
			total_bytes = total_bytes + #chunk
			if total_bytes > max_bytes then
				too_large = true
				fd:close()
				fd = nil
				return
			end
			local ok_write = fd:writeall(chunk)
			if not ok_write then
				write_err = true
			end
		end
		if eof and fd then
			fd:close()
			fd = nil
		end
	end)

	-- Always call formvalue() to drive multipart parsing and invoke the file handler
	local form_token = http.formvalue("token") or ""
	if fd then
		fd:close()
		fd = nil
	end
	if not verify_csrf(form_token) then
		if tmp_path then fs.unlink(tmp_path) end
		return
	end

	if too_large then
		if tmp_path then fs.unlink(tmp_path) end
		write_json({ ok = false, message = "文件超出大小限制（最大 " .. tostring(math.floor(max_bytes / 1024)) .. " KiB）" }, 400, "Bad Request")
		return
	end
	if write_err or not tmp_path or total_bytes < 2 then
		if tmp_path then fs.unlink(tmp_path) end
		write_json({ ok = false, message = "未接收到有效的 JSON 配置文件" }, 400, "Bad Request")
		return
	end

	local code = exec_cmd({ "/usr/sbin/singbox-install-config", tmp_path })
	fs.unlink(tmp_path)

	if code ~= 0 then
		write_json({ ok = false, message = "核心校验未通过，原有配置已安全保留。请确认导出的 JSON 适用于 sing-box v1.14.x 且数据盘已挂载。" })
		return
	end

	local enabled = (cur:get("singbox", "main", "enabled") == "1")
	local mode = cur:get("singbox", "main", "mode") or "tproxy"
	if enabled then
		exec_cmd({ "/etc/init.d/sing-box", "restart" })
		local ready = wait_for_service_ready(mode, 6)
		if ready then
			write_json({ ok = true, message = "新 VPS 配置已校验、安装并重启生效" })
		else
			write_json({ ok = true, message = "新配置已安装并触发重启，服务正在初始化（请稍候刷新状态）" })
		end
	else
		write_json({ ok = true, message = "新 VPS 配置已校验并保存（当前服务未启用，可点击上方启动）" })
	end
end

function action_diagnose()
	local code, out, err = exec_cmd({ "/usr/sbin/arthur-diagnose" })
	if code == 0 then
		write_json({ ok = true, output = out })
	else
		write_json({ ok = false, output = (out ~= "" and out or err), message = "诊断脚本执行异常" })
	end
end

function action_logs()
	local code, out = exec_cmd({ "logread", "-e", "sing-box" })
	local lines = {}
	if code == 0 and out ~= "" then
		for line in out:gmatch("[^\r\n]+") do
			table.insert(lines, line)
		end
	end
	local max_lines = 80
	local start_idx = 1
	if #lines > max_lines then
		start_idx = #lines - max_lines + 1
	end
	local recent = {}
	for i = start_idx, #lines do
		table.insert(recent, lines[i])
	end
	write_json({
		ok = true,
		output = (#recent > 0) and table.concat(recent, "\n") or "暂无 sing-box 相关日志。"
	})
end
