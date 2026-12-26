# 实验室京东云亚瑟（RE-SS-01）精简 IPv6 代理固件刷机与上手指南

本指南面向实验室日常使用场景，说明如何为 **京东云无线宝 AX1800 Pro（亚瑟，铭牌型号 `RE-SS-01`）** 刷入本仓库定制的精简版 IPv6-to-VPS 透明代理固件，并在 5 分钟内完成校园网 IPv6 直连 VPS 上网。

> **安全与隐私提示**：本仓库及公开构建产物不包含任何私人 VPS 域名、IP、节点密码、订阅链接、Clash API 密钥或 Wi-Fi 密码。所有私人配置均在刷机后于局域网内单独导入路由器数据分区。

---

## 一、定制固件特性与精简清单

本精简固件基于 `LiBwrt/LibWrt` `25.12-nss`（Linux 6.12 内核，`qualcommax/ipq60xx`，512 MB RAM 内存配置），针对 512 MB 内存的亚瑟做深度瘦身，专注稳定、低内存占用与开箱即用的校园网 IPv6 透明代理体验。

### 保留的核心能力

| 类别 | 核心组件与说明 |
| --- | --- |
| 硬件与无线 | `jdcloud,re-ss-01` 设备支持、512 MB RAM `ath11k` / `IPQ` / `NSS 12.2` 内存配置、`wpad-openssl`、`zram`（LZO-RLE） |
| IPv6 与校园网兼容 | `odhcpd-ipv6only` 固定至 `2026-06-29`（含上游 `f0d855358b86` 与 `d402cdae4316` 修复，解决 IPv6 TProxy 下 LAN 客户端 NDP 回程发现问题）、DHCPv6 / RA / NDP 中继、PPPoE 拨号支持 |
| 透明代理核心 | SagerNet 官方 OpenWrt/musl `aarch64_cortex-a53` **`sing-box v1.14.11`**（非 feeds 编译包），首次启动后运行于 `/mnt/mmcblk0p27/sing-box`；支持 Hysteria 2、VLESS Vision、AnyTLS、Trojan、TUIC、SS2022 等现代协议 |
| 规则与 DNS 自动化 | `nftables-json` + `kmod-nft-tproxy` + `kmod-nft-fib` + `ip-full` + `ss`；新增 `dns_redirect` 自动接管，检测到 `127.0.0.1:1053` 监听时自动切换 `dnsmasq`，停服或兜底时自动无损还原 |
| 数据分区存储 | `block-mount` + `kmod-fs-ext4` + `e2fsprogs` + `blkid` + `lsblk`，自动挂载 `/dev/mmcblk0p27` 到 `/mnt/mmcblk0p27` |
| 精简界面与主题 | 精简中文 LuCI + **Argon 主题**（自动跟随系统浅色/深色模式、无外网壁纸依赖）+ 全新 **Sing-box 校园网关仪表盘**（支持浏览器直接拖拽上传 JSON 或配置 HTTPS 链接） |

### 已移除的冗余组件（全面瘦身）

为降低固件体积、缩短编译时间并释放 512 MB 路由器内存与连接跟踪资源，已彻底移除以下非必需组件：

- **容器与虚拟化**：Docker、dockerd、docker-compose、containerd、luci-app-dockerman、cgroup / HugeTLB / THP 相关内核选项
- **文件共享与发现**：Samba4、luci-app-samba4、Avahi、wsdd2、D-Bus
- **无用插件与终端**：vlmcsd（KMS）、UPnP（miniupnpd）、WOL 网络唤醒、SQM 流量整形、ttyd 网页终端、DDNS/ZeroTier/Passwall 语言包、frpc
- **跑分与调试重工具**：CoreMark、iperf3、tmux、htop、fdisk、Boost 库
- **外设与多余协议**：USB 网卡/存储/串口/手机共享（`kmod-usb-*`、`usbmuxd`）、非 ext4 文件系统（btrfs/f2fs/ntfs3/vfat/xfs）、WireGuard / 6rd / VXLAN / GRE6 / Bonding / NAT46 / SIT 隧道、旧版 iptables 冗余扩展

---

## 二、刷机前准备与机型核对

### 1. 严格核对硬件型号

本固件 **仅适用于京东云无线宝 AX1800 Pro（亚瑟）**，机身底部铭牌型号必须为 **`RE-SS-01`**。

- **切勿**刷入雅典娜（AX6600）、太乙、鲁班、百里（`RE-SP-01B`）等其他型号，否则极易变砖。
- 若设备已运行 OpenWrt，可通过 SSH 执行 `ubus call system board` 确认 `"board_name": "jdcloud,re-ss-01"`。

### 2. 下载固件并校验 SHA-256（macOS 示例）

前往仓库 GitHub Actions 的 `JDC1800-6.12-WIFI-SINGBOX` 构建产物（Artifact）或 Releases 页面，下载 **`singbox-dualstack`**（推荐，校园双栈 IPv6 代理版）固件压缩包并解压，其中包含：

- `*-jdcloud_re-ss-01-squashfs-sysupgrade.bin`（用于已有 OpenWrt 网页或命令行升级）
- `*-jdcloud_re-ss-01-squashfs-factory.bin`（用于第三方 U-Boot Web 恢复页刷入）
- `sha256sums`（校验文件）
- `sing-box-core.txt`（核心版本与 SHA-256 追溯信息）

在 macOS 终端进入固件所在目录执行校验：

```sh
shasum -a 256 -c sha256sums --ignore-missing
```

若系统自带 `shasum` 不支持 `--ignore-missing`，可直接核对单个文件摘要与 `sha256sums` 中对应行是否完全一致：

```sh
shasum -a 256 *jdcloud_re-ss-01*sysupgrade.bin
grep jdcloud_re-ss-01 sha256sums
```

### 3. 网线直连与 Mac 有线网卡设置

1. 刷机阶段**先拔掉 WAN 口网线**（避免校园网 DHCP 或地址冲突干扰），仅用一根网线将电脑直连路由器任意一个 **LAN 口**。
2. 刷机完成前，将 macOS 有线网卡（系统设置 → 网络 → 以太网/USB 以太网）设为 **使用 DHCP**（若从 U-Boot 刷机，见下方场景 B 临时设为静态 `192.168.1.2`）。
3. 请勿中途断电。

---

## 三、分场景刷机步骤

请根据路由器当前所处的状态，选择对应场景操作：

### 场景 A：路由器已运行 OpenWrt / LibWrt（最常见）

已有 OpenWrt 系统通常**不需要**重刷 U-Boot，直接刷写 `sysupgrade.bin` 即可。

1. **备份旧配置与私人文件**（以防需要回滚）：
   - 浏览器进入旧后台「系统 → 备份与升级 → 生成备份」下载配置包。
   - 如 `/mnt/mmcblk0p27/sing-box/config/config.json` 中已有私人配置，也建议用 `scp` 备存到本机安全目录。
2. **命令行预检（推荐）**：
   将 `sysupgrade.bin` 上传到路由器 `/tmp/` 目录后，先运行只读校验：

   ```sh
   ubus call system board
   sysupgrade -T /tmp/openwrt-qualcommax-ipq60xx-jdcloud_re-ss-01-squashfs-sysupgrade.bin
   ```

   确认无报错（退出码为 0）；校验失败时**严禁**强行加 `-F` 刷机。
3. **执行刷写（网页或命令行二选一）**：
   - **网页刷写**：进入 LuCI「系统 → 备份与升级 → 刷写新的固件」，选择 `*-jdcloud_re-ss-01-squashfs-sysupgrade.bin`。
   - **关键提示**：首次从旧版臃肿固件或不同分支切入本精简固件时，强烈建议**取消勾选「保留当前配置」**，避免旧版网络、防火墙、Docker/Samba 残留配置或旧 LAN IP 覆盖新固件默认值。
   - **关于数据盘 `/mnt/mmcblk0p27`**：`sysupgrade` 只刷新系统分区，常规情况下不会格式化独立 ext4 数据分区 `/dev/mmcblk0p27`，但刷机前仍应备份重要数据。
4. 点击刷写后耐心等待 **2–4 分钟**，期间路由器会自动重启；待指示灯稳定、电脑通过 DHCP 重新获取到 `192.168.1.x` 地址后，即完成刷机。

### 场景 B：已刷第三方 U-Boot（大分区 U-Boot Web 恢复页）

如果路由器已刷入支持 Web 恢复页的第三方 U-Boot（如常见大分区 U-Boot）：

1. 拔掉路由器电源线，仅用网线将电脑连接至路由器 **LAN 口**。
2. 在电脑有线网卡设置静态 IPv4：
   - IP 地址：`192.168.1.2`（或 `192.168.1.10`）
   - 子网掩码：`255.255.255.0`
   - 路由器/网关：`192.168.1.1`
3. 用卡针**长按机身 Reset 键不松手**，插上电源线，持续按住约 **8–10 秒**（观察指示灯闪烁/变色）后松手。
4. 浏览器访问 `http://192.168.1.1/`，进入 U-Boot Web 刷机界面。
5. 选择下载并校验通过的 **`*-jdcloud_re-ss-01-squashfs-factory.bin`**（注意：U-Boot 页面使用 `factory.bin`，不要选错成 `sysupgrade.bin`），点击上传并确认更新。
6. 等待刷写完成并自动重启（约 3 分钟）。重启完成后，**务必把电脑有线网卡改回自动 DHCP**，再访问 `http://192.168.1.1/`。

### 场景 C：京东原厂固件（首次折腾）

如果设备仍是京东云出厂固件，**不能**直接在原厂页面刷写 OpenWrt 镜像，也不要盲目刷入来源不明或不匹配分区表的 U-Boot：

1. 请先查阅仓库内附带的参考资料 [刷机前确认与实机验收](tutorial.md) 及 `docs/assets/` 中的开启 SSH 教程，核对原厂固件版本号。
2. 标准安全路线为：确认原厂版本支持免拆开启 SSH → 备份原厂分区（尤其是 `ART` / 无线校准分区与原厂分区表）→ 按匹配分区方案刷入适配 `RE-SS-01` 的 U-Boot 或上游 initramfs 过渡镜像 → 再按场景 A/B 刷入本固件。
3. 备份好的原厂分区文件请妥善保存在本地电脑，切勿上传至公开仓库。

---

## 四、5 分钟完成校园网 IPv6 直连 VPS 上网

### Step 1：首次登录后台、改密码并开启 Wi-Fi

1. 电脑网线连 LAN 口并开启自动 DHCP，浏览器打开 `http://192.168.1.1/`。
2. 首次启动已自动应用 **Argon 主题** 与简体中文界面，主机名为 `JDC-Arthur`、时区为 `Asia/Shanghai`。使用默认 root 密码登录后：
   - **立即修改 root 密码**：进入「系统 → 管理权」，设置强密码并保存。
   - **配置并开启 Wi-Fi**：公开固件不含默认 Wi-Fi 密码；进入「网络 → 无线」，为 2.4 GHz 和 5 GHz 射频分别设置你的实验室 SSID、WPA2-PSK/WPA3 密码并启用。

### Step 2：接通校园网 WAN 口，确认 WAN IPv6 上联

1. 将校园网网线插入路由器 **WAN 口**。
2. 进入左侧菜单 **「服务 → Sing-box」**（默认打开 **概览与配置** 仪表盘）。
3. 观察顶部第一张状态卡 **「WAN IPv6 上联」**：
   - 显示绿色 **已就绪**，并列出公网 IPv6 地址（如 `2001:da8:...` 或校园分配的全局 `/64`）与默认路由。
   - **校园网优势说明**：多数高校校园网仅对 IPv4 出口做 Web 认证拦截，而 **IPv6 公网直通免认证**。只要「WAN IPv6 上联」就绪，即使尚未完成 IPv4 网页认证，路由器也可以直接经 IPv6 连接你的 VPS 代理节点。

### Step 3：从 VPS 管理面板导出配置并导入路由器

出厂状态下，Sing-box 运行**内置直连兜底配置**（确保首次开机网络可用、且不会劫持 DNS）。请登录你的私有 VPS 面板（例如 `https://your-vps-panel.example`），任选以下两种方式之一导入配置：

#### 方式 1（推荐 · 校园增强版）：拖拽上传 JSON 配置

适合需要完整校园分流、DNS 防泄漏、多协议优选与 Yacd 面板的场景：

1. 在电脑浏览器访问你的 VPS 面板校园配置导出页：`https://your-vps-panel.example/vps/openwrt-campus/`。
2. 勾选可用的 **IPv6 节点** 与所需协议（如 Hysteria 2、VLESS Vision、AnyTLS 等），导出并下载 `openwrt-campus.json`。
3. 回到路由器 **「服务 → Sing-box → 概览与配置」**，在 **「VPS 配置导入」** 卡片中保持默认标签 **「上传 JSON 配置（推荐）」**。
4. 将 `openwrt-campus.json` 直接拖入上传框（或点击选择文件），浏览器会先进行 JSON 语法预检；点击 **「上传并校验生效」**。
5. 路由器会自动用 `sing-box v1.14.11` 核心校验配置、以 `0600` 权限原子安装到 `/mnt/mmcblk0p27/sing-box/config/config.json`，并重启服务生效。若配置有误，原有配置会完好保留。

#### 方式 2：绑定 HTTPS 私有配置链接

适合希望路由器在开机或手动点击时自动拉取最新节点订阅的场景：

1. 访问你的 VPS 面板订阅页：`https://your-vps-panel.example/vps/openwrt-ipv6/`，生成私有 HTTPS 配置链接。
2. 在路由器 **「VPS 配置导入」** 卡片切换到 **「HTTPS 配置链接」** 标签。
3. 粘贴链接（输入框已做密码掩码，页面不会明文回显已保存的链接），按需勾选「开机自动拉取更新（`update_on_boot`）」，点击 **「保存并立即拉取生效」**。

### Step 4：验证状态与日常使用

导入成功后，刷新仪表盘，确认顶部 **4 张实时状态卡全部正常**：

1. **WAN IPv6 上联**：绿色「已就绪」，显示公网 IPv6 与默认路由。
2. **TProxy 透明代理**：绿色「接管中」，`IPv4 :9898 ✓` 与 `IPv6 :9899 ✓` 均监听，规则表 `inet singbox_tproxy` 活跃。
3. **DNS 接管状态**：绿色「已接管」，`127.0.0.1:1053 ✓`，且 `dnsmasq` 已自动转发至 sing-box。
4. **数据分区与配置**：绿色显示可用空间（`/mnt/mmcblk0p27`），配置类型为「自定义 VPS 配置」。

常用日常操作：

- **切换节点与运行模式（Rule / Direct / Global）**：点击仪表盘顶部的 **「打开 Yacd 面板」** 按钮：
  - 若你的配置将 `external_controller` 监听在局域网端口（如 `0.0.0.0:9091`），浏览器会直接打开 `http://192.168.1.1:9091/ui/`；
  - 若监听在路由器本机回环（如 `127.0.0.1:9090`），页面会弹出一条可直接复制的 SSH 端口转发命令（`ssh -N -L 9090:127.0.0.1:9090 root@192.168.1.1`），在电脑终端运行后访问 `http://127.0.0.1:9090/ui/` 即可。
- **手机/电脑实测**：分别测试访问外网网站（经 VPS 节点）和校内网站（直连）是否流畅。
- **（可选）增加纯 IPv4 备用 Wi-Fi**：如果实验室中有部分手机 App 或电视盒子在校园双栈 IPv6 下加载国内视频 CDN 较慢，可按 [亚瑟运维文档](arthur-operations.md) 使用仓库附带的 `scripts/configure-ipv4-wifi.sh` 在路由器上额外创建一个纯 IPv4 的专用 Wi-Fi SSID（默认保留原有双栈 Wi-Fi 供 PT/IPv6 使用，两套 Wi-Fi 共用同一套 Sing-box 代理）。

---

## 五、常见问题与回滚急救

### 1. WAN IPv6 上联显示「未获取」

- 确认网线插在路由器 **WAN 口** 而非 LAN 口。
- 进入「网络 → 接口」，检查 `WAN6` 状态是否为 `DHCPv6 客户端` 且已启用；尝试点击「重启」重新请求上游 RA/DHCPv6。
- 在仪表盘底部点击 **「运行一键诊断」**，查看 `ip -6 addr show` 与 `ip -6 route show table main` 输出，确认校园网端口本身已下发 IPv6。

### 2. 数据分区 `/mnt/mmcblk0p27` 显示「未挂载」

为保护容量较小的系统 overlay，数据盘未以可写 ext4 挂载到 `/mnt/mmcblk0p27` 时，Sing-box 会主动拒绝写入核心与配置。请 SSH 登录路由器排查：

```sh
lsblk -o NAME,SIZE,FSTYPE,LABEL,MOUNTPOINT
block info /dev/mmcblk0p27
mount | grep mmcblk0p27
```

若分区存在但未自动挂载，可检查 `/etc/config/fstab` 后执行 `block mount` 或在「系统 → 挂载点」中启用 `/dev/mmcblk0p27`。

### 3. 上传新 JSON 报错或拉取失败

- **无需担心断网**：无论是网页拖拽上传还是 HTTPS 链接拉取，系统都会先在临时文件用当前 `sing-box v1.14.11` 核心执行严格语法与结构检查；失败会立即丢弃临时文件并完整保留原有活动配置。
- 若需查看详细报错行号，可 SSH 到路由器手动测试候选文件（请勿将含私人节点的报错粘贴到公开社区）：

  ```sh
  /mnt/mmcblk0p27/sing-box/bin/sing-box check \
    -D /mnt/mmcblk0p27/sing-box/state \
    -c /tmp/your-candidate.json
  ```

- 若希望彻底停用代理并立刻恢复普通直连，可在仪表盘点击 **「停止服务」**（会自动撤除 TProxy 规则并把 `dnsmasq` 恢复为修改前的原始配置），或在 SSH 执行：

  ```sh
  uci set singbox.main.enabled='0'
  uci commit singbox
  /etc/init.d/sing-box stop
  ```

### 4. 忘记后台密码或改错网络配置进不去管理页

- **方法一（OpenWrt Failsafe 安全模式）**：路由器通电启动，当系统指示灯开始快闪时迅速连续按几次 Reset 键，进入极快闪烁的 Failsafe 模式；电脑设静态 IP `192.168.1.2/24`，执行 `ssh root@192.168.1.1`（免密），然后运行 `mount_root` 后用 `passwd` 重置密码或 `firstboot && reboot` 恢复出厂配置。
- **方法二（长按恢复出厂）**：系统正常启动完成后，长按 Reset 键 **10 秒以上**松手，路由器将清空 overlay 配置并重启恢复到默认 `192.168.1.1`（注意：独立数据盘 `/mnt/mmcblk0p27` 不会随 `firstboot` 自动清空，如需重置私人 JSON，重新登录后删除 `/mnt/mmcblk0p27/sing-box/config/config.json` 并重启服务即可恢复出厂直连模板）。
