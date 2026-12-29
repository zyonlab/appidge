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
    hotTag: string;
    cards: { title: string; hot?: boolean; body: string; tools: string[] }[];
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
      '全局代理开着，AI 客户端、Docker、pip 照样连不上？Appidge 在 macOS 上按进程接管网络，把不认系统代理的应用强制转给你自己的代理，支持透明代理与代理链。非 VPN、不含节点，先下载试用。',
    hero: {
      h1Pain: '全局代理开着，Claude、Docker、pip 照样连不上？',
      h1Em: '按进程抓流量，强制转给你的代理',
      subHtml:
        '这些软件<strong>根本不理会系统代理</strong>。Appidge 在系统网络层按进程接管流量，转给<strong>你自己的 Clash、Surge 或任何代理</strong>；想直连的，点一下就改。',
      ctaDownload: '免费下载试用',
      ctaBuy: '购买许可证',
      noteHtml: '<b>先用，觉得好再买</b> · 14 天无理由退款 · 不含节点，流量出口永远是你自己的',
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
        '<b>点一行试试</b>：看这条连接怎么走的，再给它定规则——走代理、直连还是拦截，当场生效',
    },
    scenes: {
      eyebrow: '这些坑你多半踩过',
      h2: '系统代理对很多软件来说，就是个摆设',
      sub:
        '系统代理全凭应用自觉，想绕就绕。Appidge 在系统网络层接管，不给它们绕的机会。',
      hotTag: '重灾区',
      cards: [
        {
          title: 'AI 客户端与编辑器',
          hot: true,
          body: '自己实现网络请求，代理配了等于没配。登录转圈、消息发不出去是常事。',
          tools: ['Claude Desktop', 'ChatGPT App', 'Cursor'],
        },
        {
          title: 'Docker 与命令行',
          body: '不认你在终端里 export 的代理。git、pip、npm 各配一套，还经常失效。',
          tools: ['Docker', 'git', 'pip', 'npm', 'Homebrew'],
        },
        {
          title: '模型与数据下载',
          body: '几十 GB 的模型，直连下到一半断掉，只能重来。',
          tools: ['Hugging Face', 'Ollama', 'conda'],
        },
      ],
    },
    features: {
      eyebrow: '功能',
      h2: '连不上时知道为什么，平时知道谁在联网',
      sub:
        '除了转发，Appidge 还帮你查问题、管住隐私。',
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
        title: '看清是谁启动了它',
        body:
          '只看到 python3，不知道是谁在用？Appidge 会标出启动它的应用。一条规则就能管住这个应用和它启动的所有程序。',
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
          title: '代理断了，不会悄悄直连',
          body: '该走代理的连接会断开，不会改成直连。',
        },
        {
          title: '只提醒，不替你动手',
          body: '代理断开、AI 工具在发遥测、上传量不寻常，都可以提醒你。',
        },
      ],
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
      h2: '让每个进程都听你的规则',
      ctaDownload: '免费下载试用',
    },
  },
  en: {
    metaDescription:
      "Proxy's on system-wide, yet Claude, Docker, and pip still won't connect? Appidge intercepts traffic per process on macOS and forces apps that ignore proxy settings through your own proxy — transparent proxies and proxy chains included. Not a VPN, no bundled nodes. Free trial.",
    hero: {
      h1Pain: "Proxy's on — and Claude, Docker, pip still won't connect?",
      h1Em: 'Force any process through your proxy.',
      subHtml:
        'A lot of software <strong>never reads macOS proxy settings</strong>. Appidge intercepts traffic per process at the system layer and routes it through <strong>the proxy you already run</strong> — transparent proxies and proxy chains included.',
      ctaDownload: 'Download free trial',
      ctaBuy: 'Buy a license',
      noteHtml:
        '<b>Free trial</b> · 14-day money-back guarantee · No bundled nodes — traffic exits through your own setup',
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
        '<b>Click any row</b> to see the path that connection took, then set its rule — proxy, direct, or block — effective on the spot',
    },
    scenes: {
      eyebrow: 'Sound familiar?',
      h2: 'To a lot of software, proxy settings are just a suggestion',
      sub:
        'Proxy settings are voluntary, and plenty of apps ignore them. Appidge takes over at the system network layer, so they can’t.',
      hotTag: 'worst offenders',
      cards: [
        {
          title: 'AI clients & editors',
          hot: true,
          body: 'They ship their own networking, so your proxy settings might as well not exist. Logins hang and messages fail.',
          tools: ['Claude Desktop', 'ChatGPT App', 'Cursor'],
        },
        {
          title: 'Docker & the command line',
          body: 'They ignore the proxy you exported in your shell. git, pip and npm each need their own setup, and it often breaks.',
          tools: ['Docker', 'git', 'pip', 'npm', 'Homebrew'],
        },
        {
          title: 'Model & dataset downloads',
          body: 'A direct download that drops at 30 GB means starting over.',
          tools: ['Hugging Face', 'Ollama', 'conda'],
        },
      ],
    },
    features: {
      eyebrow: 'Features',
      h2: 'Know why an app won’t connect, and what the others are up to',
      sub:
        'Beyond forwarding, Appidge helps you troubleshoot and stay private.',
      ai: {
        title: 'Let AI find out why it won’t connect',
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
          'You see python3, but who is running it? Appidge shows the app that started it. One rule can cover that app and everything it launches.',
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
          title: 'Never silently direct',
          body: 'If your proxy goes down, connections that should use it are closed, not sent direct.',
        },
        {
          title: 'Reminders, not interference',
          body: 'Get told when a proxy drops, an AI tool sends telemetry or an upload looks unusual.',
        },
      ],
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
      h2: 'Put every process under your rules',
      ctaDownload: 'Download free trial',
    },
  },
};
