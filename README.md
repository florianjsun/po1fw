<div align="center">
  <h1>po1fw</h1>
  <p><b>咕咕云腾讯大带宽（po1）防火墙白名单全平台自动维护工具</b></p>
  <p>覆盖 OpenWrt 软路由 · Linux / macOS / Windows · Android · iOS / macOS 六大代理客户端</p>
  <p>
    <a href="https://florianjsun.github.io/po1fw/"><b>在线配置与一键安装页</b></a>
    &nbsp;·&nbsp;
    <a href="#快速安装">快速安装</a>
    &nbsp;·&nbsp;
    <a href="#命令行与管理">命令参考</a>
    &nbsp;·&nbsp;
    <a href="#常见问题">FAQ</a>
  </p>
  <p>
    <a href="https://github.com/florianjsun/po1fw/actions/workflows/ci.yml"><img src="https://github.com/florianjsun/po1fw/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
    <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-059669.svg" alt="MIT License" /></a>
  </p>
</div>

---

## 核心设计

咕咕云腾讯大带宽产品（po1，`cany_tencentecs`）防火墙仅放行白名单内的公网来源 IP。`po1fw` 参考 [po0fw](https://github.com/w0ven/po0fw) 的全平台架构，针对咕咕云接口特性做了完整适配：

- **专用 `GET` 加白接口**：调用 `GET https://www.guguyun.com/cany_tencentecs/firewall/whitelist?token=<ctecsfw_...>`（注意：咕咕云接口仅支持 `GET`，`POST` 会返回 `404`）。
- **`/32` 单 IP 精准适配**：咕咕云当前策略为 `entry_policy: "single_ip"`（`/32` 单 IP），家宽同 C 段重拨换尾号同样需要重新加白，因此全平台均采用 **网络变化即时触发 + 10 分钟定时兜底** 双通道机制。
- **内置直连分流规则**：所有 iOS / macOS 代理客户端模块均内置 `DOMAIN,www.guguyun.com,DIRECT`（QX 为 `host, www.guguyun.com, direct`），防止请求走代理导致误把节点 IP 加白。
- **幂等自愈与多机合并**：服务端对已存在 IP 幂等返回（`action: "exists"`, `changed: 0`），满额按 FIFO 自动淘汰；单处配置可用英文逗号拼接多台机器 Token，内置 3 次退避重试与静默通知策略。

> **凭证安全提示**：Token（形如 `ctecsfw_...`，位于咕咕云控制台机器防火墙加白链接的 `token=` 参数中）等同于对应机器的白名单写入凭证，请勿在公开仓库或群聊中泄露。

---

## 平台支持矩阵

| 运行环境 | 部署方案 | 触发机制 | 推荐场景 |
| :--- | :--- | :--- | :--- |
| **OpenWrt / Kwrt 软路由** | [`openwrt/install-openwrt.sh`](openwrt/install-openwrt.sh) | WAN `ifup`/`ifupdate` 秒级 + 10 分钟 cron | **首选推荐**：家宽重拨 5 秒内恢复，全家 Wi-Fi 设备共享 |
| **Linux / macOS** | [`install-linux.sh`](install-linux.sh) + [`po1fw.sh`](po1fw.sh) | `systemd` timer（root）或 `crontab`（非 root） | Linux 主机、桌面工作站、macOS 终端 |
| **Windows** | [`windows/install-windows.ps1`](windows/install-windows.ps1) | 静默计划任务：网络连接事件 + 10 分钟定时 | Windows 10 / 11 台式机与笔记本（无黑框闪烁） |
| **iOS / macOS 代理客户端** | Surge / Loon / Stash / QX / SR / Egern | `network-changed` 即时 + 10 分钟 cron | iPhone / iPad / Mac 移动蜂窝与多网络切换 |
| **Android** | [MacroDroid / HTTP Shortcuts / Termux](android/README.md) | 网络连接变化触发 + 15 分钟定期兜底 | 安卓手机移动数据与外出 Wi-Fi 切换 |
| **iOS 无代理环境** | [系统「快捷指令」个人自动化](ios/README.md) | 连接任意 Wi-Fi 时自动运行 | 未安装代理客户端的轻量 iOS 用户 |

---

## 快速安装

前往 **[https://florianjsun.github.io/po1fw/](https://florianjsun.github.io/po1fw/)** 粘贴你的加白链接或 `ctecsfw_` Token，可直接生成填好参数的各平台命令与一键安装入口（所有操作均在浏览器本地完成，不会上传 Token）。

### 1. OpenWrt / Kwrt 软路由（推荐）

```sh
curl -fsSL https://raw.githubusercontent.com/florianjsun/po1fw/main/openwrt/install-openwrt.sh -o /tmp/i.sh
PO1FW_TOKENS="ctecsfw_你的token" sh /tmp/i.sh
```

- 自动安装至 `/usr/bin/po1fw`，配置文件 `/etc/po1fw.conf`（权限 `600`）；
- 注册 `*/10 * * * *` cron 兜底（日志 `/tmp/po1fw.log`）与 `/etc/hotplug.d/iface/99-po1fw` WAN 重拨秒级触发；
- ⚠️ 若软路由运行了 OpenClash / PassWall / Nikki / HomeProxy 等透明代理，请务必将 `www.guguyun.com` 加入直连规则。

### 2. Linux / macOS / Termux

```sh
curl -fsSL https://raw.githubusercontent.com/florianjsun/po1fw/main/install-linux.sh | PO1FW_TOKENS="ctecsfw_你的token" sh
```

- Linux（root）注册 `systemd` 定时器 `po1fw.timer`（每 10 分钟）；
- macOS / 非 root / Termux 自动写入 `crontab`（Termux 需启用 `sv-enable crond`）。

### 3. Windows（PowerShell 5.1+）

以**管理员身份**打开 PowerShell 执行：

```powershell
irm https://raw.githubusercontent.com/florianjsun/po1fw/main/windows/install-windows.ps1 -OutFile i.ps1
powershell -ExecutionPolicy Bypass -File i.ps1 -Tokens "ctecsfw_你的token"
```

- 部署至 `%ProgramData%\po1fw\`，通过 `wscript.exe` 无窗口静默拉起；
- 同时绑定每 10 分钟定时触发器与 `EventID 10000` 网络连接事件触发器，优先调用系统内置 `curl.exe -4` 强制 IPv4。

### 4. iOS / macOS 代理客户端模块

推荐打开 **[https://florianjsun.github.io/po1fw/](https://florianjsun.github.io/po1fw/)** 一键安装，或手动复制以下模块地址：

| 客户端 | 模块 / 片段路径 | Token 配置方式 |
| :--- | :--- | :--- |
| **Surge** | [`surge/po1-firewall-whitelist.sgmodule`](surge/po1-firewall-whitelist.sgmodule) | 模块参数 `tokens`（多机器用 `,` 分隔，自带状态面板） |
| **Loon** | [`loon/po1-firewall-whitelist.plugin`](loon/po1-firewall-whitelist.plugin) | 插件参数 `API tokens`（多机器用 `,` 分隔） |
| **Stash** | [`stash/po1-firewall-whitelist.stoverride`](stash/po1-firewall-whitelist.stoverride) | 编辑覆写内两处 `argument: tokens=`（自带磁贴面板） |
| **Shadowrocket** | [`shadowrocket/po1-firewall-whitelist.srmodule`](shadowrocket/po1-firewall-whitelist.srmodule) | 长按模块 → 编辑纯文本，替换两行占位（多机器用 `\|` 分隔） |
| **Egern** | [`egern/po1-firewall-whitelist.yaml`](egern/po1-firewall-whitelist.yaml) | 模块参数 `tokens`（原生异步脚本，多机器用 `,` 分隔） |
| **Quantumult X** | [`quantumultx/po1-firewall-whitelist.snippet`](quantumultx/po1-firewall-whitelist.snippet) | 加入本地 `[task_local]` 与 `[filter_local]`，用 BoxJs 写入键 `po1fw_tokens` |

更多细节请查看：
- [Android 配置指南 (`android/README.md`)](android/README.md)
- [iOS / macOS 配置指南 (`ios/README.md`)](ios/README.md)

---

## 命令行与管理

### Shell CLI（OpenWrt / Linux / macOS / Termux）

```sh
po1fw                               # 读取配置文件并执行加白
po1fw ctecsfw_aaa,ctecsfw_bbb       # 临时指定单台/多台机器 Token 执行加白
po1fw uninstall                     # 一键卸载定时任务、hotplug、配置文件与主程序
po1fw --help                        # 查看帮助
```

### Windows PowerShell

```powershell
# 手动执行一次加白
powershell -ExecutionPolicy Bypass -File "$env:ProgramData\po1fw\po1fw.ps1"

# 一键卸载计划任务与本地文件（管理员 PowerShell）
irm https://raw.githubusercontent.com/florianjsun/po1fw/main/windows/install-windows.ps1 -OutFile u.ps1
powershell -ExecutionPolicy Bypass -File u.ps1 -Uninstall
```

### 配置来源与优先级

命令行参数 > 环境变量 `PO1FW_TOKENS` > 本地配置文件：

| 环境 | 默认配置文件路径 | 格式说明 |
| :--- | :--- | :--- |
| Linux (root) / OpenWrt | `/etc/po1fw.conf` | `PO1FW_TOKENS="ctecsfw_xxx,ctecsfw_yyy"`（权限 `0600`） |
| macOS / Linux (非 root) | `~/.config/po1fw/po1fw.conf` | 同上，亦兼容每行一条裸 Token |
| Windows | `%ProgramData%\po1fw\po1fw.conf` | 纯 Token 串或 `PO1FW_TOKENS="..."` 均可 |

---

## 开发与测试

仓库内置零外部依赖的 Shell 测试套件与 Node.js 客户端沙箱测试：

```sh
/bin/sh tests/test-po1fw.sh       # 验证 GET URL 拼接、JSON 解析、重试自愈、多机、配置文件解析与卸载
node tests/test-js-clients.mjs    # 模拟 Surge/Loon/Stash/Shadowrocket/QX/Egern 环境并校验全部模块文件
```

---

## 常见问题

- **为什么不能直接照搬 `po0fw` 的 `POST` 请求？**  
  咕咕云 `cany_tencentecs` 白名单端点仅接受 `GET` 请求，使用 `POST` 会直接返回 `404 Not Found`。
- **开启代理后加白成功，但还是连不上机器？**  
  请检查加白日志或面板返回的 `cidr` 是否为你本地真实的宽带/蜂窝 IP。如果显示的是海外节点 IP，说明 `www.guguyun.com` 走了代理，请在代理客户端中为 `www.guguyun.com` 添加 `DIRECT` 直连规则。
- **家里宽带没断 Wi-Fi 但连不上了？**  
  咕咕云白名单按 `/32` 单 IP 放行，家宽重拨后即使在同一 C 段内尾号变化也会失效。推荐在软路由部署本工具（Hotplug 5 秒内自动补白），其余设备靠 10 分钟定时兜底自愈。
- **是否支持固定槽位（`@0`）？**  
  本工具各脚本已兼容 `ctecsfw_xxx@N` 语法（请求时会追加 `&slot=N`）。是否生效取决于咕咕云控制台对应产品是否开放固定槽位功能，不加 `@N` 时默认使用 `fifo` 模式。

---

## 致谢与许可

- 本项目架构、全平台脚本组织与 iOS/macOS 客户端模块设计深度参考了 [w0ven/po0fw](https://github.com/w0ven/po0fw) 与 [reallinzc/po0fw](https://github.com/reallinzc/po0fw)，在此向原作者致谢。
- 本项目基于 [MIT License](LICENSE) 开源。
