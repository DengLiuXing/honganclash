# 红岸（HongAn）补丁

本仓库在上游 FlClash 之上加红岸面板支持。为了 `git merge upstream/main` 一直可做，红岸逻辑必须留在少数自有文件里；
对上游文件的修改只允许是下面列出的路由行。

## 红岸代码在哪

| 文件 | 内容 |
|---|---|
| `lib/common/hongan.dart` | 面板 API（登录、订阅、节点表）、账号模型、Clash 配置生成、账号持久化 `honganAccounts`、`createHonganProfile` / `refreshHonganProfile` |
| `lib/common/hongan_rules.g.dart` | 内嵌的 516 条红岸规则，手工生成物，由 `tools/hongan/` 产出 |
| `lib/views/profiles/hongan.dart` | 账号导入对话框 |
| `test/common/hongan_test.dart` | 节点解析与配置生成的测试 |
| `tools/hongan/` | 规则导出脚本、生成脚本、原始规则表 `rules_516.txt`、维护说明 |
| `tools/hongan_fetch.py` | 独立的面板取配置脚本（三级兜底），不属于应用运行时 |

## 允许改的上游文件

| 文件 | 改动 |
|---|---|
| `lib/bootstrap.dart` | 启动时 `await honganAccounts.load();` |
| `lib/common/common.dart` | `export 'hongan.dart';` |
| `lib/common/constant.dart` | `repository` 指向本仓库（应用内更新检查） |
| `lib/providers/actions/profiles.dart` | `updateProfile` 把红岸 profile 路由到 `_syncHonganProfile`；`updateProfiles` 的过滤条件放行红岸 profile；`deleteProfile` 清账号；`addHonganProfile`、`_syncHonganProfile`、`_finishProfileUpdate`、`_notifyHonganRule` |
| `lib/views/profiles/add.dart` | 菜单项与 `_toHongan` |
| `lib/views/profiles/profiles.dart` | 两处判断：显示用量、显示刷新菜单项 |
| `test/widgets/profile_focus_test.dart` | 用量显示用例 |

加新逻辑时先放 `lib/common/hongan.dart`；只有需要 `ref`、provider 或导航时才碰上面这些文件，并保持一跳。

## 不要做的事

- 不要在 `Preferences` 里加红岸字段。账号表由 `honganAccounts` 自己读写 `SharedPreferences`，
  `lib/common/preferences.dart` 必须与上游逐字一致。
- 不要裁 `build.yaml` 的发布矩阵。`test/tool/release_contract_test.dart` 把它当发布契约，站点脚本、release notes
  模板和应用内更新器都按它核对文件名；要动先读那个测试。
- 不要手改 `lib/common/hongan_rules.g.dart`。它由 `python tools/hongan/gen_rules_dart.py` 从
  `tools/hongan/rules_516.txt` 生成，改规则要重跑导出与生成两步，见 `tools/hongan/README.md`。
- 不要从 `upload` job 删掉 `Post to Telegram`。上游 `test/tool/publish_test.dart` 断言它在 `Release`、
  Homebrew 与 fdroid 之后；fork 用 `vars.TELEGRAM_ENABLED` 让它默认 skipped，不配置变量就不发。
- 不要把红岸代码、密钥或面板地址提交到官方 `chen08209/FlClash`。

## 版本与发布

- `.upstream-version` 记录当前上游版本，`pubspec.yaml` 的 app version 必须与它一致（`tool/fork_version.sh` 对齐）。
- tag 形如 `vX.Y.Z-honganBeta`、`vX.Y.Z-honganBeta.0.0.N[+M]`，CI 用 `tool/check_fork_version.sh` 校验。
- CI 相对上游的差异都带 `# fork:` 注释，`grep -rn "# fork:" .github/workflows/` 可全部列出；同步上游时只需解决这些点。

## 跟进上游

- 合并后按 CI 的同款命令验收，别只跑红岸测试：`dart format --output=none --set-exit-if-changed lib test tool plugins`、
  `flutter analyze --no-fatal-infos`、`dart run tool/test.dart`。带 `@TestOn('!windows')` 的文件（如
  `test/tool/release_script_test.dart`）在 Windows 上会被静默跳过，动到它们时用 Git Bash 复现一遍。
- `.github/workflows/hongan.yaml` 是红岸专用的快速信号（format + analyze + `hongan_test` / `profile_focus_test`），
  只在上面那批文件变动时触发；它不碰上游的 `build.yaml`，所以上游改 CI 不会和它冲突。
- 上游有 3 个测试把 `build.yaml` 当契约：`test/tool/publish_test.dart`（upload 的步骤与顺序）、
  `test/tool/release_contract_test.dart`（构建矩阵）、`test/tool/flutter_pin_test.dart`（FLUTTER_VERSION）。
  改那个文件之前先读它们。
