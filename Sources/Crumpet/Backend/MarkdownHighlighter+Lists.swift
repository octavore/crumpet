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
    for index in 0..<node.childCount {
      guard let child = node.child(at: index) else { continue }
      let childRange = nsRange(child.byteRange, base: base)
      if (child.nodeType ?? "").hasPrefix("list_marker") {
        contentStart = NSMaxRange(childRange)
        continue
      }
      contentStart = childRange.location
      break
    }
    let lineStart = source.lineRange(for: NSRange(location: range.location, length: 0)).location
    let prefixLength = max(0, contentStart - lineStart)
    guard prefixLength > 0 else { return nil }

    let bodyFont: [NSAttributedString.Key: Any] = [.font: TextStyle.body.font]
    var indent = source.substring(with: NSRange(location: lineStart, length: prefixLength))
      .size(withAttributes: bodyFont).width
    var padding: CGFloat = 0
    if let marker = renderedMarker(node, in: source, base: base),
      marker.range.location >= lineStart, NSMaxRange(marker.range) <= contentStart
    {
      let leadingWidth = source.substring(
        with: NSRange(location: lineStart, length: marker.range.location - lineStart)
      ).size(withAttributes: bodyFont).width
      let afterWidth = source.substring(
        with: NSRange(
          location: NSMaxRange(marker.range), length: contentStart - NSMaxRange(marker.range))
      ).size(withAttributes: bodyFont).width
      let natural = leadingWidth + marker.width + marker.kern + afterWidth

      let digits = max(Self.reservedOrderedDigits, widestMarker - 1)
      let tabular: [NSAttributedString.Key: Any] = [.font: Self.tabularBodyFont]
      let column =
        String(repeating: "0", count: digits).size(withAttributes: tabular).width
        + max(".".size(withAttributes: tabular).width, ")".size(withAttributes: tabular).width)
      let columnStart = parentTextIndent ?? leadingWidth
      let aligned = columnStart + column + Self.orderedMarkerKern + afterWidth
      padding = max(0, aligned - natural)
      indent = natural + padding
    }

    let style = NSMutableParagraphStyle()
    style.setParagraphStyle(TextStyle.body.paragraphStyle)
    style.headIndent = indent
    // Attribute fixing applies each paragraph's first-character style to the
    // whole paragraph, so the style must start at the paragraph start, not at
    // a nested item's marker.
    storage.addAttribute(.paragraphStyle, value: style, range: source.paragraphRange(for: range))

    // Only the marker line is padded. Continuation paragraphs are indented by
    // their typed whitespace.
    if padding > 0 {
      let markerStyle = NSMutableParagraphStyle()
      markerStyle.setParagraphStyle(style)
      markerStyle.firstLineHeadIndent += padding
      let markerLine = source.paragraphRange(for: NSRange(location: range.location, length: 0))
      storage.addAttribute(.paragraphStyle, value: markerStyle, range: markerLine)
    }
    return indent
  }

  /// Rendered marker of a list item: the typed range, the drawn width,
  /// and the trailing kern. Nil for an item with no space after its marker.
  private func renderedMarker(
    _ node: Node, in source: NSString, base: Int
  ) -> (range: NSRange, width: CGFloat, kern: CGFloat)? {
    if let range = orderedMarker(node, in: source, base: base) {
      let width = source.substring(with: range)
        .size(withAttributes: [.font: Self.tabularBodyFont]).width
      return (range, width, Self.orderedMarkerKern)
    }
    guard let range = unorderedBulletMarker(node, in: source, base: base) else { return nil }
    let style = Typography.listBulletStyle
    guard let scalar = style.markerScalar else {
      let width = source.substring(with: range)
        .size(withAttributes: [.font: TextStyle.body.font]).width
      return (range, width, Self.bulletKern(style))
    }
    let markerFont = Typography.current.font(
      ofSize: Typography.baseSize * style.markerScale, weight: .regular)
    let width = String(scalar).size(withAttributes: [.font: markerFont]).width
    return (range, width, Self.bulletKern(style))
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
  static var orderedMarkerKern: CGFloat {
    Typography.baseSize * (orderedMarkerTrailingKern + listMarkerGap)
  }

  /// Kern after a bullet drawn in `style`, in points.
  static func bulletKern(_ style: ListBulletStyle) -> CGFloat {
    Typography.baseSize * (style.markerTrailingKern + listMarkerGap)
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
  /// glyph `Typography.listBulletStyle` selects. An ordered marker is only
  /// colored like a bullet.
  func tagUnorderedBullet(
    _ node: Node, in storage: NSTextStorage, source: NSString, base: Int
  ) {
    if let bulletRange = unorderedBulletMarker(node, in: source, base: base) {
      tagBullet(bulletRange, in: storage)
    } else if let markerRange = orderedMarker(node, in: source, base: base) {
      addColor(Typography.colorScheme.listBullet, to: markerRange, in: storage)
      storage.addAttribute(.font, value: Self.tabularBodyFont, range: markerRange)
      storage.addAttribute(
        .kern, value: Self.orderedMarkerKern,
        range: NSRange(location: NSMaxRange(markerRange) - 1, length: 1))
    }
  }

  /// Body font with fixed-width digits, so item text aligns across numbers.
  static var tabularBodyFont: PlatformFont {
    let body = TextStyle.body.font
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

  /// Tags the bullet of every empty unordered item (`- ` with only whitespace
  /// after it) in `ranges`. An empty item cannot interrupt a paragraph, so an
  /// empty nested item under an item's text is not parsed as a `list_item`.
  /// Lines in a code block according to `root` are skipped. With no `root`,
  /// every line is checked.
  func tagEmptyBullets(
    in ranges: [NSRange], root: Node?, source: NSString, storage: NSTextStorage
  ) {
    forEachLine(covering: ranges, in: source) { line in
      if let bullet = emptyBullet(in: line, source: source),
        root.map({ !enclosedByCodeBlock($0, at: bullet) }) ?? true
      {
        tagBullet(NSRange(location: bullet, length: 1), in: storage)
      }
    }
  }

  /// The bullet's offset if `line` is optional indentation, `-`, `*`, or `+`,
  /// then only spaces or tabs.
  private func emptyBullet(in line: NSRange, source: NSString) -> Int? {
    var index = line.location
    let end = line.location + line.length
    while index < end, isIndentation(source.character(at: index)) { index += 1 }
    guard index + 1 < end else { return nil }
    let bullet = source.character(at: index)
    guard bullet == 0x2D || bullet == 0x2A || bullet == 0x2B,  // - * +
      isIndentation(source.character(at: index + 1))
    else { return nil }
    var rest = index + 1
    while rest < end, isIndentation(source.character(at: rest)) { rest += 1 }
    guard rest == end || isNewline(source.character(at: rest)) else { return nil }
    return index
  }

  /// Applies the bullet tag, color, font, baseline offset, and kern.
  private func tagBullet(_ bulletRange: NSRange, in storage: NSTextStorage) {
    storage.addAttribute(.listBulletMarker, value: true, range: bulletRange)
    addColor(Typography.colorScheme.listBullet, to: bulletRange, in: storage)
    let style = Typography.listBulletStyle
    if let scalar = style.markerScalar {
      let markerFont = Typography.current.font(
        ofSize: Typography.baseSize * style.markerScale, weight: .regular)
      if style.markerScale != 1 {
        // `shouldSetLineFragmentRect` keeps the larger font from growing the line.
        storage.addAttribute(.font, value: markerFont, range: bulletRange)
      }
      // Centers the glyph on the body font's x-height.
      let glyphMid = markerFont.glyphBoundingRect(for: scalar).midY
      let offset = TextStyle.body.font.xHeight / 2 - glyphMid + style.markerRaise
      if abs(offset) > 0.01 {
        storage.addAttribute(.baselineOffset, value: offset, range: bulletRange)
      }
    }
    storage.addAttribute(.kern, value: Self.bulletKern(style), range: bulletRange)
  }
}
