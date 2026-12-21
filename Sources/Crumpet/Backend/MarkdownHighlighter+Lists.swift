import Foundation
import SwiftTreeSitter

#if canImport(UIKit)
  import UIKit
#elseif canImport(AppKit)
  import AppKit
#endif

/// List item styling: the hanging indent and the rendered bullet.
extension MarkdownHighlighter {
  /// Lays out the lists in `range` and sets the hanging indent of its lines.
  /// Lines above `range` in the same run are read for context. Returns the
  /// layout for `tagListMarkers`.
  ///
  /// Bullets and ordered markers are right-aligned in a shared marker column.
  /// The column fits `reservedOrderedDigits` digits, or the digits of the
  /// widest marker of the sibling group if that is longer. It also fits the
  /// wider of the `.` and `)` delimiters, so text aligns across delimiters.
  /// The column starts at the parent text indent for a nested item, or after
  /// the leading indentation otherwise. A first-line indent pads the marker
  /// line, so item text lines up across bullet and ordered lists.
  ///
  /// Continuation lines get the indent of the item they continue and are
  /// marked with `.listContinuation`. `alignListContinuations` indents their
  /// first line once their fonts are set.
  func applyListLayout(
    in range: NSRange, root: Node, source: NSString, storage: NSTextStorage
  ) -> ListLayout {
    let start = ListLayout.runStart(at: range.location, in: source)
    let layout = ListLayout(
      source: source, range: NSRange(location: start, length: NSMaxRange(range) - start)
    ) { [self] offset in codeBlockStart(root, at: offset) }

    // Parents come before their children, so a parent indent is known first.
    var indents: [(indent: CGFloat, padding: CGFloat)?] = []
    for item in layout.items {
      let widest = layout.widest[item.group]
      indents.append(
        itemIndent(
          lineStart: item.marker.lineStart, contentStart: item.contentStart,
          marker: renderedMarker(item.marker, in: source), source: source,
          widestMarker: widest > 0 ? max(widest, Self.reservedOrderedDigits + 1) : 0,
          parentTextIndent: item.parent.flatMap { indents[$0]?.indent }))
    }

    for line in layout.lines where NSLocationInRange(line.range.location, range) {
      if let item = line.item, let (indent, padding) = indents[item] {
        storage.addAttribute(
          .paragraphStyle, value: itemStyle(indent, padding: padding, line: line.range, storage),
          range: line.range)
      } else if let owner = line.owner, let (indent, _) = indents[owner] {
        storage.addAttribute(
          .paragraphStyle, value: itemStyle(indent, padding: 0, line: line.range, storage),
          range: line.range)
        storage.addAttribute(.listContinuation, value: line.continuation, range: line.range)
      }
    }
    return layout
  }

  /// Paragraph style of `line` with `indent` as the head indent and the first
  /// line padded by `padding`.
  private func itemStyle(
    _ indent: CGFloat, padding: CGFloat, line: NSRange, _ storage: NSTextStorage
  ) -> NSParagraphStyle {
    let current =
      storage.attribute(.paragraphStyle, at: line.location, effectiveRange: nil)
      as? NSParagraphStyle ?? TextStyle.body.paragraphStyle(in: style)
    let result = NSMutableParagraphStyle()
    result.setParagraphStyle(current)
    result.headIndent = indent
    result.firstLineHeadIndent = current.firstLineHeadIndent + padding
    return result
  }

  /// Tags the markers of the item lines of `layout` in `range`.
  func tagListMarkers(_ layout: ListLayout, in range: NSRange, storage: NSTextStorage) {
    for line in layout.lines where NSLocationInRange(line.range.location, range) {
      guard let item = line.item else { continue }
      tagListMarker(layout.items[item].marker, in: storage)
    }
  }

  /// Tags a bullet so the layout manager draws it as the glyph
  /// `EditorStyle.listBulletStyle` selects. A bullet with no space after it
  /// stays unrendered. An ordered marker is only colored like a bullet.
  func tagListMarker(_ marker: ListMarker, in storage: NSTextStorage) {
    if marker.ordered {
      tagOrderedMarker(marker.range, in: storage)
    } else if marker.hasSpacing {
      tagBullet(marker.range, in: storage)
    }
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
      // `column` counts leading whitespace characters, so it is a length.
      let width = storage.attributedSubstring(
        from: NSRange(location: line.location, length: column)
      ).size().width
      let aligned = NSMutableParagraphStyle()
      aligned.setParagraphStyle(itemStyle)
      aligned.firstLineHeadIndent = max(0, itemStyle.headIndent - width)
      storage.addAttribute(.paragraphStyle, value: aligned, range: line)
    }
  }

  /// Rendered marker of a list item: the typed range, the drawn width, and
  /// the trailing kern. Nil for a bullet with no space after it.
  private func renderedMarker(
    _ marker: ListMarker, in source: NSString
  ) -> (range: NSRange, width: CGFloat, kern: CGFloat)? {
    if marker.ordered { return renderedOrdered(marker.range, in: source) }
    return marker.hasSpacing ? renderedBullet(marker.range, in: source) : nil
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
        // `shouldSetLineFragmentRect` prevents the larger font from growing the line.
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
