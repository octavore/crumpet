import XCTest

@testable import Crumpet

#if canImport(UIKit)
  import UIKit
#elseif canImport(AppKit)
  import AppKit
#endif

/// Exercises `MarkdownHighlighter` directly against an `NSTextStorage`, both for
/// a one-shot parse and for the incremental "type a character at a time" path the
/// editor actually uses.
@MainActor
final class MarkdownHighlighterTests: XCTestCase {

  /// Table rendering is opt-in (experimental); the table cases below assume it on.
  private var style: EditorStyle = {
    var style = EditorStyle()
    style.tablesEnabled = true
    return style
  }()

  // MARK: Helpers

  /// Highlights `markdown` in a fresh storage (the one-shot / first-render path).
  private func styled(_ markdown: String) -> NSTextStorage {
    let storage = NSTextStorage(string: markdown)
    MarkdownHighlighter(style: style).highlight(storage)
    return storage
  }

  /// Builds `markdown` one appended character at a time through the incremental
  /// path: the highlighter is the storage's delegate, so each insertion drives
  /// `didProcessEditing` exactly as the live text view does while you type.
  private func typed(_ markdown: String) -> NSTextStorage {
    let storage = NSTextStorage(string: "")
    let highlighter = MarkdownHighlighter(style: style)
    storage.delegate = highlighter
    for ch in markdown {
      storage.replaceCharacters(
        in: NSRange(location: storage.length, length: 0), with: String(ch))
    }
    // Settle the debounced whole-document reparse so multi-paragraph structure
    // (a code fence) reaches the same state the live editor shows once idle.
    highlighter.flushPendingParse(storage)
    return storage
  }

  /// A `-` line under a list item's text (an empty nested bullet) parses as a
  /// setext underline, but must not turn the item into a heading.
  func testEmptyNestedBulletDoesNotMakeListItemHeading() {
    let md = "- Toggle bold\n    - \n- Change the block style\n"
    let storage = styled(md)

    XCTAssertEqual(
      font(storage, at: 2).pointSize, style.bodyFont.pointSize,
      "a list item followed by an empty nested bullet should stay body text")
  }

  /// A continuation paragraph of a list item is drawn aligned with the item
  /// text. Its typed indent up to the content column is drawn within the
  /// hanging indent.
  func testContinuationParagraphAlignsWithItemText() {
    let storage = styled("- p\n- a\n\n  more\n")
    let item = paragraphStyle(storage, at: 4)
    let more = paragraphStyle(storage, at: 9)
    let spaces = "  ".size(withAttributes: [.font: style.bodyFont]).width
    XCTAssertEqual(more.headIndent, item.headIndent, accuracy: 0.01)
    XCTAssertEqual(more.firstLineHeadIndent + spaces, item.headIndent, accuracy: 0.01)
  }

  /// A lazy continuation line is drawn at the item text, also when typed.
  /// A line at column 0 after a blank line is not indented.
  func testLazyContinuationLineAlignsWithItemText() {
    for storage in [styled("- p\nlazy\n"), typed("- p\nlazy\n")] {
      let item = paragraphStyle(storage, at: 0)
      let lazy = paragraphStyle(storage, at: 4)
      XCTAssertEqual(lazy.firstLineHeadIndent, item.headIndent, accuracy: 0.01)
      XCTAssertEqual(lazy.headIndent, item.headIndent, accuracy: 0.01)
    }
    let after = paragraphStyle(styled("- p\n\nafter\n"), at: 5)
    XCTAssertEqual(after.firstLineHeadIndent, 0, accuracy: 0.01)
    XCTAssertEqual(after.headIndent, 0, accuracy: 0.01)
  }

  /// A line under a nested item that reaches only the outer item content
  /// column is aligned with the outer item text. This holds for a lazy
  /// continuation line and for a paragraph after a blank line.
  func testLineUnderNestedItemAlignsWithOuterItem() {
    let spaces = "  ".size(withAttributes: [.font: style.bodyFont]).width
    for doc in ["- a\n  - b\n  para\n", "- a\n  - b\n\n  para\n"] {
      let storage = styled(doc)
      let outer = paragraphStyle(storage, at: 0)
      let para = paragraphStyle(storage, at: (doc as NSString).range(of: "  para").location)
      XCTAssertEqual(para.headIndent, outer.headIndent, accuracy: 0.01, doc)
      XCTAssertEqual(para.firstLineHeadIndent + spaces, outer.headIndent, accuracy: 0.01, doc)
    }
  }

  /// Sibling items of a nested list are indented alike, also if a fenced code
  /// block follows the list inside the outer item.
  func testNestedSiblingsAlignAroundFence() {
    let doc =
      "- axo\n    - global env?\n    - fix punctuation\n    - task line\n    ```\n    code\n    ```\n    -  password"
    let storage = typed(doc)
    func indents(_ needle: String) -> (CGFloat, CGFloat) {
      let p = paragraphStyle(storage, at: (doc as NSString).range(of: needle).location)
      return (p.firstLineHeadIndent, p.headIndent)
    }
    let global = indents("    - global")
    let fix = indents("    - fix")
    let task = indents("    - task")
    let password = indents("    -  password")
    XCTAssertEqual(global.0, fix.0, accuracy: 0.01)
    XCTAssertEqual(global.1, fix.1, accuracy: 0.01)
    XCTAssertEqual(global.0, task.0, accuracy: 0.01)
    XCTAssertEqual(global.1, task.1, accuracy: 0.01)
    XCTAssertEqual(global.0, password.0, accuracy: 0.01)
  }

  /// Markup inside a fenced block is plain code, also inside a list item.
  func testFencedBlockContentIsNotFormatted() {
    let docs = [
      "- axo\n    - a\n    ```\n    **bold** `x` _i_\n    - item\n    1. one\n    # h\n    ```\n    - b\n",
      "```\n**bold** `x` _i_\n- item\n1. one\n# h\n```\n",
      "- axo\n    - a\n      ```\n      **bold** `x` _i_\n      - item\n      1. one\n      # h\n      ```\n    - b\n",
      "- axo\n  ```\n  **bold** `x` _i_\n  - item\n  1. one\n  # h\n  ```\n- b\n",
      "- axo\n    - a\n    ```sh\n    **bold** `x` _i_\n    - item\n    1. one\n    # h\n    ```\n    - b\n",
    ]
    for doc in docs {
      let pasted = NSTextStorage(string: "intro\n")
      let pasteHighlighter = MarkdownHighlighter(style: style)
      pasted.delegate = pasteHighlighter
      pasted.replaceCharacters(in: NSRange(location: pasted.length, length: 0), with: doc)
      pasteHighlighter.flushPendingParse(pasted)
      for (name, storage) in [("styled", styled(doc)), ("typed", typed(doc)), ("pasted", pasted)] {
        let offset = name == "pasted" ? 6 : 0
        let source = doc as NSString
        let start = source.range(of: "**bold**").location
        let end = source.range(of: "```", options: .backwards).location
        for i in start..<end where source.character(at: i) != 10 && source.character(at: i) != 32 {
          let attrs = storage.attributes(at: i + offset, effectiveRange: nil)
          let traits = (attrs[.font] as? NSFont)?.fontDescriptor.symbolicTraits ?? []
          let char = source.substring(with: NSRange(location: i, length: 1))
          let label = "\(name) at \(i) '\(char)'"
          XCTAssertTrue(traits.contains(.monoSpace), "font \(label)")
          XCTAssertFalse(traits.contains(.bold), "bold \(label)")
          XCTAssertNil(attrs[.markdownMarker], "marker \(label)")
          XCTAssertNil(attrs[.listBulletMarker], "bullet \(label)")
        }
      }
    }
  }

  /// Empty list markers inside a fenced block are plain code.
  func testEmptyMarkersInFenceAreNotTagged() {
    let docs = [
      "```\n-\n- \n1.\n2. \n```\n",
      "- axo\n    - a\n    ```\n    -\n    - \n    1.\n    2. \n    ```\n    - b\n",
      "- axo\n    - a\n      ```\n      -\n      - \n      1.\n      2. \n      ```\n",
    ]
    for doc in docs {
      for (name, storage) in [("styled", styled(doc)), ("typed", typed(doc))] {
        let source = doc as NSString
        let start = source.range(of: "```\n").upperBound
        let end = source.range(of: "```", options: .backwards).location
        for i in start..<end where source.character(at: i) != 10 && source.character(at: i) != 32 {
          let attrs = storage.attributes(at: i, effectiveRange: nil)
          let traits = (attrs[.font] as? NSFont)?.fontDescriptor.symbolicTraits ?? []
          let label = "\(name) at \(i) in \(doc.debugDescription)"
          XCTAssertTrue(traits.contains(.monoSpace), "font \(label)")
          XCTAssertNil(attrs[.markdownMarker], "marker \(label)")
          XCTAssertNil(attrs[.listBulletMarker], "bullet \(label)")
          XCTAssertNil(attrs[.kern], "kern \(label)")
        }
      }
    }
  }

  /// Typing markup into an existing fenced block leaves it unformatted.
  func testTypingMarkupIntoFenceIsNotFormatted() {
    for prefix in ["", "- axo\n    - a\n    "] {
      let indent = prefix.isEmpty ? "" : "    "
      let storage = typed("\(prefix)```\n\(indent)\n\(indent)```\n")
      let highlighter = MarkdownHighlighter(style: style)
      storage.delegate = highlighter
      highlighter.highlight(storage)
      var location = (storage.string as NSString).range(of: "```\n").upperBound + indent.count
      for ch in "**b** - x\n\(indent)- item\n\(indent)# h" {
        storage.replaceCharacters(in: NSRange(location: location, length: 0), with: String(ch))
        location += 1
      }
      highlighter.flushPendingParse(storage)
      let source = storage.string as NSString
      let start = source.range(of: "**b**").location
      let end = source.range(of: "# h").upperBound
      for i in start..<end where source.character(at: i) != 10 && source.character(at: i) != 32 {
        let attrs = storage.attributes(at: i, effectiveRange: nil)
        let traits = (attrs[.font] as? NSFont)?.fontDescriptor.symbolicTraits ?? []
        let label =
          "prefix '\(prefix)' at \(i) '\(source.substring(with: NSRange(location: i, length: 1)))'"
        XCTAssertTrue(traits.contains(.monoSpace), "font \(label)")
        XCTAssertFalse(traits.contains(.bold), "bold \(label)")
        XCTAssertNil(attrs[.markdownMarker], "marker \(label)")
        XCTAssertNil(attrs[.listBulletMarker], "bullet \(label)")
      }
    }
  }

  /// A fenced block inside a list item draws its fence and code lines at the
  /// same indent, and the code font does not reach the next item's marker line.
  func testFencedBlockInItemAlignsAndDoesNotLeakFont() {
    let doc = "- axo\n    - a\n    ```\n    code\n    ```\n    - b\n"
    for storage in [styled(doc), typed(doc)] {
      let source = doc as NSString
      func at(_ needle: String) -> Int { source.range(of: needle).location }
      let fence = paragraphStyle(storage, at: at("    ```"))
      let code = paragraphStyle(storage, at: at("    code"))
      XCTAssertEqual(code.firstLineHeadIndent, fence.firstLineHeadIndent, accuracy: 0.01)
      let b = at("    - b")
      XCTAssertEqual(
        font(storage, at: b).pointSize, style.bodyFont.pointSize, "leading indent of next item")
      XCTAssertEqual(font(storage, at: b).fontName, style.bodyFont.fontName)
    }
  }

  /// Editing a later item keeps the continuation lines of an earlier item
  /// aligned. The item indent is applied to the whole enclosing item, which
  /// reaches past the restyled range.
  func testEditingLaterItemKeepsEarlierContinuationAligned() {
    let doc = "asdfads\n- asdf\n  - asdf\n    asdf\n  - asdf\n    asdf"
    let expected = paragraphStyle(styled(doc), at: 24)
    let actual = paragraphStyle(typed(doc), at: 24)
    XCTAssertEqual(actual.firstLineHeadIndent, expected.firstLineHeadIndent, accuracy: 0.01)
    XCTAssertEqual(actual.headIndent, expected.headIndent, accuracy: 0.01)
  }

  /// Whitespace past the content column of an item stays visible, so code in
  /// an item is drawn at its indent past the item text.
  func testIndentedCodeInItemKeepsExtraIndent() {
    let storage = styled("- a\n\n      code\n")
    let item = paragraphStyle(storage, at: 0)
    let code = paragraphStyle(storage, at: 5)
    let prefix = storage.attributedSubstring(from: NSRange(location: 5, length: 2)).size().width
    XCTAssertEqual(code.firstLineHeadIndent + prefix, item.headIndent, accuracy: 0.01)
  }

  /// An empty item is indented like the item it becomes once it has text.
  /// The parser does not see these empty items as list items. An empty
  /// sibling at the document end and an empty nested bullet parse as text of
  /// the item above. An empty nested ordered item parses as an error node. An
  /// empty ordered marker is also colored and kerned.
  func testEmptyItemIsStyledLikeFilledItem() {
    let cases: [(before: String, marker: String, after: String)] = [
      ("- p\n  - x\n  ", "- ", ""),
      ("1. p\n   1. x\n   ", "2. ", ""),
      ("- p\n  1. x\n  ", "2. ", ""),
      ("- Toggle bold\n  ", "- ", "\n- Change\n"),
      ("- Toggle bold\n    ", "- ", "\n- Change\n"),
      ("1. sdf\n   ", "3. ", ""),
      ("1. sdf\n   2. two\n      ", "3. ", ""),
    ]
    for (before, marker, after) in cases {
      let empty = styled(before + marker + after)
      let filled = styled(before + marker + "x" + after)
      let markerStart = (before as NSString).length
      let line = (before as NSString).lineRange(for: NSRange(location: markerStart, length: 0))
        .location
      let emptyStyle = paragraphStyle(empty, at: line)
      let filledStyle = paragraphStyle(filled, at: line)
      XCTAssertEqual(emptyStyle.headIndent, filledStyle.headIndent, accuracy: 0.01, before)
      XCTAssertEqual(
        emptyStyle.firstLineHeadIndent, filledStyle.firstLineHeadIndent, accuracy: 0.01, before)
      if marker.first?.isNumber == true {
        let delimiter = markerStart + (marker as NSString).length - 2
        XCTAssertNotNil(empty.attribute(.kern, at: delimiter, effectiveRange: nil), before)
      }
    }
  }

  private func paragraphStyle(_ storage: NSTextStorage, at location: Int) -> NSParagraphStyle {
    storage.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle
      ?? NSParagraphStyle.default
  }

  private func font(_ storage: NSTextStorage, at location: Int) -> PlatformFont {
    let value = storage.attribute(.font, at: location, effectiveRange: nil)
    return value as? PlatformFont ?? style.bodyFont
  }

  private func isMonospaced(_ font: PlatformFont) -> Bool {
    font.fontDescriptor.symbolicTraits.contains(.monoSpace)
  }

  private func isBold(_ font: PlatformFont) -> Bool {
    font.traits.contains(.boldTrait)
  }

  private func isItalic(_ font: PlatformFont) -> Bool {
    font.traits.contains(.italicTrait)
  }

  /// Index of the first character of `needle` within `haystack`.
  private func index(of needle: String, in haystack: String) -> Int {
    (haystack as NSString).range(of: needle).location
  }

  // MARK: Block-level

  func testHeadingIsTitleFont() {
    let md = "# Hello"
    let storage = styled(md)
    XCTAssertEqual(font(storage, at: index(of: "Hello", in: md)).pointSize, 28)
  }

  /// Deep block nesting parses on the first render and after an edit. Up to
  /// about 1000 levels the scanner state fits in its buffer and the blocks
  /// close. Deeper nesting loses scanner state but does not crash.
  func testDeeplyNestedBlocksParse() {
    for depth in [300, 1000, 2000] {
      let md = String(repeating: ">", count: depth) + " deep\n\n# After"
      let storage = styled(md)
      let highlighter = MarkdownHighlighter(style: style)
      highlighter.highlight(storage)
      storage.delegate = highlighter
      storage.replaceCharacters(in: NSRange(location: depth, length: 0), with: " very")
      highlighter.flushPendingParse(storage)

      guard depth <= 1000 else { continue }
      XCTAssertEqual(
        font(storage, at: index(of: "After", in: storage.string)).pointSize, 28,
        "depth \(depth)")
    }
  }

  func testFencedCodeBlockIsMonospaced() {
    let md = "```\nlet x = 1\n```"
    let storage = styled(md)
    let loc = index(of: "let x", in: md)
    XCTAssertTrue(isMonospaced(font(storage, at: loc)), "fenced code block should be monospaced")
  }

  // MARK: List bullets

  func testUnorderedBulletCharacterIsTagged() {
    let md = "- one\n* two\n+ three\n1. four"
    let storage = styled(md)
    for marker in ["-", "*", "+"] {
      let loc = index(of: marker, in: md)
      XCTAssertNotNil(
        storage.attribute(.listBulletMarker, at: loc, effectiveRange: nil),
        "\(marker) bullet should be tagged")
    }
    // The ordered marker's digit is not drawn as a glyph.
    XCTAssertNil(
      storage.attribute(.listBulletMarker, at: index(of: "1. four", in: md), effectiveRange: nil))
  }

  /// First-line indent of the line containing `needle`.
  private func firstLineIndent(_ storage: NSTextStorage, _ needle: String) -> CGFloat {
    let loc = (storage.string as NSString).range(of: needle).location
    let style = storage.attribute(.paragraphStyle, at: loc, effectiveRange: nil)
    return (style as? NSParagraphStyle)?.firstLineHeadIndent ?? 0
  }

  /// Right edge x position of the marker on the item line starting with
  /// `prefix`, from the first-line indent plus the marker width in the
  /// tabular font.
  private func markerEnd(_ storage: NSTextStorage, _ prefix: String) -> CGFloat {
    let marker = prefix.split(separator: " ").first.map(String.init) ?? prefix
    let width = (marker as NSString)
      .size(withAttributes: [.font: MarkdownHighlighter(style: style).tabularBodyFont]).width
    return firstLineIndent(storage, prefix) + width
  }

  func testOrderedMarkersRightAlignAcrossDigitCounts() {
    var md = ""
    for n in 1...10 { md += "\(n). item \(n)\n" }
    for storage in [styled(md), typed(md)] {
      let ten = markerEnd(storage, "10. item")
      XCTAssertGreaterThan(firstLineIndent(storage, "9. item"), 0)
      XCTAssertEqual(markerEnd(storage, "9. item"), ten, accuracy: 0.01)
      XCTAssertEqual(markerEnd(storage, "1. item"), ten, accuracy: 0.01)
    }
  }

  /// The marker padding applies to the marker line only. A continuation
  /// paragraph is aligned with the item text instead.
  func testOrderedMarkerPaddingOnlyOnMarkerLine() {
    var md = ""
    for n in 1...9 { md += "\(n). item \(n)\n" }
    md += "\n   continued\n\n10. item 10\n"
    let storage = styled(md)
    XCTAssertGreaterThan(firstLineIndent(storage, "9. item"), 0)
    let at = (storage.string as NSString).range(of: "   continued").location
    let item = paragraphStyle(
      storage, at: (storage.string as NSString).range(of: "9. item").location)
    let spaces = "   ".size(withAttributes: [.font: style.bodyFont]).width
    XCTAssertEqual(firstLineIndent(storage, "continued") + spaces, item.headIndent, accuracy: 0.01)
    XCTAssertEqual(paragraphStyle(storage, at: at).headIndent, item.headIndent, accuracy: 0.01)
  }

  func testTypingTenthItemDoesNotShiftEarlierItems() {
    var md = ""
    for n in 1...9 { md += "\(n). item \(n)\n" }
    let storage = NSTextStorage(string: md)
    let highlighter = MarkdownHighlighter(style: style)
    highlighter.highlight(storage)
    storage.delegate = highlighter
    let before = markerEnd(storage, "1. item")
    XCTAssertGreaterThan(firstLineIndent(storage, "1. item"), 0)
    // The debounced reparse is not settled, so only immediate restyling counts.
    for ch in "10. item 10" {
      storage.replaceCharacters(
        in: NSRange(location: storage.length, length: 0), with: String(ch))
    }
    XCTAssertEqual(markerEnd(storage, "1. item"), before, accuracy: 0.01)
    XCTAssertEqual(markerEnd(storage, "10. item"), before, accuracy: 0.01)
  }

  func testBulletAndOrderedTextAlign() {
    let md = "- bullet\n\ntext\n\n1. one\n\ntext\n\n10) ten\n"
    for storage in [styled(md), typed(md)] {
      let bullet = headIndent(storage, at: index(of: "bullet", in: md))
      XCTAssertGreaterThan(bullet, 0)
      XCTAssertEqual(headIndent(storage, at: index(of: "one", in: md)), bullet, accuracy: 0.01)
      XCTAssertEqual(headIndent(storage, at: index(of: "ten", in: md)), bullet, accuracy: 0.01)
      XCTAssertGreaterThan(firstLineIndent(storage, "- bullet"), 0)
    }
  }

  func testEmptyItemIndentsLikeItsSiblings() {
    let md = "- one\n- \n- three\n"
    let empty = index(of: "- \n", in: md)
    let styledStorage = styled(md)

    let storage = NSTextStorage(string: "- one\n- three\n")
    let highlighter = MarkdownHighlighter(style: style)
    highlighter.highlight(storage)
    storage.delegate = highlighter
    storage.replaceCharacters(in: NSRange(location: 6, length: 0), with: "- \n")
    highlighter.flushPendingParse(storage)

    for storage in [styledStorage, storage] {
      let style = storage.attribute(.paragraphStyle, at: empty, effectiveRange: nil)
      let first = (style as? NSParagraphStyle)?.firstLineHeadIndent ?? 0
      XCTAssertGreaterThan(firstLineIndent(storage, "- one"), 0)
      XCTAssertEqual(first, firstLineIndent(storage, "- one"), accuracy: 0.01)
      XCTAssertEqual(
        headIndent(storage, at: empty), headIndent(storage, at: index(of: "one", in: md)),
        accuracy: 0.01)
    }
  }

  func testNestedMarkerColumnStartsAtParentText() {
    let md = "- parent\n  - child\n"
    let storage = styled(md)
    let parent = headIndent(storage, at: index(of: "parent", in: md))
    let child = headIndent(storage, at: index(of: "child", in: md))
    XCTAssertEqual(child - parent, parent, accuracy: 0.01)
  }

  func testOrderedMarkerHasTrailingKern() {
    let md = "1. one\n2) two"
    let storage = styled(md)
    let expected = MarkdownHighlighter(style: style).orderedMarkerKern
    for delimiter in ["1.", "2)"] {
      let loc = index(of: delimiter, in: md) + 1
      XCTAssertEqual(
        storage.attribute(.kern, at: loc, effectiveRange: nil) as? CGFloat, expected)
    }
  }

  func testOrderedMarkerPaddingSurvivesKeystroke() {
    var md = ""
    for n in 1...10 { md += "\(n). item \(n)\n" }
    let storage = NSTextStorage(string: md)
    let highlighter = MarkdownHighlighter(style: style)
    highlighter.highlight(storage)
    storage.delegate = highlighter
    let before = firstLineIndent(storage, "9. item")
    let loc = (md as NSString).range(of: "item 9").location + 4
    storage.replaceCharacters(in: NSRange(location: loc, length: 0), with: "x")
    XCTAssertGreaterThan(before, 0)
    XCTAssertEqual(firstLineIndent(storage, "9. itemx"), before, accuracy: 0.01)
  }

  func testOrderedMarkerUsesBulletColor() {
    let md = "1. one\n2) two"
    let storage = styled(md)
    let bullet = PlatformColor(style.colorScheme.listBullet)
    for marker in ["1.", "2)"] {
      let loc = index(of: marker, in: md)
      for offset in 0..<2 {
        XCTAssertEqual(
          storage.attribute(.foregroundColor, at: loc + offset, effectiveRange: nil)
            as? PlatformColor,
          bullet, "\(marker) should use the bullet color")
      }
    }
  }

  func testBulletTagOnlyCoversTheMarker() {
    let md = "- item"
    let storage = styled(md)
    XCTAssertNil(
      storage.attribute(.listBulletMarker, at: index(of: "item", in: md), effectiveRange: nil))
  }

  /// An enlarged marker glyph (a scaled `ListBulletStyle`) must not leak its
  /// font onto the item's text. The marker font is layered in the inline pass
  /// so `stampBlockBase` never records it as the item's block base and smears
  /// it across every character the next keystroke restyles.
  func testScaledMarkerFontStaysOnTheMarker() {
    style.listBulletStyle = .disc

    // Type the item, let the whole-document parse settle, then type one more
    // character: the keystroke restyles the paragraph from its recorded block
    // base, which is where a marker font would have leaked in.
    let storage = typed("- hello")
    storage.replaceCharacters(in: NSRange(location: storage.length, length: 0), with: "x")

    let content = index(of: "hello", in: "- hellox")
    XCTAssertEqual(
      font(storage, at: content).pointSize, style.bodyFont.pointSize,
      "item text should keep the body font size after a keystroke")
    XCTAssertEqual(
      font(storage, at: storage.length - 1).pointSize, style.bodyFont.pointSize,
      "the just-typed character should be the body font size")
    XCTAssertNil(
      storage.attribute(.baselineOffset, at: content, effectiveRange: nil),
      "the marker's baseline offset should not reach the item text")
  }

  // MARK: Tables

  private func model(_ storage: NSTextStorage, at location: Int) -> TableModel? {
    storage.attribute(.tableModel, at: location, effectiveRange: nil) as? TableModel
  }

  func testPipeTableModelHasCellsAndAlignments() throws {
    let md = "Intro\n\n| a | **b** |\n| :-- | --: |\n| 1 | 2 |\n|x|  |\n\nAfter"
    let storage = styled(md)
    let table = try XCTUnwrap(model(storage, at: index(of: "| a", in: md)))
    XCTAssertEqual(table.grid, [["a", "**b**"], ["1", "2"], ["x", ""]])
    XCTAssertEqual(table.alignments, [.left, .right])
    XCTAssertEqual(table.range.location, index(of: "| a", in: md))
    XCTAssertEqual(NSMaxRange(table.range), index(of: "\n\nAfter", in: md))
    let empty = table.rows[2].cells[1]
    XCTAssertEqual(empty.range.length, 0)
    XCTAssertEqual(empty.range.location, index(of: "|  |", in: md) + 2)
  }

  /// The model covers every character of the table, delimiter row included,
  /// and nothing outside it. A blank line ends the table. A line directly
  /// after it would be another row.
  func testPipeTableModelCoversOnlyTheTable() throws {
    let md = "Intro\n| a | b |\n| - | - |\n| 1 | 2 |\n\nAfter"
    let storage = styled(md)
    let table = try XCTUnwrap(model(storage, at: index(of: "| a", in: md)))
    for location in table.range.location..<NSMaxRange(table.range) {
      XCTAssertTrue(model(storage, at: location) === table, "character \(location) is in the table")
    }
    XCTAssertNil(model(storage, at: index(of: "Intro", in: md)))
    XCTAssertNil(model(storage, at: index(of: "After", in: md)))
    XCTAssertNil(model(storage, at: NSMaxRange(table.range)), "the final line break is not")
  }

  /// A short row reports blank cells up to the table column count.
  func testPipeTableShortRowIsPadded() throws {
    let md = "| a | b | c |\n| - | - | - |\n| 1 |"
    let table = try XCTUnwrap(model(styled(md), at: 0))
    XCTAssertEqual(table.columnCount, 3)
    XCTAssertEqual(table.grid[1], ["1", "", ""])
    XCTAssertEqual(table.rows[1].cells.count, 1)
  }

  /// With the experimental flag off a table is left as plain text with no
  /// model. Cell contents still get emphasis.
  func testPipeTableDisabledLeavesPlainText() {
    style.tablesEnabled = false
    let md = "| a | b |\n| - | - |\n| **x** | 2 |"
    let storage = styled(md)
    XCTAssertNil(model(storage, at: 0), "a disabled table should carry no model")
    XCTAssertTrue(isBold(font(storage, at: index(of: "x", in: md))), "**x** in a cell still bolds")
  }

  /// An edit inside a table reparses immediately, so the model already
  /// describes the edited text when the edit returns.
  func testPipeTableModelIsFreshAfterAKeystroke() throws {
    let storage = NSTextStorage(string: "| a | b |\n| - | - |\n| 1 | 2 |\n\nAfter")
    let highlighter = MarkdownHighlighter(style: style)
    highlighter.highlight(storage)
    storage.delegate = highlighter

    let one = index(of: "1", in: storage.string)
    storage.replaceCharacters(in: NSRange(location: one + 1, length: 0), with: "23")
    let table = try XCTUnwrap(model(storage, at: 0))
    XCTAssertEqual(table.grid[1], ["123", "2"])
    XCTAssertEqual(NSMaxRange(table.range), index(of: "\n\nAfter", in: storage.string))
    XCTAssertTrue(model(storage, at: NSMaxRange(table.range) - 1) === table)
  }

  func testTableMarkdownRoundTrips() throws {
    let markdown = TableModel.markdown(
      cells: [["a", "b"], ["1 | 2", ""]], alignments: [.center, .none])
    XCTAssertEqual(markdown, "| a | b |\n| :---: | --- |\n| 1 \\| 2 |  |")
    let table = try XCTUnwrap(model(styled(markdown), at: 0))
    XCTAssertEqual(table.grid, [["a", "b"], ["1 \\| 2", ""]])
    XCTAssertEqual(table.alignments, [.center, .none])
  }

  func testTableEscapingKeepsEscapedPipes() {
    XCTAssertEqual(TableModel.escaped("a|b"), "a\\|b")
    XCTAssertEqual(TableModel.escaped("a\\|b"), "a\\|b")
    XCTAssertEqual(TableModel.escaped("a\nb"), "a b")
  }

  private func headIndent(_ storage: NSTextStorage, at location: Int) -> CGFloat {
    let value = storage.attribute(.paragraphStyle, at: location, effectiveRange: nil)
    return (value as? NSParagraphStyle)?.headIndent ?? 0
  }

  // MARK: Lists

  /// A marker wider than the two reserved digits hangs further.
  func testWiderMarkerHangsFurther() {
    let ten = headIndent(styled("10. item"), at: index(of: "item", in: "10. item"))
    let hundred = headIndent(styled("100. item"), at: index(of: "item", in: "100. item"))
    XCTAssertGreaterThan(hundred, ten)
  }

  /// Deleting the marker demotes the item back to a plain body paragraph with no
  /// hanging indent.
  func testDeletingMarkerRemovesIndent() {
    let storage = NSTextStorage(string: "")
    let highlighter = MarkdownHighlighter(style: style)
    storage.delegate = highlighter
    storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "- item")
    storage.replaceCharacters(in: NSRange(location: 0, length: 2), with: "")  // drop "- "
    highlighter.flushPendingParse(storage)
    XCTAssertEqual(
      headIndent(storage, at: index(of: "item", in: "item")), 0,
      "a paragraph that is no longer a list item should lose its hanging indent")
  }

  // MARK: Inline (one-shot)

  func testInlineCodeSpanIsMonospaced_oneShot() {
    let md = "a `code` b"
    let storage = styled(md)
    let loc = index(of: "code", in: md)
    XCTAssertTrue(
      isMonospaced(font(storage, at: loc)),
      "inline code span should be monospaced on a one-shot parse")
  }

  func testInlineCodeInHeadingScalesWithHeading() {
    let md = "# a `code` b"
    let expected = (font(styled(md), at: 2).pointSize * style.codeRatio).rounded()
    for storage in [styled(md), typed(md)] {
      let f = font(storage, at: index(of: "code", in: md))
      XCTAssertTrue(isMonospaced(f))
      XCTAssertEqual(f.pointSize, expected, "code in a heading should scale with the heading")
    }
  }

  func testBoldIsBold_oneShot() {
    let md = "a **bold** b"
    let storage = styled(md)
    XCTAssertTrue(isBold(font(storage, at: index(of: "bold", in: md))))
  }

  func testItalicIsItalic_oneShot() {
    let md = "a *slanted* b"
    let storage = styled(md)
    XCTAssertTrue(isItalic(font(storage, at: index(of: "slanted", in: md))))
  }

  // MARK: Inline (typed incrementally, "as we type")

  func testInlineCodeSpanIsMonospaced_typed() {
    let md = "a `code` b"
    let storage = typed(md)
    let loc = index(of: "code", in: md)
    XCTAssertTrue(
      isMonospaced(font(storage, at: loc)),
      "inline code span should be monospaced after typing it character by character")
  }

  func testBoldIsBold_typed() {
    let md = "a **bold** b"
    let storage = typed(md)
    XCTAssertTrue(isBold(font(storage, at: index(of: "bold", in: md))))
  }

  func testFencedCodeBlockIsMonospaced_typed() {
    let md = "```\nlet x = 1\n```"
    let storage = typed(md)
    let loc = index(of: "let x", in: md)
    XCTAssertTrue(isMonospaced(font(storage, at: loc)))
  }

  // MARK: Context-dependent paragraphs (transient styling)

  /// Types `insert` at `location` into an already-highlighted `md` and returns
  /// the storage without settling the deferred parse: the mid-keystroke state
  /// the user actually sees, which is where a paragraph read out of context
  /// flashes.
  private func midKeystroke(_ md: String, insert: String, at location: Int) -> NSTextStorage {
    let storage = NSTextStorage(string: md)
    let highlighter = MarkdownHighlighter(style: style)
    highlighter.highlight(storage)
    storage.delegate = highlighter
    storage.replaceCharacters(in: NSRange(location: location, length: 0), with: insert)
    return storage
  }

  /// A `#` line inside a fence is not a heading, but parsed alone it is
  /// exactly one, since the fence is in another paragraph. The keystroke path
  /// has to take the enclosing code block from the previous tree.
  func testEditingHashLineInsideFenceStaysCode() {
    let md = "```\n# foo\n```"
    let loc = index(of: "# foo", in: md)
    let storage = midKeystroke(md, insert: "d", at: loc + 5)

    let f = font(storage, at: loc)
    XCTAssertTrue(isMonospaced(f), "a # line inside a fence should stay monospaced while typing")
    XCTAssertEqual(
      f.pointSize, style.bodyFont.pointSize,
      "a # line inside a fence should not be sized as a heading while typing")
  }

  /// Setext headings (`===`, `---` underlines) are not styled, only ATX ones.
  func testSetextHeadingsAreNotStyled() {
    for md in ["Title\n=====\n\nbody", "Title\n-----\n\nbody"] {
      let storage = styled(md)

      XCTAssertEqual(
        font(storage, at: 0).pointSize, style.bodyFont.pointSize,
        "a setext heading should stay body text")
    }
  }

  /// Inline markup is still styled on the keystroke itself: it's decidable
  /// from the paragraph alone, so there is nothing to defer.
  func testInlineMarkupStyledOnKeystroke() {
    let md = "a **bold* b"
    let storage = midKeystroke(md, insert: "*", at: index(of: " b", in: md))

    XCTAssertTrue(
      isBold(font(storage, at: index(of: "bold", in: md))),
      "closing an emphasis span should bold it without waiting for the deferred parse")
  }

  /// Typing a block marker still takes effect as you type it: the edit lands in the
  /// line's marker run, which skips the debounce and runs the real parse at once.
  /// No flush here: this is the keystroke itself.
  func testTypedHeadingMarkerAppliesOnKeystroke() {
    let storage = midKeystroke("Hello", insert: "# ", at: 0)

    XCTAssertEqual(
      font(storage, at: 2).pointSize, 28, "typing `# ` should make the line a heading immediately")
  }

  /// The `## ` prefix is tagged for concealment, and the tag survives a
  /// keystroke in the heading text before the deferred parse runs.
  func testHeadingMarkerSurvivesAKeystroke() {
    let md = "## Title"
    let storage = NSTextStorage(string: md)
    let highlighter = MarkdownHighlighter(style: style)
    highlighter.highlight(storage)
    storage.delegate = highlighter

    for location in 0..<3 {
      XCTAssertNotNil(storage.attribute(.markdownMarker, at: location, effectiveRange: nil))
    }
    XCTAssertNil(storage.attribute(.markdownMarker, at: 3, effectiveRange: nil))

    storage.replaceCharacters(in: NSRange(location: storage.length, length: 0), with: "x")
    for location in 0..<3 {
      XCTAssertNotNil(
        storage.attribute(.markdownMarker, at: location, effectiveRange: nil),
        "typing in the heading should keep its prefix concealable")
    }
    XCTAssertNil(storage.attribute(.markdownMarker, at: 3, effectiveRange: nil))
  }

  /// The heading's reveal span ends at the end of its text, not at the start
  /// of the next line, so a caret moved down off the heading re-conceals it.
  func testHeadingRevealSpanExcludesLineTerminator() {
    let md = "## Title\n\nbody"
    let storage = NSTextStorage(string: md)
    MarkdownHighlighter(style: style).highlight(storage)

    let value = storage.attribute(.markdownMarker, at: 0, effectiveRange: nil) as? NSValue
    let span = value.map { MarkerSpan.span(from: $0, markerStart: 0) }
    XCTAssertEqual(span, NSRange(location: 0, length: 8))
  }

  /// And deleting it takes it away again, on the keystroke.
  func testDeletedHeadingMarkerRevertsOnKeystroke() {
    let md = "# Hello"
    let storage = NSTextStorage(string: md)
    let highlighter = MarkdownHighlighter(style: style)
    highlighter.highlight(storage)
    storage.delegate = highlighter

    storage.replaceCharacters(in: NSRange(location: 0, length: 1), with: "")
    XCTAssertEqual(
      font(storage, at: index(of: "Hello", in: md) - 1).pointSize, style.bodyFont.pointSize,
      "deleting the `#` should drop the line back to body immediately")
  }

  /// The detector is a trigger, not a decision. A `#` typed at the start of a
  /// line inside a fence trips it exactly like a real heading marker would,
  /// and the parse it triggers correctly leaves the line as code.
  func testTypedHashInsideFenceIsNotPromoted() {
    let md = "```\nfoo\n```"
    let loc = index(of: "foo", in: md)
    let storage = midKeystroke(md, insert: "# ", at: loc)

    let f = font(storage, at: loc + 2)
    XCTAssertTrue(isMonospaced(f), "a `#` typed inside a fence is code, not a heading")
    XCTAssertEqual(f.pointSize, style.bodyFont.pointSize)
  }

  /// A line typed fresh into an existing fence is text the last full parse
  /// never saw, so it has no recorded block style; it still has to come out
  /// as code.
  func testNewLineInsideFenceIsCode() {
    let md = "```\nlet x = 1\n```"
    let storage = midKeystroke(md, insert: "y", at: index(of: "\n```", in: md))

    XCTAssertTrue(
      isMonospaced(font(storage, at: index(of: "let x", in: md) + 9)),
      "text typed inside a fence should be monospaced immediately")
  }

  // MARK: Incremental vs. full parse

  /// A compact, comparable description of a character's styling.
  private func signature(_ storage: NSTextStorage, at location: Int) -> String {
    let f = font(storage, at: location)
    return
      "\(Int(f.pointSize))/\(isMonospaced(f) ? "m" : "-")/\(isBold(f) ? "b" : "-")/\(isItalic(f) ? "i" : "-")"
  }

  /// Applies `edits` (each replaces `range` with a string) to a storage,
  /// re-highlighting after each one, then asserts every character ends up with
  /// the same style a fresh one-shot parse of the final text produces.
  private func assertIncrementalMatchesFull(
    _ edits: [(NSRange, String)], file: StaticString = #filePath, line: UInt = #line
  ) {
    let storage = NSTextStorage(string: "")
    let highlighter = MarkdownHighlighter(style: style)
    storage.delegate = highlighter
    for (range, replacement) in edits {
      storage.replaceCharacters(in: range, with: replacement)
    }
    highlighter.flushPendingParse(storage)
    let full = styled(storage.string)
    let md = storage.string
    for i in 0..<(md as NSString).length {
      XCTAssertEqual(
        signature(storage, at: i), signature(full, at: i),
        "char \(i) (\((md as NSString).substring(with: NSRange(location: i, length: 1)).debugDescription)) "
          + "differs between incremental and full parse of \(md.debugDescription)",
        file: file, line: line)
    }
  }

  /// Wrapping an existing word in backticks by inserting the closing then the
  /// opening backtick: the caret moves left, the classic "select word, add
  /// code formatting" motion.
  func testWrapWordInBackticks() {
    let start = "a code b"
    assertIncrementalMatchesFull([
      (NSRange(location: 0, length: 0), start),  // "a code b"
      (NSRange(location: 6, length: 0), "`"),  // "a code` b"
      (NSRange(location: 2, length: 0), "`"),  // "a `code` b"
    ])
  }

  /// Inserting a code span in the middle of a finished paragraph.
  func testInsertCodeSpanInMiddle() {
    assertIncrementalMatchesFull([
      (NSRange(location: 0, length: 0), "before  after"),
      (NSRange(location: 7, length: 0), "`code`"),  // "before `code` after"
    ])
  }

  /// Turning an existing body line into a heading by typing "# " in front.
  func testPromoteLineToHeading() {
    assertIncrementalMatchesFull([
      (NSRange(location: 0, length: 0), "Hello"),
      (NSRange(location: 0, length: 0), "#"),
      (NSRange(location: 1, length: 0), " "),  // "# Hello"
    ])
  }

  /// Removing a backtick should *unstyle* the former code span.
  func testDeletingBacktickUnstyles() {
    assertIncrementalMatchesFull([
      (NSRange(location: 0, length: 0), "a `code` b"),
      (NSRange(location: 7, length: 1), ""),  // "a `code b", no longer a span
    ])
  }
}
