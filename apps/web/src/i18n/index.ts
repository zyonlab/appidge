/**
 * i18n 基础设施 —— 纯静态双语：
 *  - 英文（默认）：根路径（/、/pricing、/faq …），x-default 指向英文
 *  - 中文：/zh/ 前缀（/zh/、/zh/pricing …）
 * 每页文案字典放 src/i18n/<page>.ts，UI 公共字符串在本文件。
 */

export type Locale = 'zh' | 'en';

export const LOCALES: readonly Locale[] = ['zh', 'en'] as const;

/** <html lang> 值。 */
export const HTML_LANG: Record<Locale, string> = {
  zh: 'zh-Hans',
  en: 'en',
};

/** og:locale 值。 */
export const OG_LOCALE: Record<Locale, string> = {
  zh: 'zh_CN',
  en: 'en_US',
};

/** hreflang 值（与 sitemap i18n 配置保持一致）。 */
export const HREFLANG: Record<Locale, string> = {
  zh: 'zh-Hans',
  en: 'en',
};

/**
 * 由「locale 无关的逻辑路径」得到该 locale 的真实路径。
 * localePath('en', '/pricing') === '/pricing'
 * localePath('zh', '/pricing') === '/zh/pricing'
 * localePath('zh', '/') === '/zh/'
 */
export function localePath(locale: Locale, path: string): string {
  if (locale === 'en') return path;
  return path === '/' ? '/zh/' : `/zh${path}`;
}

/** 站点级 UI 字符串（Header / Footer / 布局）。 */
export const ui = {
  zh: {
    skipToContent: '跳到主内容',
    nav: {
      home: '首页',
      features: '功能',
      download: '下载',
      pricing: '定价',
      faq: '常见问题',
      refund: '退款政策',
    },
    navCta: '下载 App',
    langSwitch: { label: 'English', title: 'Switch to English' },
    legal: {
      heading: '法律条款',
      refund: '退款政策',
      privacy: '隐私政策',
      terms: '服务条款',
      dataUsage: '数据使用',
    },
    footer: {
      blurb:
        'macOS 上按进程转发流量的工具。哪个应用走你的代理、哪个直连，由你设置。不是 VPN，不提供节点。',
      product: '产品',
      support: '支持',
      guides: '教程',
      guidePerApp: 'Mac 指定应用走代理',
      guideCodexApp: 'Codex 桌面版设代理',
      guideCcxt: 'CCXT 设代理',
      guideVpnSplit: 'Mac VPN 分应用',
      guideTerminal: 'Mac 终端代理不生效',
      guideGit: 'Git 走 SOCKS5 代理',
      guideCodex: 'Codex CLI 设代理',
      guideProxychains: 'proxychains 不生效',
      guideClaudeSocks: 'Claude Code 用 SOCKS5 代理',
      guideClaudeDesktop: 'Claude Desktop 设代理',
      guideAntigravity: 'Antigravity 设代理',
      guideVscode: 'VS Code 用 SOCKS5 代理',
      guideDocker: 'Docker Desktop 设代理',
      guideAlternatives: 'Proxifier 替代品对比',
      source: '源码',
      sourceCode: 'GitHub 仓库',
      sourceLicense: '源码许可证',
      reportSecurity: '报告安全问题',
      legal: '法律',
      privacy: '隐私政策',
      terms: '服务条款',
      dataUsage: '数据使用',
      meta: '结账由 Creem（Merchant of Record）处理 · 本产品不提供 VPN 或代理节点服务',
      trademark:
        'Proxifier、Clash、Surge 及本站提及的其他名称均为其各自所有者的商标，仅用于说明兼容性或类别，与本产品无关联、亦未获其背书。',
      rights: '保留所有权利。',
    },
  },
  en: {
    skipToContent: 'Skip to content',
    nav: {
      home: 'Home',
      features: 'Features',
      download: 'Download',
      pricing: 'Pricing',
      faq: 'FAQ',
      refund: 'Refunds',
    },
    navCta: 'Download',
    langSwitch: { label: '中文', title: '切换到中文' },
    legal: {
      heading: 'Legal',
      refund: 'Refund Policy',
      privacy: 'Privacy Policy',
      terms: 'Terms of Service',
      dataUsage: 'Data Usage',
    },
    footer: {
      blurb:
        'Per-process traffic forwarding for macOS. You choose which apps use your proxy and which connect directly. Not a VPN, no nodes included.',
      product: 'Product',
      support: 'Support',
      guides: 'Guides',
      guidePerApp: 'Per-app proxy on Mac',
      guideCodexApp: 'Codex app proxy',
      guideCcxt: 'CCXT proxy',
      guideVpnSplit: 'VPN split tunneling on Mac',
      guideTerminal: 'Mac terminal proxy',
      guideGit: 'Git over SOCKS5',
      guideCodex: 'Codex CLI proxy',
      guideProxychains: 'proxychains on Mac',
      guideClaudeSocks: 'Claude Code with SOCKS5',
      guideClaudeDesktop: 'Claude Desktop proxy',
      guideAntigravity: 'Antigravity proxy',
      guideVscode: 'VS Code with SOCKS5',
      guideDocker: 'Docker Desktop proxy',
      guideAlternatives: 'Proxifier alternatives',
      source: 'Source',
      sourceCode: 'GitHub repo',
      sourceLicense: 'Source license',
      reportSecurity: 'Report a security issue',
      legal: 'Legal',
      privacy: 'Privacy Policy',
      terms: 'Terms of Service',
      dataUsage: 'Data Usage',
      meta: 'Checkout handled by Creem (Merchant of Record) · This product provides no VPN or proxy node service',
      trademark:
        'Proxifier, Clash, Surge, and other names mentioned on this site are trademarks of their respective owners, used only to indicate compatibility or category. Appidge is not affiliated with or endorsed by any of them.',
      rights: 'All rights reserved.',
    },
  },
} as const;
