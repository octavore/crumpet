import Foundation

/// List marker at the start of a Markdown line. Offsets are in the text the
/// line was read from. Used by the highlighter and the list editing commands.
struct ListMarker {
  /// Start of the line.
  let lineStart: Int
  /// Bullet (`-`, `*`, `+`), or number and delimiter (`1.`, `1)`).
  let range: NSRange
  /// Number of an ordered marker. Nil for a bullet.
  let number: Int?
  /// End of the spaces and tabs after the marker.
  let spacingEnd: Int
  /// Start of the item text. A task checkbox (`[ ]`, `[x]`, `[X]`) and the
  /// spacing after it are skipped.
  let contentStart: Int
  /// End of the line without its line break.
  let lineEnd: Int

  /// Marker at the start of `line` in `source`, after optional indentation.
  /// The marker is followed by a space, a tab, or the line end. An ordered
  /// marker has one to nine digits. Nil if the line has no marker.
  init?(in line: NSRange, of source: NSString) {
    var end = NSMaxRange(line)
    while end > line.location, Self.isLineBreak(source.character(at: end - 1)) { end -= 1 }
    var index = line.location
    while index < end, Self.isSpace(source.character(at: index)) { index += 1 }
    let start = index
    guard index < end else { return nil }

    let first = source.character(at: index)
    var number: Int?
    if first == 0x2D || first == 0x2A || first == 0x2B {  // - * +
      index += 1
    } else {
      while index < end, index - start < 9, Self.isDigit(source.character(at: index)) {
        index += 1
      }
      guard index > start, index < end,
        source.character(at: index) == 0x2E || source.character(at: index) == 0x29  // . )
      else { return nil }
      number = Int(source.substring(with: NSRange(location: start, length: index - start)))
      index += 1
    }
    guard index == end || Self.isSpace(source.character(at: index)) else { return nil }
    let markerEnd = index

    while index < end, Self.isSpace(source.character(at: index)) { index += 1 }
    let spacingEnd = index

    if index + 2 < end, source.character(at: index) == 0x5B,  // [
      source.character(at: index + 2) == 0x5D,  // ]
      [0x20, 0x78, 0x58].contains(source.character(at: index + 1))  // space x X
    {
      index += 3
      while index < end, Self.isSpace(source.character(at: index)) { index += 1 }
    }

    self.lineStart = line.location
    self.range = NSRange(location: start, length: markerEnd - start)
    self.number = number
    self.spacingEnd = spacingEnd
    self.contentStart = index
    self.lineEnd = end
  }

  /// Marker at the start of `line`, which holds one line.
  init?(line: NSString) {
    self.init(in: NSRange(location: 0, length: line.length), of: line)
  }

  var ordered: Bool { number != nil }

  /// Whether a space or tab follows the marker.
  var hasSpacing: Bool { spacingEnd > NSMaxRange(range) }

  /// Whether only spaces and tabs follow the marker, with at least one. A
  /// task checkbox counts as text.
  var isEmpty: Bool { hasSpacing && spacingEnd == lineEnd }

  /// Whether text follows the marker and its task checkbox.
  var hasText: Bool { contentStart < lineEnd }

  /// Range of the number of an ordered marker. Nil for a bullet.
  var numberRange: NSRange? {
    ordered ? NSRange(location: range.location, length: range.length - 1) : nil
  }

  /// Indent column of the marker and column after its spacing, counting a
  /// tab as `tab` columns. `source` is the text the marker was read from.
  func columns(in source: NSString, tab: Int) -> (indent: Int, content: Int) {
    var indent = 0
    for index in lineStart..<range.location {
      indent += source.character(at: index) == 0x09 ? tab : 1
    }
    var content = indent + range.length
    for index in NSMaxRange(range)..<spacingEnd {
      content += source.character(at: index) == 0x09 ? tab : 1
    }
    return (indent, content)
  }

  static func isSpace(_ character: unichar) -> Bool { character == 0x20 || character == 0x09 }

  private static func isDigit(_ character: unichar) -> Bool { (0x30...0x39).contains(character) }

  private static func isLineBreak(_ character: unichar) -> Bool {
    character == 0x0A || character == 0x0D || character == 0x2028 || character == 0x2029
  }
}
