import Foundation

#if canImport(UIKit)
  import UIKit
#elseif canImport(AppKit)
  import AppKit
#endif

/// Measured layout of one table: column widths and row heights, in points,
/// excluding the border.
///
/// Measured with the same TextKit 1 setup the cell text views use, so a cell
/// wraps in the view exactly where it wrapped here.
struct TableGeometry: Equatable {
  var columnWidths: [CGFloat]
  var rowHeights: [CGFloat]

  /// Space between a cell edge and its text, left and right.
  static let horizontalInset: CGFloat = 10
  /// Space between a cell edge and its text, top and bottom.
  static let verticalInset: CGFloat = 7
  /// Widest a column grows before its text wraps.
  static let maxColumnWidth: CGFloat = 320
  static let minColumnWidth: CGFloat = 56
  static let border: CGFloat = 1
  static let cornerRadius: CGFloat = 8
  /// Space above and below the table inside its line fragment.
  static let margin: CGFloat = 6

  var contentWidth: CGFloat { columnWidths.reduce(0, +) }
  var contentHeight: CGFloat { rowHeights.reduce(0, +) }

  /// Widget size in a text column `maxWidth` wide. A table wider than the
  /// column scrolls horizontally inside it.
  func frameSize(maxWidth: CGFloat) -> CGSize {
    CGSize(
      width: min(contentWidth + 2 * Self.border, max(0, maxWidth)),
      height: contentHeight + 2 * Self.border)
  }

  /// Height of the line fragment the table lays out in.
  var lineHeight: CGFloat { contentHeight + 2 * Self.border + 2 * Self.margin }

  /// Left edge of each column, from the content origin.
  var columnOffsets: [CGFloat] {
    var offsets: [CGFloat] = []
    var x: CGFloat = 0
    for width in columnWidths {
      offsets.append(x)
      x += width
    }
    return offsets
  }

  /// Top edge of each row, from the content origin.
  var rowOffsets: [CGFloat] {
    var offsets: [CGFloat] = []
    var y: CGFloat = 0
    for height in rowHeights {
      offsets.append(y)
      y += height
    }
    return offsets
  }

  /// Measures `model` for a text column `maxWidth` wide. With `fitting`, columns
  /// shrink together until the table fits the column, down to the minimum
  /// column width. Without it, a wide table keeps its natural width.
  @MainActor
  static func measure(
    _ model: TableModel, maxWidth: CGFloat, style: EditorStyle, fitting: Bool = false
  ) -> TableGeometry {
    let grid = model.grid
    return measure(
      rows: grid.count, columns: model.columnCount, maxWidth: maxWidth, fitting: fitting
    ) { row, column, width in
      TableCellMeasurer.size(
        of: grid[row][column], style: style, isHeader: row == 0,
        alignment: width == nil ? .none : model.alignments[column], width: width)
    }
  }

  /// Measures a table of `rows` by `columns` cells. `size` returns the text
  /// size of a cell laid out in a width, or on one line if the width is nil.
  @MainActor
  static func measure(
    rows: Int, columns: Int, maxWidth: CGFloat, fitting: Bool,
    size: (_ row: Int, _ column: Int, _ width: CGFloat?) -> CGSize
  ) -> TableGeometry {
    let limit = max(minColumnWidth, min(maxColumnWidth, maxWidth - 2 * border))
    var widths: [CGFloat] = []
    for column in 0..<columns {
      var natural: CGFloat = 0
      for row in 0..<rows {
        natural = max(natural, size(row, column, nil).width)
      }
      widths.append(min(limit, max(minColumnWidth, (natural + 2 * horizontalInset).rounded(.up))))
    }
    let available = maxWidth - 2 * border
    if fitting, available > 0 {
      // Cap the widest columns first, so short columns keep their text on one line.
      var cap = widths.max() ?? 0
      while cap > minColumnWidth, widths.reduce(0, { $0 + min($1, cap) }) > available {
        cap -= 1
      }
      widths = widths.map { min($0, cap) }
    }
    var heights: [CGFloat] = []
    for row in 0..<rows {
      var height: CGFloat = 0
      for column in 0..<columns {
        height = max(height, size(row, column, widths[column] - 2 * horizontalInset).height)
      }
      heights.append((height + 2 * verticalInset).rounded(.up))
    }
    return TableGeometry(columnWidths: widths, rowHeights: heights)
  }
}

/// Text attributes of a table cell.
@MainActor
enum TableCellStyle {
  /// Inline styler for cell text, separate from any document highlighter.
  private static let styler = MarkdownHighlighter()

  static func font(style: EditorStyle, isHeader: Bool) -> PlatformFont {
    let body = style.bodyFont
    return isHeader ? body.with(traits: body.traits.union(.boldTrait)) : body
  }

  static func attributes(style: EditorStyle, isHeader: Bool, alignment: TableAlignment)
    -> [NSAttributedString.Key: Any]
  {
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineSpacing = 2
    switch alignment {
    case .none, .left: paragraph.alignment = .natural
    case .center: paragraph.alignment = .center
    case .right: paragraph.alignment = .right
    }
    return [
      .font: font(style: style, isHeader: isHeader),
      .paragraphStyle: paragraph,
      .foregroundColor: PlatformColor(style.colorScheme.text),
    ]
  }

  /// Restyles all of `storage` as a cell. Inline Markdown is styled and its
  /// markers are dimmed. Only attributes change, so this is safe to call from
  /// text storage edit processing.
  static func apply(
    to storage: NSTextStorage, style: EditorStyle, isHeader: Bool, alignment: TableAlignment
  ) {
    let full = NSRange(location: 0, length: storage.length)
    guard full.length > 0 else { return }
    storage.setAttributes(
      attributes(style: style, isHeader: isHeader, alignment: alignment), range: full)
    styler.style = style
    styler.styleInlineText(in: storage)
    let dimmed = PlatformColor(style.colorScheme.text).withAlphaComponent(0.4)
    storage.enumerateAttribute(.markdownMarker, in: full) { value, range, _ in
      if value != nil { storage.addAttribute(.foregroundColor, value: dimmed, range: range) }
    }
  }
}

/// Measures cell text with a scratch TextKit 1 stack.
@MainActor
enum TableCellMeasurer {
  private static let storage = NSTextStorage()
  private static let container: NSTextContainer = {
    let container = NSTextContainer(size: CGSize(width: 1e7, height: 1e7))
    container.lineFragmentPadding = 0
    return container
  }()
  private static let layoutManager: NSLayoutManager = {
    let manager = NSLayoutManager()
    manager.addTextContainer(container)
    storage.addLayoutManager(manager)
    return manager
  }()

  /// Size of `text` laid out `width` wide, or on one line if `width` is nil.
  /// Empty text measures as one line with no width.
  static func size(
    of text: String, style: EditorStyle, isHeader: Bool, alignment: TableAlignment,
    width: CGFloat?
  ) -> CGSize {
    let sample = text.isEmpty ? "X" : text
    storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: sample)
    TableCellStyle.apply(to: storage, style: style, isHeader: isHeader, alignment: alignment)
    let used = layOut(width: width)
    return CGSize(width: text.isEmpty ? 0 : used.width, height: used.height)
  }

  /// Size of styled `text` laid out `width` wide, or on one line if `width` is
  /// nil. A one-line measurement ignores the paragraph alignment.
  static func size(of text: NSAttributedString, width: CGFloat?) -> CGSize {
    storage.setAttributedString(text)
    if width == nil {
      let full = NSRange(location: 0, length: storage.length)
      storage.enumerateAttribute(.paragraphStyle, in: full) { value, range, _ in
        guard let paragraph = value as? NSParagraphStyle, paragraph.alignment != .natural,
          let natural = paragraph.mutableCopy() as? NSMutableParagraphStyle
        else { return }
        natural.alignment = .natural
        storage.addAttribute(.paragraphStyle, value: natural, range: range)
      }
    }
    return layOut(width: width)
  }

  /// Used size of the storage text, rounded up.
  private static func layOut(width: CGFloat?) -> CGSize {
    let manager = layoutManager
    container.size = CGSize(width: max(1, width ?? 1e7), height: 1e7)
    manager.ensureLayout(for: container)
    let used = manager.usedRect(for: container).size
    return CGSize(width: used.width.rounded(.up), height: used.height.rounded(.up))
  }
}
