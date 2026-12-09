import Foundation
import SwiftTreeSitter

#if canImport(UIKit)
  import UIKit
#elseif canImport(AppKit)
  import AppKit
#endif

/// List item styling: the hanging indent and the rendered bullet.
extension MarkdownHighlighter {
  /// Sets a hanging indent so wrapped and continuation lines align under the
  /// item's text, and returns that indent. A nested item overrides it with its
  /// own deeper indent.
  ///
  /// Bullets and ordered markers are right-aligned in a shared marker column.
  /// The column fits `reservedOrderedDigits` digits, or the digits of the
  /// widest marker of the list (`widestMarker`) if that is longer. It also
  /// fits the wider of the `.` and `)` delimiters, so text aligns across
  /// delimiters. The column
  /// starts at `parentTextIndent` for a nested item, or after the leading
  /// indentation otherwise. A first-line indent pads the marker line, so item
  /// text lines up across bullet and ordered lists.
  @discardableResult
  func applyListIndent(
    _ node: Node, range: NSRange, in storage: NSTextStorage, source: NSString, base: Int,
    widestMarker: Int, parentTextIndent: CGFloat?
  ) -> CGFloat? {
    guard range.length > 0 else { return nil }
    // The prefix runs from the line start to the first child that is not the
    // marker. Measuring from the line start counts a nested item's leading
    // indentation, which tree-sitter assigns to the parent. An empty item has
    // no child after the marker, so its prefix ends at the marker end.
    var contentStart = range.location
    var markerEnd = range.location
    var hasContent = false
    for index in 0..<node.childCount {
      guard let child = node.child(at: index) else { continue }
      let childRange = nsRange(child.byteRange, base: base)
      if (child.nodeType ?? "").hasPrefix("list_marker") {
        contentStart = NSMaxRange(childRange)
        markerEnd = contentStart
        continue
      }
      contentStart = childRange.location
      hasContent = true
      break
    }
    let markerLine = source.lineRange(for: NSRange(location: range.location, length: 0))
    let lineStart = markerLine.location
    // Content that starts on a later line leaves the marker line empty. Its
    // text indent is that of an empty item.
    if hasContent, contentStart >= NSMaxRange(markerLine) {
      contentStart = markerEnd
      hasContent = false
    }
    // The space after the marker of an empty item counts as indentation, as
    // it does once the item has text.
    if !hasContent, contentStart < source.length, isIndentation(source.character(at: contentStart))
    {
      contentStart += 1
    }
    guard
      let (indent, padding) = itemIndent(
        lineStart: lineStart, contentStart: contentStart,
        marker: renderedMarker(node, in: source, base: base), source: source,
        widestMarker: widestMarker, parentTextIndent: parentTextIndent)
    else { return nil }
    // Indented lines under an empty item are not part of its node.
    let itemRange =
      hasContent
      ? range
      : NSUnionRange(
        range,
        continuation(after: markerLine, indentedTo: contentStart + 1 - lineStart, in: source))
    applyItemIndent(
      indent, padding: padding, contentColumn: contentStart - lineStart, itemRange: itemRange,
      markerLine: range.location, in: storage, source: source)
    return indent
  }

  /// Text indent of a list item and the padding of its marker line. The
  /// marker line runs from `lineStart` to `contentStart`. Nil if that run is
  /// empty.
  private func itemIndent(
    lineStart: Int, contentStart: Int, marker: (range: NSRange, width: CGFloat, kern: CGFloat)?,
    source: NSString, widestMarker: Int, parentTextIndent: CGFloat?
  ) -> (indent: CGFloat, padding: CGFloat)? {
    let prefixLength = max(0, contentStart - lineStart)
    guard prefixLength > 0 else { return nil }

    let bodyFont: [NSAttributedString.Key: Any] = [.font: style.bodyFont]
    let width = source.substring(with: NSRange(location: lineStart, length: prefixLength))
      .size(withAttributes: bodyFont).width
    guard let marker, marker.range.location >= lineStart, NSMaxRange(marker.range) <= contentStart
    else { return (width, 0) }

    let leadingWidth = source.substring(
      with: NSRange(location: lineStart, length: marker.range.location - lineStart)
    ).size(withAttributes: bodyFont).width
    let afterWidth = source.substring(
      with: NSRange(
        location: NSMaxRange(marker.range), length: contentStart - NSMaxRange(marker.range))
    ).size(withAttributes: bodyFont).width
    let natural = leadingWidth + marker.width + marker.kern + afterWidth

    let digits = max(Self.reservedOrderedDigits, widestMarker - 1)
    let tabular: [NSAttributedString.Key: Any] = [.font: tabularBodyFont]
    let column =
      String(repeating: "0", count: digits).size(withAttributes: tabular).width
      + max(".".size(withAttributes: tabular).width, ")".size(withAttributes: tabular).width)
    let columnStart = parentTextIndent ?? leadingWidth
    let aligned = columnStart + column + orderedMarkerKern + afterWidth
    let padding = max(0, aligned - natural)
    return (natural + padding, padding)
  }

  /// Sets `indent` as the head indent of the item lines of `itemRange`, and
  /// pads the line at `markerLine` by `padding`. Item lines are the marker
  /// line and lines indented to `contentColumn`. They are marked as
  /// continuation lines with `contentColumn`. Other lines keep the indent of
  /// an enclosing item they reach, or the body style. This covers lazy
  /// continuation lines and the lines a nested item range reaches past its
  /// end.
  private func applyItemIndent(
    _ indent: CGFloat, padding: CGFloat, contentColumn: Int, itemRange range: NSRange,
    markerLine: Int, in storage: NSTextStorage, source: NSString
  ) {
    let itemStyle = NSMutableParagraphStyle()
    itemStyle.setParagraphStyle(TextStyle.body.paragraphStyle(in: style))
    itemStyle.headIndent = indent
    // Only the marker line is padded. `alignListContinuations` indents the
    // continuation lines once their fonts are set.
    let markerStyle = NSMutableParagraphStyle()
    markerStyle.setParagraphStyle(itemStyle)
    markerStyle.firstLineHeadIndent += padding
    let marker = source.paragraphRange(for: NSRange(location: markerLine, length: 0))

    // Attribute fixing applies each paragraph's first-character style to the
    // whole paragraph, so styles are set on whole lines, not from a nested
    // item's marker.
    let paragraphs = source.paragraphRange(for: range)
    indentedParagraphs.append(paragraphs)
    forEachLine(covering: [paragraphs], in: source) { line in
      if line.location == marker.location {
        storage.addAttribute(.paragraphStyle, value: markerStyle, range: line)
        storage.removeAttribute(.listContinuation, range: line)
      } else if indentation(of: line, upTo: contentColumn, in: source) == contentColumn {
        storage.addAttribute(.paragraphStyle, value: itemStyle, range: line)
        storage.addAttribute(.listContinuation, value: contentColumn, range: line)
      }
    }
  }

  /// Number of leading spaces and tabs of `line`, up to `limit`.
  private func indentation(of line: NSRange, upTo limit: Int, in source: NSString) -> Int {
    var count = 0
    while count < limit, count < line.length,
      isIndentation(source.character(at: line.location + count))
    {
      count += 1
    }
    return count
  }

  /// Aligns the text of list continuation lines in `ranges` with the item
  /// text. Leading whitespace up to the item content column is drawn within
  /// the hanging indent. Further whitespace, such as the indent of code in
  /// the item, is drawn after it. Runs after block styling, since the
  /// whitespace width depends on the line font.
  func alignListContinuations(in ranges: [NSRange], source: NSString, storage: NSTextStorage) {
    forEachLine(covering: ranges, in: source) { line in
      guard
        let column = storage.attribute(.listContinuation, at: line.location, effectiveRange: nil)
          as? Int,
        let itemStyle = storage.attribute(.paragraphStyle, at: line.location, effectiveRange: nil)
          as? NSParagraphStyle
      else { return }
      // Indentation is drawn in the body font, so code lines line up with
      // fence lines.
      let leading = indentation(of: line, upTo: line.length, in: source)
      if leading > 0 {
        storage.addAttribute(
          .font, value: style.bodyFont, range: NSRange(location: line.location, length: leading))
      }
      let count = indentation(of: line, upTo: column, in: source)
      let width = storage.attributedSubstring(from: NSRange(location: line.location, length: count))
        .size().width
      let aligned = NSMutableParagraphStyle()
      aligned.setParagraphStyle(itemStyle)
      aligned.firstLineHeadIndent = max(0, itemStyle.headIndent - width)
      storage.addAttribute(.paragraphStyle, value: aligned, range: line)
    }
  }

  /// Rendered marker of a list item: the typed range, the drawn width,
  /// and the trailing kern. Nil for an item with no space after its marker.
  private func renderedMarker(
    _ node: Node, in source: NSString, base: Int
  ) -> (range: NSRange, width: CGFloat, kern: CGFloat)? {
    if let range = orderedMarker(node, in: source, base: base) {
      return renderedOrdered(range, in: source)
    }
    guard let range = unorderedBulletMarker(node, in: source, base: base) else { return nil }
    return renderedBullet(range, in: source)
  }

  /// Rendered ordered marker at `range`: the drawn width and the trailing kern.
  private func renderedOrdered(
    _ range: NSRange, in source: NSString
  ) -> (range: NSRange, width: CGFloat, kern: CGFloat) {
    let width = source.substring(with: range)
      .size(withAttributes: [.font: tabularBodyFont]).width
    return (range, width, orderedMarkerKern)
  }

  /// Rendered bullet at `range`: the drawn width and the trailing kern.
  private func renderedBullet(
    _ range: NSRange, in source: NSString
  ) -> (range: NSRange, width: CGFloat, kern: CGFloat) {
    let bullet = style.listBulletStyle
    guard let scalar = bullet.markerScalar else {
      let width = source.substring(with: range)
        .size(withAttributes: [.font: style.bodyFont]).width
      return (range, width, bulletKern(bullet))
    }
    let markerFont = style.family.font(
      ofSize: style.baseSize * bullet.markerScale, weight: .regular,
      customFontName: style.customFontName)
    let width = String(scalar).size(withAttributes: [.font: markerFont]).width
    return (range, width, bulletKern(bullet))
  }

  /// Length of the widest ordered marker among the items of `list`, at least
  /// `reservedOrderedDigits` digits plus the delimiter. Zero for an unordered
  /// list.
  func widestOrderedMarker(in list: Node, source: NSString, base: Int) -> Int {
    var widest = 0
    for index in 0..<list.childCount {
      guard let item = list.child(at: index), item.nodeType == "list_item",
        let range = orderedMarker(item, in: source, base: base)
      else { continue }
      widest = max(widest, range.length, Self.reservedOrderedDigits + 1)
    }
    return widest
  }

  /// Digit count the marker column of every list reserves space for. Ordered
  /// items 1 to 99 then align without shifting as the list grows.
  static let reservedOrderedDigits = 2

  /// Space between an ordered marker and the item text, as a multiple of the
  /// body size. Applied as kerning on the delimiter, together with
  /// `listMarkerGap`.
  static let orderedMarkerTrailingKern: CGFloat = 0.2

  /// Extra space between every list marker and the item text, as a multiple
  /// of the body size. Added to the trailing kern of bullets and ordered
  /// markers.
  static let listMarkerGap: CGFloat = 0.35

  /// Kern after an ordered marker, in points.
  var orderedMarkerKern: CGFloat {
    style.baseSize * (Self.orderedMarkerTrailingKern + Self.listMarkerGap)
  }

  /// Kern after a bullet drawn in `bullet`, in points.
  func bulletKern(_ bullet: ListBulletStyle) -> CGFloat {
    style.baseSize * (bullet.markerTrailingKern + Self.listMarkerGap)
  }

  /// The range of an unordered item's bullet character, or nil for an
  /// ordered item.
  private func unorderedBulletMarker(
    _ node: Node, in source: NSString, base: Int
  ) -> NSRange? {
    for index in 0..<node.childCount {
      guard let child = node.child(at: index) else { continue }
      guard (child.nodeType ?? "").hasPrefix("list_marker") else { continue }
      let markerRange = nsRange(child.byteRange, base: base)
      guard markerRange.length > 0,
        markerRange.location + markerRange.length <= source.length
      else { return nil }
      let text = source.substring(with: markerRange)
      let leading = text.prefix { $0 == " " || $0 == "\t" }.count
      // A bullet with no space after it is an empty item, which stays unrendered.
      let afterLeading = text.dropFirst(leading)
      guard let bullet = afterLeading.first,
        bullet == "-" || bullet == "*" || bullet == "+",
        let next = afterLeading.dropFirst().first, next == " " || next == "\t"
      else { return nil }
      return NSRange(location: markerRange.location + leading, length: 1)
    }
    return nil
  }

  /// The range of an ordered item's number and delimiter (`1.` or `1)`), or
  /// nil for an unordered item.
  private func orderedMarker(
    _ node: Node, in source: NSString, base: Int
  ) -> NSRange? {
    for index in 0..<node.childCount {
      guard let child = node.child(at: index) else { continue }
      guard (child.nodeType ?? "").hasPrefix("list_marker") else { continue }
      let markerRange = nsRange(child.byteRange, base: base)
      guard markerRange.length > 0,
        markerRange.location + markerRange.length <= source.length
      else { return nil }
      let text = source.substring(with: markerRange)
      let leading = text.prefix { $0 == " " || $0 == "\t" }.count
      let marker = text.dropFirst(leading).prefix { !$0.isWhitespace }
      guard let delimiter = marker.last, delimiter == "." || delimiter == ")",
        marker.dropLast().allSatisfy(\.isNumber), marker.count > 1
      else { return nil }
      return NSRange(
        location: markerRange.location + leading, length: (String(marker) as NSString).length)
    }
    return nil
  }

  /// Tags an unordered item's bullet so the layout manager draws it as the
  /// glyph `EditorStyle.listBulletStyle` selects. An ordered marker is only
  /// colored like a bullet.
  func tagUnorderedBullet(
    _ node: Node, in storage: NSTextStorage, source: NSString, base: Int
  ) {
    if let bulletRange = unorderedBulletMarker(node, in: source, base: base) {
      tagBullet(bulletRange, in: storage)
    } else if let markerRange = orderedMarker(node, in: source, base: base) {
      tagOrderedMarker(markerRange, in: storage)
    }
  }

  /// Applies the bullet color, tabular font, and kern to an ordered marker.
  private func tagOrderedMarker(_ markerRange: NSRange, in storage: NSTextStorage) {
    addColor(style.colorScheme.listBullet, to: markerRange, in: storage)
    storage.addAttribute(.font, value: tabularBodyFont, range: markerRange)
    storage.addAttribute(
      .kern, value: orderedMarkerKern,
      range: NSRange(location: NSMaxRange(markerRange) - 1, length: 1))
  }

  /// Body font with fixed-width digits, so item text aligns across numbers.
  var tabularBodyFont: PlatformFont {
    let body = style.bodyFont
    #if canImport(UIKit)
      let features: [[UIFontDescriptor.FeatureKey: Int]] = [
        [
          .type: kNumberSpacingType,
          .selector: kMonospacedNumbersSelector,
        ]
      ]
      let descriptor = body.fontDescriptor.addingAttributes([.featureSettings: features])
      return UIFont(descriptor: descriptor, size: body.pointSize)
    #else
      let features: [[NSFontDescriptor.FeatureKey: Int]] = [
        [
          .typeIdentifier: kNumberSpacingType,
          .selectorIdentifier: kMonospacedNumbersSelector,
        ]
      ]
      let descriptor = body.fontDescriptor.addingAttributes([.featureSettings: features])
      return NSFont(descriptor: descriptor, size: body.pointSize) ?? body
    #endif
  }

  /// Tags the marker of every empty item (`- ` or `1. ` with only whitespace
  /// after it) in `ranges`. An empty item cannot interrupt a paragraph, so an
  /// empty nested item under an item's text is not parsed as a `list_item`.
  /// Lines in a code block according to `root` are skipped. With no `root`,
  /// every line is checked.
  func tagEmptyMarkers(
    in ranges: [NSRange], root: Node?, source: NSString, storage: NSTextStorage
  ) {
    forEachLine(covering: ranges, in: source) { line in
      guard let marker = emptyMarker(in: line, source: source),
        root.map({ !enclosedByCodeBlock($0, at: marker.range.location) }) ?? true
      else { return }
      if marker.ordered {
        tagOrderedMarker(marker.range, in: storage)
      } else {
        tagBullet(marker.range, in: storage)
      }
    }
  }

  /// Indents every empty item in `ranges` that `root` does not parse as a
  /// list item, as a list item at that position would be indented. Lines in
  /// a code block are skipped.
  func indentEmptyMarkers(
    in ranges: [NSRange], root: Node, source: NSString, storage: NSTextStorage
  ) {
    forEachLine(covering: ranges, in: source) { line in
      guard let marker = emptyMarker(in: line, source: source),
        !enclosedByCodeBlock(root, at: marker.range.location),
        !isItemMarker(root, at: marker.range.location)
      else { return }
      let parentTextIndent = parentItemTextIndent(
        above: line, column: marker.range.location - line.location, root: root, source: source,
        storage: storage)
      let rendered =
        marker.ordered
        ? renderedOrdered(marker.range, in: source) : renderedBullet(marker.range, in: source)
      // A lone ordered item reserves the same digits as a list of one item.
      let widest = marker.ordered ? max(marker.range.length, Self.reservedOrderedDigits + 1) : 0
      // The content starts after the marker and one space, as it does once
      // the item has text.
      let contentStart = NSMaxRange(marker.range) + 1
      guard
        let (indent, padding) = itemIndent(
          lineStart: line.location, contentStart: contentStart, marker: rendered,
          source: source, widestMarker: widest, parentTextIndent: parentTextIndent)
      else { return }
      let contentColumn = contentStart - line.location
      applyItemIndent(
        indent, padding: padding, contentColumn: contentColumn,
        itemRange: NSUnionRange(
          line, continuation(after: line, indentedTo: contentColumn, in: source)),
        markerLine: line.location, in: storage, source: source)
    }
  }

  /// The lines after `line` that are indented to `column` or further, up to
  /// the first line that is not. Blank lines between them are included. Empty
  /// if no line follows.
  private func continuation(after line: NSRange, indentedTo column: Int, in source: NSString)
    -> NSRange
  {
    var end = NSMaxRange(line)
    var location = end
    while location < source.length {
      let next = source.paragraphRange(for: NSRange(location: location, length: 0))
      var index = next.location
      while index < NSMaxRange(next), isIndentation(source.character(at: index)) { index += 1 }
      let blank = index >= NSMaxRange(next) || isNewline(source.character(at: index))
      if !blank {
        guard index - next.location >= column else { break }
        end = NSMaxRange(next)
      }
      location = NSMaxRange(next)
    }
    return NSRange(location: end, length: 0)
  }

  /// Text indent of the list item that encloses an item whose marker is at
  /// `column` characters into `line`. The parent is the nearest item line
  /// above with its marker at a smaller column. Its head indent is the parent
  /// text indent. Nil if a line at column 0 that is not a list item comes
  /// first. Blank lines and lines in a code block are skipped.
  private func parentItemTextIndent(
    above line: NSRange, column: Int, root: Node, source: NSString, storage: NSTextStorage
  ) -> CGFloat? {
    var location = line.location
    while location > 0 {
      let above = source.paragraphRange(for: NSRange(location: location - 1, length: 0))
      location = above.location
      if let marker = listMarker(in: above, source: source) {
        guard marker.range.location - above.location < column,
          !enclosedByCodeBlock(root, at: marker.range.location)
        else { continue }
        let style =
          storage.attribute(.paragraphStyle, at: above.location, effectiveRange: nil)
          as? NSParagraphStyle
        return style.flatMap { $0.headIndent > 0 ? $0.headIndent : nil }
      }
      if endsLists(above, root: root, source: source) { return nil }
    }
    return nil
  }

  /// Whether `line` starts at column 0 with text that is not a list marker
  /// and not code. An empty item below such a line has no parent above it.
  private func endsLists(_ line: NSRange, root: Node, source: NSString) -> Bool {
    guard line.length > 0, listMarker(in: line, source: source) == nil else { return false }
    let first = source.character(at: line.location)
    return !isIndentation(first) && !isNewline(first)
      && !enclosedByCodeBlock(root, at: line.location)
  }

  /// Whether the character at `offset` is part of the marker of a list item
  /// in `root`. A marker the parser could not place in an item is not.
  private func isItemMarker(_ root: Node, at offset: Int) -> Bool {
    let byte = UInt32(offset * 2)
    var node = root.descendant(in: byte..<byte)
    while let current = node {
      if (current.nodeType ?? "").hasPrefix("list_marker") {
        return current.parent?.nodeType == "list_item"
      }
      node = current.parent
    }
    return false
  }

  /// Lines holding an empty list item that a restyle of `ranges` can
  /// re-indent. Their indent comes from the items above. The scan runs from
  /// the first range to the first line after the last range that ends the
  /// lists above it.
  func emptyMarkerLines(after ranges: [NSRange], root: Node, in source: NSString) -> [NSRange] {
    guard let first = ranges.map(\.location).min(), let last = ranges.map(NSMaxRange).max()
    else { return [] }
    var lines: [NSRange] = []
    var location = min(first, source.length)
    while location < source.length {
      let line = source.paragraphRange(for: NSRange(location: location, length: 0))
      if emptyMarker(in: line, source: source) != nil {
        lines.append(line)
      } else if line.location >= last, endsLists(line, root: root, source: source) {
        break
      }
      location = NSMaxRange(line)
    }
    return lines
  }

  /// The marker range of `line` if it is optional indentation, a bullet
  /// (`-`, `*`, `+`) or an ordered marker (`1.`, `1)`), then only spaces or
  /// tabs, with at least one.
  private func emptyMarker(in line: NSRange, source: NSString) -> (range: NSRange, ordered: Bool)? {
    guard let marker = listMarker(in: line, source: source) else { return nil }
    let end = line.location + line.length
    var index = NSMaxRange(marker.range)
    guard index < end, isIndentation(source.character(at: index)) else { return nil }
    while index < end, isIndentation(source.character(at: index)) { index += 1 }
    guard index == end || isNewline(source.character(at: index)) else { return nil }
    return marker
  }

  /// The marker range of `line` if it is optional indentation, then a bullet
  /// (`-`, `*`, `+`) or an ordered marker (`1.`, `1)`), then a space, a tab,
  /// or the line end.
  private func listMarker(in line: NSRange, source: NSString) -> (range: NSRange, ordered: Bool)? {
    var index = line.location
    let end = line.location + line.length
    while index < end, isIndentation(source.character(at: index)) { index += 1 }
    let start = index
    guard index < end else { return nil }
    let first = source.character(at: index)
    let ordered: Bool
    if first == 0x2D || first == 0x2A || first == 0x2B {  // - * +
      index += 1
      ordered = false
    } else {
      // Up to nine digits, then `.` or `)`.
      while index < end, index - start < 9, (0x30...0x39).contains(source.character(at: index)) {
        index += 1
      }
      guard index > start, index < end,
        source.character(at: index) == 0x2E || source.character(at: index) == 0x29
      else { return nil }
      index += 1
      ordered = true
    }
    guard
      index == end || isIndentation(source.character(at: index))
        || isNewline(source.character(at: index))
    else { return nil }
    return (NSRange(location: start, length: index - start), ordered)
  }

  /// Applies the bullet tag, color, font, baseline offset, and kern.
  private func tagBullet(_ bulletRange: NSRange, in storage: NSTextStorage) {
    storage.addAttribute(.listBulletMarker, value: true, range: bulletRange)
    addColor(style.colorScheme.listBullet, to: bulletRange, in: storage)
    let bullet = style.listBulletStyle
    if let scalar = bullet.markerScalar {
      let markerFont = style.family.font(
        ofSize: style.baseSize * bullet.markerScale, weight: .regular,
        customFontName: style.customFontName)
      if bullet.markerScale != 1 {
        // `shouldSetLineFragmentRect` keeps the larger font from growing the line.
        storage.addAttribute(.font, value: markerFont, range: bulletRange)
      }
      // Centers the glyph on the body font's x-height.
      let glyphMid = markerFont.glyphBoundingRect(for: scalar).midY
      let offset = style.bodyFont.xHeight / 2 - glyphMid + bullet.markerRaise
      if abs(offset) > 0.01 {
        storage.addAttribute(.baselineOffset, value: offset, range: bulletRange)
      }
    }
    storage.addAttribute(.kern, value: bulletKern(bullet), range: bulletRange)
  }
}
