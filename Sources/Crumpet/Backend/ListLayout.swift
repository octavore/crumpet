import Foundation

/// List structure of a run of Markdown lines, computed in one pass from the
/// top. A stack holds the items that enclose the current line. Each line is a
/// list item line or continues the item it is indented under.
///
/// A text line ends the items it is not indented under. A lazy continuation
/// line is the exception. It directly follows item text, reaches no open item
/// content column, and does not start another block. It continues the item
/// of the text above and ends no items.
///
/// A run starts at a line that resets the stack: a line at column 0 with text
/// that is not a list marker, if it interrupts a list, follows a blank line,
/// or starts the text.
///
/// Empty items are items like any other. Code blocks are taken from the
/// caller. A code line is not a list item, and only the first line of a code
/// block ends items. Later lines of the block belong to the item of the first line.
/// Columns count a tab as four columns.
struct ListLayout {
  /// List item that starts on a line of the run.
  struct Item {
    let marker: ListMarker
    /// Start of the item text on the marker line. For an empty item it is
    /// after the marker and one space, as it is once the item has text.
    let contentStart: Int
    /// Column that continuation lines are indented to.
    let content: Int
    /// Index of the enclosing item. Nil for a top-level item.
    let parent: Int?
    /// Index of the sibling group in `widest`. Siblings are consecutive
    /// items of the same parent with the same bullet or delimiter.
    let group: Int
  }

  /// Line of the run, with its line break.
  struct Line {
    let range: NSRange
    /// Index of the item whose marker starts the line.
    let item: Int?
    /// Index of the item the line continues. Nil for an item line and for a
    /// line outside every item.
    let owner: Int?
    /// Number of leading characters of a continuation line that reach the
    /// owner content column.
    let continuation: Int
  }

  private(set) var items: [Item] = []
  private(set) var lines: [Line] = []
  /// Length of the widest ordered marker of each sibling group. Zero for a
  /// bullet group.
  private(set) var widest: [Int] = []

  /// Columns per tab.
  static let tab = 4

  /// Lays out the lines from `range.location` through `NSMaxRange(range)`,
  /// then the lines after it up to the end of the run. `range.location` must
  /// start a run, as `runStart(at:in:)` returns. `codeBlock` returns the start
  /// of the code block that holds an offset, or nil outside code blocks.
  init(source: NSString, range: NSRange, codeBlock: @escaping (Int) -> Int?) {
    var stack: [Int] = []
    // Open sibling group of each item, and of the top level. Text owned by an
    // item closes its group.
    var childGroup: [Int?] = []
    var topGroup: Int?
    var groupKinds: [unichar] = []
    // Whether the previous line is code, and the owner of the first line of
    // its block.
    var inCode = false
    var codeOwner: Int?
    // Item of the text on the previous line. Nil after a blank line, code,
    // an empty item, or text outside every item.
    var paragraphItem: Int?

    // Innermost item at or above `start` whose content column is at most
    // `column`.
    func enclosing(from start: Int?, column: Int) -> Int? {
      var candidate = start
      while let index = candidate, items[index].content > column {
        candidate = items[index].parent
      }
      return candidate
    }

    var location = range.location
    while location < source.length {
      let line = source.paragraphRange(for: NSRange(location: location, length: 0))
      if location >= NSMaxRange(range), Self.opensRun(line, in: source) { break }
      location = NSMaxRange(line)

      let text = MarkdownLine(line, in: source, tab: Self.tab, codeBlock: codeBlock)
      let column = text.column
      var item: MarkdownLine.Item?
      var isCode = false
      switch text.kind {
      case .blank:
        let owner = enclosing(from: stack.last, column: column)
        lines.append(continuationLine(line, owner: owner, in: source))
        paragraphItem = nil
        continue
      case .code(let role):
        if role != .open, inCode {
          lines.append(
            continuationLine(
              line, owner: enclosing(from: codeOwner, column: column), in: source))
          paragraphItem = nil
          continue
        }
        isCode = true
      case .item(let found):
        item = found
      case .interrupter, .paragraph:
        break
      }
      inCode = false

      if let item {
        let marker = item.marker
        // A marker indented four columns past the enclosing content is text.
        if item.indent < (stack.last.map { items[$0].content } ?? 0) + 4 {
          while let last = stack.last, items[last].content > item.indent { stack.removeLast() }
          let parent = stack.last
          let kind = Self.kind(of: marker, in: source)
          let open = parent.map { childGroup[$0] } ?? topGroup
          let group: Int
          if let open, groupKinds[open] == kind {
            group = open
          } else {
            group = groupKinds.count
            groupKinds.append(kind)
            widest.append(0)
          }
          if let parent { childGroup[parent] = group } else { topGroup = group }
          if marker.ordered { widest[group] = max(widest[group], marker.range.length) }

          let (contentStart, content) = Self.content(of: item)
          items.append(
            Item(
              marker: marker, contentStart: contentStart, content: content, parent: parent,
              group: group))
          childGroup.append(nil)
          stack.append(items.count - 1)
          lines.append(Line(range: line, item: items.count - 1, owner: nil, continuation: 0))
          paragraphItem = marker.hasText ? items.count - 1 : nil
          continue
        }
      }

      if let paragraphItem, !isCode, enclosing(from: stack.last, column: column) == nil,
        !text.startsBlock(in: source)
      {
        lines.append(
          Line(
            range: line, item: nil, owner: paragraphItem,
            continuation: text.textStart - line.location))
        continue
      }

      // Text or the first line of a code block.
      while let last = stack.last, items[last].content > column { stack.removeLast() }
      let owner = stack.last
      if let owner { childGroup[owner] = nil } else { topGroup = nil }
      if isCode {
        inCode = true
        codeOwner = owner
      }
      paragraphItem = isCode ? nil : owner
      lines.append(continuationLine(line, owner: owner, in: source))
    }
  }

  /// Continuation line owned by `owner`.
  private func continuationLine(_ line: NSRange, owner: Int?, in source: NSString) -> Line {
    guard let owner else { return Line(range: line, item: nil, owner: nil, continuation: 0) }
    let content = items[owner].content
    var column = 0
    var index = line.location
    while column < content, index < NSMaxRange(line),
      ListMarker.isSpace(source.character(at: index))
    {
      column = Self.advance(column, by: source.character(at: index))
      index += 1
    }
    return Line(range: line, item: nil, owner: owner, continuation: index - line.location)
  }

  /// Start of the run that holds `location`: the nearest line at or above it
  /// that opens a run, or the text start.
  static func runStart(at location: Int, in source: NSString) -> Int {
    var line = source.paragraphRange(
      for: NSRange(location: min(location, source.length), length: 0))
    while line.location > 0, !opensRun(line, in: source) {
      line = source.paragraphRange(for: NSRange(location: line.location - 1, length: 0))
    }
    return line.location
  }

  /// End of the run that holds the line before `location`: the start of the
  /// first line at or after `location` that opens a run, or the text end.
  static func runEnd(at location: Int, in source: NSString) -> Int {
    var location = location
    while location < source.length {
      let line = source.paragraphRange(for: NSRange(location: location, length: 0))
      if opensRun(line, in: source) { return line.location }
      location = NSMaxRange(line)
    }
    return source.length
  }

  /// Whether `line` has text at column 0 that is not a list marker, and
  /// interrupts a list, follows a blank line, or starts the text. Such a line
  /// is not a lazy continuation line, so no item encloses it and a run can
  /// start there.
  static func opensRun(_ line: NSRange, in source: NSString) -> Bool {
    guard line.length > 0 else { return false }
    let text = MarkdownLine(line, in: source)
    switch text.kind {
    case .blank, .item: return false
    case .interrupter: return true
    default: break
    }
    guard text.column == 0 else { return false }
    guard line.location > 0 else { return true }
    let above = source.paragraphRange(for: NSRange(location: line.location - 1, length: 0))
    if case .blank = MarkdownLine(above, in: source).kind { return true }
    return false
  }

  /// Start and column of the item text of `item`. An empty item and an item
  /// with five or more columns of spacing have their text one column after
  /// the marker.
  private static func content(of item: MarkdownLine.Item) -> (start: Int, column: Int) {
    let marker = item.marker
    let markerEnd = NSMaxRange(marker.range)
    let afterMarker = item.indent + marker.range.length
    if marker.spacingEnd == marker.lineEnd {
      return marker.hasSpacing ? (markerEnd + 1, afterMarker + 1) : (markerEnd, afterMarker)
    }
    if item.content - afterMarker >= 5 { return (markerEnd + 1, afterMarker + 1) }
    return (marker.spacingEnd, item.content)
  }

  /// Bullet character, or the delimiter of an ordered marker.
  private static func kind(of marker: ListMarker, in source: NSString) -> unichar {
    source.character(at: NSMaxRange(marker.range) - 1)
  }

  /// Column after `character` at `column`.
  private static func advance(_ column: Int, by character: unichar) -> Int {
    column + (character == 0x09 ? tab : 1)
  }

}
