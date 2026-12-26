import SwiftUI
import MarkdownReaderKit
import WebKit
import OSLog

class MarkdownNavigationDecider: WebPage.NavigationDeciding {
    /// 回归修复：Markdown 内链不再全局广播 `.openLinkedMarkdownFile`。WebView 通过
    /// 此 closure 把链接 URL 回传给所属 session，再按目录内导航或外部打开规则处理，
    /// 确保内链只由来源窗口处理（需求 §6.7）。
    var onOpenLinkedMarkdownFile: ((URL) -> Void)?

    func decidePolicy(
        for action: WebPage.NavigationAction,
        preferences: inout WebPage.NavigationPreferences
    ) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .allow }

        if url.scheme == "mr" {
            if action.target?.isMainFrame == true,
               action.navigationType == .linkActivated,
               let fileURL = localFileURL(fromMRURL: url),
               FileService.isTreeDisplayExtension(fileURL),
               FileManager.default.fileExists(atPath: fileURL.path) {
                let handler = onOpenLinkedMarkdownFile
                await MainActor.run {
                    handler?(fileURL)
                }
                return .cancel
            }
            return .allow
        }

        if url.scheme == "about" {
            return .allow
        }

        if url.scheme == "file" {
            if action.target?.isMainFrame == true && action.navigationType == .linkActivated {
                let fileURL = url.standardizedFileURL
                if FileService.isTreeDisplayExtension(fileURL),
                   FileManager.default.fileExists(atPath: fileURL.path) {
                    let handler = onOpenLinkedMarkdownFile
                    await MainActor.run {
                        handler?(fileURL)
                    }
                }
                return .cancel
            }
            return .allow
        }

        NSWorkspace.shared.open(url)
        return .cancel
    }

    func decidePolicy(for response: WebPage.NavigationResponse) async -> WKNavigationResponsePolicy {
        .allow
    }

    func decideAuthenticationChallengeDisposition(for challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        (.performDefaultHandling, nil)
    }

    private func localFileURL(fromMRURL url: URL) -> URL? {
        var path = url.path
        guard !path.isEmpty else { return nil }

        if path.hasPrefix("/") {
            path = String(path.dropFirst())
        }

        // mr:///css/... is a bundled resource, while mr:////Users/... is a local absolute path.
        guard path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path).standardizedFileURL
    }
}

struct WebViewMarkdownView: View {
    let content: String
    let fileURL: URL?
    var resourceSearchPaths: [URL]? = nil
    var contentPadding: CGFloat = 20
    var maxContentWidthFollowsWindow: Bool = false
    var scrollToSourceLineRequest: DocumentViewModel.SourceScrollRequest?
    let themeCSS: String
    var isDark: Bool = true
    /// 内容一键复制总开关：控制阅读页右上角整篇内容复制按钮。运行时切换走
    /// 无重载 JavaScript bridge（`MR.setDocumentCopyButtonEnabled`），不触发 requestRender。
    var documentCopyEnabled: Bool = true
    /// Mermaid 图表引擎。变化时整页重载以切换脚本，不走增量 `replaceContent`。
    var diagramEngine: DiagramRenderEngine = .mermaid
    var searchQuery: String = ""
    var searchCaseSensitive: Bool = false
    var searchWholeWord: Bool = false
    var searchCurrentIndex: Int = -1
    var isFindBarVisible: Bool = false
    /// 内容版本号，变化时强制完全重新加载（而非增量更新）
    /// 用于 reload 操作等场景，即使 content 值未变也需刷新视图
    var contentVersion: Int = 0
   var onVisibleHeadingChanged: ((MarkdownHTMLService.HeadingInfo?) -> Void)?
   var onVisibleLineChanged: ((SourceLine) -> Void)?
    /// 模式切换位置交接。仅 `destination == .rendered` 且 `contentVersion` 匹配时由本视图消费。
    var scrollTransfer: ScrollTransfer?
    /// 交接定位应用后以相同 UUID 回执。
    var onScrollTransferApplied: ((UUID) -> Void)?
    /// 采集当前视口顶部的源码滚动锚点（供模式切换采样）。
  var captureSourceScrollAnchor: (@MainActor @Sendable (SourceScrollAnchor) -> Void)?
  /// 切换触发的采样回调，带触发时 token。
  var onRenderedAnchorTriggered: (@MainActor @Sendable (SourceScrollAnchor, UUID) -> Void)?
  /// 切换主动触发采样的请求 token。变化时立即执行一次 JS capture。
  var renderedCaptureRequest: UUID?
   /// 回归修复：本窗口命令目标（由 WindowSceneHost 注入）。视图直接在其上注册 zoom
    /// handler，不再发布独立 focusedSceneValue 覆盖焦点路由，也不在内部临时 @FocusedValue 反查。
    var commandTarget: WindowCommandTarget?

    /// 回归修复：Markdown 内链回调。WebView 把点击的本地 Markdown 链接回传给所属
    /// session，按目录内导航或外部打开规则处理，不再全局广播。
    var onOpenLinkedMarkdownFile: ((URL) -> Void)?

    /// 当前是否处于渲染模式。控制渲染闸门：仅 Rendered 时纯 content 变更才请求渲染，
    /// 进入 Rendered 时请求一次最新快照；切回 Raw 不请求。
    var isRenderedMode: Bool = false {
        didSet {
            // 离开 Rendered 模式时，立即清除与当前模式不兼容的 pending 显式请求，
            // 不得在隐藏 WebView 执行延迟旧定位。进入 Rendered 时若残留旧 pending
            // （理论上已被清空）也一并清除，确保定位只服从当前可见模式。
            if !isRenderedMode {
                pendingScrollToSourceLine = nil
                cancelScrollTransferWork()
            }
        }
    }
    /// 实际 `requestRender()` 发起时同步报告该请求所属世代。DetailView 用它调用
    /// `RenderedModeTransitionState.track(generation:)`，使 Raw→Rendered 过渡等待真实目标。
    var onRenderRequested: ((UInt) -> Void)?
    /// 目标渲染世代的内容已更新或整页加载已结束时报告。仅匹配 `onRenderRequested`
    /// 报告过的世代才会触发；过期世代、取消或 JavaScript 失败均不报告。DetailView 用它
    /// 调用 `RenderedModeTransitionState.completeIfMatching(generation:)` 结束过渡。
    var onRenderGenerationCompleted: ((UInt) -> Void)?
    var onRenderGenerationFailed: ((UInt, String) -> Void)?
    var onScrollTransferFailed: ((UUID) -> Void)?

    @Environment(\.language) private var language
    /// 当前屏幕像素倍率。变化时经既有 `requestRender()` 走 latest-wins 调度整页重载，
    /// 以便注入对应倍率的缓存复制图标 CSS 变量。不绕过 scheduler 直接 `page.load`。
    @Environment(\.displayScale) private var displayScale

    @State private var page = WebPage()
    @Binding var exportedPage: WebPage?
    @State private var scrollPosition = ScrollPosition(edge: .top)
    @State private var scrollSyncTask: Task<Void, Never>?
    @State private var searchTask: Task<Void, Never>?
    @State private var renderWorker = WebViewRenderWorker()
    @State private var prepared: WebViewRenderWorker.Output?
    @State private var awaitingContent = false
    @State private var replacementCompleted: UInt?
    @State private var isConfigured = false
   @State private var pendingScrollToSourceLine: DocumentViewModel.SourceScrollRequest?
    @State private var pendingScrollTransfer: ScrollTransfer?
    @State private var zoomLevel: CGFloat = 1.0
    /// 渲染触发收敛：latest-wins 请求世代。`fileURL`/`content`/`contentVersion`
    /// 任一变化只递增世代；`.task(id:)` 在一次 `Task.yield()` 后对最终快照执行唯一渲染。
    @State private var renderScheduler = WebViewRenderScheduler()
    /// 上一次已应用的渲染快照，用于决策下一次动作（loadPage/replaceContent/none）。
    @State private var lastAppliedRender: WebViewRenderSnapshot?
    /// 当前整页已加载的运行时需求。增量替换前与下一份 HTML 的需求比较：需求变化即提升为
    /// 整页加载（新出现的图表/公式需对应脚本，已加载库无法卸载）。仅整页加载路径写入。
    @State private var loadedRuntimeRequirements: MarkdownHTMLService.MarkdownRuntimeRequirements?
    private let logger = Logger(subsystem: "com.markdownreader.app", category: "WebViewMarkdownView")
    /// 当前进行中的增量 `MR.replaceContent` 写入任务，新请求或视图消失时取消。
    @State private var contentReplacementTask: Task<Void, Never>?
    /// 当前进行中的滚动交接定位任务，新交接、模式离开或视图消失时取消。
    @State private var scrollTransferTask: Task<Void, Never>?
    /// 与定位任务配套的超时。它是独立 Task，取消定位任务不会自动取消它，必须单独取消。
    @State private var scrollTransferTimeoutTask: Task<Void, Never>?
    /// 当前仍有效的滚动交接 ID。超时回调只认这个值，避免读到发起当时冻结的 View 副本。
    @State private var activeScrollTransferID: UUID?
    /// 整页加载中等待完成的渲染世代。`page.load` 时记录，`page.isLoading` 变 false 且
    /// 世代仍最新时通过 `onRenderGenerationCompleted` 报告。用于 loadPage 完成边界。
    @State private var pendingLoadCompletionGeneration: UInt?
    /// `.none`（快照无变化）时若页面仍在加载而暂存的等待世代。页面加载结束后补报完成，
    /// 保证 Raw→Rendered→Raw→Rendered（未修改）这类无内容变化的过渡也能闭合。
    @State private var pendingNoneCompletionGeneration: UInt?
    /// 持有 navigationDecider，使其生命周期与视图一致，便于注入内链 closure。
    @State private var navigationDecider = MarkdownNavigationDecider()

    var body: some View {
        webViewBase
            .modifier(DocumentCopyEventsModifier(
                isDocumentCopyEnabled: documentCopyEnabled,
                isFindBarVisible: isFindBarVisible,
                language: language,
                onAppear: handleAppear,
                onDocumentCopyEnabledChange: handleDocumentCopyEnabledChange,
                onFindBarVisibleChange: handleFindBarVisibleChange,
                onUpdateDocumentCopyButtonLabels: updateDocumentCopyButtonLabels
            ))
            .modifier(DocumentContentEventsModifier(
                content: content,
                contentVersion: contentVersion,
                fileURL: fileURL,
                isRenderedMode: isRenderedMode,
               scrollToLine: scrollToSourceLineRequest,
              scrollTransfer: scrollTransfer,
              renderedCaptureRequest: renderedCaptureRequest,
              pageIsLoading: page.isLoading,
               themeCSS: themeCSS,
               contentPadding: contentPadding,
               maxContentWidthFollowsWindow: maxContentWidthFollowsWindow,
               searchQuery: searchQuery,
               searchCaseSensitive: searchCaseSensitive,
               searchWholeWord: searchWholeWord,
               searchCurrentIndex: searchCurrentIndex,
               displayScale: displayScale,
               diagramEngine: diagramEngine,
              onRequestRenderIfNeeded: requestRenderIfNeeded,
              onScrollToLineChange: handleScrollToLineChange,
             onScrollTransferChange: handleScrollTransferChange,
             onRenderedCaptureRequest: performCaptureSourceScrollAnchor,
             onLoadingChange: handleLoadingChange,
                onUpdateThemeCSS: updateThemeCSS,
                onUpdateContentPadding: updateContentPadding,
                onUpdateMaxContentWidth: updateMaxContentWidth,
                onUpdateSearchHighlight: updateSearchHighlight,
                onSetSearchCurrent: setSearchCurrent
            ))
            .modifier(WebViewRenderLifecycleModifier(
                commandTargetIdentifier: commandTarget?.objectIdentifier,
                onDisappear: handleDisappear,
                onCommandTargetChange: registerZoomHandler,
                renderGeneration: renderScheduler.generation,
                renderTaskBody: renderTaskBody
            ))
            // 在最新视图上装配页面，以免异步解析期间的主题、语言、内边距变化被旧快照覆盖。
            .onChange(of: prepared?.generation) { _, _ in
                guard let output = prepared else { return }
                prepared = nil
                guard renderScheduler.accepts(output.generation) else { return }
                applyPreparedRender(output)
            }
            .onChange(of: replacementCompleted) { _, generation in
                guard let generation, renderScheduler.accepts(generation) else { return }
                awaitingContent = false
                applyPendingScroll()
                if isFindBarVisible { updateSearchHighlight() }
                exportedPage = page
                onRenderGenerationCompleted?(generation)
            }
            .modifier(OpenExternalLinksModifier())
    }

    /// WebView 及其纯展示配置，不含事件 modifier。拆分以减轻整条 View 表达式的类型推断负担。
    private var webViewBase: some View {
        WebView(page)
            .webViewScrollPosition($scrollPosition)
            .webViewLinkPreviews(.disabled)
            .webViewTextSelection(.enabled)
            .webViewBackForwardNavigationGestures(.disabled)
            .webViewMagnificationGestures(.enabled)
            .webViewContentBackground(.hidden)
            .webViewOnScrollGeometryChange(for: Int.self, of: { geometry in
                Int(geometry.contentOffset.y)
            }, action: { _, _ in
                scheduleScrollSync()
            })
    }

    /// `.onAppear` 入口：配置 WebPage、注册 zoom handler、同步内链 closure，并发起首次渲染请求。
    private func handleAppear() {
        configurePageIfNeeded()
        registerZoomHandler()
        syncLinkedFileHandler()
        requestRender()
    }

   /// `scrollToSourceLineRequest` 变化：页面加载中暂存，否则立即滚动。
   /// 仅在 Rendered 模式消费；离开 Rendered 模式或请求被清空时，清除暂存 pending，
   /// 不在隐藏 WebView 执行旧定位。
   private func handleScrollToLineChange(_ newValue: DocumentViewModel.SourceScrollRequest?) {
       guard let request = newValue else {
           // 请求被清空（模式切换等）：丢弃已暂存的 pending，使已排队旧动作失效。
           pendingScrollToSourceLine = nil
           return
       }
       guard isRenderedMode else {
           // 非 Rendered 模式：隐藏 WebView 不得新建 pending 或执行 JavaScript。
           return
       }
       if page.isLoading || awaitingContent {
           pendingScrollToSourceLine = request
       } else {
           scrollToLineRequest(request)
       }
   }

    /// `scrollTransfer` 变化：仅消费 destination == .rendered 且 contentVersion 匹配的交接。
    /// 页面加载中暂存，加载结束后验证 id/version 仍一致再执行。
    private func handleScrollTransferChange(_ newValue: ScrollTransfer?) {
        guard let transfer = newValue else {
            cancelScrollTransferWork()
            return
        }
        guard transfer.destination == .rendered else {
            cancelScrollTransferWork()
            return
        }
        guard transfer.contentVersion == contentVersion else {
            cancelScrollTransferWork()
            return
        }
        if page.isLoading || awaitingContent || lastAppliedRender?.contentVersion != contentVersion
            || lastAppliedRender?.content != content {
            pendingScrollTransfer = transfer
        } else {
            applyScrollTransfer(transfer)
        }
    }

    /// 调用 JS bridge 定位到锚点位置，成功后以相同 UUID 回执；失败或超时触发 onScrollTransferFailed。
    private func cancelScrollTransferWork() {
        pendingScrollTransfer = nil
        scrollTransferTask?.cancel()
        scrollTransferTask = nil
        scrollTransferTimeoutTask?.cancel()
        scrollTransferTimeoutTask = nil
        activeScrollTransferID = nil
    }

    private func applyScrollTransfer(_ transfer: ScrollTransfer) {
        cancelScrollTransferWork()
        let anchor = transfer.anchor
        let id = transfer.id
        activeScrollTransferID = id
        scrollTransferTask = Task { @MainActor [anchor, id, page] in
            // callJavaScript 将字符串作为函数体执行，需要显式 return 才能拿到结果。
            // scrollToSourceScrollAnchor 是 async 函数，需要 await。
            let js = "return await MR.scrollToSourceScrollAnchor(\(anchor.sourcePosition), \(anchor.documentProgress))"

            // 超时是独立 Task，取消定位任务不会连带取消它。回执前先核对仍有效的交接 ID。
            scrollTransferTimeoutTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled, activeScrollTransferID == id else {
                    logger.notice("Scroll transfer timeout ignored: superseded or cancelled (transfer: \(id.uuidString, privacy: .public))")
                    return
                }
                logger.error("Scroll transfer timed out after 1500ms for transfer \(id.uuidString, privacy: .public)")
                onScrollTransferFailed?(id)
            }

            do {
                let res = try await page.callJavaScript(js)
                scrollTransferTimeoutTask?.cancel()
                guard !Task.isCancelled, activeScrollTransferID == id else {
                    logger.notice("Scroll transfer result ignored: task cancelled or superseded (transfer: \(id.uuidString, privacy: .public))")
                    return
                }
                let success = (res as? Bool) ?? false
                if success {
                    logger.info("Scroll transfer applied successfully for transfer \(id.uuidString, privacy: .public)")
                    onScrollTransferApplied?(id)
                } else {
                    logger.error("Scroll transfer returned false from JS for transfer \(id.uuidString, privacy: .public)")
                    onScrollTransferFailed?(id)
                }
            } catch {
                scrollTransferTimeoutTask?.cancel()
                guard !Task.isCancelled, activeScrollTransferID == id else {
                    logger.notice("Scroll transfer JS error ignored: context changed (transfer: \(id.uuidString, privacy: .public))")
                    return
                }
                logger.error("Scroll transfer JS error for transfer \(id.uuidString, privacy: .public): \(error.localizedDescription, privacy: .public)")
                onScrollTransferFailed?(id)
            }
        }
    }



    /// 采集当前视口顶部的源码滚动锚点，通过 completion 回调返回。
   private func performCaptureSourceScrollAnchor() {
       let triggerToken = renderedCaptureRequest
       Task { @MainActor [page, triggerToken] in
           guard !page.isLoading else { return }
         // callJavaScript 需要显式 return 才能拿到结果
         let result = try? await page.callJavaScript("return MR.captureSourceScrollAnchor()")
          guard let dict = result as? [String: Any] else { return }
           guard let sourcePosition = dict["sourcePosition"] as? Double,
                 let documentProgress = dict["documentProgress"] as? Double else { return }
           guard sourcePosition >= 1 else { return }
           let anchor = SourceScrollAnchor(
               sourcePosition: sourcePosition,
               documentProgress: documentProgress
           )
           captureSourceScrollAnchor?(anchor)
           if let token = triggerToken {
               onRenderedAnchorTriggered?(anchor, token)
           }
       }
   }

    /// `page.isLoading` 变化：加载完成后处理待滚动源码行、恢复缩放，并补报等待中的完成世代。
    /// loadPage 与 `.none`（页面仍在加载时）分别记录 `pendingLoadCompletionGeneration` 和
    /// `pendingNoneCompletionGeneration`，二者可能属于不同世代；加载结束时各自校验
    /// `renderScheduler.accepts(gen)` 后报告——失效世代被忽略，最新世代补报完成。
    private func handleLoadingChange(_ isLoading: Bool) {
        guard !awaitingContent, !isLoading else { return }
        applyPendingScroll()
        syncDocumentCopyButtonVisibility()
        if isFindBarVisible { updateSearchHighlight() }
        if zoomLevel != 1.0 { restoreZoom() }
        scheduleScrollSync()

        if let loadGen = pendingLoadCompletionGeneration {
            pendingLoadCompletionGeneration = nil
            if renderScheduler.accepts(loadGen) {
                checkReadinessAndReportCompletion(generation: loadGen)
            }
        }
        if let noneGen = pendingNoneCompletionGeneration {
            pendingNoneCompletionGeneration = nil
            if renderScheduler.accepts(noneGen) {
                checkReadinessAndReportCompletion(generation: noneGen)
            }
        }
    }

    private func applyPendingScroll() {
       if let request = pendingScrollToSourceLine {
           pendingScrollToSourceLine = nil
           // 加载结束消费 pending 前验证：pending ID 仍是当前请求、当前为 Rendered
           // 模式。请求被清空/替换或已离开 Rendered 时丢弃 pending，不执行旧定位。
           if RenderedExplicitScrollRequestPolicy.shouldApplyPending(
               pendingRequest: request,
               currentRequest: scrollToSourceLineRequest,
               isRenderedMode: isRenderedMode,
               isLoading: false
           ) {
               scrollToLineRequest(request)
           }
       }
       if let transfer = pendingScrollTransfer {
           pendingScrollTransfer = nil
           if isRenderedMode, transfer.id == scrollTransfer?.id, transfer.contentVersion == contentVersion {
               applyScrollTransfer(transfer)
           }
       }
    }

    /// 在报告完成前执行渲染就绪校验，确认 CSS 生效且 MR 运行时完备；
    /// 校验失败时上报 onRenderGenerationFailed 而非伪成功。
    private func checkReadinessAndReportCompletion(generation: UInt) {
        guard renderScheduler.accepts(generation) else {
            logger.notice("Readiness check skipped: generation \(generation) expired before check")
            return
        }
        Task { @MainActor [page, generation] in
            guard renderScheduler.accepts(generation) else {
                logger.notice("Readiness check skipped: generation \(generation) expired during task start")
                return
            }
            do {
                let jsResult = try await page.callJavaScript("return " + WebViewRenderReadinessPolicy.checkScript)
                guard renderScheduler.accepts(generation) else {
                    logger.notice("Readiness check result ignored: generation \(generation) expired after JS call")
                    return
                }
                let status = WebViewRenderReadinessPolicy.evaluate(result: jsResult)
                switch status {
                case .ready:
                    logger.info("Render generation \(generation) verified ready")
                    exportedPage = page
                    onRenderGenerationCompleted?(generation)
                case .notReady(let reason):
                    logger.error("Render generation \(generation) not ready: \(reason, privacy: .public)")
                    onRenderGenerationFailed?(generation, reason)
                }
            } catch {
                guard renderScheduler.accepts(generation) else {
                    logger.notice("Readiness check error ignored: generation \(generation) expired after JS error")
                    return
                }
                logger.error("Render generation \(generation) readiness check JS error: \(error.localizedDescription, privacy: .public)")
                onRenderGenerationFailed?(generation, error.localizedDescription)
            }
        }
    }

    /// `.task(id: generation)` 的任务体，抽成独立函数以减轻整条 View 表达式的类型推断负担。
    private func renderTaskBody() async {
        let generation = renderScheduler.generation
        await Task.yield()
        guard !Task.isCancelled, renderScheduler.accepts(generation), isConfigured else { return }
        await applyLatestRender(generation: generation)
    }

    /// `.onDisappear` 清理：取消增量写入、失效世代、清理 zoom handler 与内链 closure。
    /// 清除两个 pending 完成世代，禁止已销毁页面回调 DetailView。
    private func handleDisappear() {
        scrollSyncTask?.cancel()
        searchTask?.cancel()
        exportedPage = nil
        prepared = nil
        awaitingContent = false
        contentReplacementTask?.cancel()
        contentReplacementTask = nil
        cancelScrollTransferWork()
        pendingLoadCompletionGeneration = nil
        pendingNoneCompletionGeneration = nil
        _ = renderScheduler.request()
        commandTarget?.zoomHandler = nil
        navigationDecider.onOpenLinkedMarkdownFile = nil
    }

    /// `isFindBarVisible` 变化：关闭时清除查找高亮，并同步渲染复制按钮显隐。
    private func handleFindBarVisibleChange(_ isVisible: Bool) {
        if isVisible {
            updateSearchHighlight()
        } else {
            clearSearchHighlight()
        }
        syncDocumentCopyButtonVisibility()
    }

    /// 请求一次渲染：取消进行中的增量写入并递增世代。不解析 Markdown，也不调用 `page.load`。
    /// 三个文档输入的 `.onChange` 都只调用此方法，把“何时渲染”收敛到一个世代。
    /// 同步报告该请求所属世代，供 DetailView 在 Raw→Rendered 过渡中 `track(generation:)`。
    @discardableResult
    private func requestRender() -> UInt {
        contentReplacementTask?.cancel()
        contentReplacementTask = nil
        scrollSyncTask?.cancel()
        searchTask?.cancel()
        exportedPage = nil
        awaitingContent = true
        let generation = renderScheduler.request()
        onRenderRequested?(generation)
        return generation
    }

    /// 渲染闸门入口：按变更种类与当前模式决定是否请求。`.content` 仅 Rendered 请求；
    /// `.fileURL`/`.contentVersion` 始终请求（预热隐藏 WebView）；`.displayMode` 仅进入
    /// Rendered 请求。闸门否决时直接返回，不递增世代、不报告，隐藏 WebView 保持上次快照。
    private func requestRenderIfNeeded(change: WebViewRenderChange) {
        if change == .displayMode {
            scrollSyncTask?.cancel()
            if !isRenderedMode { clearSearchHighlight() }
        }
        guard WebViewRenderEligibility.shouldRequest(
            change: change, isRenderedMode: isRenderedMode
        ) else { return }
        _ = requestRender()
    }

    /// 对当前输入构造最终快照，按策略执行唯一渲染动作。
    /// 必须在 `.task(id:)` 的 `Task.yield()` 之后调用，确保读到的是同一轮状态收敛后的值。
    private func applyLatestRender(generation: UInt) async {
        let next = WebViewRenderSnapshot(
            fileURL: fileURL,
            content: content,
            contentVersion: contentVersion,
            diagramEngine: diagramEngine
        )

        if WebViewRenderPolicy.action(previous: lastAppliedRender, next: next) == .none {
            awaitingContent = false
            if !page.isLoading {
                applyPendingScroll()
                if isFindBarVisible { updateSearchHighlight() }
            }
            reportCompletionIfIdle(generation: generation)
            return
        }
        guard let output = await renderWorker.prepare(next, generation: generation),
              !Task.isCancelled, renderScheduler.accepts(generation) else { return }
        prepared = output
    }

    private func applyPreparedRender(_ output: WebViewRenderWorker.Output) {
        let action = WebViewRenderPolicy.action(previous: lastAppliedRender, next: output.snapshot)
        if action == .loadPage || page.isLoading || WebViewRuntimePolicy.action(
            current: loadedRuntimeRequirements, next: output.requirements
        ) == .loadPage {
            awaitingContent = false
            lastAppliedRender = output.snapshot
            loadPage(output.snapshot, renderResult: output.result,
                     runtimeRequirements: output.requirements, generation: output.generation)
        } else {
            replaceContent(output)
        }
    }

    /// 把 zoom handler 注册到注入的本窗口命令目标（由 WindowSceneHost 发布并绑定本 session）。
    private func registerZoomHandler() {
        commandTarget?.zoomHandler = { cmd in
            switch cmd {
            case .in: applyZoom(zoomLevel + 0.1)
            case .out: applyZoom(zoomLevel - 0.1)
            case .reset: applyZoom(1.0)
            }
        }
    }

    /// 把父视图注入的内链 closure 同步到 navigationDecider。
    /// 仅在 WebPage 尚未创建时安全（navigationDecider 为 @State，始终存活）。
    private func syncLinkedFileHandler() {
        navigationDecider.onOpenLinkedMarkdownFile = onOpenLinkedMarkdownFile
    }

    /// 仅创建并配置 `WebPage`、注入 navigation decider。页面就绪后才交给 PDF 导出。
    /// 首次配置后内容加载由 `requestRender()` → `.task(id:)` → `applyLatestRender` 统一调度。
    private func configurePageIfNeeded() {
        guard !isConfigured else { return }
        isConfigured = true

        let scheme = URLScheme("mr")!
        let handler = MarkdownURLSchemeHandler(baseURL: fileURL?.deletingLastPathComponent(), resourceSearchPaths: resourceSearchPaths)
        var configuration = WebPage.Configuration()
        configuration.urlSchemeHandlers[scheme] = handler

        navigationDecider.onOpenLinkedMarkdownFile = onOpenLinkedMarkdownFile
        page = WebPage(
            configuration: configuration,
            navigationDecider: navigationDecider
        )
    }

    /// 用已完成的单次 `RenderResult` 与检测到的运行时需求整页装配。不再次调用 `render`。
    /// 完整加载路径与运行时升级路径共用，确保每次整页加载都记录 `loadedRuntimeRequirements`。
    /// `generation` 记入 `pendingLoadCompletionGeneration`，待 `page.isLoading` 变 false 且世代
    /// 仍最新时通过 `onRenderGenerationCompleted` 报告——这是 loadPage 的真实完成边界。
    private func loadPage(
        _ snapshot: WebViewRenderSnapshot,
        renderResult: MarkdownHTMLService.RenderResult,
        runtimeRequirements: MarkdownHTMLService.MarkdownRuntimeRequirements,
        generation: UInt
    ) {
        let baseURL = snapshot.fileURL?.deletingLastPathComponent()
        loadedRuntimeRequirements = runtimeRequirements
        // 仅整页加载时获取缓存图标：按当前屏幕倍率取 data URL，传给页面壳注入 :root CSS 变量。
        // replaceContent、updateThemeCSS、copy click、5 秒 timer 与 mr:// handler 均不调用提供者。
        let documentCopyWebIcons = SFSymbolWebImageProvider.shared.documentCopyWebIcons(
            displayScale: displayScale
        )
        let documentCopyConfiguration = DocumentCopyPageConfiguration(
            isEnabled: documentCopyEnabled,
            format: .richText,
            rawMarkdown: nil,
            copyTitle: L10n.tr(.contentCopy, language: language),
            copiedTitle: L10n.tr(.contentCopied, language: language),
            webIcons: documentCopyWebIcons
        )
        let html = MarkdownHTMLService.buildFullHTML(
            renderResult: renderResult,
            themeCSS: themeCSS,
            contentPadding: contentPadding,
            maxContentWidthFollowsWindow: maxContentWidthFollowsWindow,
            baseURL: baseURL,
            isDark: isDark,
            documentCopyConfiguration: documentCopyConfiguration,
            runtimeRequirements: runtimeRequirements,
            diagramEngine: snapshot.diagramEngine
        )

        scrollPosition = ScrollPosition(edge: .top)

        let effectiveBaseURL = baseURL ?? URL(string: "about:blank")!
        // 整页加载开始：记录等待完成的世代。`page.isLoading` 变 false 且世代仍最新时
        // 经 `handleLoadingChange` 报告完成。先置 pending 再 load，避免加载过快在回调
        // 注册前结束导致漏报。
        pendingNoneCompletionGeneration = nil
        pendingLoadCompletionGeneration = generation
        _ = page.load(html: html, baseURL: effectiveBaseURL)

        if let request = scrollToSourceLineRequest, isRenderedMode {
            pendingScrollToSourceLine = request
            let capturedRequest = request
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [capturedRequest] in
                guard pendingScrollToSourceLine == capturedRequest else { return }
                pendingScrollToSourceLine = nil
                // 0.8 秒兜底清理只能清除相同 UUID 的 pending，不得恢复或执行已取消的请求：
                // 再次校验该 pending ID 仍是当前请求、当前为 Rendered 模式、页面不在加载中。
                guard RenderedExplicitScrollRequestPolicy.shouldApplyPending(
                    pendingRequest: capturedRequest,
                    currentRequest: scrollToSourceLineRequest,
                    isRenderedMode: isRenderedMode,
                    isLoading: page.isLoading
                ) else { return }
                scrollToLineRequest(capturedRequest)
            }
        }
    }

    private func replaceContent(_ output: WebViewRenderWorker.Output) {
        let generation = output.generation
        // 发起写入后旧页面不再可信。若被下一次请求打断，下一世代按整页加载恢复。
        lastAppliedRender = nil
        contentReplacementTask?.cancel()
        contentReplacementTask = Task { @MainActor [page] in
            guard !Task.isCancelled, renderScheduler.accepts(generation) else { return }
            // 仅当 `MR.replaceContent` 返回显式 true 且世代仍最新时才报告完成。
            // `WebPage.callJavaScript(_ functionBody:)` 把字符串当作 JS 函数体执行，
            // 不是表达式——必须用 `return` 才能把 Boolean 回执桥接回 Swift；裸表达式
            // `MR.replaceContent(...)` 会返回 nil，导致永不完成（这正是修复前的根因）。
            // `false`（未找到 #mr-content）、`nil`（桥接无值）、非 Boolean 桥接值
            // 以及过期 generation 都不报告成功，避免过渡完成时用户看到旧渲染或空白。
            do {
                let result = try await page.callJavaScript(
                    "return MR.replaceContent(html)", arguments: ["html": output.result.html]
                )
                guard !Task.isCancelled, renderScheduler.accepts(generation) else {
                    logger.notice("replaceContent result ignored: task cancelled or generation \(generation) expired")
                    return
                }
                if WebViewContentReplacementCompletionPolicy.shouldComplete(
                    javaScriptResult: result,
                    isCurrentGeneration: true
                ) {
                    lastAppliedRender = output.snapshot
                    replacementCompleted = generation
                } else {
                    awaitingContent = false
                    logger.error("replaceContent returned false/invalid for generation \(generation)")
                    onRenderGenerationFailed?(generation, "MR.replaceContent returned false")
                }
            } catch {
                guard !Task.isCancelled, renderScheduler.accepts(generation) else {
                    logger.notice("replaceContent JS error ignored: task cancelled or generation \(generation) expired")
                    return
                }
                awaitingContent = false
                logger.error("replaceContent JS error for generation \(generation): \(error.localizedDescription, privacy: .public)")
                onRenderGenerationFailed?(generation, error.localizedDescription)
            }
        }
    }

    /// 快照无变化（`.none`）时的完成报告：页面空闲则校验就绪后报告，否则暂存世代，
    /// 待 `page.isLoading` 变 false 时由 `handleLoadingChange` 补报。
    private func reportCompletionIfIdle(generation: UInt) {
        if page.isLoading {
            pendingNoneCompletionGeneration = generation
        } else {
            checkReadinessAndReportCompletion(generation: generation)
        }
    }

    private func scrollToLineRequest(_ request: DocumentViewModel.SourceScrollRequest) {
        // 入口防御性验证：仅 Rendered 模式且请求仍是当前请求时执行 JavaScript。
        // 隐藏 WebView 或已被替换/清空的请求不得执行旧定位，避免覆盖模式切换锚点。
        guard isRenderedMode,
              let current = scrollToSourceLineRequest,
              current.id == request.id else { return }
        let arguments = RenderedLineNavigationBridge.arguments(for: request, zoomLevel: zoomLevel)
        let js = "MR.scrollToLine(\(arguments.lineNumber), \(arguments.placementLiteral), \(arguments.topMarginCSSPixels))"
        Task { @MainActor [js] in
            _ = try? await page.callJavaScript(js)
        }
    }

    private func updateThemeCSS(_ themeCSS: String) {
        let escaped = themeCSS
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "`", with: "\\`")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "'", with: "\\'")

        Task { @MainActor [escaped] in
            do {
                _ = try await page.callJavaScript("document.getElementById('mr-theme-style').textContent = '\(escaped)'")
                _ = try await page.callJavaScript("MR.rerenderMermaid()")
                _ = try await page.callJavaScript("MR.rerenderPlantUML()")
            } catch {
                print("[MarkdownReader] updateThemeCSS failed: \(error)")
            }
        }
    }

    private func updateContentPadding(_ padding: CGFloat) {
        Task { @MainActor [padding] in
            _ = try? await page.callJavaScript("document.documentElement.style.setProperty('--content-padding', '\(padding)px')")
        }
    }

    private func updateMaxContentWidth(_ followsWindow: Bool) {
        let value = followsWindow ? "none" : "980px"
        Task { @MainActor [value] in
            _ = try? await page.callJavaScript("document.documentElement.style.setProperty('--content-max-width', '\(value)')")
        }
    }

    private func updateSearchHighlight() {
        searchTask?.cancel()
        guard isFindBarVisible, isRenderedMode, !searchQuery.isEmpty else {
            clearSearchHighlight()
            return
        }
        guard !awaitingContent, !page.isLoading else { return }
        searchTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            _ = try? await page.callJavaScript(
                "MR.highlightSearch(query, sensitive, wholeWord, index)",
                arguments: ["query": searchQuery, "sensitive": searchCaseSensitive,
                            "wholeWord": searchWholeWord, "index": searchCurrentIndex]
            )
            if !Task.isCancelled { searchTask = nil }
        }
    }

    private func setSearchCurrent(_ index: Int) {
        guard isRenderedMode, isFindBarVisible, !searchQuery.isEmpty else { return }
        if searchTask != nil {
            updateSearchHighlight()
            return
        }
        Task { @MainActor in
            _ = try? await page.callJavaScript("MR.setSearchCurrent(index)", arguments: ["index": index])
        }
    }

    private func clearSearchHighlight() {
        searchTask?.cancel()
        searchTask = nil
        Task { @MainActor in
            _ = try? await page.callJavaScript("MR.clearSearchHighlight()")
        }
    }

    /// 查找栏显隐同步到 DOM 按钮：查找栏打开期间渲染复制按钮隐藏且不接收点击。
    private func syncDocumentCopyButtonVisibility() {
        let hidden = isFindBarVisible
        Task { @MainActor [hidden] in
            _ = try? await page.callJavaScript("MR.setDocumentCopyButtonHidden(\(hidden))")
        }
    }

    /// 总开关变化：无重载地增删 DOM 按钮，不触发 requestRender/page.load/MR.replaceContent。
    /// 关闭时 JS 端 clear timer + remove 按钮；开启时幂等创建，并按当前查找栏状态同步显隐。
    private func handleDocumentCopyEnabledChange(_ isEnabled: Bool) {
        Task { @MainActor [isEnabled] in
            _ = try? await page.callJavaScript("MR.setDocumentCopyButtonEnabled(\(isEnabled))")
            // 创建/移除后仍需遵守查找栏显隐约定。
            _ = try? await page.callJavaScript("MR.setDocumentCopyButtonHidden(\(isFindBarVisible))")
        }
    }

    /// 运行时语言变化时更新 DOM 按钮的普通/成功标签，不整页重新加载。
    private func updateDocumentCopyButtonLabels() {
        let normal = L10n.tr(.contentCopy, language: language).jsEscaped
        let copied = L10n.tr(.contentCopied, language: language).jsEscaped
        Task { @MainActor [normal, copied] in
            _ = try? await page.callJavaScript("MR.setDocumentCopyButtonLabels('\(normal)', '\(copied)')")
        }
    }

    private func scheduleScrollSync() {
        scrollSyncTask?.cancel()
        guard isRenderedMode, !awaitingContent, !page.isLoading else { return }
        scrollSyncTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, !page.isLoading else { return }
            let result = try? await page.callJavaScript(
                "return {line: MR.getTopVisibleLine(), heading: MR.getVisibleHeading(), anchor: MR.captureSourceScrollAnchor()}"
            )
            guard !Task.isCancelled, let state = result as? [String: Any] else { return }
            if let line = state["line"] as? Int, line > 0 {
                onVisibleLineChanged?(SourceLine(oneBased: line))
            }
            if let heading = state["heading"] as? [String: Any],
               let id = heading["id"] as? String, let level = heading["level"] as? Int,
               let title = heading["title"] as? String, let line = heading["lineNumber"] as? Int {
                onVisibleHeadingChanged?(.init(id: id, level: level, title: title,
                                               sourceLine: line > 0 ? SourceLine(oneBased: line) : nil))
            } else {
                onVisibleHeadingChanged?(nil)
            }
            if let anchor = state["anchor"] as? [String: Any],
               let position = anchor["sourcePosition"] as? Double, position >= 1,
               let progress = anchor["documentProgress"] as? Double {
                captureSourceScrollAnchor?(.init(sourcePosition: position, documentProgress: progress))
            }
        }
    }

    // MARK: - 缩放

    /// 恢复缩放级别（页面加载完成后调用）
    private func restoreZoom() {
        let rounded = String(format: "%.2f", zoomLevel)
        Task { @MainActor [rounded] in
            _ = try? await page.callJavaScript("document.body.style.zoom = '\(rounded)'")
        }
    }

    private func applyZoom(_ level: CGFloat) {
        let clamped = min(max(level, 0.3), 3.0)
        zoomLevel = clamped
        let rounded = String(format: "%.2f", clamped)
        Task { @MainActor [rounded] in
            _ = try? await page.callJavaScript("document.body.style.zoom = '\(rounded)'")
        }
    }
}

private extension String {
    /// 转义用于 JS 单引号字符串字面量的字符，与现有 updateContent/updateThemeCSS 转义一致。
    var jsEscaped: String {
        replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "`", with: "\\`")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "'", with: "\\'")
    }
}

/// 渲染视图显式按行跳转请求（大纲/查找）的 pending 生命周期判定，提取为无 UI
/// 副作用的纯逻辑，使其在无 WebPage 的 headless 环境可单独测试。
///
/// 解决的竞态：页面加载中会把请求保存到 `pendingScrollToSourceLine`，加载结束后
/// 在隐藏 Rendered 视图执行旧定位，覆盖模式切换后的锚点位置。该策略把 pending
/// 请求 UUID 变成可取消的执行令牌：执行前验证 pending ID 仍是 ViewModel 当前请求、
/// 当前为 Rendered 模式、页面不在加载中。请求清空、离开 Rendered 模式或被新请求
/// 替换时，pending 一律丢弃，不执行 JavaScript。
///
/// 与 `ExplicitScrollRequestExecutionPolicy`（Raw 端）对称，但额外校验页面加载状态：
/// Rendered 端的执行前提是页面已就绪，加载中须由调用方暂存待加载结束再次校验。
enum RenderedExplicitScrollRequestPolicy {
    /// 决定页面加载结束（或立即执行路径）时是否真正消费 pending 请求。
    ///
    /// 三个边界都必须通过：pending ID 仍是当前请求（未被清空或替换）、当前为
    /// Rendered 模式（隐藏 WebView 不执行）、页面不在加载中。任一不满足则丢弃
    /// pending，不执行 JavaScript。
    ///
    /// - Parameters:
    ///   - pendingRequest: 暂存的请求（含 UUID）。
    ///   - currentRequest: 当前 ViewModel 请求（可能已被清空或替换）。
    ///   - isRenderedMode: 当前是否为渲染模式。
    ///   - isLoading: 页面是否仍在加载。
    static func shouldApplyPending(
        pendingRequest: DocumentViewModel.SourceScrollRequest,
        currentRequest: DocumentViewModel.SourceScrollRequest?,
        isRenderedMode: Bool,
        isLoading: Bool
    ) -> Bool {
        !isLoading
            && isRenderedMode
            && currentRequest?.id == pendingRequest.id
    }
}

/// 渲染视图按行跳转的 JavaScript 参数构造（纯函数，可在 headless 环境单独测试）。
///
/// 大纲点击（`.outlineTop`）的 12pt 视觉边距直接以常量 12 传入：CSS `zoom` 已缩放布局，
/// `getBoundingClientRect()` 与 `window.scrollY`/`scrollTo` 同处缩放后坐标系，12pt 视觉
/// 边距即对应 12 个缩放后 CSS 像素，不随 `zoomLevel` 变化。
/// `.reveal`（查找）不携带顶部边距，继续走 `scrollIntoView` 居中策略。
enum RenderedLineNavigationBridge {
    /// 桥接参数：目标行号、落点策略字面量、顶部边距 CSS 像素。
    struct Arguments: Equatable {
        let lineNumber: Int
        let placement: DocumentViewModel.SourceScrollPlacement
        let topMarginCSSPixels: CGFloat
    }

    static func arguments(
        for request: DocumentViewModel.SourceScrollRequest,
        zoomLevel: CGFloat
    ) -> Arguments {
        let topMargin: CGFloat
        switch request.placement {
        case .outlineTop:
            // CSS `zoom` 会缩放布局，`getBoundingClientRect()` 与 `window.scrollY`/`scrollTo`
            // 均在缩放后的同一坐标系工作。因此 12pt 视觉边距对应 12 个缩放后 CSS 像素，
            // 直接传 12 即可，不随 zoomLevel 缩放。
            _ = zoomLevel
            topMargin = 12
        case .reveal:
            topMargin = 0
        }
        return Arguments(
            lineNumber: request.sourceLine.oneBased,
            placement: request.placement,
            topMarginCSSPixels: topMargin
        )
    }
}

private extension RenderedLineNavigationBridge.Arguments {
    /// 传给 `MR.scrollToLine` 的 placement 字面量（与 JS 端枚举字符串一致）。
    var placementLiteral: String {
        switch placement {
        case .outlineTop:
            return "'outlineTop'"
        case .reveal:
            return "'reveal'"
        }
    }
}

/// 承载 WebView 生命周期末尾的几个 modifier（onDisappear / 命令目标变化 /
/// 渲染触发收敛的 `.task(id:)`）。抽成 `ViewModifier` 以打断主 `body` 的超长
/// modifier 链，让 Swift 类型推断在合理时间内完成。
private struct WebViewRenderLifecycleModifier: ViewModifier {
    let commandTargetIdentifier: ObjectIdentifier?
    let onDisappear: () -> Void
    let onCommandTargetChange: () -> Void
    let renderGeneration: UInt
    let renderTaskBody: () async -> Void

    func body(content: Content) -> some View {
        content
            .onDisappear { onDisappear() }
            // 回归修复：zoom handler 直接注册到注入的本窗口命令目标，
            // 不再发布独立 focusedSceneValue（覆盖会抢夺焦点路由）。
            .onChange(of: commandTargetIdentifier) { _, _ in onCommandTargetChange() }
            // 渲染触发收敛：三个文档输入只递增世代；本任务在一次 yield 后对最终快照
            // 执行唯一渲染动作，旧世代随新请求自动取消。
            .task(id: renderGeneration) {
                await renderTaskBody()
            }
    }
}

/// 把外部链接交给系统打开。抽成独立 `ViewModifier` 以打断主 `body` 的超长 modifier 链，
/// 让 Swift 类型推断在合理时间内完成。
private struct OpenExternalLinksModifier: ViewModifier {
    func body(content: Content) -> some View {
        content.environment(\.openURL, OpenURLAction { url in
            NSWorkspace.shared.open(url)
            return .handled
        })
    }
}

/// 内容复制相关 onChange。单独成 modifier 以减轻主 body 类型推断负担。
private struct DocumentCopyEventsModifier: ViewModifier {
    let isDocumentCopyEnabled: Bool
    let isFindBarVisible: Bool
    let language: Language
    let onAppear: () -> Void
    let onDocumentCopyEnabledChange: (Bool) -> Void
    let onFindBarVisibleChange: (Bool) -> Void
    let onUpdateDocumentCopyButtonLabels: () -> Void

    func body(content: Content) -> some View {
        content
            .onAppear { onAppear() }
            .onChange(of: isFindBarVisible) { _, isVisible in onFindBarVisibleChange(isVisible) }
            .onChange(of: language) { _, _ in onUpdateDocumentCopyButtonLabels() }
            .onChange(of: isDocumentCopyEnabled) { _, isEnabled in onDocumentCopyEnabledChange(isEnabled) }
    }
}

/// 正文内容/查找/缩放相关 onChange。单独成 modifier 以减轻主 body 类型推断负担。
private struct DocumentContentEventsModifier: ViewModifier {
    let content: String
    let contentVersion: Int
    let fileURL: URL?
    let isRenderedMode: Bool
    let scrollToLine: DocumentViewModel.SourceScrollRequest?
    let scrollTransfer: ScrollTransfer?
    let renderedCaptureRequest: UUID?
    let pageIsLoading: Bool
    let themeCSS: String
    let contentPadding: CGFloat
    let maxContentWidthFollowsWindow: Bool
    let searchQuery: String
    let searchCaseSensitive: Bool
    let searchWholeWord: Bool
    let searchCurrentIndex: Int
    let displayScale: CGFloat
    let diagramEngine: DiagramRenderEngine
    /// 按变更种类走渲染闸门：`.content` 仅 Rendered 请求；`.fileURL`/`.contentVersion`/
    /// `.displayScale` 始终请求（预热隐藏 WebView）；`.displayMode` 仅进入 Rendered 请求。
    let onRequestRenderIfNeeded: (WebViewRenderChange) -> Void
    let onScrollToLineChange: (DocumentViewModel.SourceScrollRequest?) -> Void
    let onScrollTransferChange: (ScrollTransfer?) -> Void
    let onRenderedCaptureRequest: () -> Void
    let onLoadingChange: (Bool) -> Void
    let onUpdateThemeCSS: (String) -> Void
    let onUpdateContentPadding: (CGFloat) -> Void
    let onUpdateMaxContentWidth: (Bool) -> Void
    let onUpdateSearchHighlight: () -> Void
    let onSetSearchCurrent: (Int) -> Void

    func body(content: Content) -> some View {
        // 分段约束 SwiftUI 类型推断，兼容 macOS 26 runner 的 Swift 编译器。
        let renderEvents = content
            // 纯内容变更：仅 Rendered 时请求渲染；Raw 编辑期闸门否决，隐藏 WebView 保持快照。
            .onChange(of: self.content) { _, _ in onRequestRenderIfNeeded(.content) }
            .onChange(of: contentVersion) { _, _ in onRequestRenderIfNeeded(.contentVersion) }
            .onChange(of: fileURL) { _, _ in
                onScrollTransferChange(nil)
                onRequestRenderIfNeeded(.fileURL)
            }
            // isRenderedMode false→true：请求一次最新快照；true→false：取消未完成的滚动交接。
            .onChange(of: isRenderedMode) { _, isRendered in
                if !isRendered {
                    onScrollTransferChange(nil)
                }
                onRequestRenderIfNeeded(.displayMode)
            }
        let scrollEvents = renderEvents
            .onChange(of: scrollToLine) { _, newValue in onScrollToLineChange(newValue) }
            .onChange(of: scrollTransfer) { _, newValue in onScrollTransferChange(newValue) }
            .onChange(of: renderedCaptureRequest) { _, _ in onRenderedCaptureRequest() }
            .onChange(of: pageIsLoading) { _, isLoading in onLoadingChange(isLoading) }
        let appearanceEvents = scrollEvents
            .onChange(of: themeCSS) { _, _ in onUpdateThemeCSS(themeCSS) }
            .onChange(of: contentPadding) { _, newValue in onUpdateContentPadding(newValue) }
            .onChange(of: maxContentWidthFollowsWindow) { _, newValue in onUpdateMaxContentWidth(newValue) }
        let searchEvents = appearanceEvents
            .onChange(of: searchQuery) { _, _ in onUpdateSearchHighlight() }
            .onChange(of: searchCaseSensitive) { _, _ in onUpdateSearchHighlight() }
            .onChange(of: searchWholeWord) { _, _ in onUpdateSearchHighlight() }
            .onChange(of: searchCurrentIndex) { _, newValue in onSetSearchCurrent(newValue) }
        return searchEvents
            // 屏幕倍率变化需重载注入对应缓存图标 CSS 变量，始终请求，与模式无关。
            .onChange(of: displayScale) { _, _ in onRequestRenderIfNeeded(.contentVersion) }
            .onChange(of: diagramEngine) { _, _ in onRequestRenderIfNeeded(.diagramEngine) }
    }
}
