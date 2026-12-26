'use strict';

(function () {
	const root = document.getElementById('sb-app');
	if (!root) return;

	const API_BASE = (root.getAttribute('data-api-base') || '').replace(/\/+$/, '');
	const CSRF_TOKEN = root.getAttribute('data-token') || '';
	const MAX_CLIENT_BYTES = 4 * 1024 * 1024;

	let latestStatus = null;
	let selectedFile = null;
	let switchesSynced = false;
	let currentDiagTab = 'diagnose';
	let pollTimer = null;

	const $ = (id) => document.getElementById(id);

	// Detect Argon dark theme by background luminance in case Argon uses inline styles
	function detectThemeLuminance() {
		try {
			const bg = window.getComputedStyle(document.body).backgroundColor;
			const m = bg && bg.match(/rgba?\((\d+),\s*(\d+),\s*(\d+)/);
			if (!m) return;
			const r = parseInt(m[1], 10);
			const g = parseInt(m[2], 10);
			const b = parseInt(m[3], 10);
			const luma = (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255;
			if (luma < 0.45) {
				root.classList.add('sb-dark');
				root.classList.remove('sb-force-light');
			} else {
				root.classList.remove('sb-dark');
				root.classList.add('sb-force-light');
			}
		} catch (_) {
			// Fallback to CSS prefers-color-scheme
		}
	}

	function showBanner(type, message) {
		const banner = $('sb-banner');
		const text = $('sb-banner-text');
		banner.className = 'sb-banner ' + (type === 'ok' ? 'sb-banner-ok' : type === 'err' ? 'sb-banner-err' : 'sb-banner-info');
		text.textContent = message;
	}

	function hideBanner() {
		$('sb-banner').classList.add('sb-hidden');
	}

	function setTag(el, type, label) {
		el.className = 'sb-tag ' + (type === 'ok' ? 'sb-tag-ok' : type === 'warn' ? 'sb-tag-warn' : type === 'err' ? 'sb-tag-err' : 'sb-tag-muted');
		el.textContent = label;
	}

	function formatBytes(bytes) {
		if (!bytes || bytes <= 0) return '0 B';
		if (bytes < 1024) return bytes + ' B';
		if (bytes < 1024 * 1024) return (bytes / 1024).toFixed(1) + ' KiB';
		return (bytes / (1024 * 1024)).toFixed(2) + ' MiB';
	}

	function formatTime(unixSec) {
		if (!unixSec) return '--';
		try {
			const d = new Date(unixSec * 1000);
			const pad = (n) => String(n).padStart(2, '0');
			return d.getFullYear() + '-' + pad(d.getMonth() + 1) + '-' + pad(d.getDate()) + ' ' +
				pad(d.getHours()) + ':' + pad(d.getMinutes());
		} catch (_) {
			return '--';
		}
	}

	async function apiGet(endpoint) {
		const res = await fetch(API_BASE + '/' + endpoint, {
			method: 'GET',
			credentials: 'same-origin',
			headers: { 'Accept': 'application/json' }
		});
		if (!res.ok) throw new Error('HTTP ' + res.status);
		return res.json();
	}

	async function apiPostForm(endpoint, fields) {
		const body = new URLSearchParams();
		if (CSRF_TOKEN) body.set('token', CSRF_TOKEN);
		for (const key of Object.keys(fields || {})) {
			body.set(key, String(fields[key]));
		}
		const res = await fetch(API_BASE + '/' + endpoint, {
			method: 'POST',
			credentials: 'same-origin',
			headers: {
				'Accept': 'application/json',
				'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8',
				'X-CSRF-Token': CSRF_TOKEN
			},
			body: body.toString()
		});
		let data = null;
		try {
			data = await res.json();
		} catch (_) {
			throw new Error('HTTP ' + res.status);
		}
		return data;
	}

	function renderStatus(data) {
		latestStatus = data;

		// Hero pills
		$('sb-core-version').textContent = data.core_version || '--';
		$('sb-profile-name').textContent = data.profile || '--';

		const pill = $('sb-status-pill');
		const pillText = $('sb-status-text');
		const isRunning = !!(data.service && data.service.running);
		const isCustom = !!(data.storage && data.storage.config_type === 'custom');

		if (isRunning && isCustom) {
			pill.className = 'sb-pill sb-pill-ok';
			pillText.textContent = '运行中（已启用 VPS 配置）';
		} else if (isRunning) {
			pill.className = 'sb-pill sb-pill-warn';
			pillText.textContent = '运行中（出厂直连兜底）';
		} else {
			pill.className = 'sb-pill sb-pill-err';
			pillText.textContent = '已停止';
		}

		$('sb-btn-toggle-label').textContent = isRunning ? '停止服务' : '启动服务';
		$('sb-btn-toggle').setAttribute('data-next-action', isRunning ? 'stop' : 'start');

		// Yacd button
		const yacdBtn = $('sb-btn-yacd');
		const api = data.clash_api || {};
		if (isRunning && api.enabled && api.port > 0) {
			yacdBtn.disabled = false;
			yacdBtn.title = api.loopback
				? 'Clash API 监听在路由器回环端口 ' + api.port + '，点击查看 SSH 隧道命令'
				: '打开 Yacd 节点管理面板（端口 ' + api.port + '）';
		} else {
			yacdBtn.disabled = true;
			yacdBtn.title = '导入启用 clash_api 的 VPS 配置并运行后可用';
		}

		// Metric 1: WAN IPv6
		const wan6 = data.wan6 || {};
		const addrs = Array.isArray(wan6.addresses) ? wan6.addresses : [];
		if (addrs.length > 0 && wan6.has_default_route) {
			setTag($('sb-m-wan6-badge'), 'ok', '已就绪');
			$('sb-m-wan6-addr').textContent = addrs[0];
			$('sb-m-wan6-sub').textContent = '已获取公网 IPv6 与默认路由' + (addrs.length > 1 ? '（共 ' + addrs.length + ' 个地址）' : '');
		} else if (addrs.length > 0) {
			setTag($('sb-m-wan6-badge'), 'warn', '无默认路由');
			$('sb-m-wan6-addr').textContent = addrs[0];
			$('sb-m-wan6-sub').textContent = '已分配地址，但未检测到 IPv6 默认路由';
		} else {
			setTag($('sb-m-wan6-badge'), 'err', '未获取');
			$('sb-m-wan6-addr').textContent = '无全局 IPv6';
			$('sb-m-wan6-sub').textContent = '请检查校园网 WAN 口连线与 wan6 接口';
		}

		// Metric 2: TProxy
		const tp = data.tproxy || {};
		const mode = (tp.mode || 'tproxy').toUpperCase();
		if (tp.mode === 'tun') {
			setTag($('sb-m-tproxy-badge'), isRunning ? 'ok' : 'muted', isRunning ? 'TUN 运行' : '未运行');
			$('sb-m-tproxy-ports').textContent = 'TUN 模式';
			$('sb-m-tproxy-sub').textContent = '路由与接管由私人 JSON 内部管理';
		} else {
			if (tp.table_active && tp.listen4) {
				setTag($('sb-m-tproxy-badge'), 'ok', '接管中');
			} else if (isRunning) {
				setTag($('sb-m-tproxy-badge'), 'warn', '部分就绪');
			} else {
				setTag($('sb-m-tproxy-badge'), 'muted', '未激活');
			}
			const v4s = 'IPv4 :' + (tp.port4 || 9898) + (tp.listen4 ? ' ✓' : ' ✗');
			const v6s = (data.service && data.service.client_ipv6)
				? (' · IPv6 :' + (tp.port6 || 9899) + (tp.listen6 ? ' ✓' : ' ✗'))
				: ' · IPv6 关';
			$('sb-m-tproxy-ports').textContent = v4s + v6s;
			const ifs = Array.isArray(tp.lan_ifnames) && tp.lan_ifnames.length ? tp.lan_ifnames.join(', ') : 'br-lan';
			$('sb-m-tproxy-sub').textContent = mode + ' · 表 ' + (tp.table_active ? '活跃' : '未加载') + ' · 网桥 ' + ifs;
		}

		// Metric 3: DNS Redirect
		const dns = data.dns || {};
		if (dns.port_listening && dns.dnsmasq_forwarding) {
			setTag($('sb-m-dns-badge'), 'ok', '已接管');
			$('sb-m-dns-port').textContent = '127.0.0.1:1053 ✓';
			$('sb-m-dns-sub').textContent = dns.managed ? 'dnsmasq 已自动转发至 sing-box' : 'dnsmasq 已手动转发至 sing-box';
		} else if (dns.port_listening) {
			setTag($('sb-m-dns-badge'), 'warn', '未转发');
			$('sb-m-dns-port').textContent = '127.0.0.1:1053 ✓';
			$('sb-m-dns-sub').textContent = 'sing-box 正在监听，但 dnsmasq 未转发';
		} else {
			setTag($('sb-m-dns-badge'), 'muted', '默认解析');
			$('sb-m-dns-port').textContent = '127.0.0.1:1053 未监听';
			$('sb-m-dns-sub').textContent = '当前配置未启用 dns-in，使用系统默认 DNS';
		}

		// Metric 4: Storage & Config
		const st = data.storage || {};
		if (st.mounted) {
			setTag($('sb-m-storage-badge'), isCustom ? 'ok' : 'warn', st.free_human + ' 可用');
		} else {
			setTag($('sb-m-storage-badge'), 'err', '未挂载');
		}
		if (st.config_type === 'custom') {
			$('sb-m-storage-type').textContent = '自定义 VPS 配置';
		} else if (st.config_type === 'fallback') {
			$('sb-m-storage-type').textContent = '出厂直连兜底';
		} else {
			$('sb-m-storage-type').textContent = '配置文件缺失';
		}
		$('sb-m-storage-sub').textContent = (st.mount_point || '/mnt/mmcblk0p27') +
			(st.mounted ? (' · ' + formatBytes(st.config_size) + ' · ' + formatTime(st.config_mtime)) : ' 未以 ext4 读写挂载');

		// URL placeholder & clear button state
		const hasUrl = !!(data.service && data.service.has_config_url);
		$('sb-url-input').placeholder = hasUrl
			? '已保存私有链接（留空保持不变）'
			: 'https://your-vps-panel.example/vps/openwrt-ipv6/...';
		$('sb-btn-clear-url').disabled = !hasUrl;

		// Sync switches on initial load only (avoid fighting user edits)
		if (!switchesSynced && data.service) {
			$('sb-sw-enabled').checked = !!data.service.enabled;
			$('sb-sw-ipv6').checked = !!data.service.client_ipv6;
			$('sb-sw-dns').checked = !!data.service.dns_redirect;
			$('sb-url-boot').checked = !!data.service.update_on_boot;
			switchesSynced = true;
		}
	}

	async function refreshStatus(silent) {
		try {
			const data = await apiGet('api_status');
			if (data && data.ok) {
				renderStatus(data);
			}
		} catch (err) {
			if (!silent) {
				showBanner('err', '获取状态失败：' + err.message);
			}
		}
	}

	async function runServiceAction(action, btn) {
		if (btn) btn.disabled = true;
		showBanner('info', '正在执行操作，请稍候...');
		try {
			const res = await apiPostForm('api_action', { action: action });
			showBanner(res.ok ? 'ok' : 'err', res.message || (res.ok ? '操作完成' : '操作失败'));
			switchesSynced = false;
			await refreshStatus(true);
		} catch (err) {
			showBanner('err', '请求失败：' + err.message);
		} finally {
			if (btn) btn.disabled = false;
		}
	}

	// File selection & client-side JSON validation
	function clearSelectedFile() {
		selectedFile = null;
		$('sb-file-input').value = '';
		$('sb-file-meta').classList.add('sb-hidden');
		$('sb-btn-upload').disabled = true;
	}

	function handleFile(file) {
		if (!file) return;
		if (file.size < 2 || file.size > MAX_CLIENT_BYTES) {
			clearSelectedFile();
			showBanner('err', '文件大小无效（需在 2 B 至 4 MiB 之间）。');
			return;
		}
		const reader = new FileReader();
		reader.onload = function () {
			try {
				const parsed = JSON.parse(String(reader.result || ''));
				if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
					throw new Error('根节点必须为 JSON 对象');
				}
				selectedFile = file;
				$('sb-file-name').textContent = file.name;
				$('sb-file-info').textContent = formatBytes(file.size) + ' · 本地 JSON 语法校验通过';
				$('sb-file-meta').classList.remove('sb-hidden');
				$('sb-btn-upload').disabled = false;
				hideBanner();
			} catch (err) {
				clearSelectedFile();
				showBanner('err', '所选文件不是合法的 JSON：' + err.message);
			}
		};
		reader.onerror = function () {
			clearSelectedFile();
			showBanner('err', '读取本地文件失败。');
		};
		reader.readAsText(file);
	}

	async function uploadSelectedFile() {
		if (!selectedFile) return;
		const btn = $('sb-btn-upload');
		btn.disabled = true;
		showBanner('info', '正在上传并由路由器核心校验 JSON 配置...');
		try {
			const fd = new FormData();
			if (CSRF_TOKEN) fd.append('token', CSRF_TOKEN);
			fd.append('config_file', selectedFile, selectedFile.name || 'config.json');
			const res = await fetch(API_BASE + '/api_upload_config', {
				method: 'POST',
				credentials: 'same-origin',
				headers: {
					'Accept': 'application/json',
					'X-CSRF-Token': CSRF_TOKEN
				},
				body: fd
			});
			const data = await res.json();
			showBanner(data.ok ? 'ok' : 'err', data.message || (data.ok ? '上传成功' : '上传失败'));
			if (data.ok) {
				clearSelectedFile();
				switchesSynced = false;
				await refreshStatus(true);
			} else {
				btn.disabled = false;
			}
		} catch (err) {
			showBanner('err', '上传配置失败：' + err.message);
			btn.disabled = false;
		}
	}

	// Diagnostics & Logs
	async function loadDiagnose() {
		const out = $('sb-console-out');
		const btn = $('sb-btn-run-diag');
		btn.disabled = true;
		out.textContent = '正在执行 arthur-diagnose 只读诊断，请稍候...';
		try {
			const res = await apiGet('api_diagnose');
			out.textContent = (res && res.output) ? res.output : '未返回诊断内容。';
		} catch (err) {
			out.textContent = '诊断请求失败：' + err.message;
		} finally {
			btn.disabled = false;
		}
	}

	async function loadLogs() {
		const out = $('sb-console-out');
		const btn = $('sb-btn-load-logs');
		btn.disabled = true;
		out.textContent = '正在读取最近运行日志...';
		try {
			const res = await apiGet('api_logs');
			out.textContent = (res && res.output) ? res.output : '暂无 sing-box 相关日志。';
		} catch (err) {
			out.textContent = '日志请求失败：' + err.message;
		} finally {
			btn.disabled = false;
		}
	}

	async function copyText(text, successMsg) {
		try {
			if (navigator.clipboard && navigator.clipboard.writeText) {
				await navigator.clipboard.writeText(text);
			} else {
				const ta = document.createElement('textarea');
				ta.value = text;
				ta.style.position = 'fixed';
				ta.style.opacity = '0';
				document.body.appendChild(ta);
				ta.select();
				document.execCommand('copy');
				document.body.removeChild(ta);
			}
			showBanner('ok', successMsg || '已复制到剪贴板');
		} catch (_) {
			showBanner('err', '复制失败，请手动选中复制');
		}
	}

	function openYacd() {
		const api = latestStatus && latestStatus.clash_api;
		if (!api || !api.enabled || !api.port) return;
		const host = window.location.hostname || '192.168.1.1';
		if (!api.loopback) {
			window.open('http://' + host + ':' + api.port + '/ui/', '_blank', 'noopener,noreferrer');
			return;
		}
		const cmd = 'ssh -N -L ' + api.port + ':127.0.0.1:' + api.port + ' root@' + host;
		const localUrl = 'http://127.0.0.1:' + api.port + '/ui/';
		$('sb-ssh-cmd').textContent = cmd;
		const link = $('sb-local-yacd-link');
		link.href = localUrl;
		link.textContent = '打开 ' + localUrl;
		$('sb-modal').classList.remove('sb-hidden');
	}

	function closeModal() {
		$('sb-modal').classList.add('sb-hidden');
	}

	// Bind events
	$('sb-banner-close').addEventListener('click', hideBanner);
	$('sb-btn-restart').addEventListener('click', function () { runServiceAction('restart', this); });
	$('sb-btn-toggle').addEventListener('click', function () {
		const nextAct = this.getAttribute('data-next-action') || 'stop';
		runServiceAction(nextAct, this);
	});
	$('sb-btn-check').addEventListener('click', function () { runServiceAction('check', this); });
	$('sb-btn-yacd').addEventListener('click', openYacd);
	$('sb-btn-refresh').addEventListener('click', function () {
		switchesSynced = false;
		refreshStatus(false);
	});

	// Import tab switcher
	document.querySelectorAll('[data-import-tab]').forEach(function (tabBtn) {
		tabBtn.addEventListener('click', function () {
			const target = tabBtn.getAttribute('data-import-tab');
			document.querySelectorAll('[data-import-tab]').forEach(function (b) {
				const active = b.getAttribute('data-import-tab') === target;
				b.classList.toggle('sb-active', active);
				b.setAttribute('aria-selected', active ? 'true' : 'false');
			});
			$('sb-tab-upload').classList.toggle('sb-hidden', target !== 'upload');
			$('sb-tab-url').classList.toggle('sb-hidden', target !== 'url');
		});
	});

	// Dropzone
	const dropzone = $('sb-dropzone');
	const fileInput = $('sb-file-input');
	dropzone.addEventListener('click', function () { fileInput.click(); });
	dropzone.addEventListener('keydown', function (e) {
		if (e.key === 'Enter' || e.key === ' ') {
			e.preventDefault();
			fileInput.click();
		}
	});
	fileInput.addEventListener('change', function () {
		if (fileInput.files && fileInput.files[0]) {
			handleFile(fileInput.files[0]);
		}
	});
	dropzone.addEventListener('dragover', function (e) {
		e.preventDefault();
		dropzone.classList.add('sb-dragover');
	});
	dropzone.addEventListener('dragleave', function () {
		dropzone.classList.remove('sb-dragover');
	});
	dropzone.addEventListener('drop', function (e) {
		e.preventDefault();
		dropzone.classList.remove('sb-dragover');
		if (e.dataTransfer && e.dataTransfer.files && e.dataTransfer.files[0]) {
			handleFile(e.dataTransfer.files[0]);
		}
	});
	$('sb-file-clear').addEventListener('click', clearSelectedFile);
	$('sb-btn-upload').addEventListener('click', uploadSelectedFile);

	// URL save / clear
	$('sb-btn-save-url').addEventListener('click', async function () {
		const btn = this;
		const urlVal = ($('sb-url-input').value || '').trim();
		const bootVal = $('sb-url-boot').checked ? '1' : '0';
		if (urlVal && !/^https:\/\/\S+$/.test(urlVal)) {
			showBanner('err', '请输入合法的 HTTPS 配置链接（以 https:// 开头）。');
			return;
		}
		btn.disabled = true;
		showBanner('info', '正在保存并从 HTTPS 链接拉取配置...');
		try {
			const res = await apiPostForm('api_save_url', {
				config_url: urlVal,
				update_on_boot: bootVal,
				fetch_now: '1'
			});
			showBanner(res.ok ? 'ok' : 'err', res.message || (res.ok ? '更新成功' : '更新失败'));
			if (res.ok) {
				$('sb-url-input').value = '';
				switchesSynced = false;
				await refreshStatus(true);
			}
		} catch (err) {
			showBanner('err', '请求失败：' + err.message);
		} finally {
			btn.disabled = false;
		}
	});

	$('sb-btn-clear-url').addEventListener('click', async function () {
		const btn = this;
		btn.disabled = true;
		try {
			const res = await apiPostForm('api_save_url', { clear: '1' });
			showBanner(res.ok ? 'ok' : 'err', res.message || '已清除');
			$('sb-url-input').value = '';
			await refreshStatus(true);
		} catch (err) {
			showBanner('err', '清除失败：' + err.message);
		} finally {
			await refreshStatus(true);
		}
	});

	// Quick switches save
	$('sb-btn-save-switches').addEventListener('click', async function () {
		const btn = this;
		btn.disabled = true;
		showBanner('info', '正在保存核心开关并应用...');
		try {
			const res = await apiPostForm('api_save_switches', {
				enabled: $('sb-sw-enabled').checked ? '1' : '0',
				client_ipv6: $('sb-sw-ipv6').checked ? '1' : '0',
				dns_redirect: $('sb-sw-dns').checked ? '1' : '0'
			});
			showBanner(res.ok ? 'ok' : 'err', res.message || (res.ok ? '已保存' : '保存失败'));
			switchesSynced = false;
			await refreshStatus(true);
		} catch (err) {
			showBanner('err', '保存失败：' + err.message);
		} finally {
			btn.disabled = false;
		}
	});

	// Diagnostics / Logs tab switcher
	document.querySelectorAll('[data-diag-tab]').forEach(function (tabBtn) {
		tabBtn.addEventListener('click', function () {
			currentDiagTab = tabBtn.getAttribute('data-diag-tab');
			document.querySelectorAll('[data-diag-tab]').forEach(function (b) {
				b.classList.toggle('sb-active', b.getAttribute('data-diag-tab') === currentDiagTab);
			});
			$('sb-btn-run-diag').classList.toggle('sb-hidden', currentDiagTab !== 'diagnose');
			$('sb-btn-load-logs').classList.toggle('sb-hidden', currentDiagTab !== 'logs');
			if (currentDiagTab === 'logs') {
				loadLogs();
			}
		});
	});
	$('sb-btn-run-diag').addEventListener('click', loadDiagnose);
	$('sb-btn-load-logs').addEventListener('click', loadLogs);
	$('sb-btn-copy-console').addEventListener('click', function () {
		copyText($('sb-console-out').textContent || '', '输出已复制到剪贴板');
	});

	// Modal events
	$('sb-modal-close').addEventListener('click', closeModal);
	$('sb-modal-ok').addEventListener('click', closeModal);
	$('sb-modal-backdrop').addEventListener('click', closeModal);
	$('sb-btn-copy-ssh').addEventListener('click', function () {
		copyText($('sb-ssh-cmd').textContent || '', 'SSH 隧道命令已复制');
	});

	// Init
	detectThemeLuminance();
	refreshStatus(false);
	pollTimer = window.setInterval(function () {
		if (!document.hidden) refreshStatus(true);
	}, 10000);
	window.addEventListener('beforeunload', function () {
		if (pollTimer) window.clearInterval(pollTimer);
	});
})();
