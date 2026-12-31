<p align="center">
  <img src="./apps/web/public/dove.webp" alt="" width="96" />
</p>

<h1 align="center">Appidge</h1>

<p align="center">
  <strong>Proxy's on, and Claude, Docker and pip still won't connect?<br>Send any Mac app through the proxy you already run.</strong>
</p>

<p align="center">
  <a href="https://appidge.com"><b>Download free trial</b></a> &nbsp;·&nbsp;
  <a href="#light">Benchmarks</a> &nbsp;·&nbsp;
  <a href="#faq">FAQ</a> &nbsp;·&nbsp;
  <a href="https://x.com/Appidge">X @Appidge</a> &nbsp;·&nbsp;
  <a href="./README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-26+%20%C2%B7%20Apple%20silicon-000000.svg?logo=apple&logoColor=white" alt="macOS 26+, Apple silicon">
  <a href="LICENSE"><img src="https://img.shields.io/badge/Source--available-PolyForm%20Noncommercial-blue.svg" alt="Source-available, PolyForm Noncommercial 1.0.0"></a>
</p>

<p align="center">
  <img src="./docs/images/activity.webp" alt="Appidge's Activity page: each connection with its app, destination, status, route and traffic (demo data)" width="900" />
  <br><sub>Demo data</sub>
</p>

macOS proxy settings are voluntary, and plenty of software ignores them. Appidge takes over connections at the system network layer, so **your rules** decide where each app goes: through your proxy, direct, or blocked.

It is not a VPN and comes with no nodes. Bring Clash, Surge, or any SOCKS5 or HTTP proxy.

## What you get

### Every app follows your rules

Match by app, host and port. Click a connection to change its route, and the rule applies right away. Use one proxy, a chain, failover or load balancing.

### See which app started it

You see `python3`, but who is running it? Appidge shows the chain, such as `iTerm → claude → python3`. One rule can cover an app **and everything it launches**.

### Let AI find out why it won't connect

Click **Ask AI** and paste the prompt into Claude Code, Codex or another MCP client. It checks in a fixed order, so you learn which step broke:

`Mac network → Appidge → DNS → proxy → destination → app`

- **Off by default.** You turn it on in Settings → MCP.
- **It sees little.** By default the AI gets failed destinations as main domains only, such as `*.example.com`. It never gets your connection log, traffic volume, proxy address or password.
- **You stay in charge.** If you allow suggestions, a suggested rule applies only when you click Add.

[Everything the AI can see →](https://appidge.com/data-usage#mcp)

### Incognito

One click in the toolbar. Connections are shown on screen only, never written to disk, and gone when you turn it off or quit. Only traffic totals are kept.

### Never silently direct

If your proxy goes down, connections that should use it are closed, not quietly sent direct. Each failure shows the step and the reason.

### Reminders, not interference

Get told when a proxy drops, an AI tool contacts a known telemetry address, or an upload looks unusual. Appidge doesn't block anything you didn't ask it to.

### Know where your data went

Traffic for today, this month and all time, with the share that went through your proxy.

<a id="light"></a>
## Light enough to forget

Appidge handles your connections all day, so it has to stay out of the way.

| | Measured |
| --- | --- |
| **CPU in light everyday use**, app and extension together | **0.6–2.8%** of one core |
| **Memory**, window open | **58–75 MB** app + **23 MB** extension |
| **Forwarding speed**, one connection | **10–11 Gbit/s** |
| **Time added per round trip** | about **0.06 ms** |
| **Time added per new connection** | about **0.5 ms** |

CPU is a share of **one** core. Measured on an M1 Max with 32 GB, macOS 27.2.1, on 2026-12-29.

The forwarding test uses local connections and Appidge's own forwarding code. It leaves out the time macOS takes to hand a connection to Appidge. [Method, full results and how to run it yourself →](./docs/benchmarks.md)

## Get started

1. **[Download Appidge](https://appidge.com)**, drag it into Applications and approve the network extension.
2. **Add your proxy**, for example `127.0.0.1:7890`. Turn off TUN or enhanced mode in your proxy client first, or the two will fight over your traffic.
3. **Open the app that wouldn't connect.** It shows up in Activity, and you can change its route there.

Requires macOS 26 or later and Apple silicon.

**Try it free for 7 days.** Then pay once for 3 Macs, with a 14-day refund. No subscription. See [current pricing](https://appidge.com).

<a id="faq"></a>
## FAQ

<details>
<summary><b>Does my traffic pass through your servers?</b></summary>
<br>

No. It is forwarded on your Mac to your own proxy, or directly. The app has no built-in usage analytics or crash reporting. It contacts our servers for licensing and updates. See [Data Usage](https://appidge.com/data-usage).
</details>

<details>
<summary><b>Will it loop with Clash, Surge or xray on the same Mac?</b></summary>
<br>

No. Appidge finds the exact process behind your local proxy port and lets that process's own traffic through. Other programs of the same kind, such as another `node`, still follow your rules.
</details>

<details>
<summary><b>What about UDP and QUIC?</b></summary>
<br>

For apps that use the proxy, UDP is blocked by default, which makes most apps fall back from QUIC to TCP. You can let it go direct instead, or send it through a SOCKS5 proxy that supports UDP.
</details>

<details>
<summary><b>Does it change my routes or DNS settings?</b></summary>
<br>

No. It uses Apple's Network Extension transparent proxy, not a virtual network interface.
</details>

<details>
<summary><b>Can I build it myself?</b></summary>
<br>

You can build it and open the app without an Apple account. **To route traffic, you need a paid Apple Developer account.** macOS only loads the network extension if it is signed with the Network Extension capability, which Apple doesn't offer to free accounts. You also need to use your own app IDs and app group.

The license allows this for personal and other noncommercial use. See the [development guide](./docs/development.md) (in Chinese).
</details>

## Source and license

The source is public so you can check what Appidge does. It is **source-available, not open source**: [PolyForm Noncommercial 1.0.0](LICENSE) covers personal and other noncommercial use. Commercial use and the official signed build need a [license](https://appidge.com). The name and icon are covered by [TRADEMARKS.md](./TRADEMARKS.md).

Found a bug? [Open an issue](https://github.com/zyonlab/appidge/issues), in English or Chinese. We don't accept outside code contributions for now.

<p align="center">
  <a href="https://appidge.com"><b>Download Appidge and put every app under your rules</b></a>
</p>
