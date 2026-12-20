import XCTest

@testable import Crumpet

/// Exercises `MarkdownLine` on plain text, without a text view.
final class MarkdownLineTests: XCTestCase {
  /// Classification of each line of `markdown`. Code blocks are the line
  /// ranges in `code`, given as line indices.
  private func classify(_ markdown: String, code: [ClosedRange<Int>] = []) -> [MarkdownLine] {
    let source = markdown as NSString
    var ranges: [NSRange] = []
    var location = 0
    while location < source.length {
      let range = source.paragraphRange(for: NSRange(location: location, length: 0))
      ranges.append(range)
      location = NSMaxRange(range)
    }
    let starts = ranges.map(\.location)
    return ranges.map { range in
      MarkdownLine(range, in: source, tab: 4) { offset in
        let line = (starts.lastIndex { $0 <= offset }) ?? 0
        return code.first { $0.contains(line) }.map { starts[$0.lowerBound] }
      }
    }
  }

  private func label(_ line: MarkdownLine) -> String {
    switch line.kind {
    case .blank: return "blank"
    case .item(let item): return "item \(item.indent) \(item.content)"
    case .code(.open): return "open"
    case .code(.body): return "body"
    case .code(.close): return "close"
    case .interrupter: return "interrupter"
    case .paragraph: return "paragraph \(line.column)"
    }
  }

  func testBlankAndParagraph() {
    let lines = classify("text\n\n   \n  indented\n")
    XCTAssertEqual(lines.map(label), ["paragraph 0", "blank", "blank", "paragraph 2"])
  }

  func testItemColumns() {
    let lines = classify("- a\n  1. b\n\t- c\n-\n")
    XCTAssertEqual(lines.map(label), ["item 0 2", "item 2 5", "item 4 6", "item 0 1"])
    guard case .item(let ordered) = lines[1].kind, case .item(let empty) = lines[3].kind else {
      return XCTFail("not items")
    }
    XCTAssertEqual(ordered.number, 1)
    XCTAssertFalse(ordered.isEmpty)
    XCTAssertTrue(empty.isEmpty)
    XCTAssertNil(empty.number)
  }

  /// A thematic break is not an item. Headings, fences, and breaks interrupt
  /// only at column 0.
  func testInterrupters() {
    let lines = classify("- - -\n# h\n```\n***\n  # h\n  ---\n#hash\n")
    XCTAssertEqual(
      lines.map(label),
      [
        "interrupter", "interrupter", "interrupter", "interrupter", "paragraph 2",
        "paragraph 2", "paragraph 0",
      ])
  }

  func testCodeRoles() {
    let lines = classify("- a\n  ```\n  x\n\n  - y\n  ```\n- b\n", code: [1...5])
    XCTAssertEqual(
      lines.map(label), ["item 0 2", "open", "body", "blank", "body", "close", "item 0 2"])
  }

  /// Without a code block lookup, no line is code.
  func testNoCodeBlockLookup() {
    let source = "```\ncode\n```\n" as NSString
    let line = MarkdownLine(NSRange(location: 0, length: 4), in: source)
    guard case .interrupter = line.kind else { return XCTFail(label(line)) }
  }

  func testStartsBlock() {
    let source = "> q\n# h\n```\n---\ntext\n" as NSString
    var location = 0
    var results: [Bool] = []
    while location < source.length {
      let range = source.paragraphRange(for: NSRange(location: location, length: 0))
      results.append(MarkdownLine(range, in: source).startsBlock(in: source))
      location = NSMaxRange(range)
    }
    XCTAssertEqual(results, [true, true, true, true, false])
  }
}
