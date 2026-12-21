import XCTest

@testable import Crumpet

/// Exercises `ListLayout` on plain text, without a text view.
final class ListLayoutTests: XCTestCase {
  /// Layout of all of `markdown`. Code blocks are the line ranges in `code`,
  /// given as line indices.
  private func layout(_ markdown: String, code: [ClosedRange<Int>] = []) -> ListLayout {
    let source = markdown as NSString
    var starts: [Int] = []
    source.enumerateSubstrings(
      in: NSRange(location: 0, length: source.length), options: [.byLines, .substringNotRequired]
    ) { _, range, _, _ in starts.append(range.location) }
    return ListLayout(source: source, range: NSRange(location: 0, length: source.length)) {
      offset in
      let line = (starts.lastIndex { $0 <= offset }) ?? 0
      return code.first { $0.contains(line) }.map { starts[$0.lowerBound] }
    }
  }

  /// Item index of each line, or the owner index prefixed with `>`, or `-`.
  private func shape(_ layout: ListLayout) -> [String] {
    layout.lines.map { line in
      if let item = line.item { return "\(item)" }
      if let owner = line.owner { return ">\(owner)" }
      return "-"
    }
  }

  func testNestedItemsAndContinuations() {
    let result = layout("- a\n  - b\n    more\n  back\n- c\n")
    XCTAssertEqual(shape(result), ["0", "1", ">1", ">0", "2"])
    XCTAssertEqual(result.items.map(\.parent), [nil, 0, nil])
    XCTAssertEqual(result.items.map(\.content), [2, 4, 2])
    XCTAssertEqual(result.lines[2].continuation, 4)
  }

  /// A lazy line continues the item of the text above and ends no items.
  func testLazyLineContinuesItem() {
    let result = layout("- a\n  - b\nlazy\n    more\n  - c\n")
    XCTAssertEqual(shape(result), ["0", "1", ">1", ">1", "2"])
    XCTAssertEqual(result.items[1].group, result.items[2].group)
  }

  /// A line at column 0 is not lazy after a blank line, an empty item, or
  /// code, or if it starts a heading, quote, or thematic break.
  func testLineThatIsNotLazyEndsItems() {
    XCTAssertEqual(shape(layout("- a\n\nafter\n")), ["0", "-", "-"])
    XCTAssertEqual(shape(layout("- \nafter\n")), ["0", "-"])
    XCTAssertEqual(
      shape(layout("- a\n  ```\n  ```\nafter\n", code: [1...2])), ["0", ">0", ">0", "-"])
    for line in ["# h", "> q", "***"] {
      XCTAssertEqual(shape(layout("- a\n\(line)\n  more\n")), ["0", "-", "-"], line)
    }
  }

  func testBlankLinesKeepItemsOpen() {
    XCTAssertEqual(shape(layout("- a\n\n  para\n")), ["0", "-", ">0"])
  }

  func testEmptyItemIsAnItem() {
    let result = layout("- p\n  - \n    more\n")
    XCTAssertEqual(shape(result), ["0", "1", ">1"])
    XCTAssertEqual(result.items[1].content, 4)
    XCTAssertEqual(result.items[1].contentStart, 8)
  }

  func testMarkerFarPastContentIsText() {
    XCTAssertEqual(shape(layout("- a\n          - b\n")), ["0", ">0"])
  }

  func testUnderIndentedMarkerIsSibling() {
    let result = layout("- a\n - b\n")
    XCTAssertEqual(result.items.map(\.parent), [nil, nil])
    XCTAssertEqual(result.items[0].group, result.items[1].group)
  }

  func testThematicBreakIsNotAnItem() {
    XCTAssertEqual(shape(layout("- a\n- - -\n")), ["0", "-"])
  }

  func testSiblingGroups() {
    let result = layout("1. a\n10. b\n- c\n- d\n  text\n  - e\n")
    let groups = result.items.map(\.group)
    XCTAssertEqual(groups[0], groups[1])
    XCTAssertNotEqual(groups[1], groups[2])
    XCTAssertEqual(groups[2], groups[3])
    XCTAssertEqual(result.widest[groups[0]], 3)
    XCTAssertEqual(result.widest[groups[2]], 0)
  }

  func testTextUnderItemSplitsNestedGroup() {
    let result = layout("- a\n  - b\n  text\n  - c\n")
    XCTAssertNotEqual(result.items[1].group, result.items[2].group)
  }

  /// Later lines of a code block have the owner of the first line, also if
  /// they are indented less or look like list items.
  func testCodeLinesKeepOpenerOwner() {
    let result = layout("- a\n  - b\n  ```\n  - x\n  ```\n  - c\n", code: [2...4])
    XCTAssertEqual(shape(result), ["0", "1", ">0", ">0", ">0", "2"])
    XCTAssertEqual(result.items[2].parent, 0)
  }

  func testContentWithWideSpacingStartsAfterMarker() {
    let result = layout("-      code\n")
    XCTAssertEqual(result.items[0].content, 2)
    XCTAssertEqual(result.items[0].contentStart, 2)
  }

  func testRunBoundaries() {
    let source = "intro\n- a\n  - b\nlazy\n\nafter\n- d\n" as NSString
    let b = source.range(of: "  - b").location
    XCTAssertEqual(ListLayout.runStart(at: b, in: source), 0)
    XCTAssertEqual(ListLayout.runEnd(at: b, in: source), source.range(of: "after").location)
    let d = source.range(of: "- d").location
    XCTAssertEqual(ListLayout.runStart(at: d, in: source), source.range(of: "after").location)
  }
}
