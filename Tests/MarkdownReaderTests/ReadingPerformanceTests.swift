import XCTest
import WebKit
import SwiftUI
import MarkdownReaderKit
@testable import MarkdownReader

/// Release 对比用例。设置 MR_BENCHMARK=1 启用大样本，常规回归只验证小样本。
@MainActor
final class ReadingPerformanceTests: XCTestCase {
    private let large = ProcessInfo.processInfo.environment["MR_BENCHMARK"] == "1"
    private let paragraph = "这是一个文档性能测试段落，包含中文、英文和一些数字。 Quick brown fox 1234567890. "
    private var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }
    private var document: String {
        String(repeating: "## 标题 123\n\n" + paragraph + "\n\n", count: large ? 3900 : 20)
    }

    func testRenderSamples() throws {
        var samples = [("mixed", String(repeating: paragraph + "Use `foo.bar()` 🐱\n\n```swift\nlet a = 2\n```\n\n", count: large ? 300 : 3))]
        if large {
            for file in ["README.md", "CHANGELOG.md"] {
                samples.append((file, try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)))
            }
            for n in [400, 800, 1600] {
                samples.append(("inline\(n)", String(repeating: paragraph + "Use `foo.bar()` in text.\n\n", count: n)))
            }
            samples.append(("plain", String(repeating: paragraph + "Use [foo.bar()] in text.\n\n", count: 800)))
        }
        for (name, text) in samples {
            var times = [Double]()
            var html = ""
            for _ in 0..<(large ? 3 : 1) {
                let start = CFAbsoluteTimeGetCurrent()
                let result = MarkdownHTMLService.render(text)
                times.append(1000 * (CFAbsoluteTimeGetCurrent() - start))
                if !html.isEmpty { XCTAssertTrue(html.utf8.elementsEqual(result.html.utf8)) }
                html = result.html
            }
            XCTAssertFalse(html.isEmpty)
            if name == "mixed" {
                XCTAssertTrue(html.contains("<code>foo.bar()</code>"))
                XCTAssertTrue(html.contains("language-swift"))
            }
            if large {
                print("BENCH render \(name) bytes=\(text.utf8.count) ms=\(times)")
                if let directory = ProcessInfo.processInfo.environment["MR_BENCHMARK_OUTPUT"] {
                    try Data(html.utf8).write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".html"))
                }
            }
        }
    }

    func testGutterRedraw() {
        let view = HighlightableTextView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        let scroll = LineNumberScrollView(frame: view.frame)
        scroll.hasVerticalScroller = true
        view.isRichText = false
        view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.textContainer?.widthTracksTextView = true
        scroll.documentView = view
        view.string = document
        scroll.configureLineNumberGutter(showLineNumbers: true, textView: view, labelColor: .gray,
            labelFont: .monospacedSystemFont(ofSize: 12, weight: .regular), backgroundColor: .white, contentPadding: 20)
        view.layoutManager!.ensureLayout(for: view.textContainer!)
        let height = view.layoutManager!.usedRect(for: view.textContainer!).height
        view.setFrameSize(NSSize(width: 900, height: height + 100))
        for position in [0.0, 0.5, 0.95] {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: (height - 700) * position))
            var times = [Double]()
            for _ in 0..<(large ? 7 : 1) {
                let start = CFAbsoluteTimeGetCurrent()
                autoreleasepool { scroll.reflectScrolledClipView(scroll.contentView) }
                times.append(1000 * (CFAbsoluteTimeGetCurrent() - start))
            }
            XCTAssertNotNil(scroll.lineNumberGutterLayer?.contents)
            if large { print("BENCH gutter \(position) height=\(height) median=\(times.sorted()[3])") }
        }
    }

    func testWebSearch() async throws {
        var configuration = WebPage.Configuration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.urlSchemeHandlers[URLScheme("mr")!] = MarkdownURLSchemeHandler(
            baseURL: nil, resourceSearchPaths: [root.appendingPathComponent("Sources/MarkdownReader/Resources")])
        let page = WebPage(configuration: configuration)
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 800, height: 600),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: WebView(page))
        window.orderBack(nil)
        defer { window.close() }
        let colors = ThemeColors.from(PresetThemes.defaultTheme(for: .light))
        let html = MarkdownHTMLService.buildFullHTML(content: document,
            themeCSS: colors.cssCustomProperties + colors.codeHighlightCSS, contentPadding: 20,
            baseURL: nil, isDark: false, runtimeRequirements: .init(requiresMermaid: false, requiresKaTeX: false))
        _ = page.load(html: html, baseURL: URL(string: "about:blank")!)
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(50))
            if !page.isLoading, try await page.callJavaScript("return !!window.MR") as? Bool == true { break }
        }
        let start = CFAbsoluteTimeGetCurrent()
        let count = try await page.callJavaScript("return MR.highlightSearch('文',false,false,0)")
        let highlight = 1000 * (CFAbsoluteTimeGetCurrent() - start)
        XCTAssertEqual(count as? Int, large ? 11700 : 60)
        if large { try await Task.sleep(for: .milliseconds(500)) }
        let clearStart = CFAbsoluteTimeGetCurrent()
        _ = try await page.callJavaScript("MR.clearSearchHighlight()")
        let clear = 1000 * (CFAbsoluteTimeGetCurrent() - clearStart)
        if large { print("BENCH web highlight=\(highlight) clear=\(clear)") }
    }
}
