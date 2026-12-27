# Markdown Reader v2.4.15

修复渲染模式下复制 Markdown 内容到 Apple Mail 时表格样式与阅读排版丢失的问题。

## 🐛 修复

- **渲染模式复制保真**：在复制期间将选区内的主题色、表头背景、隔行底色、边框、行高、代码与标题字体及正文宽度临时展开为内联样式，复制完成后立即恢复原 DOM 与选区，保留 WebKit 原生富文本剪贴板格式
- **表格自适应宽度**：表格使用 `min(100%, 原始像素宽)` 的 `min-width`/`max-width`，在宽窗口保持阅读宽度，在较窄的 Apple Mail 写信窗口中可随窗口收缩
- **选区裁剪与隔离**：全选复制时裁剪越界选区至 `#mr-content` 内部并隐藏代码块复制按钮，避免带入浮动按钮和外层容器属性；局部选区保持原范围，`textarea` / `input` / `[contenteditable]` 复制不受影响

## ✅ 测试

- 本机 `swift test` 全部 389 个单元测试通过（0 失败，较 v2.4.14 的 387 个新增 `RenderedCopyTests` 2 个用例；用例使用合成 `copy` 事件，不读写剪贴板，校验复制期间的临时内联样式、原页 DOM/选区恢复、局部选区与输入框隔离）
- 本机通过 `WKWebView` + `NSPasteboard`（备份后还原）实测同文档真实剪贴板 `public.html` / `com.apple.webarchive` 输出：修复前 `var(--...)` 泄漏 34 处、`mr-copy-btn` 残留 1 处，修复后均为 0 处，`padding`、`border-collapse`、`font-weight` 均正常保留（未执行 Apple Mail 图形界面手工粘贴）
- `scripts/tests/homebrew-cask-sync-test.sh` 40 项与 `scripts/tests/release-test.sh` 全部通过

## 🍺 Homebrew

```bash
brew update && brew upgrade --cask --greedy markdownreader
```

## 🖥️ 系统要求

- macOS 26 (Tahoe) 或更高版本
- Apple Silicon 原生支持

---

感谢使用 Markdown Reader！如有问题或建议，欢迎在 GitHub Issues 反馈。
