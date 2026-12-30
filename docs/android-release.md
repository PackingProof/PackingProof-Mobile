# Android 构建与发布

本文档约定 PackingProof-Mobile 的 Android 本地 Release 测试包和正式发布流程。Android 是主要发布目标。

Android 工具链（Gradle/JVM 测试、签名目录、APK 构建）只在 Windows 上，iOS 工具链（Xcode、TestFlight）只在 Mac 上；**Release 渠道凭据（gh / gitee）不绑定机器，哪一侧凭据可用就在哪一侧创建 Release**（APK 仍在 Windows 侧构建，必要时经局域网取回）。AI 在哪一边运行都走同一套顺序，缺的那一半按 `docs/cross-machine-development.md` 通过局域网 SSH 到具备该工具链的机器上执行，不要因为本机不是某一台就跳过。

## 脚本总览

发布涉及的脚本按调用顺序如下，接手发布时从上往下走即可：

| 脚本 | 需要在这台机器上执行 | 作用 |
| --- | --- | --- |
| `Tools/Check-ReleasePrereqs.ps1` | Windows | 只读自检（PowerShell 7）：`.env`、签名目录、GitHub App 与 Gitee 令牌、工具链 |
| `Tools/Check-ReleasePrereqs.sh` | Mac | 只读自检：TestFlight 凭据、`altool`、工具链、本机渠道（gh / gitee）可用性 |
| `Tools/github_release_bot.py` | 两台 | GitHub App 认证、版本标签推送和 Release 操作 |
| `Tools/test-ci.sh` | 两台 | 本地 CI 门禁，各跑自己那一半 |
| `Tools/Publish-Android.ps1` | Windows | 构建并校验正式签名 APK |
| `Tools/Publish-iOS.sh` | Mac | 构建并校验 App Store IPA（不上传） |
| `双击发布Release.bat` | Windows | 发布入口，调用 `Tools/Publish-Releases.ps1` |
| `Tools/Publish-Releases.ps1` / `.sh` | 本机渠道可用的一侧 | 创建 GitHub + Gitee Release 并上传 APK 与 build-manifest.json（两份脚本等价） |
| `Tools/Upload-TestFlight.sh` | Mac | 上传 IPA 到 TestFlight |

本机配置集中在仓库根目录 `.env`，模板是已跟踪的 `.env.example`；真实凭据只存在于本机与持有发布权限的人手里，仓库内不保存。

表里的机器指的是**具备该工具链的机器**，不代表 AI 只能在那一侧工作：缺哪一半就走 SSH 过去跑，并把输出和退出码读回来。

## 构建入口

- `Tools/Publish-Android.ps1` 是正式发布入口，从当前精确 Git tag 解析版本，并委托 `Tools/Build-Android.ps1` 编译和验证
- `Tools/Build-Android.ps1` 是底层构建器，也可生成使用 debug 签名的本地诊断 APK
- `Tools/Build-Release-Diagnostic.ps1` 使用仓库外正式签名配置，按 `pubspec.yaml` 版本生成可覆盖安装的 Release 测试 APK
- 仓库根目录的 `双击构建Release调试版.bat` 是 `Tools/Build-Release-Diagnostic.ps1` 的便捷入口
- `dist/android/` 只保存生成产物，禁止提交

## 本地 Release 测试包

可直接双击仓库根目录的 `双击构建Release调试版.bat`。该入口读取 `pubspec.yaml` 版本，使用仓库外正式签名配置生成 ARM64 Release 测试 APK：

```text
dist/android/PackingProof-Mobile-v<versionName>+<versionCode>.apk
```

它可覆盖安装到使用相同正式签名证书的现有应用，不用于正式发布。签名目录通过仓库外配置提供，任何凭据都不得写入仓库或日志。

## 发布顺序

固化为以下顺序，任一步失败都不得继续：

0. 两半自检都要跑：Windows 侧用 PowerShell 7 跑 `pwsh -NoProfile -File Tools\Check-ReleasePrereqs.ps1`，Mac 侧跑 `./Tools/Check-ReleasePrereqs.sh`；当前环境缺工具链时按 `docs/cross-machine-development.md` 走 SSH 到另一台执行。有阻断项先解决，不要等构建到一半才发现凭据不齐。渠道凭据（gh / gitee）不绑定机器：发布前只要**至少有一侧**可用即可，两台机器都会报告本机渠道状态
1. 提交全部改动，确认工作区干净，版本号已更新
2. 本地 CI 两半都要跑：`./Tools/test-ci.sh`（Mac 侧跑 golden/RunnerTests/iOS 构建，Windows 侧跑 Android 原生测试）；在哪一侧运行都可以，另一侧走 SSH 补齐，跳过项必须在另一台补齐
3. 在本地源码仓库给通过验证的提交打 `source-v<versionName>+<versionCode>` 标签。在独立构建副本给同一提交打构建脚本使用的临时精确标签 `v<versionName>+<versionCode>`
4. 以该标签身份执行发布构建：Android 在具备 Android 工具链的 Windows 机器上执行 `Tools/Publish-Android.ps1`，iOS 在 Mac 上执行 `Tools/Publish-iOS.sh`；不在那台机器时走局域网 SSH
5. 构建与校验全部通过且获准对外发布后，按本次源码发布方式同步两站版本标签，详见下文
6. Release 在**渠道凭据可用的一侧**创建：APK 在 Windows 侧构建，先按 `SHA256SUMS.txt` 核对；Windows 侧双击 `双击发布Release.bat` 或执行 `pwsh -NoProfile -File Tools\Publish-Releases.ps1 <发布笔记文件> --title "<一句话内容>"`，Mac 侧执行 `./Tools/Publish-Releases.sh <发布笔记文件> --title "<一句话内容>"`（两份脚本等价，Mac 侧需先把 APK 取到 `dist/android/`），两条路径都一次性创建 GitHub 与 Gitee Release 并上传 APK
7. iOS 执行 `./Tools/Upload-TestFlight.sh` 上传 TestFlight，不附 IPA

Android 正式包只能在具备 Android 工具链的 Windows 编译机上构建（`Tools/Publish-Android.ps1`，签名目录来自仓库外配置）；Release 创建不绑定机器，哪一侧的渠道凭据可用就在哪一侧执行 `Tools/Publish-Releases.ps1` 或 `Tools/Publish-Releases.sh`。iOS 侧（golden/RunnerTests/iOS 构建/TestFlight 上传）只在 Mac 上。两边对等：AI 在哪一侧运行，就本侧直接跑、另一侧走局域网 SSH 补齐，不要因为“平时在某一台机器上工作”而跳过另一半。`.github/workflows/release.yml` 保留为手动触发（`workflow_dispatch`）的备用通道，日常发布不走它。

## 发布前验证与审计

- 本地 CI（`Tools/test-ci.sh`）是发布门禁，检查项与 `.github/workflows/ci.yml` 保持一致；两者任一变更都要同步另一处
- 执行 `flutter analyze`、完整 Flutter 测试、Android 原生测试和受影响的真机流程
- 录制、相机、音频、权限、后台生命周期、安装升级和局域网备份变更必须真机验证
- 审计自上个版本以来的完整变更，检查技术债、CPU/电池/IO/UI 性能、并发与竞态、遗漏需求、未解决缺陷或 TODO，以及资源生命周期回归
- 重点检查录制、相机生命周期、存储清理、注册与配对、备份、上传回执和本地文件删除
- 每个失败或不稳定测试都必须调查；可信的数据安全、正确性、兼容性、性能或竞态问题是发布阻断项，除非用户明确接受并记录例外
- 通过分析和测试不等于自动满足发布条件，必须记录审计结论后才能创建 tag
- 对照 `pubspec.yaml` 与 `android/app/build.gradle.kts` 的直接运行时依赖检查“关于”页开源鸣谢，并同步更新组件断言
- 构建脚本必须校验并复用匹配的固定语音资源，只生成缺失或提示内容变化的资源

## 正式发布

在隔离的干净构建副本中，先核对 HEAD 与本地源码标签的提交一致，再创建临时构建标签。以 11063 为例：

```powershell
git tag v0.5.31+11063
pwsh -NoProfile -File Tools\Publish-Android.ps1
```

- 签名目录不需要手动传：脚本会读取仓库根目录 `.env` 的 `PACKING_PROOF_SIGNING_DIRECTORY`。`.env` 已被 `.gitignore` 忽略，只存在于编译机本地，禁止提交。需要临时覆盖时才用 `-SigningDirectory <external-signing-directory>`；两者都缺失时脚本会直接失败
- tag 优先使用 `v<versionName>+<increasing-versionCode>`，例如 `v0.5.4+11004`
- 仅当 `pubspec.yaml` 中版本名称一致且包含 version code 时，才允许纯 `v<versionName>` tag
- 正式脚本必须拒绝脏工作区、缺失或歧义 tag，以及缺少仓库外签名配置
- 使用 `-ForceClean` 仅处理确需完整 `flutter clean` 的工具链或缓存故障；日常构建不得无故全量清理
- `Tools/Build-Android.ps1` 的诊断默认值必须与 `pubspec.yaml` 保持一致
- 只发布单一 `arm64-v8a` APK；若重新出现 32 位 ARM 或 x86 包装，构建必须失败

构建输入会指纹化已跟踪的 Android 配置、依赖文件和 Flutter SDK。输入匹配时可复用 Gradle 与原生缓存，但每次构建仍必须重新生成 Flutter Release 产物，并验证 `libapp.so` 中的 Git revision 和时间戳。

## 产物与发布平台

### 版本标签与源码归档

GitHub 和 Gitee 根据版本标签生成 ZIP 和 tar.gz 归档。发布流程不另行提交快照或上传源码压缩包。两站使用同一版本标签和提交。下文以 `v0.5.33+11069` 为例。

- 默认公开源码。在本地源码仓库核对 `source-v0.5.33+11069` 对应的原始构建提交及全部祖先历史，检查其中的凭据、私有配置和发布范围。用 `python3 Tools/github_release_bot.py push-source v0.5.33+11069` 预演。机器人只推送指向该提交的轻量标签 `v0.5.33+11069`，该提交及全部祖先随标签公开。Gitee 使用相同提交，推送引用为 `<构建提交哈希>:refs/tags/v0.5.33+11069`。
- 指定不公开源码时，在独立发布仓库的 `release/rc` 追加空提交，并在该提交创建同名轻量标签。用源码仓库的 `Tools/github_release_bot.py push-rc v0.5.33+11069` 预演。Gitee 同步相同的 `release/rc` 和版本标签。该分支全部祖先均为空树。此方式不改变之前已公开的版本。

核对预演结果后加 `--confirm` 执行 GitHub 推送。Gitee 单独推送，关闭 `push.followTags`。不强推，不使用 `--all`、`--tags` 或 `--mirror`。本地 `source-v…` 标签和开发分支不推送。双机同步使用 bundle 或明确指定源码提交。

在隔离构建副本运行 `dart tool/check_public_release.dart v0.5.33+11069`。脚本核对本地精确标签、当前提交和两站版本标签，输出两站一致的发布提交哈希。iOS 清单只追加到已有 Release，不创建标签或 Release。

正式构建目录输出必须包含：

```text
dist/android/PackingProof-Mobile-v<versionName>+<versionCode>.apk
SHA256SUMS.txt
build-manifest.json
```

- 不生成 Android Release ZIP
- 只有固定语音资源、元数据、Git revision、正式签名和 SHA256 全部验证通过，才算构建成功
- keystore、`签名凭据.txt`、证书和其他签名配置必须位于仓库外，禁止打印、提交、复制或打包

Android 发布脚本向 GitHub 和 Gitee 上传 APK 和 `build-manifest.json`。电脑端通过清单的 `versionName` 和 `versionCode` 核对版本并显示构建号。其他构建信息留在本地。iOS 不再上传 IPA，只发布到 TestFlight；`SHA256SUMS.txt` 仅用于本地发布门禁与问题追踪，不作为 Release 附件。

两个平台的 Release 用哪一侧的渠道凭据就在哪一侧创建：`Tools/Publish-Releases.ps1`（Windows）与 `Tools/Publish-Releases.sh`（Mac）是等价实现，改动其一时必须同步另一处。它按当前精确 tag 找 `dist/android/` 下的 APK 和 `build-manifest.json`（两者缺一即失败），先建 GitHub Release（连不上时自动重试），再建 Gitee Release 并逐个上传这两份附件；已存在的 Release 会跳过创建，可安全重跑：

```powershell
pwsh -NoProfile -File Tools\Publish-Releases.ps1 dist\android\RELEASE_NOTES-v<versionName>+<versionCode>.md `
  --title "<一句话内容>" [--prerelease]
```

- GitHub 与电脑版共用仓库外的 `~/.config/PackingProof/github-apps/packingproof-release-bot`，可通过环境变量 `PACKINGPROOF_GITHUB_RELEASE_BOT_DIR` 指定目录。每台执行发布的机器需有授权的 `app.json` 和它指定的私钥。工具使用 Python 3、OpenSSL（Windows 可用 Git 自带版本）和 gh，每次为手机版仓库申请临时令牌，只传给当前子进程。忽略旧 GH_TOKEN 和个人登录态，不写入 .env
- Windows 用 `python Tools/github_release_bot.py check`，Mac 用 `python3 Tools/github_release_bot.py check` 验证签发与读取。缺少机器人配置时改在已配置的机器执行。Gitee 仍从 .env 读取 GITEE_TOKEN 并执行只读验证
- 两个发布脚本在创建任何 Release 之前都会先校验 Gitee 令牌，认证不可用时直接失败并指出令牌来源，避免 GitHub 建好之后才在 Gitee 这一步断掉
- Gitee 返回空间不足或附件配额不足时，排除最新版本和本次发布，在其余 Release 的 APK 附件中按实际字节数选出最大的一个（同大小优先最早发布的版本）。核对版本、文件名和附件 ID 后，仅删除该 APK 并重试上传。无法确认大小或删除后空间仍不足时，停止清理并报告。禁止删除整条 Release、其他附件、Git 标签或本地构建产物
- Gitee 会把附件名里的 `+` 显示成空格，属于平台行为，不是构建问题
- 建 Gitee Release 使用 `--target <已校验的发布提交哈希>`，GitHub 使用 `--verify-tag`，禁止回退到默认分支

发布笔记必须基于仓库根目录的 `RELEASE_NOTES_TEMPLATE.md`：

- 按用户影响排列体验优化、新增功能、问题修复和其他说明，合并同类条目，省略空栏目与内部工程改动
- 列出两站的 Android 安装包直链、覆盖升级说明和 iOS TestFlight 入口。未验证事项与例外记录在本地发布审核记录中，影响使用的已知限制写入公开说明
- GitHub 与 Gitee 内容保持一致
- 标题固定为 `v<X.Y.Z+VVVV> <一句话内容>`，不加产品名或“发布”等前缀
- 预览版只写相对上一版本的增量内容
- 正式版汇总上一个正式版以来包含所有中间预览版的更新
