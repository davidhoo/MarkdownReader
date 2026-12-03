import AppKit
import MarkdownReaderKit
import XCTest
@testable import MarkdownReader

@MainActor
final class SidebarCopyFileTests: TemporaryDirectoryTestCase {

    private func makeIsolatedPasteboard() -> NSPasteboard {
        NSPasteboard.withUniqueName()
    }

    // MARK: - 本地化

    func testCopyFileMenuLabelIsLocalizedAcrossAllLanguages() {
        let key = L10n.Key.contextMenuCopyFile
        for language in Language.allCases {
            let text = L10n.tr(key, language: language)
            XCTAssertFalse(text.isEmpty, "\(language) 缺少 contextMenuCopyFile 文本")
            XCTAssertNotEqual(text, key.rawValue, "\(language) 缺少 contextMenuCopyFile 翻译")
        }
        XCTAssertEqual(L10n.tr(key, language: .en), "Copy File")
        XCTAssertEqual(L10n.tr(key, language: .zhCN), "复制文件")
        XCTAssertEqual(L10n.tr(key, language: .zhTW), "複製檔案")
    }

    // MARK: - 剪贴板写入行为

    func testCopyFileWritesFinderCompatibleFileURLAndFilenames() throws {
        let fileURL = try makeFile(named: "readme.md", content: "# Hello")
        let viewModel = FileTreeViewModel()
        let pasteboard = makeIsolatedPasteboard()
        defer { pasteboard.releaseGlobally() }

        let succeeded = viewModel.copyFileToPasteboard(fileURL, pasteboard: pasteboard)
        XCTAssertTrue(succeeded)

        let readURLs = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]
        XCTAssertEqual(readURLs, [fileURL.standardizedFileURL])

        let filenames = pasteboard.propertyList(
            forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")
        ) as? [String]
        XCTAssertEqual(filenames, [fileURL.standardizedFileURL.path])

        // 应写入文件对象而非纯文本路径，避免邮件或富文本编辑器误粘贴为文字
        XCTAssertNil(pasteboard.string(forType: .string))
    }

    func testCopyFileClearsPreviousPasteboardContents() throws {
        let fileURL = try makeFile(named: "attachment.md", content: "# Attachment")
        let viewModel = FileTreeViewModel()
        let pasteboard = makeIsolatedPasteboard()
        defer { pasteboard.releaseGlobally() }

        pasteboard.clearContents()
        pasteboard.setString("/some/old/path.md", forType: .string)

        let succeeded = viewModel.copyFileToPasteboard(fileURL, pasteboard: pasteboard)
        XCTAssertTrue(succeeded)
        XCTAssertNil(pasteboard.string(forType: .string))

        let readURLs = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]
        XCTAssertEqual(readURLs, [fileURL.standardizedFileURL])
    }

    func testCopyFilePreservesUnicodeSpacesAndSpecialCharacters() throws {
        let subdir = try makeDirectory(named: "测试 目录 #1")
        let fileURL = try makeFile(named: "笔记 100% #draft.md", in: subdir, content: "# Draft")
        let viewModel = FileTreeViewModel()
        let pasteboard = makeIsolatedPasteboard()
        defer { pasteboard.releaseGlobally() }

        let succeeded = viewModel.copyFileToPasteboard(fileURL, pasteboard: pasteboard)
        XCTAssertTrue(succeeded)

        let readURLs = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]
        XCTAssertEqual(readURLs?.first?.path, fileURL.path)

        let filenames = pasteboard.propertyList(
            forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")
        ) as? [String]
        XCTAssertEqual(filenames, [fileURL.path])
    }

    func testCopyFileAcceptsSymbolicLinkToFile() throws {
        let targetURL = try makeFile(named: "target.md", content: "# Target")
        let linkURL = temporaryDirectory!.appendingPathComponent("alias.md")
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: targetURL)

        let viewModel = FileTreeViewModel()
        let pasteboard = makeIsolatedPasteboard()
        defer { pasteboard.releaseGlobally() }

        let succeeded = viewModel.copyFileToPasteboard(linkURL, pasteboard: pasteboard)
        XCTAssertTrue(succeeded)

        let readURLs = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]
        XCTAssertEqual(readURLs, [linkURL.standardizedFileURL])
    }

    func testCopyFileRejectsMissingOrNonFileURLWithoutClearingPasteboard() {
        let viewModel = FileTreeViewModel()
        let pasteboard = makeIsolatedPasteboard()
        defer { pasteboard.releaseGlobally() }

        pasteboard.clearContents()
        pasteboard.setString("preserve-me", forType: .string)

        let missingURL = temporaryDirectory!.appendingPathComponent("does-not-exist.md")
        XCTAssertFalse(viewModel.copyFileToPasteboard(missingURL, pasteboard: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), "preserve-me")

        let remoteURL = URL(string: "https://example.com/file.md")!
        XCTAssertFalse(viewModel.copyFileToPasteboard(remoteURL, pasteboard: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), "preserve-me")
    }
}
