import XCTest
@testable import MarkdownReader

@MainActor
final class DirectoryPerformanceTests: TemporaryDirectoryTestCase {
    func testDirectoryLoadAndPalette() async throws {
        let large = ProcessInfo.processInfo.environment["MR_BENCHMARK"] == "1"
        let count = large ? 100 : 5
        let defaultsID = "com.markdownreader.tests.performance.\(UUID())"
        let defaults = UserDefaults(suiteName: defaultsID)!
        defer { defaults.removePersistentDomain(forName: defaultsID) }
        let tree = FileTreeViewModel(settings: SettingsModel(
            defaults: defaults, noteRecentDocument: { _ in }, clearSystemRecentDocuments: {}
        ))
        defer { tree.clearDirectory() }
        let palette = CommandPaletteViewModel()
        palette.fileTreeViewModel = tree
        for ext in ["js", "md"] {
            let root = try makeDirectory(named: ext)
            for i in 0..<count {
                let folder = root.appendingPathComponent(String(i))
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                for j in 0..<count {
                    let file = folder.appendingPathComponent("Item\(j).\(ext)")
                    XCTAssertTrue(FileManager.default.createFile(atPath: file.path, contents: nil))
                }
            }
            for _ in 0..<(large ? 3 : 1) {
                let start = CFAbsoluteTimeGetCurrent()
                await tree.loadDirectory(root)
                let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000
                XCTAssertEqual(tree.isEmptyDirectory, ext == "js")
                XCTAssertEqual(tree.nodes.first?.children?.count, count)
                palette.show()
                let searchStart = CFAbsoluteTimeGetCurrent()
                palette.searchText = "i"
                palette.handleSearchTextChanged()
                let search = (CFAbsoluteTimeGetCurrent() - searchStart) * 1000
                XCTAssertEqual(palette.filteredItems.count, ext == "md" ? 20 : 0)
                if large { print("BENCH directory \(ext) load=\(elapsed) palette=\(search)") }
                palette.hide()
            }
        }
    }
}
