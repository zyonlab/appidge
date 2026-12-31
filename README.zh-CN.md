<p align="center">
  <img src="./apps/web/public/dove.webp" alt="" width="96" />
</p>

<h1 align="center">Appidge</h1>

<p align="center">
  <strong>全局代理开着，Claude、Docker、pip 照样连不上？<br>让 Mac 上的任何应用，都走你自己的代理。</strong>
</p>

<p align="center">
  <a href="https://appidge.com/zh/"><b>免费下载试用</b></a> &nbsp;·&nbsp;
  <a href="#light">性能实测</a> &nbsp;·&nbsp;
  <a href="#faq">常见问题</a> &nbsp;·&nbsp;
  <a href="https://x.com/Appidge">X @Appidge</a> &nbsp;·&nbsp;
  <a href="./README.md">English</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-26+%20%C2%B7%20Apple%20silicon-000000.svg?logo=apple&logoColor=white" alt="macOS 26+，Apple 芯片">
  <a href="LICENSE"><img src="https://img.shields.io/badge/源码公开-PolyForm%20Noncommercial-blue.svg" alt="源码公开，PolyForm Noncommercial 1.0.0"></a>
</p>

<p align="center">
  <img src="./docs/images/activity.webp" alt="Appidge 的活动页：每条连接的应用、目标、状态、走向和流量（演示数据）" width="900" />
  <br><sub>演示数据</sub>
</p>

macOS 的系统代理全凭应用自觉，很多软件根本不理会。Appidge 在系统网络层接管连接，每个应用走代理、直连还是拦截，都由**你的规则**决定。

它不是 VPN，也不含节点。Clash、Surge，或任何 SOCKS5、HTTP 代理都能接。

## 能做什么

### 每个应用都听你的规则

按应用、目标和端口匹配。点一条连接就能改走向，马上生效。可以用单台代理，也可以用代理链、故障转移或负载均衡。

### 看清是谁启动了它

只看到 `python3`，不知道是谁在用？Appidge 会标出启动关系，比如 `iTerm → claude → python3`。一条规则就能管住一个应用**和它启动的所有程序**。

### 让 AI 查为什么连不上

点「**MCP 分析**」，把提示词发给 Claude Code、Codex 或其他支持 MCP 的 AI。它按固定顺序检查，告诉你断在哪一步：

`本机网络 → Appidge → DNS → 代理 → 目标 → 应用`

- **默认关闭**，由你在「设置 → MCP」里打开。
- **看到的很少**：默认只给没连上的目标的主域名，例如 `*.example.com`。连接日志、流量、代理地址和密码都不会给。
- **由你决定**：允许它提建议后，规则也要你点「添加」才生效。

[AI 能看到的完整清单 →](https://appidge.com/zh/data-usage#mcp)

### 无痕

工具栏点一下就开。连接只显示在屏幕上，不写进磁盘，关闭无痕或退出后就没了。流量只累计总数。

### 代理断了，不会悄悄直连

该走代理的连接会断开，不会改成直连。每次失败都写明断在哪一步、是什么原因。

### 只提醒，不替你动手

代理断开、AI 工具连接了已知的遥测地址、上传量不寻常，都可以提醒你。你没让它拦的，它不会拦。

### 流量花在哪，一眼看清

今天、本月和累计的流量，以及其中走代理的部分。

<a id="light"></a>
## 轻到感觉不到

Appidge 整天都在处理你的连接，所以不能拖慢你的 Mac。

| | 实测 |
| --- | --- |
| **日常轻度使用的 CPU**，应用加扩展 | 单核的 **0.6–2.8%** |
| **内存**，窗口开着 | 应用 **58–75 MB** + 扩展 **23 MB** |
| **转发速度**，单条连接 | **10–11 Gbit/s** |
| **每次往返多花的时间** | 约 **0.06 毫秒** |
| **每条新连接多花的时间** | 约 **0.5 毫秒** |

CPU 按**单个**核心计算。测试机器为 M1 Max、32 GB 内存、macOS 27.2.1，测于 2026-12-29。

转发测试走本机连接，用的是 Appidge 自己的转发代码，不含 macOS 把连接交给 Appidge 的耗时。[测法、完整结果和自己跑的方法 →](./docs/benchmarks.md)

## 开始使用

1. **[下载 Appidge](https://appidge.com/zh/)**，拖进「应用程序」，按提示允许网络扩展。
2. **添加你的代理**，例如 `127.0.0.1:7890`。先关掉代理客户端的 TUN 或增强模式，否则两边会抢流量。
3. **打开之前连不上的应用**。它会出现在「活动」页，在那里就能改走向。

需要 macOS 26 或更新的系统，以及 Apple 芯片。

**免费试用 7 天。** 之后一次付费，可用于 3 台 Mac，14 天内可退款，没有订阅。价格见[官网](https://appidge.com/zh/)。

<a id="faq"></a>
## 常见问题

<details>
<summary><b>我的流量会经过你们的服务器吗？</b></summary>
<br>

不会。流量在你的 Mac 上转给你自己的代理，或者直连。应用没有内置使用统计和崩溃上报，只在授权和更新时联系我们的服务器。见[数据使用](https://appidge.com/zh/data-usage)。
</details>

<details>
<summary><b>和本机的 Clash、Surge、xray 一起用，会绕成死循环吗？</b></summary>
<br>

不会。Appidge 会找到监听本地代理端口的那个进程，放行它自己的流量。同类的其他程序，比如另一个 `node`，仍按你的规则走。
</details>

<details>
<summary><b>UDP 和 QUIC 怎么处理？</b></summary>
<br>

走代理的应用，UDP 默认拦截，多数应用会从 QUIC 退回 TCP。也可以改成直连，或者交给支持 UDP 的 SOCKS5 代理。
</details>

<details>
<summary><b>会改我的路由或 DNS 设置吗？</b></summary>
<br>

不会。它用的是 Apple 的 Network Extension 透明代理，不是虚拟网卡。
</details>

<details>
<summary><b>可以自己编译吗？</b></summary>
<br>

不需要 Apple 账号就能编译和打开应用。**但要让它接管流量，需要付费的 Apple 开发者账号。** macOS 只加载带 Network Extension 权限签名的网络扩展，Apple 不向免费账号开放这个权限。应用 ID 和应用组也要换成你自己的。

许可证允许个人和其他非商业用途这样做。见[开发文档](./docs/development.md)。
</details>

## 源码与许可证

源码公开，方便你核实 Appidge 做了什么。它是**源码公开，不是开源**：[PolyForm Noncommercial 1.0.0](LICENSE) 允许个人和其他非商业用途；商业使用和官方签名版需要[购买授权](https://appidge.com/zh/)。名称和图标见 [TRADEMARKS.md](./TRADEMARKS.md)。

遇到问题请[提 Issue](https://github.com/zyonlab/appidge/issues)，中英文都行。暂不接受外部代码贡献。

<p align="center">
  <a href="https://appidge.com/zh/"><b>下载 Appidge，让每个应用都听你的规则</b></a>
</p>
