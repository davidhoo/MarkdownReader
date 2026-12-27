# Markdown Reader v2.4.14

本版本重点提升含大量代码文档的渲染、滚动定位、页内查找与大目录浏览性能，修复滚动后大纲同步与超宽代码块查找定位问题，并切换至 GitHub Actions 自动签名、校验与 Homebrew Tap 同步发布流程。

## ⚡ 性能与修复

- **后台分段渲染**：含大量行内代码和围栏代码的文档改为分段处理并在后台生成 HTML，快速切换文件时忽略过期的读取与渲染结果
- **源码行号与滚动同步**：源码行号和定位复用行首索引，阅读模式下暂停隐藏编辑器的语法高亮，并修复滚动后大纲与阅读位置同步
- **原生查找高亮**：页内查找改用 WebKit 原生高亮，合并连续输入，保留当前项导航和超宽代码块内的横向定位
- **目录与内存优化**：减少大目录重复扫描、文件变更触发的无关刷新、⌘P 搜索与文本文件重复读取；浏览其他文件时释放干净文档的正文快照与空撤销管理器，保留未保存编辑及撤销、重做历史
- **Xcode 26 编译兼容**：拆解 `DocumentContentEventsModifier` 事件链并显式解析颜色对比度测试辅助逻辑，兼容 macOS 26 runner 的 Swift 编译器类型推断

详细对比数据见 [docs/performance-2.4.14.md](https://github.com/davidhoo/MarkdownReader/blob/v2.4.14/docs/performance-2.4.14.md)。

## 🛠️ 发布流程

- 正式发布改由 GitHub Actions 自动构建、签名、验证并同步 Homebrew Tap，支持在 `main` 上只验证及在原标签上重试；发布前会回下载逐字节核对 `MarkdownReader.dmg` 与 `MarkdownReader.zip`

## ✅ 测试

- GitHub Actions `main · Verify only`（run `51968424015`，提交 `b11d6ee`，macOS 26 arm64）全部通过：
  - `swift test -c release --disable-automatic-resolution` 全部 387 个单元测试通过（0 失败）
  - `scripts/tests/homebrew-cask-sync-test.sh` 40 项全部通过
  - `scripts/tests/release-test.sh` 与 `scripts/test-packaged-app.py`（6 项）全部通过
  - 应用签名、DMG/ZIP 校验与 Homebrew Tap 访问检查全部通过

## 🍺 Homebrew

```bash
brew update && brew upgrade --cask --greedy markdownreader
```

## 🖥️ 系统要求

- macOS 26 (Tahoe) 或更高版本
- Apple Silicon 原生支持

---

感谢使用 Markdown Reader！如有问题或建议，欢迎在 GitHub Issues 反馈。
