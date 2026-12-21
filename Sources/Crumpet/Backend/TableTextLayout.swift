import Foundation

#if canImport(UIKit)
  import UIKit
#elseif canImport(AppKit)
  import AppKit
#endif

extension NSAttributedString.Key {
  /// Table cell this character belongs to in `MarkdownRenderer` output. The
  /// value is a ``TableTextCell``.
  static let tableTextCell = NSAttributedString.Key("CrumpetTableTextCell")
}

/// Table in `MarkdownText`, laid out as real text.
///
/// `MarkdownRenderer` replaces the table source with one paragraph per cell,
/// header row first. `TableTextContainer` places the lines of each cell in its
/// column, and `TableTextLayoutManager` draws the grid behind them. Columns
/// shrink to fit the line width, down to the minimum column width.
@MainActor
final class TableTextLayout: NSObject {
  /// Styled cell text, row by row, as it appears in the rendered string.
  private let cells: [[NSAttributedString]]
  /// One-line text measured for an empty cell, per row.
  private let emptySamples: [NSAttributedString]
  /// Top left corner and width of the table line fragment. Set when the first
  /// cell is laid out.
  private(set) var placement: (origin: CGPoint, width: CGFloat)?
  private var cachedGeometry: (width: CGFloat, geometry: TableGeometry)?

  init(cells: [[NSAttributedString]], emptySamples: [NSAttributedString]) {
    self.cells = cells
    self.emptySamples = emptySamples
  }

  var rowCount: Int { cells.count }
  var columnCount: Int { cells.first?.count ?? 0 }

  func geometry(width: CGFloat) -> TableGeometry {
    if let cachedGeometry, cachedGeometry.width == width { return cachedGeometry.geometry }
    let geometry = TableGeometry.measure(
      rows: rowCount, columns: columnCount, maxWidth: width, fitting: true
    ) { row, column, width in
      let text = cells[row][column]
      guard text.length > 0 else {
        return CGSize(
          width: 0, height: TableCellMeasurer.size(of: emptySamples[row], width: width).height)
      }
      return TableCellMeasurer.size(of: text, width: width)
    }
    cachedGeometry = (width, geometry)
    return geometry
  }

  /// Line fragment of a cell line. `proposed` is the rect the typesetter
  /// offers. The first line of a cell starts at the top of its row. Later lines
  /// follow the previous line.
  func lineFragmentRect(
    proposed: CGRect, row: Int, column: Int, isFirstLine: Bool
  ) -> CGRect {
    if row == 0, column == 0, isFirstLine {
      placement = (proposed.origin, proposed.width)
    }
    guard let placement else { return proposed }
    let geometry = geometry(width: placement.width)
    let border = TableGeometry.border
    let x =
      placement.origin.x + border + geometry.columnOffsets[column]
      + TableGeometry.horizontalInset
    let y =
      isFirstLine
      ? placement.origin.y + TableGeometry.margin + border + geometry.rowOffsets[row]
        + TableGeometry.verticalInset
      : proposed.minY
    let width = max(1, geometry.columnWidths[column] - 2 * TableGeometry.horizontalInset)
    return CGRect(x: x, y: y, width: width, height: proposed.height)
  }

  /// Bordered table frame in container coordinates, without the margins.
  var frame: CGRect? {
    guard let placement else { return nil }
    let geometry = geometry(width: placement.width)
    return CGRect(
      x: placement.origin.x, y: placement.origin.y + TableGeometry.margin,
      width: geometry.contentWidth + 2 * TableGeometry.border,
      height: geometry.contentHeight + 2 * TableGeometry.border)
  }

  /// Bottom of the table, margin included.
  var bottom: CGFloat? {
    frame.map { $0.maxY + TableGeometry.margin }
  }

  /// Draws the header fill, the cell lines, and the border.
  func drawGrid(at origin: CGPoint, in context: CGContext) {
    guard let placement, let frame = frame?.offsetBy(dx: origin.x, dy: origin.y) else { return }
    let geometry = geometry(width: placement.width)
    let border = TableGeometry.border
    let radius = TableGeometry.cornerRadius
    let inner = frame.insetBy(dx: border, dy: border)

    context.saveGState()
    context.addPath(
      CGPath(roundedRect: inner, cornerWidth: radius, cornerHeight: radius, transform: nil))
    context.clip()
    if let header = geometry.rowHeights.first {
      context.setFillColor(PlatformColor.tableHeaderFill.cgColor)
      context.fill(CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: header))
    }
    context.setFillColor(PlatformColor.tableGrid.cgColor)
    for y in geometry.rowOffsets.dropFirst() {
      context.fill(CGRect(x: inner.minX, y: inner.minY + y - 0.5, width: inner.width, height: 1))
    }
    for x in geometry.columnOffsets.dropFirst() {
      context.fill(CGRect(x: inner.minX + x - 0.5, y: inner.minY, width: 1, height: inner.height))
    }
    context.restoreGState()

    context.saveGState()
    context.setStrokeColor(PlatformColor.tableGrid.cgColor)
    context.setLineWidth(border)
    context.addPath(
      CGPath(
        roundedRect: frame.insetBy(dx: border / 2, dy: border / 2), cornerWidth: radius,
        cornerHeight: radius, transform: nil))
    context.strokePath()
    context.restoreGState()
  }
}

/// Position of one cell in a ``TableTextLayout``. Each cell has its own
/// instance, so a cell boundary is where the attribute value changes.
@MainActor
final class TableTextCell: NSObject {
  let table: TableTextLayout
  let row: Int
  let column: Int

  init(table: TableTextLayout, row: Int, column: Int) {
    self.table = table
    self.row = row
    self.column = column
  }
}

/// Text container for `MarkdownText`. Places the lines of each table cell in
/// the cell column, and starts the text after a table below it.
final class TableTextContainer: NSTextContainer {
  override var isSimpleRectangularTextContainer: Bool { false }

  override func lineFragmentRect(
    forProposedRect proposedRect: CGRect, at characterIndex: Int,
    writingDirection baseWritingDirection: NSWritingDirection,
    remaining remainingRect: UnsafeMutablePointer<CGRect>?
  ) -> CGRect {
    let rect = super.lineFragmentRect(
      forProposedRect: proposedRect, at: characterIndex,
      writingDirection: baseWritingDirection, remaining: remainingRect)
    guard let storage = layoutManager?.textStorage, characterIndex <= storage.length else {
      return rect
    }
    func cell(at index: Int) -> TableTextCell? {
      guard index >= 0, index < storage.length else { return nil }
      return storage.attribute(.tableTextCell, at: index, effectiveRange: nil) as? TableTextCell
    }
    let current = cell(at: characterIndex)
    let previous = cell(at: characterIndex - 1)
    return MainActor.assumeIsolated {
      if let current {
        return current.table.lineFragmentRect(
          proposed: rect, row: current.row, column: current.column,
          isFirstLine: previous !== current)
      }
      if let previous, let bottom = previous.table.bottom {
        var below = rect
        below.origin.y = max(rect.minY, bottom)
        return below
      }
      return rect
    }
  }
}

/// Layout manager for `MarkdownText`. Draws the grid of each table, and
/// counts the full table height in the used rect.
final class TableTextLayoutManager: NSLayoutManager {
  /// Tables in the text storage, in order.
  private func tables() -> [TableTextLayout] {
    guard let storage = textStorage else { return [] }
    var tables: [TableTextLayout] = []
    storage.enumerateAttribute(
      .tableTextCell, in: NSRange(location: 0, length: storage.length)
    ) { value, _, _ in
      guard let cell = value as? TableTextCell else { return }
      MainActor.assumeIsolated {
        if tables.last !== cell.table { tables.append(cell.table) }
      }
    }
    return tables
  }

  override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
    super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    #if canImport(UIKit)
      guard let context = UIGraphicsGetCurrentContext() else { return }
    #elseif canImport(AppKit)
      guard let context = NSGraphicsContext.current?.cgContext else { return }
    #endif
    // Every table is drawn, because a partial redraw can cover table space
    // that has no glyphs.
    let tables = tables()
    MainActor.assumeIsolated {
      for table in tables { table.drawGrid(at: origin, in: context) }
    }
  }

  override func usedRect(for container: NSTextContainer) -> CGRect {
    var rect = super.usedRect(for: container)
    let tables = tables()
    MainActor.assumeIsolated {
      for table in tables {
        guard let frame = table.frame else { continue }
        rect = rect.union(frame.insetBy(dx: 0, dy: -TableGeometry.margin))
      }
    }
    return rect
  }
}
