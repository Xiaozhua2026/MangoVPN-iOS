# 芒果 VPN · iOS（重建版）

SwiftUI 主界面 + NetworkExtension（Packet Tunnel）+ 定制 Xray-core，GitHub Actions 直接出 IPA。

## 目录

```
MangoVPN/          主 App（SwiftUI）
PacketTunnel/      网络扩展（租约 → 起 Xray → 探活拿确认码 → confirm → 续租）
Shared/            共用：模型 / P-256 签名与接口 / Xray 配置
patches/xray/      Xray-core 补丁（每次拨号现算 X-Mango-Proof）
scripts/           build-xray.sh  patch_xray.py
Config/            Info.plist / entitlements / xcconfig
project.yml        XcodeGen 工程描述
.github/workflows/build-ipa.yml
```

## 流程

1. `/mango/v1/ready` → `X-Mango-Challenge`
2. `/mango/v1/lease`（设备 P-256 签名）→ vless 节点、`id`、`token`、`ttl`
3. VLESS + WS + TLS 出站，`X-Mango-Lease` 头；每次 WS 拨号由补丁现算 `X-Mango-Proof`
4. 隧道起来后经 loopback 入站发探活请求，网关回 `X-Mango-Confirm: <64hex>`
5. 把该值 POST 到 `/mango/v1/account`（op=confirm）→ 放行并扣一次额度
6. `ttl` 到期前自动续租，重启内核

设备身份：每次连接生成新的设备 P-256 密钥（服务端按设备公钥计每日额度）；
界面「重置设备」= 断开 → 清本地数据 → 下次连接用全新设备密钥。
