import Foundation

#if canImport(UIKit)
  import UIKit
#elseif canImport(AppKit)
  import AppKit
#endif

/// Text attachment that shows a table in `MarkdownText`. The table is drawn
/// as an image sized to the width of its line. Columns shrink to fit, and cell
/// text wraps. The text is not selectable.
final class TableAttachment: NSTextAttachment {
  private let model: TableModel
  private let style: EditorStyle
  /// Appearance the colors resolve in. Nil uses the appearance of the view
  /// that draws the table.
  private let dark: Bool?
  private var cachedGeometry: (width: CGFloat, geometry: TableGeometry)?

  init(model: TableModel, style: EditorStyle, dark: Bool?) {
    self.model = model
    self.style = style
    self.dark = dark
    super.init(data: nil, ofType: nil)
    // AppKit draws only an attachment that has an image. The drawn image comes
    // from `image(forBounds:textContainer:characterIndex:)`.
    image = PlatformImage()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  private func geometry(fitting width: CGFloat) -> TableGeometry {
    if let cachedGeometry, cachedGeometry.width == width { return cachedGeometry.geometry }
    nonisolated(unsafe) let model = model
    let style = style
    let geometry = MainActor.assumeIsolated {
      TableGeometry.measure(model, maxWidth: width, style: style, fitting: true)
    }
    cachedGeometry = (width, geometry)
    return geometry
  }

  override func attachmentBounds(
    for textContainer: NSTextContainer?, proposedLineFragment lineFrag: CGRect,
    glyphPosition position: CGPoint, characterIndex charIndex: Int
  ) -> CGRect {
    let geometry = geometry(fitting: lineFrag.width)
    let size = geometry.frameSize(maxWidth: lineFrag.width)
    return CGRect(x: 0, y: 0, width: size.width, height: geometry.lineHeight)
  }

  override func image(
    forBounds imageBounds: CGRect, textContainer: NSTextContainer?, characterIndex charIndex: Int
  ) -> PlatformImage? {
    let geometry = geometry(fitting: imageBounds.width)
    nonisolated(unsafe) let model = model
    let style = style
    let dark = dark
    return MainActor.assumeIsolated {
      TableImageRenderer.image(
        model: model, geometry: geometry, style: style, size: imageBounds.size, dark: dark)
    }
  }
}

/// Draws a table the way `TableWidgetView` shows it, without views.
@MainActor
enum TableImageRenderer {
  static func image(
    model: TableModel, geometry: TableGeometry, style: EditorStyle, size: CGSize, dark: Bool?
  ) -> PlatformImage {
    #if canImport(UIKit)
      let traits =
        dark.map { UITraitCollection(userInterfaceStyle: $0 ? .dark : .light) }
        ?? UITraitCollection.current
      return UIGraphicsImageRenderer(size: size).image { context in
        traits.performAsCurrent {
          draw(
            model: model, geometry: geometry, style: style, size: size, in: context.cgContext,
            color: { $0.resolvedColor(with: traits).cgColor })
        }
      }
    #elseif canImport(AppKit)
      return NSImage(size: size, flipped: true) { _ in
        guard let context = NSGraphicsContext.current?.cgContext else { return false }
        let appearance =
          dark.flatMap { NSAppearance(named: $0 ? .darkAqua : .aqua) }
          ?? NSAppearance.currentDrawing()
        appearance.performAsCurrentDrawingAppearance {
          draw(
            model: model, geometry: geometry, style: style, size: size, in: context,
            color: { $0.cgColor })
        }
        return true
      }
    #endif
  }

  /// Draws into a context whose origin is the top left corner.
  private static func draw(
    model: TableModel, geometry: TableGeometry, style: EditorStyle, size: CGSize,
    in context: CGContext, color: (PlatformColor) -> CGColor
  ) {
    let border = TableGeometry.border
    let frame = CGRect(
      x: 0, y: TableGeometry.margin, width: size.width,
      height: geometry.contentHeight + 2 * border)
    let inner = frame.insetBy(dx: border, dy: border)
    let xs = geometry.columnOffsets
    let ys = geometry.rowOffsets

    context.saveGState()
    context.addPath(
      CGPath(
        roundedRect: inner, cornerWidth: TableGeometry.cornerRadius,
        cornerHeight: TableGeometry.cornerRadius, transform: nil))
    context.clip()
    if let header = geometry.rowHeights.first {
      context.setFillColor(color(.tableHeaderFill))
      context.fill(CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: header))
    }
    context.setFillColor(color(.tableGrid))
    for y in ys.dropFirst() {
      context.fill(CGRect(x: inner.minX, y: inner.minY + y - 0.5, width: inner.width, height: 1))
    }
    for x in xs.dropFirst() {
      context.fill(CGRect(x: inner.minX + x - 0.5, y: inner.minY, width: 1, height: inner.height))
    }
    context.restoreGState()

    context.setStrokeColor(color(.tableGrid))
    context.setLineWidth(border)
    context.addPath(
      CGPath(
        roundedRect: frame.insetBy(dx: border / 2, dy: border / 2),
        cornerWidth: TableGeometry.cornerRadius, cornerHeight: TableGeometry.cornerRadius,
        transform: nil))
    context.strokePath()

    // Cells clip to their column, so a column at the minimum width cannot
    // draw into the next one.
    for row in 0..<model.rows.count {
      for column in 0..<model.columnCount {
        let rect = CGRect(
          x: inner.minX + xs[column] + TableGeometry.horizontalInset,
          y: inner.minY + ys[row] + TableGeometry.verticalInset,
          width: max(0, geometry.columnWidths[column] - 2 * TableGeometry.horizontalInset),
          height: max(0, geometry.rowHeights[row] - 2 * TableGeometry.verticalInset))
        let text = cellText(
          model.text(row: row, column: column), style: style, isHeader: row == 0,
          alignment: model.alignments[column])
        context.saveGState()
        context.clip(to: rect)
        text.draw(with: rect, options: [.usesLineFragmentOrigin], context: nil)
        context.restoreGState()
      }
    }
  }

  /// Styled cell text with its Markdown delimiters removed.
  private static func cellText(
    _ text: String, style: EditorStyle, isHeader: Bool, alignment: TableAlignment
  ) -> NSAttributedString {
    let storage = NSTextStorage(string: text)
    TableCellStyle.apply(to: storage, style: style, isHeader: isHeader, alignment: alignment)
    var markers: [NSRange] = []
    storage.enumerateAttribute(.markdownMarker, in: NSRange(location: 0, length: storage.length)) {
      value, range, _ in
      if value != nil { markers.append(range) }
    }
    for range in markers.reversed() { storage.deleteCharacters(in: range) }
    return storage
  }
}
