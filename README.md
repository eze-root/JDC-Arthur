# JDC-Arthur：京东云亚瑟精简校园 IPv6 代理固件

本项目为 **JDCloud RE-SS-01（亚瑟 / AX1800 Pro）** 定制精简版 LiBwrt/OpenWrt。当前构建源为 `LiBwrt/LibWrt:25.12-nss`（Linux 6.12 + NSS 12.2，512 MB RAM 配置），目标为 `qualcommax/ipq60xx`、设备 `jdcloud_re-ss-01`，**不适用于其他京东云型号**（如 `RE-SP-01B`），刷机前请核对机身铭牌。

共同默认值：LAN 管理地址 `192.168.1.1`，主机名 `JDC-Arthur`，时区 `Asia/Shanghai`，默认启用 **Argon 美化主题（简体中文、跟随系统深浅色）**。WAN 使用 DHCP/DHCPv6，LuCI 保留 PPPoE 配置入口但不默认拨号。WAN 入站默认拒绝，管理入口只放在 LAN；公开固件不含默认 Wi-Fi 密码、私人节点、订阅 URL、证书或私人 JSON，首次登录后需自行设置 root 密码、Wi-Fi 并导入私人 VPS 配置。

> 新手与实验室成员请直接阅读完整指南：[实验室亚瑟刷机与 5 分钟 IPv6-to-VPS 上手指南](docs/devs/lab-flash-and-setup.md)。

## 固件档位与核心特性

| 固件 | 发布标签 | 客户端网络 | sing-box |
| --- | --- | --- | --- |
| 基础版 | `IPQ60XX-JD1800-6.12-WIFI` | DHCPv4 + IPv6；有前缀时下发前缀，否则使用 RA/DHCPv6/NDP relay | 不包含 |
| sing-box 双栈客户端版（默认主推） | `IPQ60XX-JD1800-6.12-SINGBOX-DUALSTACK` | 客户端 IPv4/IPv6（含 odhcpd NDP 修复） | IPv4 + IPv6 TCP/UDP TProxy + 自动 DNS 接管 |
| sing-box IPv4 客户端版 | `IPQ60XX-JD1800-6.12-SINGBOX-IPV4` | 客户端只使用 IPv4；路由器自身仍保留 WAN IPv6，可直连 IPv6 VPS | IPv4 TCP/UDP TProxy + 自动 DNS 接管 |

精简代理固件的关键特性：

- **极致精简**：已移除 Docker、Samba4、vlmcsd、UPnP、WOL、SQM、ttyd、CoreMark、iperf3、USB 外设驱动、多余文件系统及旧隧道等全部非必需组件，适配 512 MB 内存稳定长跑。
- **官方核心固定**：CI 固定下载并校验 SagerNet 官方 **`v1.14.11`** 的 OpenWrt/musl `aarch64_cortex-a53` 核心，首次启动后从 `/mnt/mmcblk0p27/sing-box/bin/sing-box` 运行；活动配置和状态也保存在该 ext4 数据分区。
- **全新可视化仪表盘**：LuCI「服务 → Sing-box」提供全新的 **「概览与配置」** 仪表盘（适配 Argon 亮/暗双色，100% 离线），实时展示 WAN IPv6、TProxy、DNS 接管与数据盘状态，支持**浏览器拖拽上传 JSON**（适配 `/vps/openwrt-campus/`）、**HTTPS 私有配置链接**（适配 `/vps/openwrt-ipv6/`）、一键诊断与 Yacd 面板入口。
- **自动无损 DNS 接管（`dns_redirect`）**：默认启用；仅当核心实际监听 `127.0.0.1:1053` 时自动将 `dnsmasq` 转发至 sing-box，使用出厂直连兜底模板或停止服务时自动安全还原。

## 编译入口

| GitHub Actions 工作流 | 触发方式 | 配置 | 产物 |
| --- | --- | --- | --- |
| `JDC1800-6.12-WIFI-SINGBOX` | 推送到 `main`（默认构建 `singbox-dualstack`）或手动触发（可选 `singbox-dualstack` / `singbox-ipv4` / `all`） | `configs/0-jd1800-tproxy.config` | 精简版双栈 / IPv4 代理固件 |
| `JDC1800-6.12-WIFI` | 仅手动触发（`workflow_dispatch`） | `configs/0-jd1800.config` | 基础版固件 |

在 [Actions](https://github.com/eze-root/JDC-Arthur/actions) 运行对应工作流；默认从该次运行的 Artifacts 下载固件、`sha256sums` 与上手指南。只有在手动运行时勾选 `publish_release`，构建才会同步发布到 [Releases](https://github.com/eze-root/JDC-Arthur/releases)。产物中的 `source-commit.txt`、`build.config` 和 `sing-box-core.txt` 用于完整追溯。

本地回归检查：

```sh
node --test tests/singbox.test.mjs
```

Linux CI（`check-arthur.yml`）还会在独立网络命名空间中检查真实 nftables 语法，并用 `luac5.1` 校验 LuCI Lua 代码、核对构建选项与 Sphinx 文档。

## 文档导航

- [实验室刷机与 5 分钟 IPv6-to-VPS 上手指南（推荐阅读）](docs/devs/lab-flash-and-setup.md)
- [sing-box 配置、更新、重启和恢复](docs/devs/singbox-tproxy.md)
- [连接、存储、升级和实机验收](docs/devs/arthur-operations.md)
- [三个固件档位的设计记录](docs/devs/firmware-profiles-plan.md)
- [刷机前确认与实机验收](docs/devs/tutorial.md)
- [在线文档](https://eze-root.github.io/JDC-Arthur/) · [固件直接下载页](https://eze-root.github.io/JDC-Arthur/downloads.html) · [改进记录](https://eze-root.github.io/JDC-Arthur/devs/changelog.html)

刷机前请核对 `ubus call system board`、镜像类型和 SHA-256 校验值。已运行 OpenWrt 的设备通常只需匹配的 `sysupgrade.bin`，首次切入本精简固件建议不保留旧配置，避免旧版网络、防火墙与插件残留覆盖新默认值。
