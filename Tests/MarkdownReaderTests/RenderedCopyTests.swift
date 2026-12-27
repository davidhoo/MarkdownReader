import MarkdownReaderKit
import WebKit
import XCTest

@MainActor
final class RenderedCopyTests: XCTestCase {
    // 在 WebKit 中运行真实样式表与脚本。合成 copy 事件不读写用户剪贴板。
    private func makePage() async throws -> WKWebView {
        let resources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/MarkdownReader/Resources")
        let css = try String(contentsOf: resources.appendingPathComponent("css/markdown.css"), encoding: .utf8)
        let script = try String(contentsOf: resources.appendingPathComponent("js/markdown-reader.js"), encoding: .utf8)
        let body = MarkdownHTMLService.render("""
        ## Heading

        | Item | Amount |
        | :--- | ---: |
        | Alpha | 10 |
        | Beta | 20 |

        End
        """).html
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        _ = try await webView.callAsyncJavaScript("""
            document.open();
            document.write('<!DOCTYPE html><html><head></head><body></body></html>');
            document.close();
            document.head.innerHTML = '<style>' + css + '</style>';
            document.body.innerHTML = '<div class="markdown-preview" data-base-url="private">' +
              '<div id="mr-content">' + body + '</div></div><button>Copy</button>';
            window.contentRoot = document.getElementById('mr-content');
            window.copy = () => document.body.dispatchEvent(new Event('copy', {bubbles:true, cancelable:true}));
            \(script)
            """, arguments: ["body": body, "css": css + """
            :root { --ink: #112233; --surface: #ffffff; --border: #556677;
              --bg-elevated: #aabbcc; --bg-subtle: #ddeeff; --content-padding: 20px;
              --content-max-width: 640px; }
            """], in: nil, contentWorld: .page)
        return webView
    }

    func testRenderedTableCarriesThemeAndReadingWidthWithoutChangingPage() async throws {
        let webView = try await makePage()
        let result = try await webView.callAsyncJavaScript("""
            const table = contentRoot.querySelector('table');
            table.style.marginTop = '2px';
            const original = document.body.innerHTML;
            const selection = getSelection();
            selection.selectAllChildren(document.body);
            const before = selection.toString();
            const nativeCopy = copy();
            const cell = table.rows[2].cells[1].style;
            const snapshot = {
              nativeCopy, inside: contentRoot.contains(selection.focusNode),
              header: table.rows[0].cells[0].style.backgroundColor,
              stripe: cell.backgroundColor, border: cell.borderTopColor, lineHeight: cell.lineHeight,
              minWidth: table.style.minWidth, maxWidth: table.style.maxWidth,
              paragraphWidth: contentRoot.querySelector('p').style.maxWidth
            };
            await new Promise(resolve => setTimeout(resolve, 10));
            return {...snapshot, restored: document.body.innerHTML === original, sameSelection: selection.toString() === before};
            """, arguments: [:], in: nil, contentWorld: .page)
        let values = try XCTUnwrap(result as? [String: Any])
        XCTAssertEqual(values["nativeCopy"] as? Bool, true)
        XCTAssertEqual(values["inside"] as? Bool, true)
        XCTAssertEqual(values["header"] as? String, "rgb(170, 187, 204)")
        XCTAssertEqual(values["stripe"] as? String, "rgb(221, 238, 255)")
        XCTAssertEqual(values["border"] as? String, "rgb(85, 102, 119)")
        XCTAssertEqual(values["lineHeight"] as? String, "25.6px")
        XCTAssertEqual(values["minWidth"] as? String, "min(100%, 600px)")
        XCTAssertEqual(values["maxWidth"] as? String, "min(100%, 600px)")
        XCTAssertEqual(values["paragraphWidth"] as? String, "600px")
        XCTAssertEqual(values["restored"] as? Bool, true)
        XCTAssertEqual(values["sameSelection"] as? Bool, true)
    }

    func testPartialSelectionAndRawCopyStayScoped() async throws {
        let webView = try await makePage()
        let result = try await webView.callAsyncJavaScript("""
            const selection = getSelection();
            const table = contentRoot.querySelector('table');
            selection.selectAllChildren(table);
            const before = selection.toString();
            copy();
            const scoped = selection.toString() === before && !!table.style.maxWidth &&
              !contentRoot.querySelector('p').hasAttribute('style');
            await new Promise(resolve => setTimeout(resolve, 10));
            const textarea = document.createElement('textarea');
            document.body.append(textarea);
            textarea.dispatchEvent(new Event('copy', {bubbles:true}));
            return scoped && !table.hasAttribute('style') && selection.toString() === before;
            """, arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(result as? Bool, true)
    }
}
