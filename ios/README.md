# iOS / macOS 自动加白指南

## 方式一：代理客户端模块（功能最全，推荐）

直接打开 **[在线配置与一键安装页](https://florianjsun.github.io/po1fw/)**，点击对应客户端的「一键安装」按钮，装好后填入你的 `ctecsfw_` Token 即可。

所有模块均已内置：
- **`DOMAIN,www.guguyun.com,DIRECT`** 直连规则（确保获取到的是本机真实公网 IP 而非代理出口 IP）
- **切网即时触发（`network-changed`）+ 每 10 分钟定时兜底**
- **静默通知**：仅在 IP 变化、发生新增/替换或请求失败时弹通知，不打扰日常使用
- **蜂窝 📶 标记**（Surge / Stash 附带状态面板，点击可随时手动刷新）

各客户端模块地址：
- **Surge**：`https://raw.githubusercontent.com/florianjsun/po1fw/main/surge/po1-firewall-whitelist.sgmodule`
- **Loon**：`https://raw.githubusercontent.com/florianjsun/po1fw/main/loon/po1-firewall-whitelist.plugin`
- **Stash**：`https://raw.githubusercontent.com/florianjsun/po1fw/main/stash/po1-firewall-whitelist.stoverride`
- **Shadowrocket**：`https://raw.githubusercontent.com/florianjsun/po1fw/main/shadowrocket/po1-firewall-whitelist.srmodule`
- **Egern**：`https://raw.githubusercontent.com/florianjsun/po1fw/main/egern/po1-firewall-whitelist.yaml`
- **Quantumult X**：`https://raw.githubusercontent.com/florianjsun/po1fw/main/quantumultx/po1-firewall-whitelist.snippet`

---

## 方式二：无代理工具 → 系统「快捷指令」

1. 打开 iOS「快捷指令」App → 新建快捷指令：
   - 添加操作：**获取 URL 内容**
   - URL：`https://www.guguyun.com/cany_tencentecs/firewall/whitelist?token=ctecsfw_你的token`
   - 方法：**`GET`**（默认即为 GET，切勿改为 POST）
2. 进入底部「自动化」→ 新建个人自动化：
   - 触发器选 **Wi-Fi** → 网络选 **任意网络** → 勾选「立即运行」→ 选择刚创建的快捷指令。
   - 建议再额外增加「充电器连接时」「打开常用 App 时」等自动化增加触发频次。

> ⚠️ **重要提示**：咕咕云 po1 白名单粒度为 **`/32` 单 IP**，家宽重拨后即使同属一个 C 段也会变更 IP。系统快捷指令无法后台定时轮询，无法感知“连着 Wi-Fi 但公网 IP 静默变化”的场景。重度用户或蜂窝场景建议使用**方式一（代理客户端模块）**，或在家中**软路由部署 OpenWrt 脚本**。
