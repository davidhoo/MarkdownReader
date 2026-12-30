# 分支策略

> 本文档记录 MarkdownReader 的分支策略与发布方案。

## 当前状态

- `main` 是唯一长期开发分支，版本号从 v2.0.0 起
- 渲染引擎：WebPage + cmark-gfm（Quick Look 使用 WKWebView）
- 最低部署：macOS 26.0
- Bundle ID：`com.markdownreader.app`
- 唯一外部依赖：swift-markdown

## 分支模型

### 日常开发

1. 执行 `git fetch origin main`，从最新的 `origin/main` 创建短期分支，例如 `git switch -c fix/copy-theme origin/main --no-track`。按用途选用 `feat/`、`fix/`、`perf/`、`refactor/`、`docs/`、`ci/` 或 `release/` 前缀。
2. 在本地 Mac 上运行 `swift test -c release --disable-automatic-resolution`，确认完整测试通过后推送开发分支，向 `main` 提交 PR，说明变更、影响范围、测试结果和风险。文档修改也走同一流程。
3. [PR 工作流](../.github/workflows/ci.yml) 在 Linux 上检查 Swift 包清单、各目标的 Swift 语法与 Shell 语法，并用本地模拟数据测试发布和 Homebrew 脚本。它只申请仓库内容读取权限，不使用发布环境、证书或 Tap 密钥。语法检查无法验证类型和 macOS 框架调用，完整编译与测试由本地 Mac 和标签发布工作流执行。
4. 合并前同步最新的 `main`、解决所有审查对话，确认 GitHub Actions 的 `Linux PR validation` 通过。若更改此任务名，需要同步更新必需检查。早于工作流的 PR 需要先同步 `main` 再触发检查。
5. 使用 Squash and merge，每个 PR 在主线上保留一个提交。当前单人维护，要求 0 份审批，维护者自行决定是否合并。合并后 GitHub 自动清理符合条件的仓库内开发分支。

### 保护规则

- `Protect main` 只匹配 `main`。要求通过 PR 合并，保持线性历史，禁止强推和删除，不设置绕过者。
- `Protect release tags` 匹配 `v*.*.*`。允许创建版本标签，禁止移动或删除。发布修正使用新版本号。

### 归档分支

| 分支 | 状态 | 说明 |
|------|------|------|
| `release/1.x` | 归档，不再维护 | Textual 渲染引擎时代的维护线，已停止开发 |

## 版本发布

正式构建、签名和上传统一在 [Release macOS](../.github/workflows/release.yml) 执行。本地的 `build-app.sh` 和 `package.sh` 只供开发验证。

### 试跑

常规发布只在推送版本标签时自动使用一次 macOS 运行器。需要单独验证签名、打包等发布环节时，可在 Actions 选择 `main`，保持 `publish` 关闭，或运行下列命令。

```bash
gh workflow run release.yml --ref main -f publish=false
```

试跑使用 CHANGELOG 中第一个带日期的版本号。它会执行 Release 测试、签名、打包、应用渲染自检、DMG 挂载、ZIP 解压和 Tap 访问检查。试跑不会上传安装包、创建标签、发布 Release 或写入 Tap。

### 正式发布

1. 更新 `CHANGELOG.md`，使第一个编号条目为 `## [X.Y.Z] - YYYY-MM-DD`，正文非空。有 `docs/releases/release-notes-vX.Y.Z.md` 时优先用作发布说明。
2. 将代码和说明通过 PR 合入 `main`。获得发版授权后，核对远端主线最新提交与计划发布的提交一致，再从该提交创建标签。不要给合并前的开发分支打标签。将下例的 X.Y.Z 换成实际版本。

```bash
git fetch origin main
git log -1 --oneline origin/main
# 核对提交后执行
git tag vX.Y.Z origin/main
git push origin vX.Y.Z
```

3. 在 Actions 检查该标签对应的运行。工作流只接受 main 历史中的提交。arm64 主应用和 Quick Look 扩展共用该版本及 Apple Development 身份。临时钥匙串在发布前移除。
4. 工作流将固定名称的 `MarkdownReader.dmg` 与 `MarkdownReader.zip` 上传至草稿，回下载逐字节核对后公开。确认 GitHub Latest 和两个附件的摘要，再按[维护流程](homebrew-tap-maintenance.md)同步并回读 Cask。所有步骤通过才算发布完成。

### 环境和重试

仓库的 `release` 环境只允许分支 `main` 和标签 `v*.*.*`。环境密钥包括 `MACOS_CERT_P12_BASE64`、`MACOS_CERT_PASSWORD`、`MACOS_SIGN_IDENTITY` 和 `HOMEBREW_TAP_DEPLOY_KEY`。前三项对应同一 Apple Development 身份，第四项对应 Tap 仓库的专用可写部署密钥。签名材料及密钥不得写入仓库、日志或工作流产物。

失败后先确认公开状态。可以重跑原任务，或对原标签执行 `gh workflow run release.yml --ref vX.Y.Z -f publish=true`。草稿允许重传，已公开的 Latest 只复核原附件并补同步 Tap。拒绝降级、移动已发布标签或用本地包替换公开附件。若需要修改已打标签的代码，使用新版本。
