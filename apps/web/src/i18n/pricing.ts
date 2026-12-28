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
      'Appidge 许可证 US$3.99，可激活 3 台 Mac。先免费下载试用，觉得好再通过 Creem 安全结账购买。14 天无理由退款。币种与税费以结账页显示为准。',
    eyebrow: '定价',
    h2: '先用，觉得好再买',
    sub: '一次付款，没有订阅。',
    card: {
      name: 'Appidge 许可证',
      price: 'US$3.99',
      priceSuffix: '／可激活 3 台 Mac',
      priceLine: '币种与税费以 Creem 结账页显示为准',
      feats: [
        '按进程接管流量，规则说了算',
        '点击进程改规则，当场生效',
        '透明代理、匿名代理、代理链都支持',
        '代理回环自动处理，应用内自动更新',
      ],
      ctaBuy: '购买许可证',
      ctaTry: '先下载试用',
      refundHtml:
        '✓ <b>14 天内无理由全额退款</b>——遇到任何问题先发邮件，我们会尽快处理。',
      notVpnHtml:
        '<b>Appidge 不是 VPN</b>，不含节点，流量也不经过我们。许可证只解锁软件功能。',
      fine: '结账由 Creem 安全处理。',
    },
    refundLink: '查看退款政策',
  },
  en: {
    title: 'Pricing',
    metaDescription:
      'Appidge license: $3.99 for 3 Macs. Download the free trial first, then buy through Creem’s secure checkout when it earns its keep. 14-day refund, no questions asked. Currency and tax are shown at checkout.',
    eyebrow: 'Pricing',
    h2: 'Try it first. Buy it when it earns its keep.',
    sub: 'One payment, no subscription.',
    card: {
      name: 'Appidge License',
      price: '$3.99',
      priceSuffix: 'for 3 Macs',
      priceLine: 'Currency and tax are shown on the Creem checkout page',
      feats: [
        'Per-process traffic interception — your rules decide',
        'Click a process to change its route, effective immediately',
        'Transparent proxies, anonymous proxies, and proxy chains supported',
        'Automatic loopback handling and in-app updates',
      ],
      ctaBuy: 'Buy a license',
      ctaTry: 'Download the trial first',
      refundHtml:
        '✓ <b>Full refund within 14 days, no questions asked</b> — email us about any problem and we’ll sort it out.',
      notVpnHtml:
        '<b>Appidge is not a VPN.</b> No nodes included, and your traffic never touches us. A license unlocks software features only.',
      fine: 'Checkout is handled securely by Creem.',
    },
    refundLink: 'Read the refund policy',
  },
};
