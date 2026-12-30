/** 首页文案 —— 中文为源语言（定稿于设计原型 v5），英文为地道翻译而非直译。 */

export interface HomeCopy {
  metaDescription: string;
  hero: {
    h1Pain: string;
    h1Em: string;
    subHtml: string;
    ctaDownload: string;
    ctaBuy: string;
    noteHtml: string;
    requirements: string;
  };
  panel: {
    title: string;
    live: string;
    thProcess: string;
    thDest: string;
    thRoute: string;
    thTraffic: string;
    badgeProxy: string;
    badgeDirect: string;
    loopName: string;
    loopDest: string;
    badgeLoop: string;
    rulesHead: string;
    ruleProxy: string;
    ruleDirect: string;
    stateLatest: string;
    stateOverridden: string;
    captionHtml: string;
  };
  scenes: {
    eyebrow: string;
    h2: string;
    sub: string;
    /** 按人群写：body 是遇到的问题，setup 是在 Appidge 里怎么设。 */
    cards: { title: string; body: string; setup: string; tools: string[] }[];
  };
  guides: {
    h3: string;
    items: { path: string; label: string }[];
  };
  features: {
    eyebrow: string;
    h2: string;
    sub: string;
    ai: {
      title: string;
      body: string;
      demoLabel: string;
      steps: { name: string; state: 'passed' | 'failed' | 'skipped' }[];
      verdict: string;
      next: string;
    };
    launcher: {
      title: string;
      body: string;
      demoLabel: string;
      chain: string[];
      chainNote: string;
      rule: string;
      ruleAction: string;
    };
    items: { title: string; body: string }[];
    /** 实测数字；出处是 docs/benchmarks.md，改数字要两边一起改。 */
    bench: { title: string; stats: { value: string; label: string }[]; note: string; link: string };
  };
  source: {
    eyebrow: string;
    h2: string;
    sub: string;
    /** repoPath 为仓库内路径；缺省时链到本站「数据使用」页。 */
    items: { title: string; body: string; link: string; repoPath?: string }[];
    note: string;
  };
  cta: {
    h2: string;
    ctaDownload: string;
  };
}

export const home: Record<'zh' | 'en', HomeCopy> = {
  zh: {
    metaDescription:
      '开了全局代理，Claude、Docker、pip 还是连不上？Appidge 让不认系统代理的 Mac 软件也走你自己的代理。支持 SOCKS5 和 HTTP，源码公开，免费试用 7 天。',
    hero: {
      h1Pain: '开了全局代理，Claude、Docker、pip 还是连不上？',
      h1Em: '不认代理的软件，也能走代理',
      subHtml:
        '这些软件可能不理会系统代理。Appidge 在系统网络层按进程接管连接，转给<strong>你正在用的 Clash、Surge，或其他 SOCKS5、HTTP 代理</strong>。',
      ctaDownload: '免费下载试用',
      ctaBuy: '购买许可证',
      noteHtml: '免费试用 7 天 · 买后 14 天内可退款 · <a href="https://github.com/zyonlab/appidge" rel="noopener">源码公开</a> · 支持无痕模式 · 不是 VPN，不含节点',
      requirements: '需要 macOS 26 或更高版本、Apple 芯片',
    },
    panel: {
      title: 'Appidge — 活动进程',
      live: 'LIVE',
      thProcess: '进程',
      thDest: '目标地',
      thRoute: '路由',
      thTraffic: '流量',
      badgeProxy: '走代理',
      badgeDirect: '直连',
      loopName: '你的代理客户端',
      loopDest: '代理自身出站',
      badgeLoop: '◌ 回环已排除',
      rulesHead: '规则 · 按时间倒序 · 最新覆盖旧',
      ruleProxy: '走代理',
      ruleDirect: '直连',
      stateLatest: '最新生效',
      stateOverridden: '已覆盖',
      captionHtml:
        '<b>点一行试试</b>：可以看到这条连接怎么走的，也可以改成走代理、直连或拦截',
    },
    scenes: {
      eyebrow: '适合谁用',
      h2: '经常要和代理打交道的人',
      sub:
        'macOS 的代理设置只是告诉应用有这个代理，用不用由应用决定。Appidge 在系统网络层接管，应用不配合也没关系。',
      cards: [
        {
          title: '每天用 AI 工具',
          body: 'Claude、ChatGPT、Cursor 开着好几个，有的能连上，有的登录一直转圈，消息发不出去。',
          setup: 'AI 应用走代理，微信、网盘设成直连，互不影响。',
          tools: ['Claude', 'Claude Code', 'ChatGPT', 'Cursor'],
        },
        {
          title: '写代码',
          body: 'git、npm、Docker 各有各的代理配置。换个代理端口，要一个个改过去。',
          setup: '给终端设一条规则，在里面运行的命令也跟着走代理。Docker 单独设一条。',
          tools: ['git', 'npm', 'pip', 'Homebrew', 'Docker'],
        },
        {
          title: '做科研、跑数据',
          body: '装 Python、R 的包经常超时，几十 GB 的模型和数据集下到一半断掉。',
          setup: '下载走代理，学校内网和期刊网站按网址设成直连。',
          tools: ['PyPI', 'conda', 'CRAN', 'Hugging Face'],
        },
      ],
    },
    guides: {
      h3: '按你的问题找办法',
      items: [
        { path: '/per-app-proxy-mac', label: 'Mac 怎么让指定应用走代理' },
        { path: '/codex-app-proxy-mac', label: 'Codex 桌面版一直 Reconnecting' },
        { path: '/claude-code-socks5-proxy', label: 'Claude Code 怎么用 SOCKS5 代理' },
        { path: '/docker-desktop-proxy-mac', label: 'Docker Desktop 怎么设代理' },
        { path: '/ccxt-proxy', label: 'CCXT 交易机器人怎么设代理' },
        { path: '/vpn-split-tunneling-mac', label: '哪些 Mac VPN 支持分应用' },
      ],
    },
    features: {
      eyebrow: '功能',
      h2: '查连不上的原因，看谁在联网',
      sub:
        '除了转发流量，还有这些功能。',
      ai: {
        title: '让 AI 帮你查为什么连不上',
        body:
          '点「MCP 分析」，把提示词发给 Claude Code、Codex 等 AI。它按固定顺序检查，不会让该走代理的流量直连；建议的规则由你点「添加」才生效。',
        demoLabel: '排查结果示例',
        steps: [
          { name: '本机网络', state: 'passed' },
          { name: 'Appidge', state: 'passed' },
          { name: 'DNS', state: 'passed' },
          { name: '代理', state: 'skipped' },
          { name: '目标', state: 'failed' },
          { name: '应用', state: 'skipped' },
        ],
        verdict: '直连不行，走代理可以',
        next: '建议给这个目标加一条代理规则，等你确认',
      },
      launcher: {
        title: '看到是谁启动的',
        body:
          '列表里有个 python3，不知道是哪个应用在用？Appidge 会标出是谁启动的。规则也可以同时管这个应用和它启动的所有程序。',
        demoLabel: '启动关系与规则示例',
        chain: ['iTerm', 'claude', 'python3'],
        chainNote: 'python3 由 claude 启动，claude 由 iTerm 启动',
        rule: 'iTerm 和它启动的程序',
        ruleAction: '走代理',
      },
      items: [
        {
          title: '无痕模式',
          body: '连接只显示在屏幕上，不写进磁盘，退出就没了。',
        },
        {
          title: '代理断了不会改直连',
          body: '规则要求走代理的连接会断开，等代理恢复再连。',
        },
        {
          title: '异常提醒',
          body: '代理断开、AI 工具在发遥测、上传量不寻常时可以通知你。只提醒，不会自动改设置。',
        },
      ],
      bench: {
        title: '一直开着，占用多少？',
        stats: [
          { value: '0.6–2.8%', label: 'CPU，占一个核心的比例' },
          { value: '58–75 MB', label: '应用内存，网络扩展另占 23 MB' },
          { value: '10 Gbit/s', label: '单条连接的转发速度' },
          { value: '0.06 ms', label: '每次往返增加的延迟' },
        ],
        note: '2026 年 12 月在 M1 Max、macOS 27 上测得。CPU 和内存是日常轻度使用，大量下载时会更高；转发速度和延迟在本机连接上测，不含你的代理、网络和 macOS 本身的耗时。',
        link: '看完整数据和测试方法（英文）',
      },
    },
    source: {
      eyebrow: '源码公开',
      h2: '装之前，可以先看代码',
      sub: 'Appidge 要经手你 Mac 上的网络流量。它拿这些流量做了什么，你应该能自己查。',
      items: [
        {
          title: '流量去了哪里',
          body: '从你的 Mac 直接到你的代理，或者直连目标网站，不经过我们的服务器。HTTPS 内容不解密。',
          link: '看转发代码',
          repoPath: 'tree/main/Packages/EngineKit/Sources/EngineKit',
        },
        {
          title: '它会联系我们做什么',
          body: '只有验证许可证和检查更新。没有使用统计，也不上传崩溃报告。',
          link: '看完整清单',
        },
        {
          title: '安装包是哪来的',
          body: 'GitHub 用公开代码打包，并留下签名记录。运行一条命令，就能查到你下载的包对应哪次提交。',
          link: '怎么核对',
          repoPath: 'blob/main/docs/verify.md#中文',
        },
      ],
      note: '源码采用 PolyForm Noncommercial 许可证：可以阅读，也可以自己编译用于非商业用途。这不是开源许可证。',
    },
    cta: {
      h2: '先装上试 7 天',
      ctaDownload: '免费下载试用',
    },
  },
  en: {
    metaDescription:
      'Send any Mac app through your own proxy, even apps that ignore the system proxy settings. Works with Clash, Surge, SOCKS5 and HTTP. 7-day free trial.',
    hero: {
      h1Pain: 'Proxy on, but Claude, Docker and pip still can’t connect?',
      h1Em: 'Make any app use your proxy',
      subHtml:
        'These apps may ignore the macOS proxy settings. Appidge takes over connections per process and sends them to <strong>the proxy you already run</strong>: Clash, Surge, or any other SOCKS5 or HTTP proxy.',
      ctaDownload: 'Download free trial',
      ctaBuy: 'Buy a license',
      noteHtml:
        '7-day free trial · 14-day refund · <a href="https://github.com/zyonlab/appidge" rel="noopener">Public source</a> · Incognito mode · Not a VPN, no nodes',
      requirements: 'Requires macOS 26 or later and Apple silicon',
    },
    panel: {
      title: 'Appidge — Active Processes',
      live: 'LIVE',
      thProcess: 'Process',
      thDest: 'Destination',
      thRoute: 'Route',
      thTraffic: 'Traffic',
      badgeProxy: 'Proxied',
      badgeDirect: 'Direct',
      loopName: 'Your proxy client',
      loopDest: 'proxy egress',
      badgeLoop: '◌ Loopback excluded',
      rulesHead: 'Rules · newest first · latest wins',
      ruleProxy: 'proxy',
      ruleDirect: 'direct',
      stateLatest: 'in effect',
      stateOverridden: 'overridden',
      captionHtml:
        '<b>Click a row</b> to see how that connection was routed, or to switch it to proxy, direct or block',
    },
    scenes: {
      eyebrow: 'Who it’s for',
      h2: 'For people who work behind a proxy',
      sub:
        'macOS only tells apps that a proxy exists. Using it is up to them. Appidge works at the system network layer, so it doesn’t need the app to cooperate.',
      cards: [
        {
          title: 'You use AI tools all day',
          body: 'You have Claude, ChatGPT and Cursor open. One connects, another hangs at login or won’t send a message.',
          setup: 'Keep the AI apps on the proxy and set chat and cloud storage to direct.',
          tools: ['Claude', 'Claude Code', 'ChatGPT', 'Cursor'],
        },
        {
          title: 'You write code',
          body: 'git, npm and Docker each have their own proxy config. Change the proxy port and you have to edit them one by one.',
          setup: 'Add one rule for your terminal, and the commands you run in it use the proxy too. Docker gets its own rule.',
          tools: ['git', 'npm', 'pip', 'Homebrew', 'Docker'],
        },
        {
          title: 'You do research',
          body: 'Python and R packages time out, and a model or dataset of tens of gigabytes drops halfway through.',
          setup: 'Keep downloads on the proxy, and set your campus network and journal sites to direct by address.',
          tools: ['PyPI', 'conda', 'CRAN', 'Hugging Face'],
        },
      ],
    },
    guides: {
      h3: 'Find a fix for your problem',
      items: [
        { path: '/per-app-proxy-mac', label: 'Send one Mac app through a proxy' },
        { path: '/codex-app-proxy-mac', label: 'Codex app stuck on Reconnecting' },
        { path: '/claude-code-socks5-proxy', label: 'Use Claude Code with a SOCKS5 proxy' },
        { path: '/docker-desktop-proxy-mac', label: 'Set a proxy in Docker Desktop' },
        { path: '/ccxt-proxy', label: 'Set a CCXT proxy for a trading bot' },
        { path: '/vpn-split-tunneling-mac', label: 'Which Mac VPNs have split tunneling' },
      ],
    },
    features: {
      eyebrow: 'Features',
      h2: 'Find out what’s failing and what’s online',
      sub:
        'What else it does besides forwarding traffic.',
      ai: {
        title: 'Ask your AI why an app won’t connect',
        body:
          'Click “Ask AI” and paste the prompt into Claude Code, Codex or another AI. It checks in a fixed order and never sends proxied traffic direct. Any rule it suggests applies only when you click Add.',
        demoLabel: 'Example diagnosis',
        steps: [
          { name: 'Mac network', state: 'passed' },
          { name: 'Appidge', state: 'passed' },
          { name: 'DNS', state: 'passed' },
          { name: 'Proxy', state: 'skipped' },
          { name: 'Target', state: 'failed' },
          { name: 'App', state: 'skipped' },
        ],
        verdict: 'Direct fails, the proxy works',
        next: 'Suggests a proxy rule for this target and waits for you',
      },
      launcher: {
        title: 'See which app started it',
        body:
          'There’s a python3 in the list and you don’t know whose it is. Appidge shows which app started it. A rule can cover that app and everything it launches.',
        demoLabel: 'Example launch chain and rule',
        chain: ['iTerm', 'claude', 'python3'],
        chainNote: 'python3 was started by claude, which was started by iTerm',
        rule: 'iTerm and everything it launches',
        ruleAction: 'Proxy',
      },
      items: [
        {
          title: 'Incognito',
          body: 'Connections are shown on screen only, never written to disk, and gone when you quit.',
        },
        {
          title: 'No fallback to direct',
          body: 'If your proxy goes down, connections that should use it are closed until it’s back.',
        },
        {
          title: 'Alerts',
          body: 'Get a notification when a proxy drops, an AI tool sends telemetry or an upload looks unusual. It only tells you; it doesn’t change any settings.',
        },
      ],
      bench: {
        title: 'What it costs to leave running',
        stats: [
          { value: '0.6–2.8%', label: 'CPU, as a share of one core' },
          { value: '58–75 MB', label: 'app memory, plus 23 MB for the network extension' },
          { value: '10 Gbit/s', label: 'forwarding speed on one connection' },
          { value: '0.06 ms', label: 'added to each round trip' },
        ],
        note: 'Measured on an M1 Max with macOS 27 in December 2026. CPU and memory are for light everyday use, and heavy downloads use more. Speed and delay were tested over local connections, so they leave out your proxy, your network and macOS’s own overhead.',
        link: 'Full results and how we tested',
      },
    },
    source: {
      eyebrow: 'Public source',
      h2: 'Read the code before you install it',
      sub: 'Appidge handles your Mac’s network traffic. You should be able to check what it does with it.',
      items: [
        {
          title: 'Where your traffic goes',
          body: 'From your Mac to your own proxy, or straight to the site. It doesn’t pass through our servers, and HTTPS is not decrypted.',
          link: 'See the forwarding code',
          repoPath: 'tree/main/Packages/EngineKit/Sources/EngineKit',
        },
        {
          title: 'When it contacts us',
          body: 'To check your license and to look for updates. There are no usage analytics or crash reports.',
          link: 'See everything it sends',
        },
        {
          title: 'Where the download comes from',
          body: 'GitHub builds it from the public code and keeps a signed record. One command tells you which commit your copy came from.',
          link: 'How to check your copy',
          repoPath: 'blob/main/docs/verify.md',
        },
      ],
      note: 'The code is under the PolyForm Noncommercial license. You can read it, and build it yourself for noncommercial use. It is not an open-source license.',
    },
    cta: {
      h2: 'Try it for 7 days',
      ctaDownload: 'Download free trial',
    },
  },
};
