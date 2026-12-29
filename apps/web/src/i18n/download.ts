/** 下载页文案。 */

export interface DownloadCopy {
  title: string;
  metaDescription: string;
  eyebrow: string;
  h1: string;
  intro: string;
  ctaDownload: string;
  ctaBuy: string;
  /** Clash 类客户端 TUN 冲突提示(CTA 下方的兼容性 callout)。 */
  tunNoticeTitle: string;
  tunNoticeBody: string;
  /** 系统要求与安装，各一行。 */
  requirements: string;
  install: string;
  /** 核对安装包来源：链接文字与仓库内路径。 */
  verify: string;
  verifyPath: string;
}

export const download: Record<'zh' | 'en', DownloadCopy> = {
  zh: {
    title: '下载',
    metaDescription:
      '下载 Appidge for macOS。下载和购买是两回事：先装上试用，确认解决了你的「不走代理」问题，再购买许可证解锁。',
    eyebrow: '下载',
    h1: '下载 Appidge',
    intro: '先装上试试，确认那些连不上的软件都通了，再买许可证。',
    ctaDownload: '下载 App（macOS）',
    ctaBuy: '购买许可证',
    tunNoticeTitle: '正在使用 Clash 类代理客户端？',
    tunNoticeBody:
      '先关掉它的 TUN／虚拟网卡／增强模式，只保留本地端口（如 127.0.0.1:7890），再在 Appidge 里把它加为代理。两边同时接管整机流量会冲突，可能断网；关掉后节点和订阅照常使用。',
    requirements: '需要 macOS 26 或更高版本、Apple 芯片。不支持 Intel Mac。',
    install:
      '打开安装包，把 Appidge 拖进「应用程序」，首次启动时按提示批准网络扩展。之后会自动更新。',
    verify: '核对安装包是用哪份代码打的',
    verifyPath: 'blob/main/docs/verify.md#中文',
  },
  en: {
    title: 'Download',
    metaDescription:
      'Download Appidge for macOS. Download and purchase are separate steps: install the trial first, confirm it fixes the apps that ignore your proxy, then buy a license to unlock.',
    eyebrow: 'Download',
    h1: 'Download Appidge',
    intro: 'Install it, check that your stubborn apps connect, then buy a license.',
    ctaDownload: 'Download for macOS',
    ctaBuy: 'Buy a license',
    tunNoticeTitle: 'Using a Clash-style proxy client?',
    tunNoticeBody:
      'Turn off its TUN / virtual-interface / enhanced mode first, keep only the local port (e.g. 127.0.0.1:7890), and add that to Appidge as a proxy. Two tools taking over all traffic will conflict and can cut off your network. Your nodes and subscriptions keep working.',
    requirements: 'Requires macOS 26 or later and Apple silicon. Intel Macs aren’t supported.',
    install:
      'Open the download, drag Appidge into Applications, and approve the network extension on first launch. Updates install themselves after that.',
    verify: 'Check which code this download was built from',
    verifyPath: 'blob/main/docs/verify.md',
  },
};
