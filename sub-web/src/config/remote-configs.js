// 远程与本地内置配置选项
export const REMOTE_CONFIGS = [
  {
    label: "本地内置 (推荐 · 无 providers 纯内联)",
    options: [
      {
        label: "ACL4SSR_Local_Full_NoAuto (离线极速 · 含 AI 分流)",
        value: "config/ACL4SSR_Local_Full_NoAuto.ini"
      },
      {
        label: "ACL4SSR_Online_Full_NoAuto (本地副本)",
        value: "config/ACL4SSR_Online_Full_NoAuto.ini"
      },
      {
        label: "ACL4SSR_Online_Full (本地副本)",
        value: "config/ACL4SSR_Online_Full.ini"
      },
      {
        label: "ACL4SSR_Online (本地副本)",
        value: "config/ACL4SSR_Online.ini"
      },
      {
        label: "ACL4SSR_Online_Mini_NoAuto (本地副本)",
        value: "config/ACL4SSR_Online_Mini_NoAuto.ini"
      }
    ]
  },
  {
    label: "ACL4SSR (在线)",
    options: [
      { label: "ACL4SSR_Online_Full_NoAuto", value: "https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/config/ACL4SSR_Online_Full_NoAuto.ini" },
      { label: "ACL4SSR", value: "https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/config/ACL4SSR.ini" },
      { label: "ACL4SSR_AdblockPlus", value: "https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/config/ACL4SSR_AdblockPlus.ini" },
      { label: "ACL4SSR_BackCN", value: "https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/config/ACL4SSR_BackCN.ini" },
      { label: "ACL4SSR_Mini", value: "https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/config/ACL4SSR_Mini.ini" },
      { label: "ACL4SSR_Mini_Fallback", value: "https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/config/ACL4SSR_Mini_Fallback.ini" },
      { label: "ACL4SSR_Mini_MultiMode", value: "https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/config/ACL4SSR_Mini_MultiMode.ini" },
      { label: "ACL4SSR_Mini_NoAuto", value: "https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/config/ACL4SSR_Mini_NoAuto.ini" },
      { label: "ACL4SSR_NoApple", value: "https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/config/ACL4SSR_NoApple.ini" },
      { label: "ACL4SSR_NoAuto", value: "https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/config/ACL4SSR_NoAuto.ini" },
      { label: "ACL4SSR_NoAuto_NoApple", value: "https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/config/ACL4SSR_NoAuto_NoApple.ini" },
      { label: "ACL4SSR_NoAuto_NoApple_NoMicrosoft", value: "https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/config/ACL4SSR_NoAuto_NoApple_NoMicrosoft.ini" },
      { label: "ACL4SSR_NoMicrosoft", value: "https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/config/ACL4SSR_NoMicrosoft.ini" },
      { label: "ACL4SSR_Online", value: "https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/config/ACL4SSR_Online.ini" },
      { label: "ACL4SSR_Online_AdblockPlus", value: "https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/config/ACL4SSR_Online_AdblockPlus.ini" },
      { label: "ACL4SSR_Online_Full", value: "https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/config/ACL4SSR_Online_Full.ini" },
      { label: "ACL4SSR_Online_Full_AdblockPlus", value: "https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/config/ACL4SSR_Online_Full_AdblockPlus.ini" },
      { label: "ACL4SSR_Online_Full_Google", value: "https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/config/ACL4SSR_Online_Full_Google.ini" },
      { label: "ACL4SSR_Online_Full_MultiMode", value: "https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/config/ACL4SSR_Online_Full_MultiMode.ini" },
      { label: "ACL4SSR_Online_Full_Netflix", value: "https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/config/ACL4SSR_Online_Full_Netflix.ini" },
      { label: "ACL4SSR_Online_Mini", value: "https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/config/ACL4SSR_Online_Mini.ini" },
      { label: "ACL4SSR_Online_Mini_AdblockPlus", value: "https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/config/ACL4SSR_Online_Mini_AdblockPlus.ini" },
      { label: "ACL4SSR_Online_Mini_Ai", value: "https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/config/ACL4SSR_Online_Mini_Ai.ini" },
      { label: "ACL4SSR_Online_Mini_Fallback", value: "https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/config/ACL4SSR_Online_Mini_Fallback.ini" },
      { label: "ACL4SSR_Online_Mini_MultiCountry", value: "https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/config/ACL4SSR_Online_Mini_MultiCountry.ini" },
      { label: "ACL4SSR_Online_Mini_MultiMode", value: "https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/config/ACL4SSR_Online_Mini_MultiMode.ini" },
      { label: "ACL4SSR_Online_Mini_NoAuto", value: "https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/config/ACL4SSR_Online_Mini_NoAuto.ini" },
      { label: "ACL4SSR_Online_MultiCountry", value: "https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/config/ACL4SSR_Online_MultiCountry.ini" },
      { label: "ACL4SSR_Online_NoAuto", value: "https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/config/ACL4SSR_Online_NoAuto.ini" },
      { label: "ACL4SSR_Online_NoReject", value: "https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/config/ACL4SSR_Online_NoReject.ini" },
      { label: "ACL4SSR_WithChinaIp", value: "https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/config/ACL4SSR_WithChinaIp.ini" },
      { label: "ACL4SSR_WithChinaIp_WithGFW", value: "https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/config/ACL4SSR_WithChinaIp_WithGFW.ini" },
      { label: "ACL4SSR_WithGFW", value: "https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/Clash/config/ACL4SSR_WithGFW.ini" }
    ]
  }
];
