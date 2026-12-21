import Foundation

/// List items that enclose a line, outermost first. The last item is the
/// nearest item above the line. Lines are fed in order through `advance`.
struct ListLevels {
  /// List item that encloses a line.
  struct Level {
    /// Indent column of the marker.
    let indent: Int
    /// Column where text after the marker starts.
    let content: Int
    /// Number of an ordered marker. Nil for a bullet.
    let number: Int?
  }

  private(set) var levels: [Level] = []

  /// Levels at the start of the line at `location`. Reads the lines of the
  /// run above it, as `ListLayout.runStart(at:in:)` returns.
  init(above location: Int, in source: NSString, tab: Int, codeBlock: @escaping (Int) -> Int?) {
    var position = ListLayout.runStart(at: location, in: source)
    while position < location {
      let range = source.paragraphRange(for: NSRange(location: position, length: 0))
      let line = MarkdownLine(range, in: source, tab: tab, codeBlock: codeBlock)
      advance(line.kind, column: line.column)
      position = NSMaxRange(range)
    }
  }

  /// Updates the levels for a line of `kind` with its text at `column`. A
  /// blank line and the lines of a code block after its first line change
  /// nothing. A text line or the first line of a code block ends the items it
  /// is not indented under.
  mutating func advance(_ kind: MarkdownLine.Kind, column: Int) {
    switch kind {
    case .blank, .code(.body), .code(.close):
      break
    case .interrupter:
      levels = []
    case .item(let item):
      levels.removeAll { $0.content > item.indent }
      levels.append(Level(indent: item.indent, content: item.content, number: item.number))
    case .paragraph, .code(.open):
      levels.removeAll { $0.content > column }
    }
  }

  /// Item that a marker at `column` is a sibling of. That is the outermost
  /// item whose content column is right of `column`. If no such item exists,
  /// it is the innermost item, which is the parent of the marker.
  func item(indentedAt column: Int) -> Level? {
    levels.first { $0.content > column } ?? levels.last
  }

  /// Whether some item has its text at or left of `column`.
  func encloses(column: Int) -> Bool {
    levels.contains { $0.content <= column }
  }
}

/// Edit that indents or dedents the list items in a selection. It is computed
/// from the text alone, in three steps. Classify the lines. Plan the text of
/// each line. Rebuild the text and map the selection.
///
/// Indent moves an item to the next deeper level among the items that enclose
/// it, and continues the numbering of that level. With no deeper level, the
/// item becomes a child of the item above, and an ordered child is renumbered
/// to 1. An item already deeper than the item above does not move.
///
/// Dedent moves an item to the indent of its parent, or one step left without
/// a parent. A text line or code fence of an item moves to the item content
/// column, or from there to the content column of the enclosing item, or to
/// column 0.
///
/// Lines nested under a moved item move with it, including lines past the
/// selection. A line is nested if it reaches the item content column. A
/// fenced code block moves as a unit.
struct ListShift {
  /// Range of the source the edit replaces.
  let range: NSRange
  /// Replacement text.
  let text: String
  /// Selection after the edit.
  let selection: NSRange

  /// Edit for `selection` in `source`, or nil if the selection holds no list
  /// item, and no text line to dedent. `step` is the number of columns an
  /// indent moves an item, and the number of columns of a tab. `codeBlock`
  /// returns the start of the fenced code block that holds an offset, or nil
  /// outside fenced blocks.
  init?(
    source: NSString, selection: NSRange, outdent: Bool, step: Int,
    codeBlock: @escaping (Int) -> Int?
  ) {
    let block = source.paragraphRange(for: selection)
    // A fenced block moves as a unit, so the edit starts at its opening line.
    var start = block.location
    if start < source.length {
      let first = MarkdownLine(block, in: source, tab: step)
      if let fence = codeBlock(first.textStart) {
        start = source.paragraphRange(for: NSRange(location: fence, length: 0)).location
      }
    }

    let lines = Lines(source: source, from: start, tab: step, codeBlock: codeBlock)
    let levels = ListLevels(above: start, in: source, tab: step, codeBlock: codeBlock)
    guard
      let plan = Self.plan(
        lines, source: source, levels: levels, selectionEnd: NSMaxRange(block),
        outdent: outdent, step: step, codeBlock: codeBlock)
    else { return nil }

    let end = NSMaxRange(plan.last!.range)
    self.range = NSRange(location: start, length: end - start)
    self.text = plan.map(\.out).joined()

    // Moves an original offset to where it lands in the new text, never
    // before the start of its own line.
    func mapped(_ offset: Int) -> Int {
      var shift = 0
      for line in plan {
        let delta = (line.out as NSString).length - line.range.length
        if offset < NSMaxRange(line.range) || NSMaxRange(line.range) == end {
          return max(offset + shift + delta, line.range.location + shift)
        }
        shift += delta
      }
      return offset + shift
    }
    let newStart = mapped(selection.location)
    let newEnd = selection.length == 0 ? newStart : mapped(NSMaxRange(selection))
    self.selection = NSRange(location: newStart, length: newEnd - newStart)
  }

  // MARK: Step 1: classify

  /// Lines of the source from an offset, classified when first read.
  private final class Lines {
    private let source: NSString
    private let tab: Int
    private let codeBlock: (Int) -> Int?
    private var read: [MarkdownLine] = []
    private var next: Int

    init(source: NSString, from start: Int, tab: Int, codeBlock: @escaping (Int) -> Int?) {
      self.source = source
      self.tab = tab
      self.codeBlock = codeBlock
      self.next = start
    }

    /// Line `index` from the start, or nil past the text end.
    subscript(index: Int) -> MarkdownLine? {
      while read.count <= index, next < source.length {
        let range = source.paragraphRange(for: NSRange(location: next, length: 0))
        read.append(MarkdownLine(range, in: source, tab: tab, codeBlock: codeBlock))
        next = NSMaxRange(range)
      }
      return index < read.count ? read[index] : nil
    }

    /// First line after `index` that is not blank.
    func nextNonBlank(after index: Int) -> MarkdownLine? {
      var index = index + 1
      while let line = self[index] {
        if case .blank = line.kind { index += 1 } else { return line }
      }
      return nil
    }
  }

  // MARK: Step 2: plan

  /// New text of a line.
  private struct Planned {
    let range: NSRange
    let out: String
  }

  /// Plans the text of the selected lines, and the lines nested under the
  /// last moved item. Nil if no line is handled.
  private static func plan(
    _ lines: Lines, source: NSString, levels seed: ListLevels, selectionEnd: Int,
    outdent: Bool, step: Int, codeBlock: (Int) -> Int?
  ) -> [Planned]? {
    var levels = seed
    var planned: [Planned] = []
    var handled = false
    var end = selectionEnd
    // Content column and column shift of the last moved item. Lines nested
    // under it move with it.
    var carry: (content: Int, shift: Int)?
    // Shift of the fenced block being planned. Every line of the block takes
    // the shift of its opening line.
    var inFence = false
    var fenceShift = 0

    var index = 0
    while let line = lines[index] {
      defer { index += 1 }
      var isBlank = false
      var role: MarkdownLine.CodeRole?
      switch line.kind {
      case .blank: isBlank = true
      case .code(let found): role = found
      default: break
      }
      let continuesFence =
        inFence
        && (role == .body || role == .close || (isBlank && codeBlock(line.textStart) != nil))
      if !continuesFence, role == nil { inFence = false }
      let nested = carry.map { !isBlank && line.column >= $0.content } ?? false

      if line.range.location >= end {
        if continuesFence {
          end = NSMaxRange(line.range)
        } else if isBlank {
          // A blank line past the selection is taken in only if a nested line
          // follows it.
          guard let carry, let next = lines.nextNonBlank(after: index),
            next.column >= carry.content
          else { break }
          end = NSMaxRange(line.range)
        } else if nested {
          end = NSMaxRange(line.range)
        } else {
          break
        }
      }

      let text = source.substring(with: line.range)
      var shift = 0
      var number: Int?
      var item: MarkdownLine.Item?
      if continuesFence {
        shift = fenceShift
      } else if role != nil {
        inFence = true
        fenceShift = 0
        if nested, let carry {
          fenceShift = carry.shift
        } else {
          carry = nil
          if outdent {
            // The fence moves like a text line of its item.
            handled = true
            if let target = outdentTarget(column: line.column, levels: levels.levels) {
              fenceShift = target - line.column
            }
          }
        }
        shift = fenceShift
      } else if isBlank {
        // A blank line stays and does not end the carry.
      } else if nested, let carry {
        shift = carry.shift
      } else if case .item(let found) = line.kind {
        handled = true
        item = found
        (shift, number) = itemShift(found, levels: levels.levels, outdent: outdent, step: step)
      } else {
        carry = nil
        if outdent, let target = outdentTarget(column: line.column, levels: levels.levels) {
          handled = true
          shift = target - line.column
        }
      }

      var out = shift == 0 ? text : shifted(text, by: shift, tab: step)
      if let number { out = renumbered(out, to: number) }
      let moved = MarkdownLine(
        NSRange(location: 0, length: (out as NSString).length), in: out as NSString, tab: step)
      if let item {
        // An item that did not move does not carry its nested lines, so
        // selected nested items are still shifted on their own.
        let columns = moved.column - line.column
        carry = columns == 0 ? nil : (item.content, columns)
      }
      if !continuesFence, !isBlank {
        levels.advance(role == nil ? moved.kind : .paragraph, column: moved.column)
      }
      planned.append(Planned(range: line.range, out: out))
    }
    return handled ? planned : nil
  }

  /// Column shift of an item line, and the number it takes if it is
  /// renumbered.
  private static func itemShift(
    _ item: MarkdownLine.Item, levels: [ListLevels.Level], outdent: Bool, step: Int
  ) -> (shift: Int, number: Int?) {
    if outdent {
      // The item moves to the indent of its parent, which makes it the
      // parent's sibling. Without a parent it moves one step left.
      let parent = levels.last { $0.content <= item.indent }
      return (-(parent.map { item.indent - $0.indent } ?? step), nil)
    }
    // The first item whose content column is right of the marker is the
    // sibling of the item. Without one, the item is already deeper than the
    // item above.
    guard let previous = levels.last,
      let sibling = levels.firstIndex(where: { $0.content > item.indent })
    else { return (0, nil) }
    if sibling + 1 < levels.count {
      // The item moves to the next deeper level and continues its numbering.
      let deeper = levels[sibling + 1]
      return (deeper.indent - item.indent, deeper.number.map { $0 + 1 })
    }
    // The item becomes a child of the item above. It must reach the parent's
    // content column, or it is not nested in Markdown. An ordered child
    // starts a new list at 1.
    return (max(step, previous.content - item.indent), 1)
  }

  /// Column that a text line or code fence at `column` moves to on dedent.
  /// That is the content column of the item it belongs to, or from there the
  /// content column of the enclosing item, or 0. Nil if no item encloses
  /// `column`. `levels` are the enclosing items, outermost first.
  static func outdentTarget(column: Int, levels: [ListLevels.Level]) -> Int? {
    guard let owner = levels.lastIndex(where: { $0.content <= column }) else { return nil }
    if column > levels[owner].content { return levels[owner].content }
    return owner > 0 ? levels[owner - 1].content : 0
  }

  // MARK: Text helpers

  /// `line` moved right by `shift` columns, or left by up to `-shift` columns
  /// of leading indentation. A tab counts as `tab` columns. A tab that spans
  /// past `-shift` columns is replaced by spaces for the columns left over.
  private static func shifted(_ line: String, by shift: Int, tab: Int) -> String {
    if shift >= 0 { return String(repeating: " ", count: shift) + line }
    let ns = line as NSString
    var removed = 0
    var index = 0
    while index < ns.length, removed < -shift {
      let character = ns.character(at: index)
      guard ListMarker.isSpace(character) else { break }
      removed += character == 0x09 ? tab : 1
      index += 1
    }
    let leftover = String(repeating: " ", count: max(removed + shift, 0))
    return leftover + ns.substring(from: index)
  }

  /// `line` with the number of its ordered marker replaced by `number`.
  /// Unchanged if the line has no ordered marker.
  private static func renumbered(_ line: String, to number: Int) -> String {
    let ns = line as NSString
    guard let range = ListMarker(line: ns)?.numberRange else { return line }
    return ns.replacingCharacters(in: range, with: String(number))
  }
}
