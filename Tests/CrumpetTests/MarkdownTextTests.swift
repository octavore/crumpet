#if canImport(AppKit)
  import AppKit
  import SwiftUI
  import XCTest

  @testable import Crumpet

  /// Exercises `MarkdownText` inside a hosting view.
  @MainActor
  final class MarkdownTextTests: XCTestCase {
    private let message =
      "Some **bold** words that wrap onto several lines when the view is narrow."

    private func size(of view: some View, width: CGFloat) -> CGSize {
      let host = NSHostingView(rootView: view.frame(width: width))
      return host.fittingSize
    }

    func testViewWrapsToTheProposedWidthAndGrowsTaller() {
      let wide = size(of: MarkdownText(message), width: 600)
      let narrow = size(of: MarkdownText(message), width: 120)
      XCTAssertEqual(wide.width, 600, accuracy: 0.5)
      XCTAssertEqual(narrow.width, 120, accuracy: 0.5)
      XCTAssertGreaterThan(narrow.height, wide.height * 2)
    }

    func testViewTakesNoPadding() {
      let one = size(of: MarkdownText("x"), width: 300)
      let font = EditorStyle().bodyFont
      let line = (font.ascender - font.descender + font.leading) * 1.25
      XCTAssertEqual(one.height, line, accuracy: 4)
    }

    func testLongerStringIsTaller() {
      let short = size(of: MarkdownText("one"), width: 200)
      let long = size(of: MarkdownText("one\n\ntwo\n\nthree"), width: 200)
      XCTAssertGreaterThan(long.height, short.height)
    }

    func testFontSizeModifierChangesTheHeight() {
      let small = size(of: MarkdownText("text").editorFontSize(12), width: 200)
      let large = size(of: MarkdownText("text").editorFontSize(30), width: 200)
      XCTAssertGreaterThan(large.height, small.height)
    }
  }
#endif
