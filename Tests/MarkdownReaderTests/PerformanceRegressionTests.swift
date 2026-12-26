import AppKit
import XCTest
import MarkdownReaderKit
@testable import MarkdownReader

@MainActor
final class PerformanceRegressionTests: TemporaryDirectoryTestCase {
    private let suite = "com.markdownreader.tests.perf.\(UUID())"

    private func makeDocument() -> DocumentViewModel {
        let settings = SettingsModel(defaults: UserDefaults(suiteName: suite)!,
                                     noteRecentDocument: { _ in }, clearSystemRecentDocuments: {})
        addTeardownBlock { [suite] in UserDefaults().removePersistentDomain(forName: suite) }
        return DocumentViewModel(settings: settings)
    }

    func testUTF16IndexTracksCharacterEditsAndEmptyLastLine() throws {
        let view = HighlightableTextView()
        view.string = "A🐱\r\n中\n"
        XCTAssertEqual(view.lineIndex.count, 3)
        XCTAssertEqual(view.lineIndex.offset(of: SourceLine(oneBased: 2)), 5)
        XCTAssertEqual(view.lineIndex.line(at: 4), .first)
        XCTAssertEqual(view.lineIndex.line(at: 7).oneBased, 3)
        let storage = try XCTUnwrap(view.textStorage)
        storage.replaceCharacters(in: NSRange(location: 5, length: 1), with: "\n")
        XCTAssertEqual(view.lineIndex.count, 4)
        storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: "")
        XCTAssertEqual(view.lineIndex.count, 1)
        XCTAssertNil(view.lineIndex.offset(of: SourceLine(oneBased: 2)))
    }

    func testCodeProtectionPreservesMixedSyntaxAndUnicode() async {
        let input = """
        # 🐱 标题

        ``a ` b`` and `:smile: $x$ ==mark==` and `🐱`

        ~~~swift
        let x = "$a$ :smile: ==hello=="
        ~~~

        ```text
        `example` and :smile:
        ```

        ==outside== and $x$
        """
        let html = MarkdownHTMLService.render(input).html
        XCTAssertTrue(html.contains("<code>a ` b</code>"))
        XCTAssertTrue(html.contains("<code>:smile: $x$ ==mark==</code>"))
        XCTAssertTrue(html.contains("<code>🐱</code>"))
        XCTAssertTrue(html.contains("$a$ :smile: ==hello=="))
        XCTAssertTrue(html.contains("`example` and :smile:"))
        XCTAssertTrue(html.contains("<mark>outside</mark>"))
        XCTAssertTrue(html.contains("language-math"))
        XCTAssertFalse(html.utf8.contains(0))
        let exported = await MarkdownHTMLService.renderForExport(input, baseURL: nil)
        XCTAssertEqual(exported.html, html)
        XCTAssertEqual(MarkdownHTMLService.renderWithInlineImages(input).html, html)
    }

    func testReadOnlyBrowsingDropsCleanSnapshotsAndEmptyManagers() async throws {
        let vm = makeDocument()
        let store = WindowUndoStore()
        vm.undoStore = store
        let first = try makeFile(named: "a.md", content: "# initial")
        await vm.loadFile(at: first)
        vm.switchDisplayMode(.raw)
        store.switchFile(to: first)
        for n in 0..<40 {
            let file = try makeFile(named: "d\(n).md", content: "# \(n)")
            await vm.loadFile(at: file)
            store.switchFile(to: file)
        }
        XCTAssertEqual(vm.cachedDocumentCount, 1)
        XCTAssertEqual(store.managerCount, 1)
        try "# latest".write(to: first, atomically: true, encoding: .utf8)
        await vm.loadFile(at: first)
        XCTAssertEqual(vm.content, "# latest")
        XCTAssertEqual(vm.displayMode, .raw)
        XCTAssertFalse(vm.hasAnyDirtyFile)
    }

    func testUnsavedSnapshotConflictAndUndoSurviveSwitching() async throws {
        let vm = makeDocument()
        let store = WindowUndoStore()
        vm.undoStore = store
        let first = try makeFile(named: "a.md", content: "# original")
        let second = try makeFile(named: "b.md", content: "# second")
        await vm.loadFile(at: first)
        store.switchFile(to: first)
        let manager = store.activeUndoManager
        manager.groupsByEvent = false
        manager.beginUndoGrouping()
        manager.registerUndo(withTarget: self) { _ in }
        manager.endUndoGrouping()
        vm.content = "# mine"
        await vm.loadFile(at: second)
        store.switchFile(to: second)
        XCTAssertTrue(vm.isFileDirty(at: first))
        XCTAssertTrue(vm.hasAnyDirtyFile)
        try "# theirs".write(to: first, atomically: true, encoding: .utf8)
        await vm.loadFile(at: first)
        store.switchFile(to: first)
        XCTAssertTrue(store.activeUndoManager === manager)
        XCTAssertTrue(manager.canUndo)
        XCTAssertEqual(vm.content, "# mine")
        XCTAssertTrue(vm.isDirty)
        XCTAssertTrue(vm.isFileModifiedExternally)
        XCTAssertEqual(vm.outlineItems.first?.title, "mine")
        await vm.reloadFromDisk()
        XCTAssertEqual(vm.content, "# theirs")
        XCTAssertFalse(vm.hasAnyDirtyFile)
        XCTAssertFalse(manager.canUndo)
    }

    func testEmptyDirtyContentSurvivesReselection() async throws {
        let vm = makeDocument()
        let url = try makeFile(named: "empty.md", content: "# title")
        await vm.loadFile(at: url)
        vm.content = ""
        await vm.loadFile(at: url)
        XCTAssertTrue(vm.isDirty)
        XCTAssertEqual(vm.content, "")
    }

    func testPendingSelectionDoesNotDiscardNewUntitledEdits() async throws {
        let vm = makeDocument()
        let next = try makeFile(named: "next.md", content: "# next")
        let temp = try XCTUnwrap(vm.createUntitledFile())
        defer { vm.clearDocument() }
        vm.content = "new edit"
        await vm.loadFile(at: next)
        XCTAssertEqual(vm.currentFileURL, temp)
        XCTAssertEqual(vm.content, "new edit")
        XCTAssertTrue(vm.isDirty)
        vm.content = ""
        await vm.loadFile(at: next)
        XCTAssertEqual(vm.currentFileURL, next)
        XCTAssertFalse(vm.isUntitled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: temp.path))
    }

    func testSwitchPreservesRedoOnlyManager() throws {
        let store = WindowUndoStore()
        let url = try makeFile(named: "redo.md")
        store.switchFile(to: url)
        let manager = store.activeUndoManager
        manager.groupsByEvent = false
        manager.beginUndoGrouping()
        manager.registerUndo(withTarget: self) { target in
            manager.registerUndo(withTarget: target) { _ in }
        }
        manager.endUndoGrouping()
        manager.undo()
        XCTAssertFalse(manager.canUndo)
        XCTAssertTrue(manager.canRedo)
        store.switchFile(to: try makeFile(named: "other.md"))
        store.switchFile(to: url)
        XCTAssertTrue(store.activeUndoManager === manager)
        XCTAssertTrue(manager.canRedo)
        manager.removeAllActions()
    }

    func testTxtDetectionUsesDisplayedContents() async throws {
        let vm = makeDocument()
        let plain = try makeFile(named: "plain.txt", content: "hello 🐱")
        let formatted = try makeFile(named: "markdown.TXT", content: "# Title\n\ntext")
        await vm.loadFile(at: plain)
        XCTAssertEqual(vm.content, "hello 🐱")
        XCTAssertTrue(vm.isPlainTextMode)
        vm.switchDisplayMode(.rendered)
        XCTAssertEqual(vm.displayMode, .raw)
        await vm.loadFile(at: formatted)
        XCTAssertFalse(vm.isPlainTextMode)
        XCTAssertEqual(vm.outlineItems.first?.title, "Title")
        XCTAssertEqual(vm.content, "# Title\n\ntext")
    }

    func testOnlyContentWritesSkipTreeRefresh() {
        let modified = UInt32(kFSEventStreamEventFlagItemModified | kFSEventStreamEventFlagItemIsFile)
        let filter = FileSystemWatcher.Filter.directoryTree
        XCTAssertFalse(filter.accepts(path: "/a.md", flags: modified))
        for extra in [kFSEventStreamEventFlagItemCreated, kFSEventStreamEventFlagItemRemoved,
                      kFSEventStreamEventFlagItemRenamed, kFSEventStreamEventFlagMustScanSubDirs] {
            XCTAssertTrue(filter.accepts(path: "/a.md", flags: modified | UInt32(extra)))
        }
        let file = FileSystemWatcher.Filter.document(URL(fileURLWithPath: "/tmp/a.md"))
        XCTAssertFalse(file.accepts(path: "/private/tmp/b.md", flags: modified))
        XCTAssertTrue(file.accepts(path: "/private/tmp/a.md", flags: modified))
        XCTAssertTrue(file.accepts(path: "/tmp", flags: UInt32(kFSEventStreamEventFlagUserDropped)))
    }

    func testExternalChangesRefreshCleanDocumentButKeepEdits() async throws {
        let vm = makeDocument()
        let file = try makeFile(named: "watch.md", content: "# initial")
        await vm.loadFile(at: file)
        defer { vm.clearDocument() }
        try "# updated".write(to: file, atomically: true, encoding: .utf8)
        for _ in 0..<80 {
            if vm.content == "# updated" { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(vm.content, "# updated")
        vm.content = "# local"
        try makeFile(named: "unrelated.md", content: "# unrelated")
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertFalse(vm.isFileModifiedExternally)
        try "# changed".write(to: file, atomically: false, encoding: .utf8)
        for _ in 0..<80 {
            if vm.isFileModifiedExternally { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(vm.isFileModifiedExternally)
        XCTAssertEqual(vm.content, "# local")
    }
}
