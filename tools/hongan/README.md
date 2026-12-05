# 红岸规则表（516 条）的维护

`lib/common/hongan_rules.g.dart` 是把红岸订阅配置里的 `rules:` 段内嵌进客户端的产物。
这里记录它是怎么来的、怎么更新、以及长期使用的风险边界。

## 为什么是内嵌快照

红岸的订阅体是私有加密（48 KB 高熵，无标准魔数），且服务端按 User-Agent 白名单放行，
面板侧也没有任何规则接口（`/user/rule*`、`/user/rules*`、`/user/config` 全 404）。
因此规则**没有可实时拉取的来源**，只能从桌面客户端本身取出后内嵌。

相比之下，真正需要"活"的数据都在线取：

| 数据 | 来源 | 是否实时 |
|---|---|---|
| 节点（host/port/sni/insecure） | `GET /user/server/fetch` | 实时 |
| 账号 uuid（= 节点密码） | `/user/getSubscribe` + `/user/info` | 实时 |
| 流量/到期 | 同上 | 实时 |
| **规则（516 条）** | 本目录 `rules_516.txt` 内嵌 | **快照** |

## 更新流程

1. 打开红岸客户端：齿轮 → 进阶配置 → 附加规则，列表滚到**最顶部**；
2. 导出（UIA 语义树 + 滚轮，逐屏抓取，实测 516/516、顺序与服务端一致）：

   ```powershell
   pwsh -File tools/hongan/export_rules_uia.ps1 -OutFile tools/hongan/rules_516.txt
   ```

3. 重新生成 Dart 常量（会顺带写入 `honganRulesVersion` 指纹，日期取当天）：

   ```bash
   python tools/hongan/gen_rules_dart.py
   ```

   脚本在 PATH 上找得到 `dart` 时会顺手 `dart format` 一次，保证产物过得了 CI 的格式检查。

4. `dart analyze lib/common/hongan_rules.g.dart` 应无告警；`hongan_test.dart` 会校验
   品牌域名、`REJECT`、Telegram 段、规则行数，以及 `honganRulesVersion` 与规则表一致。

`lib/common/hongan_rules.g.dart` 是**手工生成物**，不是 build_runner 产物：不要手改，
也不要把它挪进 `lib/**/generated/`（那里会被 `analysis_options.yaml` 排除）。

## 长短期风险

| 风险 | 影响 | 处置 |
|---|---|---|
| 面板 API / 鉴权变化（加签名、改路径、设备绑定） | 导入与刷新整体失效 | 只能跟面板走；`hongan.dart` 里错误已分类提示 |
| 规则模板漂移（新增域名、改 REJECT、改 MATCH 目标） | 内嵌快照变旧：某些站点变慢、广告回来，但不会整体断 | 发现异常就重跑上面三步 |
| 分组名变化 | 无影响：组名由本客户端生成，规则目标 `红岸云` 也在本地生成 | — |
| 节点协议变化（anytls 参数调整） | 节点连不上 | 面板字段已带默认值兜底；必要时补字段 |
| 品牌域名 `smartdns<品牌>.com` | 与流量无关，仅模板自带 | 保留即可 |

判断漂移是否明显的方法：这份模板与另一家同源机场的配置逐条比对过，
516 条里 **515 条完全一致**，唯一差异是品牌域名 —— 说明它是供应商批量复用的公共模板，
不是随套餐/地区定制的，变化频率低。

## 想要更"活"的规则

内嵌快照之外，可再加一层外部规则集（`rule-providers` + `RULE-SET`），例如 ACL4SSR /
Loyalsoldier 的域名/IP 规则，随 CDN 每天更新；内嵌 516 条作为兜底垫在它后面。
两者不冲突：先匹配外部规则集，剩下的再交给内嵌规则与 `MATCH`。

## 默认附加规则：用公共规则集，不存本地

`buildHonganConfig` 生成配置时挂一个 http `rule-provider`，规则由上游每天更新，
客户端只缓存解析结果：

```yaml
rule-providers:
  hongan-ban-ad:
    type: http
    behavior: classical
    format: text
    interval: 86400
    url: "https://raw.githubusercontent.com/ACL4SSR/ACL4SSR/master/Clash/BanAD.list"
    path: ./ruleset/hongan-ban-ad.yaml
rules:
  ...
  - RULE-SET,hongan-ban-ad,REJECT
```

实测可用（2026-12-05，HTTP 200）：

| 用途 | URL | 大小 |
|---|---|---|
| 广告/统计拦截（默认） | https://raw.githubusercontent.com/ACL4SSR/ACL4SSR/master/Clash/BanAD.list | 15,593 B |
| 应用内广告 | https://raw.githubusercontent.com/ACL4SSR/ACL4SSR/master/Clash/BanProgramAD.list | 32,638 B |
| 通用拦截（domain 行为，较大） | https://raw.githubusercontent.com/Loyalsoldier/clash-rules/release/reject.txt | 6,055,578 B |

镜像（raw 被墙时换掉 `honganAdRuleSources` 里的 URL 常量即可）：
https://gh-proxy.com/<raw 原地址>、https://ghfast.top/<raw 原地址> 均 200；
jsDelivr 对 ACL4SSR 返回 403，别用。

注意：provider 拉取失败不影响启动，只是该条 RULE-SET 在本次运行里跳过；
516 条里自带的 27 条 REJECT 仍然生效，两者重复无害。

## 主源 / 备份与提示

`resolveHonganAdRuleSource()` 每次刷新/导入时**并发**探测下列源，按优先级取第一个可用的：

1. MetaCubeX category-ads-all（behavior: domain，与内置 GEOSITE 同源）
2. ACL4SSR BanAD（behavior: classical）
3. 都失败 → 配置不写 `rule-providers`，也不写对应的 `RULE-SET`

探测是普通 GET，要求 200 且正文 > 1 KB（8 秒超时）。并发是必要的：串行时两个源都
拉不到要等满 16 秒才出配置，并发后最坏只等一轮。

`honganRuleNotice` 把降级情况折成一句话，随 `createHonganProfile` /
`refreshHonganProfile` 返回（主源正常时为 null），界面侧由
`ProfilesAction._notifyHonganRule` 弹一次提示：

- 主源失败、用了备份 → 提示改用了哪一份；
- 两份都失败 → 提示本次未附加规则集（红岸 516 条规则仍在）。

这样规则源的可用性与订阅刷新解耦：源挂了不影响节点更新，也不影响配置启动。
