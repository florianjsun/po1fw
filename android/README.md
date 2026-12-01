# Android 自动加白指南

安卓主流代理客户端（Clash Meta / mihomo、FlClash、sing-box、Surfboard 等）通常没有通用的定时脚本引擎。由于咕咕云 po1 加白只需要发一条**直连 `GET` 请求**，使用安卓自动化 App 即可稳定实现。

> 提示：你也可以在 [在线配置页](https://florianjsun.github.io/po1fw/) 粘贴你的加白链接或 Token，一键复制填好参数的 URL。

加白请求（把 `ctecsfw_你的token` 替换为实际 Token）：

```text
GET https://www.guguyun.com/cany_tencentecs/firewall/whitelist?token=ctecsfw_你的token
```

> ⚠️ **注意两点**：
> 1. 方法必须选 **`GET`**（咕咕云接口使用 `POST` 会返回 `404`）。
> 2. 如果手机开启了代理软件，请务必在分流规则中把 `www.guguyun.com` 设为 **`DIRECT`（直连）**，避免把代理节点 IP 写进白名单。

---

## 方案一：MacroDroid（推荐，免 Root）

[MacroDroid](https://play.google.com/store/apps/details?id=com.arlosoft.macrodroid) 免费版支持 5 个宏，足够使用。

创建 **2 个宏**：

### 宏 1 · 网络切换即时加白
- **触发器**：`连接性` → `网络连接变化`（同时勾选 Wi-Fi 连接、移动数据连接）
- **动作**：`网络` → `HTTP 请求`
  - 请求方法：**`GET`**
  - URL：`https://www.guguyun.com/cany_tencentecs/firewall/whitelist?token=ctecsfw_你的token`
- **约束**：无

### 宏 2 · 每 15 分钟定时兜底
- **触发器**：`日期/时间` → `定期触发`，间隔 `15 分钟`
- **动作**：同上（HTTP `GET` 请求）
- **约束**：`网络已连接`（避免断网时空跑）

> 多台机器：在同一个宏里增加多个 `HTTP 请求` 动作，分别填入不同机器的 URL 即可。

装好后请关闭 MacroDroid 的电池优化（系统设置 → 应用 → MacroDroid → 电池 → 无限制），避免后台被系统杀掉。

---

## 方案二：HTTP Shortcuts（开源轻量）

[HTTP Shortcuts](https://play.google.com/store/apps/details?id=ch.rmy.android.http_shortcuts)：

1. 新建快捷方式 → 方法 **`GET`** → URL 填上述加白链接；
2. 配置定时执行（每 15 分钟）；
3. 可将快捷方式放到桌面作为一键手动加白按钮。

---

## 方案三：Termux（命令行）

```sh
pkg install -y curl cronie
curl -fsSL https://raw.githubusercontent.com/florianjsun/po1fw/main/install-linux.sh | PO1FW_TOKENS="ctecsfw_你的token" sh
sv-enable crond
```
