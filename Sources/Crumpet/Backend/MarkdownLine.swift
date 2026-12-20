import Foundation

/// Classification of one Markdown line. The highlighter's list layout and the
/// list editing commands share it. It reads the line text, and the parse tree
/// through `codeBlock`, and needs no text view.
struct MarkdownLine {
  /// List item line.
  struct Item {
    let marker: ListMarker
    /// Indent column of the marker.
    let indent: Int
    /// Column after the marker and its spacing.
    let content: Int

    /// Number of an ordered marker. Nil for a bullet.
    var number: Int? { marker.number }

    /// Whether no text follows the marker and its task checkbox.
    var isEmpty: Bool { !marker.hasText }
  }

  /// Place of a code line in its block.
  enum CodeRole {
    /// First line of the block.
    case open
    /// Line between the first line and the closing delimiter.
    case body
    /// Closing delimiter line of a fenced block.
    case close
  }

  enum Kind {
    /// Empty line, or a line of only spaces and tabs.
    case blank
    /// List item line. A thematic break such as `- - -` is not an item.
    case item(Item)
    /// Line inside a code block, as the parse tree reports it.
    case code(CodeRole)
    /// ATX heading, code fence, or thematic break at column 0. Such a line
    /// ends the list above it.
    case interrupter
    /// Any other line with text.
    case paragraph
  }

  /// Line range, with its line break.
  let range: NSRange
  /// Column of the first character that is not a space or tab.
  let column: Int
  /// Offset of that character.
  let textStart: Int
  let kind: Kind

  /// Classifies `range`, one line of `source`. A tab counts as `tab`
  /// columns. `codeBlock` returns the start of the code block that holds an
  /// offset, or nil outside code blocks. Without it, no line is code.
  init(_ range: NSRange, in source: NSString, tab: Int = 4, codeBlock: ((Int) -> Int?)? = nil) {
    var column = 0
    var index = range.location
    while index < NSMaxRange(range), ListMarker.isSpace(source.character(at: index)) {
      column += source.character(at: index) == 0x09 ? tab : 1
      index += 1
    }
    self.range = range
    self.column = column
    self.textStart = index
    self.kind = Self.classify(
      range, column: column, textStart: index, tab: tab, source, codeBlock)
  }

  private static func classify(
    _ range: NSRange, column: Int, textStart: Int, tab: Int, _ source: NSString,
    _ codeBlock: ((Int) -> Int?)?
  ) -> Kind {
    if textStart >= NSMaxRange(range) || isLineBreak(source.character(at: textStart)) {
      return .blank
    }
    if let codeBlock, let start = codeBlock(textStart) {
      return .code(codeRole(range, textStart: textStart, blockStart: start, source, codeBlock))
    }
    if isThematicBreak(range, in: source) { return column == 0 ? .interrupter : .paragraph }
    if let marker = ListMarker(in: range, of: source) {
      let content = marker.contentColumn(indent: column, in: source, tab: tab)
      return .item(Item(marker: marker, indent: column, content: content))
    }
    if column == 0,
      isHeading(range, textStart: textStart, in: source)
        || isFence(range, textStart: textStart, in: source)
    {
      return .interrupter
    }
    return .paragraph
  }

  /// Role of a code line. A fence delimiter line is the closing line if the
  /// next line is outside the block.
  private static func codeRole(
    _ range: NSRange, textStart: Int, blockStart: Int, _ source: NSString,
    _ codeBlock: (Int) -> Int?
  ) -> CodeRole {
    if blockStart >= range.location { return .open }
    guard isFence(range, textStart: textStart, in: source) else { return .body }
    let next = NSMaxRange(range)
    guard next < source.length else { return .close }
    let line = source.paragraphRange(for: NSRange(location: next, length: 0))
    var index = line.location
    while index < NSMaxRange(line), ListMarker.isSpace(source.character(at: index)) { index += 1 }
    return codeBlock(index) == blockStart ? .body : .close
  }

  /// Whether the text of this line opens a block that ends a paragraph: an
  /// ATX heading, a thematic break, a code fence, or a block quote. A lazy
  /// continuation line is none of these.
  func startsBlock(in source: NSString) -> Bool {
    source.character(at: textStart) == 0x3E
      || Self.isHeading(range, textStart: textStart, in: source)
      || Self.isFence(range, textStart: textStart, in: source)
      || Self.isThematicBreak(range, in: source)
  }

  /// Whether `range` is one to six `#` followed by a space, a tab, or the
  /// line end.
  private static func isHeading(_ range: NSRange, textStart: Int, in source: NSString) -> Bool {
    var index = textStart
    while index < NSMaxRange(range), source.character(at: index) == 0x23 { index += 1 }
    guard index > textStart, index - textStart <= 6 else { return false }
    return index == NSMaxRange(range) || ListMarker.isSpace(source.character(at: index))
      || isLineBreak(source.character(at: index))
  }

  /// Whether `range` has three or more backticks or tildes of one kind at
  /// `textStart`.
  private static func isFence(_ range: NSRange, textStart: Int, in source: NSString) -> Bool {
    let first = source.character(at: textStart)
    guard first == 0x60 || first == 0x7E else { return false }
    var index = textStart
    while index < NSMaxRange(range), source.character(at: index) == first { index += 1 }
    return index - textStart >= 3
  }

  /// Whether `range` is three or more `-`, `*`, or `_` of one kind, with only
  /// spaces and tabs between them.
  private static func isThematicBreak(_ range: NSRange, in source: NSString) -> Bool {
    var mark: unichar?
    var count = 0
    for index in range.location..<NSMaxRange(range) {
      let character = source.character(at: index)
      if ListMarker.isSpace(character) || isLineBreak(character) { continue }
      guard character == 0x2D || character == 0x2A || character == 0x5F else { return false }
      if let mark, mark != character { return false }
      mark = character
      count += 1
    }
    return count >= 3
  }

  static func isLineBreak(_ character: unichar) -> Bool {
    character == 0x0A || character == 0x0D || character == 0x2028 || character == 0x2029
  }
}
