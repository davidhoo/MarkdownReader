# Markdown Reader v2.4.13

侧边栏文件右键菜单新增「复制文件」，支持像 Finder 一样直接复制文件本身并粘贴到其他目录或作为邮件附件，同时修正空目录的右键菜单分流。

## ✨ 新增

- **侧边栏右键「复制文件」**：文件右键菜单在「复制路径」下方新增「复制文件」，通过 `NSPasteboard` 写入标准文件 URL 对象（而非纯文本路径），可直接粘贴为文件副本或邮件/聊天附件
- **三语言本地化**：完整支持简体中文（复制文件）、繁体中文（複製檔案）与英文（Copy File）

## 🐛 修复

- **空目录右键菜单分流**：修正 `FileNodeRow` 在目录无子项进入 `else` 分支时复用文件行右键菜单的问题，现在会按 `node.isDirectory` 正确显示目录右键菜单

## ✅ 测试

- `swift test` 全部 368 个单元测试通过（新增 `SidebarCopyFileTests` 6 个用例，覆盖三语言文案、剪贴板文件对象写入、清空旧内容、特殊字符路径、符号链接及缺失/非文件 URL 保护）
- `scripts/tests/homebrew-cask-sync-test.sh` 40 项全部通过

## 🍺 Homebrew

```bash
brew update && brew upgrade --cask --greedy markdownreader
```

## 🖥️ 系统要求

- macOS 26 (Tahoe) 或更高版本
- Apple Silicon 原生支持

---

感谢使用 Markdown Reader！如有问题或建议，欢迎在 GitHub Issues 反馈。
