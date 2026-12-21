import SwiftUI
import XCTest

@testable import Crumpet

#if canImport(UIKit)
  import UIKit
#elseif canImport(AppKit)
  import AppKit
#endif

/// Exercises `MarkdownRenderer` and its read-only output.
@MainActor
final class MarkdownRendererTests: XCTestCase {
  private let scheme = EditorColorScheme(
    text: .white, code: .gray,
    syntax: .init(
      keyword: .red, string: .green, number: .blue, comment: .yellow, function: .orange,
      property: .purple))

  private func render(
    _ markdown: String, settings: EditorSettings = EditorSettings()
  ) -> NSAttributedString {
    MarkdownRenderer(typography: settings, colors: scheme).attributedString(from: markdown)
  }

  private func font(_ string: NSAttributedString, at location: Int) -> PlatformFont {
    string.attribute(.font, at: location, effectiveRange: nil) as! PlatformFont
  }

  private func location(of needle: String, in string: NSAttributedString) -> Int {
    let range = (string.string as NSString).range(of: needle)
    XCTAssertNotEqual(range.location, NSNotFound, "\(needle) not found")
    return range.location
  }

  func testBoldAndItalicMarkersAreRemoved() {
    let output = render("**bold** and *italic* and `code`")
    XCTAssertEqual(output.string, "bold and italic and code")
    XCTAssertTrue(font(output, at: location(of: "bold", in: output)).traits.contains(.boldTrait))
    XCTAssertTrue(
      font(output, at: location(of: "italic", in: output)).traits.contains(.italicTrait))
    XCTAssertTrue(
      font(output, at: location(of: "code", in: output)).fontDescriptor.symbolicTraits
        .contains(.monoSpace))
  }

  func testHeadingPrefixIsRemoved() {
    let output = render("# Title\n\nBody")
    XCTAssertEqual(output.string, "Title\n\nBody")
    XCTAssertGreaterThan(
      font(output, at: 0).pointSize, font(output, at: location(of: "Body", in: output)).pointSize)
  }

  func testNestedListShowsTheBulletGlyphAndIndents() {
    let output = render(
      "- one\n  - two\n- three", settings: EditorSettings(listBullet: .disc))
    XCTAssertEqual(output.string, "\u{2022} one\n  \u{2022} two\n\u{2022} three")

    func headIndent(_ needle: String) -> CGFloat {
      let style = output.attribute(
        .paragraphStyle, at: location(of: needle, in: output), effectiveRange: nil)
      return (style as! NSParagraphStyle).headIndent
    }
    XCTAssertGreaterThan(headIndent("two"), headIndent("one"))
    XCTAssertEqual(headIndent("one"), headIndent("three"), accuracy: 0.01)
  }

  func testBulletsStayAsTypedWithoutAStyle() {
    XCTAssertEqual(render("* one\n+ two").string, "* one\n+ two")
  }

  func testFenceLinesAreRemoved() {
    XCTAssertEqual(render("before\n\n```json\n{}\n```\n\nafter").string, "before\n\n{}\n\nafter")
    XCTAssertEqual(render("~~~\ncode\n~~~").string, "code\n")
    // A fence still being streamed has no closing line yet.
    XCTAssertEqual(render("```swift\nlet x = 1").string, "let x = 1")
  }

  func testFencedJSONBlockKeepsItsCodeAndColors() {
    let output = render("```json\n{\"name\": \"x\", \"n\": 42}\n```\n")
    XCTAssertEqual(output.string, "{\"name\": \"x\", \"n\": 42}\n")
    let key = location(of: "\"name\"", in: output)
    XCTAssertEqual(
      output.attribute(.foregroundColor, at: key, effectiveRange: nil) as? PlatformColor,
      PlatformColor(.purple))
    XCTAssertTrue(font(output, at: key).fontDescriptor.symbolicTraits.contains(.monoSpace))
  }

  func testLinkKeepsItsTextAndIsTappable() {
    let output = render("See [the docs](https://example.com/a \"title\") now")
    XCTAssertEqual(output.string, "See the docs now")
    let at = location(of: "the docs", in: output)
    XCTAssertEqual(
      output.attribute(.link, at: at, effectiveRange: nil) as? URL,
      URL(string: "https://example.com/a"))
    XCTAssertNil(output.attribute(.link, at: 0, effectiveRange: nil))
  }

  func testAutolinkIsTappable() {
    let output = render("<https://example.com>")
    XCTAssertEqual(
      output.attribute(.link, at: 1, effectiveRange: nil) as? URL,
      URL(string: "https://example.com"))
  }

  func testImageShowsAsSource() {
    let image = "![alt](a.png)"
    XCTAssertEqual(render(image).string, image)
  }

  /// Layout manager of `string` laid out `width` wide in the `MarkdownText`
  /// stack.
  private func layOut(_ string: NSAttributedString, width: CGFloat) -> NSLayoutManager {
    let storage = NSTextStorage(attributedString: string)
    let manager = TableTextLayoutManager()
    storage.addLayoutManager(manager)
    let container = TableTextContainer(size: CGSize(width: width, height: 1e7))
    container.lineFragmentPadding = 0
    manager.addTextContainer(container)
    manager.ensureLayout(for: container)
    // A text storage retains its layout managers, not the reverse.
    storages.append(storage)
    return manager
  }

  /// Text storages of `layOut(_:width:)`, kept alive for the test.
  private var storages: [NSTextStorage] = []

  private func lineRect(_ manager: NSLayoutManager, at location: Int) -> CGRect {
    manager.lineFragmentRect(
      forGlyphAt: manager.glyphIndexForCharacter(at: location), effectiveRange: nil)
  }

  func testTableBecomesCellText() {
    let output = render("intro\n\n| a | **b** |\n| - | --: |\n| 1 | [2](https://x.y) |\n\noutro")
    XCTAssertEqual(output.string, "intro\n\na\nb\n1\n2\n\noutro")
    XCTAssertTrue(font(output, at: location(of: "b", in: output)).traits.contains(.boldTrait))
    let two = location(of: "2", in: output)
    let paragraph = output.attribute(.paragraphStyle, at: two, effectiveRange: nil)
    XCTAssertEqual((paragraph as? NSParagraphStyle)?.alignment, .right)
    XCTAssertNotNil(output.attribute(.link, at: two, effectiveRange: nil))
    XCTAssertNil(
      output.attribute(.tableTextCell, at: location(of: "outro", in: output), effectiveRange: nil))
  }

  func testTableCellsLayOutInColumns() {
    let output = render("intro\n\n| a | b |\n| - | - |\n| 1 | 2 |\n\noutro")
    let manager = layOut(output, width: 400)
    let a = lineRect(manager, at: location(of: "a", in: output))
    let b = lineRect(manager, at: location(of: "b", in: output))
    let one = lineRect(manager, at: location(of: "1", in: output))
    let two = lineRect(manager, at: location(of: "2", in: output))
    let after = lineRect(manager, at: location(of: "outro", in: output))

    XCTAssertEqual(a.minY, b.minY)
    XCTAssertGreaterThanOrEqual(b.minX, a.maxX)
    XCTAssertEqual(one.minY, two.minY)
    XCTAssertGreaterThan(one.minY, a.maxY)
    XCTAssertEqual(one.minX, a.minX)
    XCTAssertGreaterThan(after.minY, two.maxY + TableGeometry.verticalInset)
    XCTAssertEqual(after.minX, 0)

    let container = manager.textContainers[0]
    let glyphs = manager.glyphRange(forBoundingRect: two, in: container)
    XCTAssertTrue(
      NSLocationInRange(manager.glyphIndexForCharacter(at: location(of: "2", in: output)), glyphs))
    let hit = manager.characterIndex(
      for: CGPoint(x: two.minX + 1, y: two.midY), in: container,
      fractionOfDistanceBetweenInsertionPoints: nil)
    XCTAssertEqual(hit, location(of: "2", in: output))
  }

  func testTableAtEndCountsInUsedHeight() {
    let output = render("| a |\n| - |\n| 1 |\n| 2 |")
    XCTAssertEqual(output.string, "a\n1\n2")
    let manager = layOut(output, width: 300)
    let last = lineRect(manager, at: location(of: "2", in: output))
    let used = manager.usedRect(for: manager.textContainers[0])
    XCTAssertGreaterThanOrEqual(
      used.maxY,
      last.maxY + TableGeometry.verticalInset + TableGeometry.border + TableGeometry.margin - 1)
  }

  func testWrappedCellPushesNextRowDown() {
    let long = Array(repeating: "word", count: 40).joined(separator: " ")
    let output = render("| a | b |\n| - | - |\n| \(long) | x |\n| 3 | 4 |")
    let manager = layOut(output, width: 300)
    let x = lineRect(manager, at: location(of: "x", in: output))
    let lastWord = lineRect(manager, at: location(of: "x", in: output) - 2)
    let three = lineRect(manager, at: location(of: "3", in: output))
    XCTAssertGreaterThan(lastWord.minY, x.minY)
    XCTAssertGreaterThan(three.minY, lastWord.maxY)
  }

  func testWideTableShrinksToTheLineWidth() {
    let cells = (0..<4).map { "column number \($0) with long text" }
    let row = "| " + cells.joined(separator: " | ") + " |"
    let delimiter = "|" + String(repeating: " - |", count: 4)
    let output = render([row, delimiter, row].joined(separator: "\n"))
    let manager = layOut(output, width: 300)
    let text = output.string as NSString
    for index in 0..<text.length {
      XCTAssertLessThanOrEqual(lineRect(manager, at: index).maxX, 300)
    }
  }

  func testBlockImageBecomesAttachmentOnceLoaded() async {
    let png = Data(
      base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
    )!
    let images = ImageStore()
    images.provider = { _ in png }
    let loaded = expectation(description: "image loads")
    images.onLoad = { _ in loaded.fulfill() }
    let renderer = MarkdownRenderer(
      style: EditorStyle(settings: EditorSettings(), colorScheme: scheme, customFontName: nil),
      appearance: .system, images: images)

    let markdown = "before\n\n![alt](a.png)\n\nafter"
    XCTAssertEqual(renderer.attributedString(from: markdown).string, markdown)
    await fulfillment(of: [loaded], timeout: 5)

    let output = renderer.attributedString(from: markdown)
    XCTAssertEqual(output.string, "before\n\n\u{FFFC}\n\nafter")
    XCTAssertTrue(
      output.attribute(.attachment, at: 8, effectiveRange: nil) is ImageAttachment)

    let inline = renderer.attributedString(from: "text ![alt](a.png) text")
    XCTAssertEqual(inline.string, "text ![alt](a.png) text")
  }

  func testEditorOnlyAttributesAreStripped() {
    let output = render(
      "# Head\n\n- **a** [l](https://x.y) `c`\n\n![i](a.png)\n\n```json\n{}\n```\n",
      settings: EditorSettings(listBullet: .disc))
    let editorOnly: [NSAttributedString.Key] = [
      .blockBase, .markdownMarker, .listBulletMarker, .listContinuation, .linkDestination,
      .imageChip, .imageChipIcon, .imageBlock, .imageCaption, .linkChipIcon, .linkSyntax,
      .fenceLine, .tableModel,
    ]
    output.enumerateAttributes(in: NSRange(location: 0, length: output.length)) { attrs, _, _ in
      for key in editorOnly {
        XCTAssertNil(attrs[key], "\(key.rawValue) should be stripped")
      }
    }
  }

  func testEveryPrefixOfAStreamedMessageRenders() {
    let message = """
      # Plan

      Here is **bold**, *italic*, `code`, and [a link](https://example.com).

      - first
        - nested **item**
      - second

      1. one
      2. two

      ```json
      {"key": [1, 2, 3], "ok": true}
      ```

      | a | b |
      | - | - |
      | 1 | 2 |

      ![image](a.png) and 😀 emoji
      """
    let renderer = MarkdownRenderer(typography: EditorSettings(listBullet: .disc))
    var prefix = ""
    for character in message {
      prefix.append(character)
      let output = renderer.attributedString(from: prefix)
      XCTAssertLessThanOrEqual(output.length, (prefix as NSString).length)
    }
  }

  func testRenderersWithDifferentSettingsDoNotAffectEachOther() {
    let small = MarkdownRenderer(typography: EditorSettings(fontSize: 12))
    let large = MarkdownRenderer(typography: EditorSettings(fontSize: 30))
    let first = small.attributedString(from: "text")
    let second = large.attributedString(from: "text")
    let third = small.attributedString(from: "text")
    XCTAssertEqual(font(first, at: 0).pointSize, 12)
    XCTAssertEqual(font(second, at: 0).pointSize, 30)
    XCTAssertEqual(font(third, at: 0).pointSize, 12)
  }

  func testFixedAppearanceResolvesAdaptiveColors() {
    let renderer = MarkdownRenderer(appearance: .dark)
    let output = renderer.attributedString(from: "text")
    let color = output.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? PlatformColor
    #if canImport(AppKit)
      XCTAssertEqual(color?.colorSpace.colorSpaceModel, .rgb)
    #endif
    XCTAssertNotNil(color)
  }

  /// Measures a full parse and style of a long message, which is what a
  /// streamed update costs.
  func testFullRenderOfALongMessageIsFast() {
    var message = ""
    for index in 0..<60 {
      message += "## Section \(index)\n\nSome **bold** and *italic* text with `code` and "
      message += "[a link](https://example.com/\(index)).\n\n- item one\n- item two\n\n"
    }
    XCTAssertGreaterThan(message.count, 4000)
    let renderer = MarkdownRenderer()
    let start = CFAbsoluteTimeGetCurrent()
    let runs = 10
    for _ in 0..<runs { _ = renderer.attributedString(from: message) }
    let each = (CFAbsoluteTimeGetCurrent() - start) / Double(runs)
    print("render of \(message.count) characters: \(Int(each * 1000)) ms")
    XCTAssertLessThan(each, 0.25)
  }
}
