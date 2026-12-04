import SwiftUI
import XCTest

@testable import Crumpet

#if canImport(AppKit)
  import AppKit

  /// Hosts `MarkdownText` in a window to check that a loaded picture replaces
  /// the image source text.
  @MainActor
  final class ReadOnlyImageTests: XCTestCase {
    private func textView(in view: NSView) -> NSTextView? {
      if let textView = view as? NSTextView { return textView }
      for subview in view.subviews {
        if let textView = textView(in: subview) { return textView }
      }
      return nil
    }

    func testLoadedImageReplacesSourceInHostedView() async throws {
      let png = Data(
        base64Encoded:
          "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
      )!
      let host = NSHostingView(
        rootView: ScrollView {
          MarkdownText("# Images\n\n![](https://example.com/a.png)\n\nAfter")
            .imageProvider { _ in png }
        })
      let window = NSWindow(
        contentRect: CGRect(x: 0, y: 0, width: 500, height: 500), styleMask: [.titled],
        backing: .buffered, defer: false)
      window.contentView = host

      var text = ""
      for _ in 0..<50 {
        try await Task.sleep(nanoseconds: 100_000_000)
        host.layoutSubtreeIfNeeded()
        text = textView(in: host)?.string ?? ""
        if text.contains("\u{FFFC}") { break }
      }
      XCTAssertTrue(text.contains("\u{FFFC}"), "text was: \(text)")
      XCTAssertFalse(text.contains("example.com"))
    }
  }
#endif
