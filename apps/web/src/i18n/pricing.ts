/** 定价页文案。 */

export interface PricingCopy {
  title: string;
  metaDescription: string;
  eyebrow: string;
  h2: string;
  sub: string;
  card: {
    name: string;
    /** 大字价格（如 "US$3.99"）。 */
    price: string;
    /** 价格后缀（授权范围，如 "／3 台 Mac"）。 */
    priceSuffix: string;
    priceLine: string;
    feats: string[];
    ctaBuy: string;
    ctaTry: string;
    refundHtml: string;
    /** 「不是 VPN」声明：定价旁必须说清楚买的是什么。 */
    notVpnHtml: string;
    fine: string;
  };
  refundLink: string;
}

export const pricing: Record<'zh' | 'en', PricingCopy> = {
  zh: {
    title: '定价',
    metaDescription:
      'Appidge 许可证 US$3.99，可激活 3 台 Mac。可先免费试用 7 天，通过 Creem 结账。14 天内无理由退款。币种与税费以结账页显示为准。',
    eyebrow: '定价',
    h2: '先试用，再决定买不买',
    sub: '一次付款，没有订阅。',
    card: {
      name: 'Appidge 许可证',
      price: 'US$3.99',
      priceSuffix: '／可激活 3 台 Mac',
      priceLine: '币种与税费以 Creem 结账页显示为准',
      feats: [
        '按应用设置走代理、直连或拦截',
        '改完规则马上生效',
        '支持 SOCKS5、HTTP 代理和代理链',
        '和 Clash、Surge 同时用，不会绕成死循环',
      ],
      ctaBuy: '购买许可证',
      ctaTry: '先下载试用',
      refundHtml:
        '✓ <b>14 天内无理由全额退款</b>，发邮件给我们就行。',
      notVpnHtml:
        '<b>源码公开</b>，买之前可以先看<a href="https://github.com/zyonlab/appidge" rel="noopener">它是怎么写的</a>。<br /><b>不是 VPN</b>，不含节点，流量不经过我们的服务器。',
      fine: '由 Creem 收款。',
    },
    refundLink: '查看退款政策',
  },
  en: {
    title: 'Pricing',
    metaDescription:
      'Appidge license: $3.99 for 3 Macs. Try it free for 7 days. Checkout is through Creem, with a 14-day refund, no questions asked. Currency and tax are shown at checkout.',
    eyebrow: 'Pricing',
    h2: 'Try it before you buy it',
    sub: 'One payment, no subscription.',
    card: {
      name: 'Appidge License',
      price: '$3.99',
      priceSuffix: 'for 3 Macs',
      priceLine: 'Currency and tax are shown on the Creem checkout page',
      feats: [
        'Set each app to proxy, direct or block',
        'Rule changes apply immediately',
        'Works with SOCKS5, HTTP and proxy chains',
        'Runs alongside Clash or Surge without looping',
      ],
      ctaBuy: 'Buy a license',
      ctaTry: 'Download the trial first',
      refundHtml:
        '✓ <b>Full refund within 14 days, no questions asked</b>. Just email us.',
      notVpnHtml:
        '<b>Public source.</b> You can <a href="https://github.com/zyonlab/appidge" rel="noopener">read the code</a> before you pay.<br /><b>Not a VPN.</b> No nodes included, and your traffic doesn’t pass through our servers.',
      fine: 'Payments are handled by Creem.',
    },
    refundLink: 'Read the refund policy',
  },
};
