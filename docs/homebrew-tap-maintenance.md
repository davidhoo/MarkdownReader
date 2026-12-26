# Homebrew Tap 维护流程

本文件说明自建 Tap `davidhoo/homebrew-markdownreader` 如何跟随正式发布更新。

正式发布必须同步更新 Cask。工作流使用从公开 Release 下载并验证过的 DMG 计算 SHA-256。

## 前提

- Tap 仓库：`davidhoo/homebrew-markdownreader`，默认分支 `main`，含 `Casks/markdownreader.rb` 与 `README.md`。
- 在 Tap 仓库配置可写 Deploy Key，对应私钥保存在 MarkdownReader 的 `release` 环境密钥 `HOMEBREW_TAP_DEPLOY_KEY` 中。GitHub Release 使用本仓库的临时令牌。
- Cask 始终指向 GitHub Release 的 `MarkdownReader.dmg`，使用真实 `sha256`，禁止 `:no_check`。
- 不增加 `preflight`/`postflight`/`zap`/`binary`，不执行 `xattr`、`spctl`、`sudo` 或任何自动移除隔离属性的操作。
- Cask 声明 `auto_updates true`（承认应用既有更新能力），用户强制由 Homebrew 升级时使用 `--greedy`。

## 每次发布

按[发布说明](branching-strategy.md)推送版本标签。GitHub Actions 在公开之前运行 `scripts/release-tap.sh check`，通过只读克隆和模拟推送检查权限。公开后 `scripts/release-tap.sh sync` 仅修改 Cask 的版本和哈希，推送到 main，重新获取远端提交并校验两项字段。

如果 Release 已公开但 Tap 步骤失败，修复权限或网络后重跑该标签的工作流。它会从公开附件重新取得哈希，跳过相同内容，拒绝向旧版本回退。不要重新编译并替换公开的 DMG。

用户获取更新可执行 `brew update && brew upgrade --cask --greedy markdownreader`。

## 应急手工更新（仅自动同步失败时）

1. 确认 Release 已公开且 DMG 可下：

   ```bash
   gh release view vX.Y.Z --repo davidhoo/MarkdownReader
   ```

2. 下载 DMG 并算 SHA-256：

   ```bash
   cd /tmp
   gh release download vX.Y.Z --repo davidhoo/MarkdownReader --pattern "MarkdownReader.dmg" --clobber
   shasum -a 256 MarkdownReader.dmg
   ```

3. 在 `homebrew-markdownreader` 中**仅**更新 `Casks/markdownreader.rb` 的 `version` 与 `sha256`。

4. 校验并推送：

   ```bash
   brew audit --cask --strict davidhoo/markdownreader/markdownreader
   brew style --cask davidhoo/markdownreader/markdownreader
   git add Casks/markdownreader.rb
   git commit -m "markdownreader X.Y.Z"
   git push origin main
   ```

## 验收要点

- `brew info --cask markdownreader` 显示正确版本、DMG URL、架构（arm64）与系统要求（macOS Tahoe）。
- Cask SHA-256 与对应 GitHub Release 的 DMG 完全一致。
- `brew audit --cask --strict` 与 `brew style --cask` 通过。
- 在未安装 MarkdownReader 的环境执行 tap、install 后，`MarkdownReader.app` 被安装到 `/Applications`。
- 发布后续版本后，`brew update && brew upgrade --cask --greedy markdownreader` 能识别并升级。
- `brew uninstall --cask markdownreader` 只卸载 App，不删除用户设置、文档或其他数据。

## 不做的事

- 不购买 Apple Developer Program；不做 Developer ID 签名、hardened runtime、公证或 stapling。
- 不提交 `Homebrew/homebrew-cask` 官方仓库。
- 不把 Homebrew 当成主分发渠道；DMG 直装与应用内更新仍保留。
- 不修改 `UpdateService.swift`、`UpdateViewModel.swift` 或应用内更新策略。
- 不承诺所有 macOS 安全策略、MDM 管理环境或未来系统版本都允许人工放行未公证应用。
- **不跳过 Homebrew Tap 同步就宣称发布完成。**
