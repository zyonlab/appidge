/** FAQ 页文案 —— 问题按目标用户真实搜索/提问方式撰写（SEO 长尾词）。 */

/** 答案下方的对照表；第一列是行标题。答案文字要能脱离表格单独读懂（结构化数据只取文字）。 */
export interface FaqTable {
  head: [string, string, string];
  rows: [string, string, string][];
  noteHtml?: string;
}

export interface FaqCopy {
  title: string;
  metaDescription: string;
  eyebrow: string;
  h2: string;
  /** aHtml 允许内链与强调标记；open 为真时该条默认展开。 */
  items: { q: string; aHtml: string; open?: boolean; table?: FaqTable }[];
}

export const faq: Record<'zh' | 'en', FaqCopy> = {
  zh: {
    title: '常见问题',
    metaDescription:
      'Appidge 常见问题：Clash 的 TUN/增强模式要不要关、为什么有些软件不走代理、支持哪些代理、是不是 VPN、和 Proxifier 的区别、AI 排查能看到什么、代理断了会不会直连、怎么激活。',
    eyebrow: 'FAQ',
    h2: '常见问题',
    items: [
      {
        q: '能开启 Clash 类客户端的 TUN／虚拟网卡／增强模式吗？',
        aHtml:
          '<strong>不能，请先关掉。</strong>它和 Appidge 一样会接管整机流量，同时开着会互相抢，典型表现就是断网。关掉后只保留代理客户端的本地端口（如 127.0.0.1:7890），再到 Appidge 的「代理」页把它加进去。这样两边搭配着用：节点和订阅由客户端管，哪个应用走代理由 Appidge 管。代理软件自己的流量会自动放行，不会绕成死循环。',
      },
      {
        q: '为什么开了全局代理，有些软件还是不走代理？',
        aHtml:
          '因为 macOS 的系统代理全凭应用自觉。很多 AI 客户端、pip、npm、Go、Docker 都会绕开它直接连。Appidge 在系统网络层按进程接管流量，不管应用认不认系统代理，都由你的规则决定走向。',
      },
      {
        q: '支持哪些代理方式？',
        aHtml:
          '你手上的 Clash、Surge 或其他代理客户端都行，也可以配置<strong>代理链</strong>，把几个代理串起来用。',
      },
      {
        q: 'Appidge 是 VPN 吗？提供节点吗？',
        aHtml:
          '都不是。它只在你的 Mac 上，把应用的流量按规则转给<strong>你自己的代理</strong>，或者直连。我们不提供节点、服务器或流量中转。',
      },
      {
        q: '和 Proxifier 有什么区别？',
        aHtml:
          '两者做的是同一类事：按进程转发到代理。Appidge 基于 macOS 的 Network Extension，能实时看到每个应用在连哪里，点一下就能改规则，马上生效。可以装上对比着用。',
      },
      {
        q: '怎么确认 Appidge 没有偷看我的流量？',
        open: true,
        aHtml:
          '看代码。Appidge 的<a href="https://github.com/zyonlab/appidge" rel="noopener">全部客户端源码</a>都在 GitHub 上。它能看到哪个应用连了哪个地址、用了多少流量，这些记录只存在你的 Mac 上。它不安装证书，也不解密 HTTPS，所以看不到网页内容、密码和消息。下载的安装包也能<a href="https://github.com/zyonlab/appidge/blob/main/docs/verify.md#中文" rel="noopener">核对是用哪份代码打的</a>。目前还没有第三方做过安全审计。',
      },
      {
        q: '平时会记录哪些数据？开启无痕模式后有什么变化？',
        aHtml:
          '平时，Appidge 会在你的 Mac 上保存连接记录、事件和流量统计，方便你回头查问题，这些都不会上传给我们。<strong>开启无痕模式后，新的连接只显示在屏幕上，不写进磁盘</strong>，关闭无痕或退出 Appidge 就没了，只累计流量总数。规则和代理照常工作。',
        table: {
          head: ['数据', '平时', '无痕模式'],
          rows: [
            ['连接记录', '保存最近约 2000 条：应用、目标地址、时间、流量、走代理还是直连', '只在屏幕上显示，不保存'],
            ['事件', '保存最近 100 条，例如新应用联网、连接被拦截', '不记录'],
            ['流量统计', '按应用统计今天、本月和累计', '只累计总数，不区分应用'],
            ['抓包文件', '默认关闭，打开后会保存连接的原始内容', '停用'],
            ['提醒', '可以写明应用和目标', '只提醒代理断开，不写名字'],
            ['规则和代理设置', '保存', '照常保存'],
          ],
          noteHtml:
            '以前的记录不会自动删除，开启时可以选择一起删掉。无痕模式只管这台 Mac 上的记录，<strong>不会隐藏你的 IP</strong>，你的代理服务商和访问的网站仍然看得到连接。',
        },
      },
      {
        q: '让 AI 排查时，它能看到什么？',
        aHtml:
          '这个功能<strong>默认关闭</strong>，由你在「设置 → MCP」里打开。打开后，AI 能看到哪些应用没连上、没连上的目标、你的规则，以及你主动选中让它分析的那条连接；目标默认只给主域名。它看不到连接日志、流量、代理地址和密码，也不能改规则、换代理或停止接管。它看到的内容会发给你使用的那家 AI 服务。完整清单见<a href="/zh/data-usage#mcp">数据使用</a>。',
      },
      {
        q: '代理突然断了，流量会改成直连吗？',
        aHtml:
          '不会。按规则该走代理的连接会直接断开，代理恢复后自动恢复正常。你也可以开启提醒，代理连不上时会收到通知。',
      },
      {
        q: '买了之后怎么激活？',
        aHtml:
          '付款后，许可证密钥会发到你的邮箱，在 Appidge 里粘贴就行。密钥存在 macOS 钥匙串里。激活后短时间断网，或授权服务临时不可用，都不会立即锁定付费功能。',
      },
      {
        q: '可以免费拿到 Appidge 吗？',
        aHtml:
          '可以。先免费试用，觉得好用的话，在 X 上发条推文说说你的真实体验，并 <a href="https://x.com/Appidge" rel="noopener">@Appidge</a>，再私信我们领取 100% 优惠码，送完为止。因为有赠品，推文里请写明这一点，并打开 X 的 Paid Partnership（付费合作）标签。',
      },
    ],
  },
  en: {
    title: 'FAQ',
    metaDescription:
      'Appidge FAQ: TUN mode in Clash-style clients, why some apps bypass your proxy, supported proxies, whether it is a VPN, how it compares to Proxifier, what AI can see, what happens when a proxy goes down, and activation.',
    eyebrow: 'FAQ',
    h2: 'Frequently asked questions',
    items: [
      {
        q: 'Can I keep TUN / virtual-interface / enhanced mode on in Clash-style clients?',
        aHtml:
          '<strong>No, turn it off first.</strong> It takes over all traffic just like Appidge does. With both on they fight over it, and you typically lose your connection. Keep only the client’s local port (e.g. 127.0.0.1:7890) and add it on Appidge’s Proxies page. The two then work together: your client handles nodes and subscriptions, and Appidge decides which apps use them. Your proxy client’s own traffic is let through automatically, so nothing loops.',
      },
      {
        q: 'Why do some apps bypass my system-wide proxy?',
        aHtml:
          'Because macOS proxy settings are voluntary. Many AI clients, pip, npm, Go and Docker simply connect directly. Appidge takes over traffic per process at the system network layer, so your rules decide where it goes whether or not the app respects proxy settings.',
      },
      {
        q: 'Which proxy setups are supported?',
        aHtml:
          'Clash, Surge or any other proxy client you already run. You can also set up <strong>proxy chains</strong> that pass through several proxies in sequence.',
      },
      {
        q: 'Is Appidge a VPN? Do you sell nodes?',
        aHtml:
          'Neither. It runs on your Mac and forwards app traffic to <strong>your own proxy</strong>, or directly, by your rules. We don’t provide nodes, servers or any traffic relay.',
      },
      {
        q: 'How is it different from Proxifier?',
        aHtml:
          'They do the same kind of job: forwarding traffic to a proxy per process. Appidge is built on the macOS Network Extension, shows live where each app connects, and lets you change a rule with a click, effective immediately. Try them side by side.',
      },
      {
        q: 'How do I know Appidge isn’t reading my traffic?',
        open: true,
        aHtml:
          'Read the code. The <a href="https://github.com/zyonlab/appidge" rel="noopener">full source of the app</a> is on GitHub. Appidge sees which app connects to which address and how much data it moves, and keeps that record on your Mac. It doesn’t install a certificate or decrypt HTTPS, so it can’t see page contents, passwords or messages sent over it. You can also <a href="https://github.com/zyonlab/appidge/blob/main/docs/verify.md" rel="noopener">check which code your download was built from</a>. No outside firm has audited it yet.',
      },
      {
        q: 'What does Appidge record, and what changes in Incognito?',
        aHtml:
          'Normally Appidge keeps connections, events and traffic totals on your Mac so you can look back at a problem. None of it is uploaded to us. <strong>In Incognito, new connections are shown on screen only and never written to disk.</strong> They’re gone when you turn Incognito off or quit, and only overall traffic totals are kept. Your rules and proxies work as usual.',
        table: {
          head: ['Data', 'Normally', 'In Incognito'],
          rows: [
            ['Connections', 'The latest 2,000 or so: app, destination, time, traffic, and proxy or direct', 'Shown on screen, not saved'],
            ['Events', 'The latest 100, such as a new app going online or a blocked connection', 'Not recorded'],
            ['Traffic', 'Per app, for today, this month and all time', 'Overall totals only, not per app'],
            ['Packet captures', 'Off by default. When on, saves the raw contents of connections', 'Disabled'],
            ['Alerts', 'Can name the app and destination', 'Only says a proxy is down, without naming it'],
            ['Rules and proxy settings', 'Saved', 'Saved as usual'],
          ],
          noteHtml:
            'Older records aren’t deleted automatically, but you can choose to delete them when you turn Incognito on. It only covers records on this Mac. <strong>It doesn’t hide your IP address</strong>, and your proxy provider and the sites you visit can still see your connections.',
        },
      },
      {
        q: 'What can AI see when it troubleshoots for me?',
        aHtml:
          'It’s <strong>off by default</strong>; you turn it on in Settings → MCP. The AI can then see which apps failed to connect, the destinations that failed, your rules, and any single connection you pick for it. By default it gets only the main domain of a destination. It can’t see your connection log, traffic, or proxy addresses and passwords, and it can’t edit rules, switch proxies or stop Appidge. What it does see is sent to the AI service you use. The full list is on the <a href="/data-usage#mcp">Data Usage</a> page.',
      },
      {
        q: 'If my proxy goes down, does traffic go direct?',
        aHtml:
          'No. Connections that your rules send through the proxy are closed, and everything recovers by itself once the proxy is back. You can also turn on a reminder for when the proxy stops answering.',
      },
      {
        q: 'How do I activate after buying?',
        aHtml:
          'Your license key arrives by email after payment. Paste it into Appidge and you’re done. It’s stored in the macOS Keychain. A brief loss of connection, or an outage of our licensing service, won’t lock you out right away.',
      },
      {
        q: 'Can I get Appidge for free?',
        aHtml:
          'Yes. Start with the free trial. If you like it, post about your honest experience on X, mention <a href="https://x.com/Appidge" rel="noopener">@Appidge</a>, then send us a DM for a 100% off code, while they last. Because the code is a gift, please say so in your post and turn on X’s Paid Partnership label.',
      },
    ],
  },
};
