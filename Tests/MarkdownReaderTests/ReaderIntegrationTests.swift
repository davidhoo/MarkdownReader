import XCTest
import WebKit
import SwiftUI
import MarkdownReaderKit
@testable import MarkdownReader

@MainActor
final class ReaderIntegrationTests: XCTestCase {
    @Observable @MainActor
    final class Reader {
        var text = "# Initial"
        var version = 1
        var page: WebPage?
        var rendered = true
        var query = ""
        var index = 0
        var heading: String?
        var visibleLine: SourceLine?
        var completed = 0
        var error: String?
        var transfer: ScrollTransfer?
        var acknowledged: UUID?
        let search = TextViewSearchRef()
    }

    private struct Host: View {
        @Bindable var reader: Reader
        var colors = ThemeColors.from(PresetThemes.defaultTheme(for: .light))
        var body: some View {
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
            WebViewMarkdownView(
                content: reader.text, fileURL: nil,
                resourceSearchPaths: [root.appendingPathComponent("Sources/MarkdownReader/Resources")],
                themeCSS: colors.cssCustomProperties + colors.codeHighlightCSS, isDark: false,
                searchQuery: reader.query, searchCurrentIndex: reader.index,
                isFindBarVisible: !reader.query.isEmpty, contentVersion: reader.version,
                onVisibleHeadingChanged: { reader.heading = $0?.title },
                onVisibleLineChanged: { reader.visibleLine = $0 },
                scrollTransfer: reader.transfer, onScrollTransferApplied: { reader.acknowledged = $0 },
                isRenderedMode: reader.rendered,
                onRenderGenerationCompleted: { _ in reader.completed += 1 },
                onRenderGenerationFailed: { _, reason in reader.error = reason },
                onScrollTransferFailed: { _ in reader.error = "transfer" },
                exportedPage: $reader.page
            )
        }
    }

    private func show(_ content: some View) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 800, height: 600),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: content.frame(width: 800, height: 600))
        window.orderBack(nil)
        return window
    }

    private func waitUntil(_ reader: Reader, _ condition: () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<200 {
            if reader.error != nil || condition() { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertNil(reader.error, line: line)
        XCTAssertTrue(condition(), line: line)
    }

    func testLatestDocumentScrollAndModeSwitch() async throws {
        let reader = Reader()
        let window = show(Host(reader: reader))
        defer { window.close() }
        try await waitUntil(reader) { reader.completed == 1 }
        let page = try XCTUnwrap(reader.page)
        reader.text = String(repeating: "旧的文档 `foo.bar()`\n\n", count: 5000)
        reader.version += 1
        try await Task.sleep(for: .milliseconds(25))
        reader.text = (1...100).map { "## Section \($0)\n\nBody \($0)" }.joined(separator: "\n\n")
        reader.version += 1
        try await waitUntil(reader) { reader.completed >= 2 && reader.page != nil }
        try await Task.sleep(for: .milliseconds(150))
        let heading = try await page.callJavaScript("return document.querySelector('h2')?.textContent")
        XCTAssertEqual(heading as? String, "Section 1")
        _ = try await page.callJavaScript("window.scrollTo(0,document.body.scrollHeight/2)")
        try await waitUntil(reader) { (reader.visibleLine?.oneBased ?? 0) > 100 && reader.heading != nil }
        let visible = try await page.callJavaScript("return MR.getVisibleHeading().title")
        XCTAssertEqual(reader.heading, visible as? String)

        reader.rendered = false
        try await Task.sleep(for: .milliseconds(100))
        let completed = reader.completed
        reader.text = "# Added\n\n" + reader.text
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(reader.completed, completed)
        reader.rendered = true
        let transfer = ScrollTransfer(id: UUID(), destination: .rendered, contentVersion: reader.version,
                                      anchor: .init(sourcePosition: 150, documentProgress: 0.4))
        reader.transfer = transfer
        try await waitUntil(reader) { reader.completed > completed && reader.acknowledged == transfer.id }
        let updated = try await page.callJavaScript("return document.querySelector('h1')?.textContent")
        XCTAssertEqual(updated as? String, "Added")
    }

    func testSearchNavigationAndClearDoNotChangeDOM() async throws {
        let reader = Reader()
        reader.text = "# Heading\n\nOne one one's `one`."
        let window = show(Host(reader: reader))
        defer { window.close() }
        try await waitUntil(reader) { reader.completed == 1 }
        let page = try XCTUnwrap(reader.page)
        let original = try await page.callJavaScript("return document.getElementById('mr-content').innerHTML")
        reader.query = "o"
        try await Task.sleep(for: .milliseconds(15))
        reader.query = "one"
        try await Task.sleep(for: .milliseconds(350))
        let count = try await page.callJavaScript("return CSS.highlights.get('mr-search')?.size")
        XCTAssertEqual(count as? Int, 4)
        reader.index = 1
        try await Task.sleep(for: .milliseconds(180))
        let offset = try await page.callJavaScript("return [...CSS.highlights.get('mr-current')][0].startOffset")
        XCTAssertEqual(offset as? Int, 4)
        let html = try await page.callJavaScript("return document.getElementById('mr-content').innerHTML")
        XCTAssertEqual(original as? String, html as? String)
        if let dir = ProcessInfo.processInfo.environment["MR_BENCHMARK_OUTPUT"] {
            let data = try await page.exported(as: .image(region: .rect(CGRect(x: 0, y: 0, width: 650, height: 210))))
            try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("search.png"))
        }
        reader.query = ""
        try await Task.sleep(for: .milliseconds(180))
        let cleared = try await page.callJavaScript("return !CSS.highlights.has('mr-search') && !CSS.highlights.has('mr-current')")
        XCTAssertEqual(cleared as? Bool, true)
        let whole = try await page.callJavaScript("return MR.highlightSearch('one',true,true,0)")
        XCTAssertEqual(whole as? Int, 3)
        _ = try await page.callJavaScript("MR.replaceContent('<p>Changed</p>')")
        let remaining = try await page.callJavaScript("return MR._searchHighlights.length")
        XCTAssertEqual(remaining as? Int, 0)
    }

    func testSearchRevealsMatchInsideWideCodeBlock() async throws {
        let reader = Reader()
        reader.text = "```\nleft " + String(repeating: "x", count: 300) + " right\n```"
        let window = show(Host(reader: reader))
        defer { window.close() }
        try await waitUntil(reader) { reader.completed == 1 }
        let page = try XCTUnwrap(reader.page)
        for term in ["right", "left"] {
            let visible = try await page.callJavaScript("""
                if (MR.highlightSearch(term, false, false, 0) !== 1) return false;
                const hit = MR._searchHighlights[0];
                const range = document.createRange();
                range.setStart(hit.startContainer, hit.startOffset);
                range.setEnd(hit.endContainer, hit.endOffset);
                const rect = range.getBoundingClientRect();
                const frame = document.querySelector('pre').getBoundingClientRect();
                return rect.left >= frame.left && rect.right <= frame.right;
                """, arguments: ["term": term])
            XCTAssertEqual(visible as? Bool, true, term)
        }
    }

    func testSourceTextRemainsVisibleAcrossAppearanceChanges() throws {
        let search = TextViewSearchRef()
        func editor(_ colors: ThemeColors) -> SyntaxHighlightedEditor {
            SyntaxHighlightedEditor(content: .constant("Plain text"), themeColors: colors,
                                    isActive: true, searchRef: search)
        }
        let host = NSHostingView(rootView: editor(.from(PresetThemes.defaultTheme(for: .light))))
        host.frame = NSRect(x: 0, y: 0, width: 700, height: 400)
        for scheme in [ThemeType.light, .dark, .light] {
            let colors = ThemeColors.from(PresetThemes.defaultTheme(for: scheme))
            host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            host.rootView = editor(colors)
            host.layoutSubtreeIfNeeded()
            let view = try XCTUnwrap(search.textView)
            XCTAssertEqual(view.string, "Plain text")
            let ink = try XCTUnwrap(view.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
            XCTAssertGreaterThan(ink.alphaComponent, 0.5)
            // Both modules expose color helpers. Resolve colors here explicitly so
            // the test remains independent of their overlapping extensions.
            func brightness(_ color: NSColor) throws -> CGFloat {
                let rgb = try XCTUnwrap(color.usingColorSpace(.sRGB))
                return 0.299 * rgb.redComponent + 0.587 * rgb.greenComponent + 0.114 * rgb.blueComponent
            }
            let foregroundBrightness = try brightness(ink)
            let backgroundBrightness = try brightness(NSColor(colors.surface))
            let contrast = abs(foregroundBrightness - backgroundBrightness)
            XCTAssertGreaterThan(contrast, 0.3)
        }
    }

    func testHiddenEditorDefersStylingUntilActive() async throws {
        let reader = Reader()
        let colors = ThemeColors.from(PresetThemes.defaultTheme(for: .light))
        let host = NSHostingView(rootView: SyntaxHighlightedEditor(
            content: .constant(reader.text), themeColors: colors, isActive: false, searchRef: reader.search))
        host.frame = NSRect(x: 0, y: 0, width: 700, height: 400)
        host.layoutSubtreeIfNeeded()
        let view = try XCTUnwrap(reader.search.textView)
        XCTAssertEqual(view.string, reader.text)
        XCTAssertTrue(view.needsHighlight)
        host.rootView = SyntaxHighlightedEditor(content: .constant(reader.text), themeColors: colors,
                                                isActive: true, searchRef: reader.search)
        host.layoutSubtreeIfNeeded()
        let font = view.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        XCTAssertTrue(NSFontManager.shared.traits(of: try XCTUnwrap(font)).contains(.boldFontMask))
    }
}
