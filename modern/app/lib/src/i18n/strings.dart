class S {
  const S(this.zh);

  final bool zh;

  String t(String en, String cn) => zh ? cn : en;

  String optionLabel(String v) {
    if (v == 'en') return 'English';
    if (v == 'zh-CN') return '简体中文';
    const zhMap = {
      'info': '信息',
      'warning': '警告',
      'error': '错误',
      'debug': '调试',
      'silent': '静默',
      'global': '全局',
      'rule': '规则',
      'direct': '直连',
      'script': '脚本',
      'light': '浅色',
      'dark': '深色',
      'Host': '主机',
      'Upload': '上传',
      'Download': '下载',
      'Upload Speed': '上传速度',
      'Download Speed': '下载速度',
      'Upload Traffic': '上传流量',
      'Download Traffic': '下载流量',
      'Time': '开始时间',
      'Destination': '目标地址',
    };
    const enMap = {
      'global': 'Global',
      'rule': 'Rule',
      'direct': 'Direct',
      'script': 'Script',
      'light': 'Light',
      'dark': 'Dark',
      'info': 'Info',
      'warning': 'Warning',
      'error': 'Error',
      'debug': 'Debug',
      'silent': 'Silent',
    };
    return zh ? (zhMap[v] ?? v) : (enMap[v] ?? v);
  }

  String displayChoice(String v) {
    const chinese = {
      'default': '默认',
      'submenu': '子菜单',
      'hidden': '隐藏',
      'Custom': '自定义',
      'festival': '节日',
      'cyberpunk': '赛博朋克',
      'latency': '按延迟',
      'alphabet': '按名称',
      'mean': '平均延迟',
      'none': '保留连接',
      'chain': '仅相关连接',
      'all': '全部断开',
      'proxy': '仅代理名称',
      'group': '仅代理组名称',
      'both': '完整代理链',
    };
    const english = {
      'default': 'Default',
      'submenu': 'Submenu',
      'hidden': 'Hidden',
      'festival': 'Festival',
      'cyberpunk': 'Cyberpunk',
      'latency': 'Latency',
      'alphabet': 'Alphabet',
      'mean': 'Mean Delay',
      'none': 'None',
      'chain': 'Chain',
      'all': 'All',
      'proxy': 'Proxy',
      'group': 'Group',
      'both': 'Both',
      'light': 'Light',
      'dark': 'Dark',
    };
    return zh ? (chinese[v] ?? optionLabel(v)) : (english[v] ?? optionLabel(v));
  }
}
