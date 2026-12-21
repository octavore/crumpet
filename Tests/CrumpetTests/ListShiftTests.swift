import XCTest

@testable import Crumpet

/// Exercises `ListShift` on plain text, without a text view.
final class ListShiftTests: XCTestCase {
  /// Text after shifting the line range `lines` of `markdown`, or nil if the
  /// shift is not handled. Fenced blocks are the line ranges in `fences`.
  private func shift(
    _ markdown: String, lines: ClosedRange<Int>, outdent: Bool = false,
    fences: [ClosedRange<Int>] = []
  ) -> String? {
    let source = markdown as NSString
    var starts: [Int] = []
    var location = 0
    while location < source.length {
      starts.append(location)
      location = NSMaxRange(source.paragraphRange(for: NSRange(location: location, length: 0)))
    }
    let end = lines.upperBound + 1 < starts.count ? starts[lines.upperBound + 1] : source.length
    let selection = NSRange(
      location: starts[lines.lowerBound], length: end - 1 - starts[lines.lowerBound])
    guard
      let edit = ListShift(
        source: source, selection: selection, outdent: outdent, step: 2,
        codeBlock: { offset in
          let line = (starts.lastIndex { $0 <= offset }) ?? 0
          return fences.first { $0.contains(line) }.map { starts[$0.lowerBound] }
        })
    else { return nil }
    return source.replacingCharacters(in: edit.range, with: edit.text)
  }

  func testIndentMakesChildOfItemAbove() {
    XCTAssertEqual(shift("- a\n- b\n", lines: 1...1), "- a\n  - b\n")
  }

  func testIndentContinuesNumberingOfDeeperLevel() {
    XCTAssertEqual(
      shift("1. a\n   1. b\n2. c\n", lines: 2...2), "1. a\n   1. b\n   2. c\n")
  }

  func testIndentRenumbersOrderedChild() {
    XCTAssertEqual(shift("1. a\n2. b\n", lines: 1...1), "1. a\n   1. b\n")
  }

  func testNestedLinesMoveWithItem() {
    XCTAssertEqual(
      shift("- a\n- b\n  - c\n    text\n- d\n", lines: 1...1),
      "- a\n  - b\n    - c\n      text\n- d\n")
  }

  func testOutdentMovesItemToParentIndent() {
    XCTAssertEqual(shift("- a\n  - b\n", lines: 1...1, outdent: true), "- a\n- b\n")
  }

  func testOutdentMovesTextLineToContentColumn() {
    XCTAssertEqual(
      shift("- a\n      text\n", lines: 1...1, outdent: true), "- a\n  text\n")
    XCTAssertEqual(shift("- a\n  text\n", lines: 1...1, outdent: true), "- a\ntext\n")
  }

  /// A removed tab that spans past the shift is replaced by spaces for the
  /// columns left over.
  func testOutdentReplacesOvershootingTabWithSpaces() {
    XCTAssertEqual(
      shift("- a\n\t text\n", lines: 1...1, outdent: true), "- a\n  text\n")
  }

  /// A marker left of the content column of the item above is its sibling.
  func testIndentOfSiblingIndentedLessThanContent() {
    XCTAssertEqual(shift("- a\n - b\n", lines: 1...1), "- a\n   - b\n")
  }

  func testFenceMovesAsUnit() {
    let text = "- a\n  ```\n  x\n  ```\n"
    XCTAssertEqual(
      shift(text, lines: 2...2, outdent: true, fences: [1...3]), "- a\n```\nx\n```\n")
  }

  func testFenceNestedUnderMovedItemMovesWithIt() {
    let text = "- a\n- b\n  ```\n  x\n  ```\n"
    XCTAssertEqual(
      shift(text, lines: 1...1, fences: [2...4]), "- a\n  - b\n    ```\n    x\n    ```\n")
  }

  func testNothingToShift() {
    XCTAssertNil(shift("text\n", lines: 0...0))
    XCTAssertNil(shift("text\n", lines: 0...0, outdent: true))
  }

  func testOutdentTarget() {
    let levels = [
      ListLevels.Level(indent: 0, content: 2, number: nil),
      ListLevels.Level(indent: 2, content: 4, number: nil),
    ]
    XCTAssertEqual(ListShift.outdentTarget(column: 6, levels: levels), 4)
    XCTAssertEqual(ListShift.outdentTarget(column: 4, levels: levels), 2)
    XCTAssertEqual(ListShift.outdentTarget(column: 2, levels: levels), 0)
    XCTAssertNil(ListShift.outdentTarget(column: 1, levels: levels))
  }
}
