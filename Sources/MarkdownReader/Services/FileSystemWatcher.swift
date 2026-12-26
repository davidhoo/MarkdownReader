import Foundation

/// 文件系统监控服务，使用 FSEventStream 实时监控目录变化
/// 当目录中发生文件创建、删除、重命名等变化时，通过回调通知
/// 所有回调均在主线程执行，确保与 @MainActor 安全交互
final class FileSystemWatcher: @unchecked Sendable {

    enum Filter: Equatable {
        case all
        case directoryTree
        case document(URL)

        func accepts(path: String, flags: FSEventStreamEventFlags) -> Bool {
            // 丢事件、根目录变化等情况必须回退到完整检查。
            let rescan = UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped |
                                kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagRootChanged |
                                kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount)
            if flags & rescan != 0 { return true }
            switch self {
            case .all:
                return true
            case .directoryTree:
                // 文件内容变化不改变树。创建、删除、重命名、隐藏属性和链接改指都保留。
                let structure = UInt32(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved |
                                       kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemInodeMetaMod |
                                       kFSEventStreamEventFlagItemXattrMod | kFSEventStreamEventFlagItemIsSymlink)
                return flags & structure != 0 || flags & UInt32(kFSEventStreamEventFlagItemModified) == 0
            case .document(let target):
                // 目录变动可能移动上级路径。文件使用路径末段兼容 /private、大小写和目录链接。
                if flags & UInt32(kFSEventStreamEventFlagItemIsDir) != 0 { return true }
                return (path as NSString).lastPathComponent.caseInsensitiveCompare(target.lastPathComponent) == .orderedSame
            }
        }
    }

    private var filter: Filter = .all

    /// 变化回调
    private var onChange: (@Sendable () -> Void)?

    /// FSEventStream 引用
    private var stream: FSEventStreamRef?

    /// 防抖定时器
    private var debounceWorkItem: DispatchWorkItem?

    /// 防抖间隔（秒）
    private let debounceInterval: TimeInterval

    /// 当前正在监控的目录集合。一个 stream 同时覆盖根目录与外部链接目标。
    private(set) var watchedURLs: Set<URL> = []

    /// 是否已失效（防止 stopWatching 后残余回调访问实例）
    private var isInvalidated = false

    init(debounceInterval: TimeInterval = 0.3) {
        self.debounceInterval = debounceInterval
    }

    deinit {
        stopWatching()
    }

    /// 开始监控指定目录（递归监控所有子目录）
    /// - Parameters:
    ///   - url: 要监控的目录 URL
    ///   - onChange: 检测到变化时的回调（在主线程执行）
    func startWatching(url: URL, onChange: @escaping @Sendable () -> Void) {
        startWatching(urls: [url], onChange: onChange)
    }

    func startWatching(urls: [URL], filter: Filter = .all, onChange: @escaping @Sendable () -> Void) {
        let urls = Set(urls.map { $0.standardizedFileURL })
        // 刷新未改变监控范围时保留 stream，避免重复重建和取消待处理事件。
        if stream != nil, watchedURLs == urls, self.filter == filter {
            self.onChange = onChange
            return
        }

        stopWatching()
        guard !urls.isEmpty else { return }

        self.onChange = onChange
        self.filter = filter
        self.watchedURLs = urls
        self.isInvalidated = false

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let pathsToWatch = urls.map(\.path).sorted() as CFArray

        // kFSEventStreamCreateFlagFileEvents: 接收文件级事件（创建、删除、重命名等）
        // kFSEventStreamCreateFlagUseCFTypes: 事件路径使用 CF 类型
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            { streamRef, clientCallBackInfo, numEvents, eventPaths, eventFlags, eventIds in
                guard let info = clientCallBackInfo else { return }
                let watcher = Unmanaged<FileSystemWatcher>.fromOpaque(info).takeUnretainedValue()
                // 防止 stopWatching 后残余回调访问已失效的实例
                guard !watcher.isInvalidated, watcher.stream == streamRef else { return }
                let paths = Unmanaged<NSArray>.fromOpaque(eventPaths).takeUnretainedValue()
                for i in 0..<numEvents {
                    guard let path = paths[i] as? String else { watcher.handleEvent(); return }
                    if watcher.filter.accepts(path: path, flags: eventFlags[i]) {
                        watcher.handleEvent()
                        return
                    }
                }
            },
            &context,
            pathsToWatch,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0,
            UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes)
        ) else {
            self.watchedURLs = []
            return
        }

        self.stream = stream

        // 在主队列上调度，确保回调在主线程执行
        FSEventStreamSetDispatchQueue(stream, DispatchQueue.main)
        FSEventStreamStart(stream)
    }

    /// 停止监控
    func stopWatching() {
        // 先标记失效，防止 FSEventStreamStop 后的残余回调访问实例
        isInvalidated = true

        if let stream = stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }

        debounceWorkItem?.cancel()
        debounceWorkItem = nil
        onChange = nil
        watchedURLs = []
    }

    /// 处理文件系统事件（防抖：连续变化合并为一次刷新）
    private func handleEvent() {
        // 取消之前的防抖定时器
        debounceWorkItem?.cancel()

        // 创建新的防抖定时器，在 debounceInterval 后执行回调
        let workItem = DispatchWorkItem { [weak self] in
            self?.onChange?()
        }
        debounceWorkItem = workItem

        DispatchQueue.main.asyncAfter(deadline: .now() + debounceInterval, execute: workItem)
    }
}
