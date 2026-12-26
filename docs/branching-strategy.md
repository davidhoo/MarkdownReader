# 分支策略

> 本文档记录 MarkdownReader 的分支策略与发布方案。

## 当前状态

- `main` 分支为唯一开发线，版本号从 v2.0.0 起
- 渲染引擎：WebPage + cmark-gfm（Quick Look 使用 WKWebView）
- 最低部署：macOS 26.0
- Bundle ID：`com.markdownreader.app`
- 唯一外部依赖：swift-markdown

## 分支模型

### 主线开发

| 分支 | 用途 | 版本号 |
|------|------|--------|
| `main` | 唯一开发分支，所有功能开发和 bug 修复 | v2.x.x |

### 归档分支

| 分支 | 状态 | 说明 |
|------|------|------|
| `release/1.x` | 归档，不再维护 | Textual 渲染引擎时代的维护线，已停止开发 |

## 版本发布

正式构建、签名和上传统一在 [Release macOS](../.github/workflows/release.yml) 执行。本地的 `build-app.sh` 和 `package.sh` 只供开发验证。

### 试跑

在 Actions 选择 `main`，保持 `publish` 关闭，或运行下列命令。

```bash
gh workflow run release.yml --ref main -f publish=false
```

试跑使用 CHANGELOG 中第一个带日期的版本号。它会执行 Release 测试、签名、打包、应用渲染自检、DMG 挂载、ZIP 解压和 Tap 访问检查。试跑不会上传安装包、创建标签、发布 Release 或写入 Tap。

### 正式发布

1. 更新 `CHANGELOG.md`，使第一个编号条目为 `## [X.Y.Z] - YYYY-MM-DD`，正文非空。有 `docs/releases/release-notes-vX.Y.Z.md` 时优先用作发布说明。
2. 提交代码和说明，推送 main。确认 HEAD 就是要发布的提交，再推送新标签。将下例的 X.Y.Z 换成实际版本。

```bash
git push origin main
git tag vX.Y.Z
git push origin vX.Y.Z
```

3. 在 Actions 检查该标签对应的运行。工作流只接受 main 历史中的提交。arm64 主应用和 Quick Look 扩展共用该版本及 Apple Development 身份。临时钥匙串在发布前移除。
4. 工作流将固定名称的 `MarkdownReader.dmg` 与 `MarkdownReader.zip` 上传至草稿，回下载逐字节核对后公开。确认 GitHub Latest 和两个附件的摘要，再按[维护流程](homebrew-tap-maintenance.md)同步并回读 Cask。所有步骤通过才算发布完成。

### 环境和重试

仓库的 `release` 环境只允许分支 `main` 和标签 `v*.*.*`。环境密钥包括 `MACOS_CERT_P12_BASE64`、`MACOS_CERT_PASSWORD`、`MACOS_SIGN_IDENTITY` 和 `HOMEBREW_TAP_DEPLOY_KEY`。前三项对应同一 Apple Development 身份，第四项对应 Tap 仓库的专用可写部署密钥。签名材料及密钥不得写入仓库、日志或工作流产物。

失败后先确认公开状态。可以重跑原任务，或对原标签执行 `gh workflow run release.yml --ref vX.Y.Z -f publish=true`。草稿允许重传，已公开的 Latest 只复核原附件并补同步 Tap。拒绝降级、移动已发布标签或用本地包替换公开附件。若需要修改已打标签的代码，使用新版本。
