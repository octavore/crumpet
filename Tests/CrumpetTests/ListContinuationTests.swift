import SwiftUI
import XCTest

@testable import Crumpet

#if canImport(AppKit)
  import AppKit
#endif

/// Exercises the list-aware Return handling (`Coordinator.handleListNewline`)
/// against a real text view: place the caret at the end of a line, press Return,
/// and check the resulting text and caret.
@MainActor
final class ListContinuationTests: XCTestCase {
  #if canImport(AppKit)
    /// Builds a coordinator wired to an NSTextView holding `text`, with the caret
    /// at `caret` (default: end of text).
    private func makeEditor(_ text: String, caret: Int? = nil)
      -> (TextViewEditor.Coordinator, NSTextView)
    {
      var stored = ""
      let binding = Binding(get: { stored }, set: { stored = $0 })
      let coord = TextViewEditor.Coordinator(text: binding, commands: EditorCommands())
      let tv = NSTextView(frame: .zero)
      tv.typingAttributes = EditorStyle().bodyAttributes
      tv.textStorage?.delegate = coord.highlighter
      coord.textView = tv
      tv.textStorage?.replaceCharacters(in: NSRange(location: 0, length: 0), with: text)
      let loc = caret ?? (text as NSString).length
      tv.setSelectedRange(NSRange(location: loc, length: 0))
      return (coord, tv)
    }

    /// Presses Return and returns whether it was handled, plus the resulting text
    /// and caret location.
    @discardableResult
    private func pressReturn(_ text: String, caret: Int? = nil)
      -> (handled: Bool, text: String, caret: Int)
    {
      let (coord, tv) = makeEditor(text, caret: caret)
      let handled = coord.handleListNewline()
      return (handled, tv.string, tv.selectedRange().location)
    }

    func testUnorderedContinues() {
      let r = pressReturn("- item")
      XCTAssertTrue(r.handled)
      XCTAssertEqual(r.text, "- item\n- ")
      XCTAssertEqual(r.caret, 9)
    }

    func testOrderedIncrements() {
      let r = pressReturn("1. item")
      XCTAssertTrue(r.handled)
      XCTAssertEqual(r.text, "1. item\n2. ")
    }

    func testOrderedIncrementsFromArbitraryNumber() {
      XCTAssertEqual(pressReturn("3. item").text, "3. item\n4. ")
    }

    func testOrderedParenDelimiterPreserved() {
      XCTAssertEqual(pressReturn("2) item").text, "2) item\n3) ")
    }

    func testStarAndPlusBullets() {
      XCTAssertEqual(pressReturn("* item").text, "* item\n* ")
      XCTAssertEqual(pressReturn("+ item").text, "+ item\n+ ")
    }

    func testNestedIndentationPreserved() {
      XCTAssertEqual(pressReturn("  - item").text, "  - item\n  - ")
      XCTAssertEqual(pressReturn("  1. item").text, "  1. item\n  2. ")
    }

    func testTaskItemContinuesUnchecked() {
      XCTAssertEqual(pressReturn("- [ ] todo").text, "- [ ] todo\n- [ ] ")
      XCTAssertEqual(pressReturn("- [x] done").text, "- [x] done\n- [ ] ")
    }

    /// Enter on an empty item with no item above ends the list: the marker is
    /// removed.
    func testEmptyItemEndsList() {
      let r = pressReturn("- ")
      XCTAssertTrue(r.handled)
      XCTAssertEqual(r.text, "")
      XCTAssertEqual(r.caret, 0)
      XCTAssertEqual(pressReturn("1. ").text, "")
    }

    /// Enter on an empty item under another item replaces the marker with the
    /// paragraph indent of the item above at the same level.
    func testEmptyItemOpensParagraphOfItemAbove() {
      let r = pressReturn("- one\n- ")
      XCTAssertEqual(r.text, "- one\n  ")
      XCTAssertEqual(r.caret, 8)
      XCTAssertEqual(pressReturn("- a\n  - b\n  - ").text, "- a\n  - b\n    ")
      XCTAssertEqual(pressReturn("- a\n  - b\n- ").text, "- a\n  - b\n  ")
    }

    /// Presses Return repeatedly from the end of `text`, as the text view
    /// would, and returns the text after each press.
    private func pressReturns(_ count: Int, after text: String) -> [String] {
      let (coord, tv) = makeEditor(text)
      return (0..<count).map { _ in
        if !coord.handleListNewline() { tv.insertNewline(nil) }
        return tv.string
      }
    }

    /// Return opens an item, then a paragraph of the item, then leaves the
    /// list. On a paragraph line of an item, Return keeps the line indent,
    /// then leaves the list.
    func testReturnSequenceLeavesItemStepByStep() {
      XCTAssertEqual(pressReturns(3, after: "- p"), ["- p\n- ", "- p\n  ", "- p\n"])
      XCTAssertEqual(
        pressReturns(3, after: "1. p"), ["1. p\n2. ", "1. p\n   ", "1. p\n"])
      XCTAssertEqual(pressReturns(2, after: "- a\n  more"), ["- a\n  more\n  ", "- a\n  more\n"])
      XCTAssertEqual(
        pressReturns(2, after: "- a\n\n  para"), ["- a\n\n  para\n  ", "- a\n\n  para\n"])
      XCTAssertEqual(
        pressReturns(2, after: "- a\n  - b\n\n  para"),
        ["- a\n  - b\n\n  para\n  ", "- a\n  - b\n\n  para\n"])
    }

    /// After Return leaves the item, the caret is drawn at column 0 before any
    /// text is typed, at the document end and before more text.
    func testCaretIsNotIndentedAfterLeavingItem() {
      for text in ["- p", "- p\n\nmore"] {
        let (coord, tv) = makeEditor(text, caret: 3)
        tv.frame = NSRect(x: 0, y: 0, width: 400, height: 400)
        for _ in 0..<3 { XCTAssertTrue(coord.handleListNewline(), text) }
        let storage = tv.textStorage!
        let lm = tv.layoutManager!
        lm.ensureLayout(for: tv.textContainer!)
        let caret = tv.selectedRange().location
        XCTAssertEqual(caret, 4, text)
        if caret == storage.length {
          XCTAssertEqual(lm.extraLineFragmentUsedRect.minX, 0, accuracy: 0.01, text)
        } else {
          // Compared with the unindented line `more`, since glyph locations
          // include the line fragment padding.
          let x = { lm.location(forGlyphAt: lm.glyphIndexForCharacter(at: $0)).x }
          XCTAssertEqual(x(caret), x(storage.length - 4), accuracy: 0.01, text)
        }
      }
    }

    /// Indented lines that are not in a list item get the default newline.
    func testReturnOnIndentedLineOutsideListNotHandled() {
      XCTAssertFalse(pressReturn("    code").handled)
      XCTAssertFalse(pressReturn("- a\n\npara\n\n  x").handled)
      XCTAssertFalse(pressReturn("  ").handled)
    }

    /// A non-list line is left to the text view's own newline handling.
    func testPlainLineNotHandled() {
      let r = pressReturn("hello")
      XCTAssertFalse(r.handled)
      XCTAssertEqual(r.text, "hello")
    }

    /// A thematic break and a hyphenated word must not read as bullets.
    func testHyphenNotMistakenForBullet() {
      XCTAssertFalse(pressReturn("---").handled)
      XCTAssertFalse(pressReturn("-word").handled)
    }

    /// Splitting mid-item carries the trailing text onto the new marker's line.
    func testCaretMidItemSplits() {
      let r = pressReturn("- abcdef", caret: 5)  // caret after "- abc"
      XCTAssertEqual(r.text, "- abc\n- def")
      XCTAssertEqual(r.caret, 8)  // right after the new "- "
    }

    /// A marker with no spacing after it is text, so Return leaves the line.
    func testMarkerWithoutSpacingIsText() {
      XCTAssertFalse(pressReturn("2024.").handled)
      XCTAssertFalse(pressReturn("-").handled)
      XCTAssertEqual(pressReturn("- a\n  -").text, "- a\n  -\n  ")
    }

    /// A caret at or before the marker leaves Return to the text view.
    func testCaretBeforeMarkerNotHandled() {
      XCTAssertFalse(pressReturn("- foo", caret: 0).handled)
      XCTAssertFalse(pressReturn("  - foo", caret: 2).handled)
    }

    /// A caret inside the marker or checkbox splits the line after them.
    func testCaretInsideMarkerSplitsAfterMarker() {
      let r = pressReturn("- foo", caret: 1)
      XCTAssertEqual(r.text, "- \n- foo")
      XCTAssertEqual(r.caret, 5)
      XCTAssertEqual(pressReturn("- [ ] foo", caret: 3).text, "- [ ] \n- [ ] foo")
    }

    /// Return in a fenced code block of a list item inserts a plain newline.
    func testReturnInCodeBlockOfItemNotHandled() {
      let text = "- item\n  ```\n  a\n  \n  ```\n"
      let (coord, tv) = makeEditor(text, caret: 19)
      coord.highlighter.flushPendingParse(tv.textStorage!)
      XCTAssertFalse(coord.handleListNewline())
      XCTAssertEqual(tv.string, text)
    }

    // MARK: Typing a bullet

    /// Types `characters` one at a time through the text view, as the keyboard
    /// would, and returns the resulting text and caret.
    private func type(_ characters: String, into text: String, caret: Int? = nil)
      -> (text: String, caret: Int)
    {
      let (coord, tv) = makeEditor(text, caret: caret)
      tv.delegate = coord
      for character in characters {
        tv.insertText(String(character), replacementRange: tv.selectedRange())
      }
      return (tv.string, tv.selectedRange().location)
    }

    func testDashOnEmptyLineAddsNoSpace() {
      let r = type("-", into: "")
      XCTAssertEqual(r.text, "-")
      XCTAssertEqual(r.caret, 1)
      XCTAssertEqual(type("-", into: "x\n  ").text, "x\n  -")
    }

    func testThreeDashesStayARule() {
      XCTAssertEqual(type("---", into: "").text, "---")
    }

    // MARK: Backspace on a marker

    private func backspace(_ text: String, caret: Int? = nil) -> (text: String, caret: Int) {
      let (coord, tv) = makeEditor(text, caret: caret)
      tv.delegate = coord
      tv.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
      return (tv.string, tv.selectedRange().location)
    }

    func testBackspaceDeletesMarkerAndSpace() {
      let r = backspace("- ")
      XCTAssertEqual(r.text, "")
      XCTAssertEqual(r.caret, 0)
      XCTAssertEqual(backspace("x\n  * ").text, "x\n  ")
      XCTAssertEqual(backspace("1. ").text, "")
      XCTAssertEqual(backspace("- abc", caret: 2).text, "abc")
    }

    func testBackspaceElsewhereDeletesOneCharacter() {
      XCTAssertEqual(backspace("- a").text, "- ")
      XCTAssertEqual(backspace("-").text, "")
      XCTAssertEqual(backspace("  ").text, " ")
      XCTAssertEqual(backspace("a- ").text, "a-")
    }

    // MARK: Tab and Shift-Tab

    private func shift(
      _ text: String, caret: Int? = nil, selection: NSRange? = nil, outdent: Bool,
      indent: Int = 2
    ) -> (handled: Bool, text: String, selection: NSRange) {
      let (coord, tv) = makeEditor(text, caret: caret)
      coord.listIndent = indent
      if let selection { tv.setSelectedRange(selection) }
      let handled = coord.shiftListIndent(outdent: outdent)
      return (handled, tv.string, tv.selectedRange())
    }

    /// Presses Tab, or Shift-Tab if `outdent`, with the caret at `|` in
    /// `text`, and returns the resulting text.
    private func tab(_ text: String, outdent: Bool = false) -> String {
      let caret = (text as NSString).range(of: "|").location
      precondition(caret != NSNotFound, "no caret in \(text)")
      return shift(text.replacingOccurrences(of: "|", with: ""), caret: caret, outdent: outdent)
        .text
    }

    /// Tab nests an item under the item above, one level only. The first item
    /// has no item above and is left unchanged.
    func testTabIndentsListItem() {
      let r = shift("- p\n- item", caret: 10, outdent: false)
      XCTAssertTrue(r.handled)
      XCTAssertEqual(r.text, "- p\n  - item")
      XCTAssertEqual(r.selection, NSRange(location: 12, length: 0))

      let second = shift(r.text, caret: r.selection.location, outdent: false)
      XCTAssertTrue(second.handled)
      XCTAssertEqual(second.text, "- p\n  - item")

      let first = shift("- item", caret: 6, outdent: false)
      XCTAssertTrue(first.handled)
      XCTAssertEqual(first.text, "- item")
    }

    /// The child must reach the parent's content column to nest in Markdown.
    func testTabReachesParentContentColumn() {
      XCTAssertEqual(
        shift("-   p\n- a", caret: 9, outdent: false).text, "-   p\n    - a")
      XCTAssertEqual(shift("1. p\n- a", caret: 8, outdent: false).text, "1. p\n   - a")
    }

    func testTabIndentsUnderIndentedParent() {
      let r = shift("- p\n  - a\n  - b", caret: 15, outdent: false)
      XCTAssertEqual(r.text, "- p\n  - a\n    - b")
    }

    func testTabIndentsSelectedItemsTogetherUnderParent() {
      let r = shift(
        "- p\n- a\n  - c\n- b", selection: NSRange(location: 4, length: 13), outdent: false)
      XCTAssertEqual(r.text, "- p\n  - a\n    - c\n  - b")
    }

    /// The bullet keeps its rendered marker tag after being indented, and the
    /// inserted spaces do not inherit it.
    func testTabKeepsBulletMarkerTag() {
      let text = "- a\n- b"
      let (coord, tv) = makeEditor(text, caret: 4)
      coord.listIndent = 2
      XCTAssertTrue(coord.shiftListIndent(outdent: false))
      let storage = tv.textStorage!
      coord.highlighter.flushPendingParse(storage)
      XCTAssertNil(storage.attribute(.listBulletMarker, at: 4, effectiveRange: nil))
      XCTAssertNil(storage.attribute(.listBulletMarker, at: 5, effectiveRange: nil))
      XCTAssertNotNil(storage.attribute(.listBulletMarker, at: 6, effectiveRange: nil), text)
    }

    /// An indent past `Typography.listIndentRange` is clamped, so the child
    /// still nests in Markdown and keeps its bullet tag.
    func testTabClampsLargeIndent() {
      let (coord, tv) = makeEditor("- p\n- ", caret: 6)
      tv.delegate = coord
      coord.listIndent = 7
      XCTAssertTrue(coord.shiftListIndent(outdent: false))
      tv.insertText("h", replacementRange: tv.selectedRange())
      let storage = tv.textStorage!
      coord.highlighter.flushPendingParse(storage)
      XCTAssertEqual(tv.string, "- p\n    - h")
      XCTAssertNotNil(storage.attribute(.listBulletMarker, at: 8, effectiveRange: nil))
    }

    func testTabRestartsNumberingOfOrderedChild() {
      let r = shift("1. 123\n2. 123", caret: 13, outdent: false)
      XCTAssertEqual(r.text, "1. 123\n   1. 123")
      XCTAssertEqual(r.selection, NSRange(location: 16, length: 0))
      XCTAssertEqual(shift("10. p\n11. a", caret: 11, outdent: false).text, "10. p\n    1. a")
      XCTAssertEqual(shift("- p\n3) a", caret: 8, outdent: false).text, "- p\n  1) a")
    }

    func testTabContinuesNumberingOfNestedList() {
      XCTAssertEqual(
        shift("1. p\n   1. a\n2. b", caret: 17, outdent: false).text, "1. p\n   1. a\n   2. b")
      XCTAssertEqual(
        shift("1. p\n2. a\n3. b", selection: NSRange(location: 5, length: 9), outdent: false).text,
        "1. p\n   1. a\n   2. b")
    }

    /// Shift-Tab moves the lines nested under the item with it, so they stay nested.
    func testShiftTabMovesNestedLines() {
      let r = shift("- p\n    - a\n        - b\n- c", caret: 11, outdent: true, indent: 4)
      XCTAssertEqual(r.text, "- p\n- a\n    - b\n- c")
      XCTAssertEqual(r.selection, NSRange(location: 7, length: 0))
    }

    /// Tab in the leading whitespace of a non-list line inserts `listIndent`
    /// spaces. Tab elsewhere in the line, or over a selection, is left to the
    /// text view.
    func testTabInLeadingWhitespaceInsertsSpaces() {
      func press(_ text: String, caret: Int, length: Int = 0) -> (Bool, String, Int) {
        let (coord, tv) = makeEditor(text)
        coord.listIndent = 4
        tv.setSelectedRange(NSRange(location: caret, length: length))
        let handled = coord.handleTab()
        return (handled, tv.string, tv.selectedRange().location)
      }
      let start = press("para", caret: 0)
      XCTAssertTrue(start.0)
      XCTAssertEqual(start.1, "    para")
      XCTAssertEqual(start.2, 4)
      XCTAssertEqual(press("a\n  b", caret: 4).1, "a\n      b")
      XCTAssertEqual(press("", caret: 0).1, "    ")
      XCTAssertFalse(press("para", caret: 2).0)
      XCTAssertFalse(press("para", caret: 0, length: 2).0)
    }

    /// Shift-Tab on a paragraph line of an item moves it to the content column
    /// of the enclosing item, then out of the list. A line past the item
    /// content column moves to that column first.
    func testShiftTabDedentsItemParagraphLine() {
      XCTAssertEqual(tab("- a\n  - b\n    asdf|", outdent: true), "- a\n  - b\n  asdf")
      XCTAssertEqual(tab("- a\n  - b\n  asdf|", outdent: true), "- a\n  - b\nasdf")
      XCTAssertEqual(tab("- a\n\n      code|", outdent: true), "- a\n\n  code")
      XCTAssertEqual(
        tab("- a\n  - b\n    one|\n    two", outdent: true), "- a\n  - b\n  one\n    two")
      XCTAssertFalse(shift("- a\n\npara", outdent: true).handled)
      XCTAssertFalse(shift("- a\n  b", outdent: false).handled)
    }

    /// Shift-Tab on a selected nested list dedents the nested items, even if
    /// the top item is already at column 0.
    func testShiftTabDedentsSelectedNestedItems() {
      let text = "- a\n  - b\n    - c"
      let r = shift(text, selection: NSRange(location: 0, length: 17), outdent: true)
      XCTAssertEqual(r.text, "- a\n- b\n  - c")
    }

    /// A heading, fence, thematic break, or paragraph at column 0 ends the
    /// list above it, with or without a blank line before it. The first item
    /// after it is not indented under an item of that list.
    func testTabDoesNotNestAcrossListEnd() {
      for separator in ["# Heading", "```", "---", "para", "\npara\n"] {
        let text = "- x\n\(separator)\n- a"
        XCTAssertEqual(tab(text + "|"), text, separator)
      }
    }

    func testTabMovesNestedLines() {
      let r = shift("- p\n- a\n  - b\n  text\n- c", caret: 7, outdent: false)
      XCTAssertEqual(r.text, "- p\n  - a\n    - b\n    text\n- c")
      XCTAssertEqual(r.selection, NSRange(location: 9, length: 0))
    }

    /// Paragraphs and code of the item after blank lines move with it.
    func testShiftMovesItemParagraphsAfterBlankLines() {
      XCTAssertEqual(
        tab("- p\n- a|\n\n  one\n\n  two\n- c"), "- p\n  - a\n\n    one\n\n    two\n- c")
      XCTAssertEqual(tab("- p\n- a|\n\n      code\n- c"), "- p\n  - a\n\n        code\n- c")
      XCTAssertEqual(
        tab("- p\n- a|\n  - b\n\n    para\n\n- c"), "- p\n  - a\n    - b\n\n      para\n\n- c")
      XCTAssertEqual(tab("- p\n  - a|\n\n    para\n- c", outdent: true), "- p\n- a\n\n  para\n- c")
      XCTAssertEqual(
        tab("- p\n  - a|\n\n    para\n\n    - b\n\n      bpara", outdent: true),
        "- p\n- a\n\n  para\n\n  - b\n\n    bpara")
    }

    /// Lines that do not reach the item content column are not part of the
    /// item and are left alone, with or without a blank line before them.
    /// Trailing blank lines are left alone too.
    func testTabLeavesLinesOutsideItem() {
      for rest in ["\n\nplain", "\n\n plain", "\n\n- b", "\n\n", "\nq", "\n q"] {
        XCTAssertEqual(tab("- p\n- a|" + rest), "- p\n  - a" + rest, rest)
      }
    }

    /// An item after a blank line in a loose list nests under the item above.
    func testTabIndentsItemInLooseList() {
      XCTAssertEqual(shift("- a\n\n- b", outdent: false).text, "- a\n\n  - b")
      XCTAssertEqual(shift("1. a\n\n2. b", outdent: false).text, "1. a\n\n   1. b")
      XCTAssertEqual(shift("- a\n\n  para\n\n- b", outdent: false).text, "- a\n\n  para\n\n  - b")
      XCTAssertEqual(shift("- a\n\n  para\n- b", outdent: false).text, "- a\n\n  para\n  - b")
      XCTAssertEqual(
        shift("1. p\n\n   1. a\n\n2. b", outdent: false).text, "1. p\n\n   1. a\n\n   2. b")
    }

    func testTabUsesConfiguredIndent() {
      XCTAssertEqual(
        shift("- p\n1. item", caret: 11, outdent: false, indent: 4).text, "- p\n    1. item")
    }

    func testShiftTabDedents() {
      let r = shift("    - item", outdent: true)
      XCTAssertTrue(r.handled)
      XCTAssertEqual(r.text, "  - item")
      XCTAssertEqual(r.selection, NSRange(location: 8, length: 0))
    }

    func testShiftTabRemovesOnlyWhatIsThere() {
      let r = shift(" - item", outdent: true, indent: 4)
      XCTAssertEqual(r.text, "- item")
    }

    func testShiftTabAtTopLevelIsHandledAndUnchanged() {
      let r = shift("- item", outdent: true)
      XCTAssertTrue(r.handled)
      XCTAssertEqual(r.text, "- item")
    }

    func testShiftTabRemovesLeadingTab() {
      XCTAssertEqual(shift("\t- item", outdent: true).text, "- item")
    }

    func testTabOutsideListFallsThrough() {
      XCTAssertFalse(shift("plain", outdent: false).handled)
      XCTAssertFalse(shift("plain", outdent: true).handled)
    }

    func testTabIndentsEverySelectedListLine() {
      let text = "- p\n- a\n- b\nplain\n- c"
      let r = shift(text, selection: NSRange(location: 4, length: 12), outdent: false)
      XCTAssertEqual(r.text, "- p\n  - a\n  - b\nplain\n- c")
      XCTAssertEqual(r.selection, NSRange(location: 6, length: 14))
    }

    func testSelectionEndingAtLineStartExcludesThatLine() {
      let r = shift("- p\n- a\n- b", selection: NSRange(location: 4, length: 4), outdent: false)
      XCTAssertEqual(r.text, "- p\n  - a\n- b")
    }
  #endif
}
