# 京东云亚瑟刷机与实机调试

适用设备为京东云无线宝 AX1800 Pro，铭牌型号 `RE-SS-01`。本仓库两份亚瑟配置的构建目标都是 `qualcommax/ipq60xx` 下的 `jdcloud_re-ss-01`。铭牌为 `RE-SP-01B` 或其他型号时，请使用对应设备的固件。

## 1. 隔离接线并确认设备状态

1. Mac 继续使用现有 Wi-Fi 上网。网线从 Mac 或 USB 网卡直连测试亚瑟的 **LAN** 口，暂时留空亚瑟的 **WAN** 口。
2. 拍摄铭牌和当前管理页的系统版本，遮住序列号、完整 MAC、二维码和密码。记录当下能进入的是京东原厂后台、OpenWrt，还是 U-Boot 恢复页。
3. 已有 OpenWrt 时，从当前管理地址登录。`192.168.1.1` 是本仓库新固件的默认 LAN 地址，已有设备可能用其他地址。若系统可通过 SSH 登录，先收集下列只读信息。

```sh
ubus call system board
cat /proc/cmdline
cat /proc/partitions
ip -4 addr show
ip -4 route show
```

4. 恢复页面确实使用 `192.168.1.1/24` 时，可以把 Mac 的**有线**接口临时设成 `192.168.1.10`，子网掩码 `255.255.255.0`，路由器和 DNS 留空。Wi-Fi 若也处于 `192.168.1.0/24`，先核对目标走哪张网卡，避免打开主路由管理页或抢占 Wi-Fi 的同网段流量。

```sh
# 在 Mac 终端执行
networksetup -listallhardwareports
route -n get default
route -n get 192.168.1.1
```

## 2. 按当前启动状态选择路径

| 当前状态 | 下一步 | 镜像或资料 |
| --- | --- | --- |
| 京东原厂系统 | 记录完整原厂版本和引导程序版本，核对该版本的安装流程与恢复入口。OpenWrt 上游提供了通过 U-Boot 控制台加载 initramfs、进入临时系统后再升级的安装路线。 | [OpenWrt RE-SS-01 安装说明](https://lists.infradead.org/pipermail/lede-commits/2026-January/029021.html)。采用该路线时，先核对对应的上游 initramfs 和 sysupgrade，再单独核对能否迁移到本项目固件。 |
| 已有 OpenWrt，能正常登录 | 保存配置和现有可恢复镜像。核对 `board_name`、分区布局和目标固件的兼容性，通过 `sysupgrade -T` 后再决定是否写入。 | 已确认适配当前分区的 `sysupgrade.bin`。 |
| 已确认能进入第三方 U-Boot 恢复页 | 记录 U-Boot 版本和恢复页显示的刷写类型，核对分区布局与镜像大小。 | 仅在该引导程序的说明明确支持时，在固件上传入口使用与其布局匹配的 `factory.bin`。是否还需要后续升级，按选定镜像的说明执行。 |

在型号、镜像校验、分区兼容性或恢复入口有一项未确认时，停在刷写之前。仓库中历史遗留的 `docs/assets/u-boot.mbn` 缺少面向当前设备的版本和分区说明。更换 U-Boot 或 GPT 需要单独核对，常规 OpenWrt 升级无需先改这两项。

## 3. 获取镜像、校验和备份

- 实机首轮用普通 Wi-Fi 构建验证有线和 Wi-Fi 基线。需要验证 Wi-Fi 上联或透明代理时，再使用 TProxy 构建。通过发行页对应的 Actions 构建记录核对项目提交、源码版本和产物文件名。[普通 Wi-Fi 构建](https://github.com/eze-root/JDC-Arthur/releases/tag/IPQ60XX-JD1800-6.12-WIFI) · [TProxy 构建](https://github.com/eze-root/JDC-Arthur/releases/tag/IPQ60XX-JD1800-6.12-WIFI-TPROXY)
- 在 Mac 用 `shasum -a 256 /path/to/image.bin` 计算具体镜像的哈希，再和同一构建的 `sha256sums` 中该文件的记录对照。可同时保存 `build.config`、`version.buildinfo` 和 `feeds.buildinfo`（构建有提供时）。
- 已有 OpenWrt 时，在 LuCI 的「系统 → 备份/升级」下载配置备份，确认备份已在电脑保存且能打开。另行保存需要保留的数据和旧镜像。配置备份只覆盖指定文件，设备的校准数据和分区级恢复资料需按对应设备的备份流程处理。备份可能包含 Wi-Fi 密码和密钥，请留在本地。[OpenWrt 升级与备份](https://openwrt.org/docs/guide-user/installation/generic.sysupgrade)
- 通过运行中的 OpenWrt 升级时，将校验过的 `sysupgrade.bin` 上传到路由器 `/tmp`，在路由器运行 `sysupgrade -T /tmp/实际镜像文件名.bin`。测试失败时，记录报错并核对机型、镜像和分区。测试通过后按确认过的路径在 LuCI 执行升级。首次验证本项目的出厂配置时，备份后取消「保留配置」，让新固件使用它自己的默认值。[OpenWrt sysupgrade 命令说明](https://openwrt.org/docs/techref/sysupgrade)

## 4. 刷完后按顺序验收

| 步骤 | 验收点 | 记录或命令 |
| --- | --- | --- |
| 1. LAN 管理 | Mac 直连 LAN 能访问 LuCI 和 SSH。 | 记录管理 IP、`ubus call system board`、`ifstatus lan`。 |
| 2. 有线上联 | 接入隔离测试上游后，WAN 获得地址和默认路由。LAN、WAN 应使用不同的 IPv4 子网。 | `ifstatus wan`、`ip -4 route show`，从 LAN 客户端分别验证 IP 连通和 DNS 解析。 |
| 3. Wi-Fi | AP 客户端能拿到地址并访问所需网络。按需求检查两条频段和 Wi-Fi 上联。 | `iw dev`、`ifstatus wwan`（使用独立的 `wwan` 时）、`logread -e netifd`。 |
| 4. TProxy | 基础路由通过后，再验证代理启动、流量接管和停止后的连通性。 | `uci get singbox.main.enabled`、`logread -e sing-box`、`ip rule show`、`ip route show table 100`。[TProxy 配置](singbox-tproxy.md) |

刷完本项目固件时先保持 WAN 空置。当前仓库的 WAN 防火墙区域默认允许入站，Dropbear 允许 root 密码登录，构建脚本也尝试启用网页终端自动登录。先换掉默认密码，确认管理服务的监听范围和 WAN 防火墙策略，再接入上游。默认 LAN 地址为 `192.168.1.1`，初始账号参见[项目 README](https://github.com/eze-root/JDC-Arthur#项目说明-)。

每一步先记录固件文件名和 SHA-256、项目提交、设备型号和内存版本、启动方式、LAN/WAN 网段、预期结果和实际结果。遇到故障，保留第一条错误和对应日志，下一次只改动一项设置。

## 5. 代码定位

| 现象 | 先查项目中的路径 |
| --- | --- |
| 镜像或包版本不同 | `.github/workflows/0-JD1800.yml`、`.github/workflows/0-JD1800-TPROXY.yml`、`configs/0-jd1800*.config`、`diy-jd1800.sh` |
| LAN/WAN 接口、默认路由或隔离异常 | `files/etc/config/network`、`files/etc/config/firewall` |
| SSH 登录异常 | `files/etc/config/dropbear` |
| 代理未启动或流量未进入代理 | `files/etc/config/singbox`、`files/etc/init.d/sing-box`、`files/etc/sbox/` |

## 附录：仅用作有线 AP

完成基本连通性测试后，如要把亚瑟用作有线 AP，将 LAN 管理地址设在上游子网，并选用一个预留或未占用的地址。例如上游网关为 `192.168.123.1`，可将 AP 管理地址设为 `192.168.123.5/24`，网关和 DNS 指向上游。关闭 AP 上的 LAN DHCP 服务，IPv6 RA 和 DHCPv6 由上游统一提供时，也关闭 AP 对应的通告与服务。应用后使用新管理地址验证，再将上游网线接到已桥接的 LAN 口，由上游负责给客户端分配地址。
