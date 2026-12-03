import SwiftUI
import MarkdownReaderKit

/// 左侧 Sidebar 目录树视图
struct SidebarView: View {
    let fileTreeViewModel: FileTreeViewModel
    let appViewModel: AppViewModel
    let documentViewModel: DocumentViewModel
    /// Task 9：用于跨窗口所有权标记（文件行「已在另一窗口打开」）。
    let session: WindowSession
    /// 回归修复：本窗口控件直接调用所属 session 的命令目标，不通过 FocusedValue 反查。
    let commandTarget: WindowCommandTarget?
    @Environment(\.language) private var language
    @Environment(\.themeColors) private var themeColors

    /// Sidebar 内容分支标识（同时供渲染探针与回归测试使用）。
    /// - `singleFile`: 未开启目录树的单文件模式，只列出当前文件条目；
    /// - `directoryTree`: 目录模式或已开启目录树的单文件模式。
    enum ContentMode: String {
        case singleFile
        case loading
        case error
        case emptyDirectory
        case directoryTree
    }

    var contentMode: ContentMode {
        if !appViewModel.showsSidebarTree && appViewModel.isSingleFileMode {
            return .singleFile
        } else if fileTreeViewModel.isLoading {
            return .loading
        } else if fileTreeViewModel.errorMessage != nil {
            return .error
        } else if fileTreeViewModel.nodes.isEmpty {
            return .emptyDirectory
        } else {
            return .directoryTree
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if appViewModel.trafficLightLeadingSpace > 0 {
                    Color.clear
                        .frame(width: appViewModel.trafficLightLeadingSpace, height: 1)
                }

                // Sidebar 隐藏按钮
                Button {
                    appViewModel.toggleSidebar()
                } label: {
                    Image(systemName: "sidebar.leading")
                        .font(.system(size: 14))
                        .foregroundStyle(themeColors.fgSecondary)
                }
                .buttonStyle(.plain)
                .help(L10n.tr(.titleBarToggleSidebar, language: language))
                .padding(.leading, appViewModel.titleBarLeadingPadding)

               // 打开按钮（与菜单 Cmd+O 功能一致，直接调用避免 WindowGroup 多实例重复弹窗）
               Button {
                    // 回归修复：直接调用本窗口命令目标，不通过 FocusedValue 反查。
                    commandTarget?.perform(.openPanel)
               } label: {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(themeColors.fgSecondary)
                }
                .buttonStyle(.plain)
                .help(L10n.tr(.titleBarOpen, language: language))
                .padding(.leading, 4)

                // 新建文件按钮
                Button {
                    // 回归修复：直接调用本窗口命令目标，不通过 FocusedValue 反查。
                    commandTarget?.perform(.newFile)
                } label: {
                    Image(systemName: "doc.badge.plus")
                        .font(.system(size: 14))
                        .foregroundStyle(themeColors.fgSecondary)
                }
                .buttonStyle(.plain)
                .help(L10n.tr(.titleBarNewFile, language: language))
                .padding(.leading, 4)

                Spacer()
            }
            .frame(height: WindowChromeConfigurator.titleBarHeight)
            .background(WindowDragArea())

            content
                .background(SidebarContentProbe(mode: contentMode.rawValue))

            // 底部固定区域：Settings 按钮（参考 Buddy 底部固定设置入口）
            settingsButton
        }
        .background(themeColors.bgSubtle)
    }

    // MARK: - 内容分支

    @ViewBuilder
    private var content: some View {
        switch contentMode {
        case .singleFile:
            // 单文件模式且未开启「在侧边栏打开当前目录」：保持原有的单文件条目列表
            singleFileView
        case .loading:
            ProgressView(L10n.tr(.loading, language: language))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .error:
            ErrorView(message: fileTreeViewModel.errorMessage ?? "")
        case .emptyDirectory:
            emptyDirectoryView
        case .directoryTree:
            directoryTreeView
        }
    }

    // MARK: - 单文件列表

    private var singleFileView: some View {
        List {
            if let url = appViewModel.singleFileURL {
                Button {
                    // Task 9：单文件模式下文件即本窗口资源，直接选择。
                    fileTreeViewModel.selectedFileURL = url
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "doc.text")
                            .font(.system(size: 14))
                            .foregroundStyle(themeColors.fgSecondary)
                        Text(url.lastPathComponent)
                            .font(.system(size: 13))
                            .foregroundStyle(themeColors.ink)
                            .lineLimit(1)
                        if documentViewModel.isFileDirty(at: url) {
                            Text("*")
                                .font(.system(size: 13))
                                .foregroundStyle(themeColors.accent)
                        }
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(
                    fileTreeViewModel.selectedFileURL == url ? themeColors.accentSoft : Color.clear
                )
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .scrollIndicators(.automatic)
        .background(OverlayScrollerHelper())
    }

    // MARK: - 目录树（使用递归 DisclosureGroup 渲染嵌套结构）

    private var directoryTreeView: some View {
        List {
            ForEach(fileTreeViewModel.nodes) { node in
                FileNodeRow(node: node, fileTreeViewModel: fileTreeViewModel, documentViewModel: documentViewModel, session: session)
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .scrollIndicators(.automatic)
        .background(OverlayScrollerHelper())
        .focusable()
        .onMoveCommand { direction in
            switch direction {
            case .up:
                _ = fileTreeViewModel.moveSelection(direction: -1)
            case .down:
                _ = fileTreeViewModel.moveSelection(direction: 1)
            default:
                break
            }
        }
        .onKeyPress(.return) {
            if let url = fileTreeViewModel.selectedFileURL,
               let node = findNode(in: fileTreeViewModel.nodes, url: url) {
                if node.isDirectory {
                    fileTreeViewModel.toggleExpand(url)
                } else {
                    fileTreeViewModel.selectFile(node)
                }
            }
            return .handled
        }
    }

    // MARK: - 空目录提示

    private var emptyDirectoryView: some View {
        VStack(spacing: 8) {
            Image(systemName: "folder")
                .font(.system(size: 32))
                .foregroundStyle(themeColors.fgMuted)
            Text(L10n.tr(.emptyDirectoryMessage, language: language))
                .font(.subheadline)
                .foregroundStyle(themeColors.fgSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 底部设置按钮

    private var settingsButton: some View {
        Button {
            appViewModel.showSettings()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "gearshape")
                    .font(.system(size: 14))
                    .foregroundStyle(themeColors.fgSecondary)
                Text(L10n.tr(.sidebarSettingsButton, language: language))
                    .font(.system(size: 13))
                    .foregroundStyle(themeColors.fgSecondary)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L10n.tr(.sidebarSettings, language: language))
    }

    // MARK: - 辅助方法

    private func findNode(in nodes: [FileNode], url: URL) -> FileNode? {
        for node in nodes {
            if node.path == url { return node }
            if node.isDirectory, let children = node.children {
                if let found = findNode(in: children, url: url) {
                    return found
                }
            }
        }
        return nil
    }
}

/// Sidebar 实际布局的 AppKit 锚点。
///
/// 探针不参与交互或状态管理；其 NSView 跟随 Sidebar 子树生命周期和几何尺寸，
/// 让回归测试能验证根目录变化确实触发重建，而普通显隐仍复用同一子树。
struct SidebarLayoutProbe: NSViewRepresentable {
    static let viewIdentifier = NSUserInterfaceItemIdentifier("markdownreader.sidebar-layout-probe")

    func makeNSView(context: Context) -> NSView {
        let view = SidebarLayoutProbeView()
        view.identifier = Self.viewIdentifier
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

private final class SidebarLayoutProbeView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Sidebar 当前内容分支的 AppKit 探针。
///
/// 与 `SidebarLayoutProbe` 同源：不参与交互与状态，只把「当前渲染的是哪个分支」
/// 暴露给 AppKit 视图树，使回归测试能验证单文件模式确实切到了目录树而非单文件条目。
struct SidebarContentProbe: NSViewRepresentable {
    static let viewIdentifier = NSUserInterfaceItemIdentifier("markdownreader.sidebar-content-probe")

    let mode: String

    func makeNSView(context: Context) -> NSView {
        let view = SidebarContentProbeView()
        view.identifier = Self.viewIdentifier
        view.mode = mode
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? SidebarContentProbeView)?.mode = mode
    }
}

/// 探针视图：仅携带内容分支标识，不参与命中测试。
final class SidebarContentProbeView: NSView {
    var mode: String = ""
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - 递归目录节点视图

/// 支持展开/折叠绑定的递归目录节点视图
struct FileNodeRow: View {
    let node: FileNode
    let fileTreeViewModel: FileTreeViewModel
    let documentViewModel: DocumentViewModel
    /// Task 9：用于跨窗口所有权标记。目录行不使用，但文件行需要。
    let session: WindowSession
    @Environment(\.themeColors) private var themeColors
    @Environment(\.language) private var language

    /// 是否为当前选中项
    private var isSelected: Bool {
        fileTreeViewModel.selectedFileURL == node.path
    }

    /// 自定义选中背景（模仿系统选中样式：左侧留空、圆角、accentSoft）
    @ViewBuilder
    private var selectionBackground: some View {
        if isSelected {
            // 先加圆角，再整体加 padding，确保圆角可见
            themeColors.accentSoft
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .padding(.leading, 28)
                .padding(.trailing, 6)
                .padding(.vertical, 2)
        } else {
            Color.clear
        }
    }

    var body: some View {
        if let children = node.children, !children.isEmpty {
            DisclosureGroup(
                isExpanded: Binding(
                    get: { fileTreeViewModel.isExpanded(node.path) },
                    set: { _ in fileTreeViewModel.toggleExpand(node.path) }
                )
            ) {
                ForEach(children) { child in
                    FileNodeRow(node: child, fileTreeViewModel: fileTreeViewModel, documentViewModel: documentViewModel, session: session)
                }
            } label: {
                FileRowView(node: node, fileTreeViewModel: fileTreeViewModel, documentViewModel: documentViewModel, session: session)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        // 点击目录标签区域切换展开/折叠
                        fileTreeViewModel.toggleExpand(node.path)
                    }
                    .contextMenu { directoryContextMenu }
            }
            .listRowBackground(selectionBackground)
        } else {
            // 文件行使用 Button 确保可靠选中
            Button {
                fileTreeViewModel.selectFile(node)
            } label: {
                FileRowView(node: node, fileTreeViewModel: fileTreeViewModel, documentViewModel: documentViewModel, session: session)
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())
            .listRowBackground(selectionBackground)
            .contextMenu {
                if node.isDirectory {
                    directoryContextMenu
                } else {
                    fileContextMenu
                }
            }
        }
    }

    // MARK: - 目录右键菜单

    /// 目录的右键菜单：新建文档、新建子目录、在访达中打开、复制路径、重命名、移动到、删除
    @ViewBuilder
    private var directoryContextMenu: some View {
        Button {
            fileTreeViewModel.createNewFileInDirectory(node.path)
        } label: {
            Label(L10n.tr(.contextMenuNewFile, language: language), systemImage: "doc.badge.plus")
        }
        Button {
            fileTreeViewModel.createSubdirectory(in: node.path)
        } label: {
            Label(L10n.tr(.contextMenuNewSubdirectory, language: language), systemImage: "folder.badge.plus")
        }
        Divider()
        Button {
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: node.path.path)
        } label: {
            Label(L10n.tr(.contextMenuOpenInFinder, language: language), systemImage: "folder")
        }
        Divider()
        Button {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(node.path.path, forType: .string)
        } label: {
            Label(L10n.tr(.contextMenuCopyPath, language: language), systemImage: "doc.on.doc")
        }
        Divider()
        Button {
            fileTreeViewModel.renameItem(node)
        } label: {
            Label(L10n.tr(.contextMenuRename, language: language), systemImage: "pencil")
        }
        Button {
            fileTreeViewModel.moveItem(node)
        } label: {
            Label(L10n.tr(.contextMenuMoveTo, language: language), systemImage: "folder.and.arrow.down")
        }
        Divider()
        Button {
            fileTreeViewModel.deleteItem(node)
        } label: {
            Label(L10n.tr(.contextMenuDelete, language: language), systemImage: "trash")
        }
    }

    // MARK: - 文件右键菜单

    /// 文件的右键菜单：重新加载、复制路径、复制文件、在访达中打开、新建文档、重命名、移动到、删除
    @ViewBuilder
    private var fileContextMenu: some View {
        // 重新加载：仅对当前打开且被外部修改的文件可用
        Button {
            // 回归修复：直接调用本窗口命令目标，不通过 FocusedValue 反查。
            fileTreeViewModel.session?.commandTarget.perform(.reloadFile)
        } label: {
            Label(L10n.tr(.contextMenuReload, language: language), systemImage: "arrow.clockwise")
        }
        .disabled(
            documentViewModel.currentFileURL != node.path
                || !documentViewModel.isFileModifiedExternally
        )
        Button {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(node.path.path, forType: .string)
        } label: {
            Label(L10n.tr(.contextMenuCopyPath, language: language), systemImage: "doc.on.doc")
        }
        Button {
            fileTreeViewModel.copyFileToPasteboard(node.path)
        } label: {
            Label(L10n.tr(.contextMenuCopyFile, language: language), systemImage: "doc.on.clipboard")
        }
        Divider()
        Button {
            NSWorkspace.shared.activateFileViewerSelecting([node.path])
        } label: {
            Label(L10n.tr(.contextMenuOpenInFinder, language: language), systemImage: "folder")
        }
        Divider()
        Button {
            // 在文件所在目录下新建文档
            fileTreeViewModel.createNewFileInDirectory(node.path.deletingLastPathComponent())
        } label: {
            Label(L10n.tr(.contextMenuNewFile, language: language), systemImage: "doc.badge.plus")
        }
        Divider()
        Button {
            fileTreeViewModel.renameItem(node)
        } label: {
            Label(L10n.tr(.contextMenuRename, language: language), systemImage: "pencil")
        }
        Button {
            fileTreeViewModel.moveItem(node)
        } label: {
            Label(L10n.tr(.contextMenuMoveTo, language: language), systemImage: "folder.and.arrow.down")
        }
        Divider()
        Button {
            fileTreeViewModel.deleteItem(node)
        } label: {
            Label(L10n.tr(.contextMenuDelete, language: language), systemImage: "trash")
        }
    }
}
