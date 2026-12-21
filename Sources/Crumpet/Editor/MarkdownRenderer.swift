import SwiftUI

#if canImport(UIKit)
  import UIKit
#elseif canImport(AppKit)
  import AppKit
#endif

/// Renders Markdown to an attributed string for display without an editor, for
/// example a chat message in a plain text view.
///
/// ```swift
/// let renderer = MarkdownRenderer(typography: EditorSettings(fontSize: 15))
/// textView.textStorage?.setAttributedString(renderer.attributedString(from: "**Hi**"))
/// ```
///
/// The renderer styles the source with the same highlighter the editor uses.
/// It needs no text view. A renderer is cheap to keep and reuse, so a view that
/// re-renders as text streams in can hold one.
///
/// The editor conceals syntax through its layout manager. A plain text view has
/// no such step, so the renderer removes the syntax characters from the
/// returned string. This covers emphasis and code span delimiters, the `#`
/// heading prefix, the brackets and destination of a link, and the fence lines
/// of a code block. Character offsets in the output therefore differ from
/// offsets in the source.
///
/// Unordered list bullets show as the glyph of ``EditorSettings/listBullet``.
/// Links carry the `link` attribute, so a text view makes them tappable.
///
/// Each table becomes its cell text, one paragraph per cell, header row
/// first. ``MarkdownText`` places the cells in columns and draws the grid. A
/// plain text view shows the cells one below the other. Images show as their
/// Markdown source in this renderer. ``MarkdownText`` loads the pictures of images that are alone
/// on their line.
@MainActor
public final class MarkdownRenderer {
  private let highlighter: MarkdownHighlighter
  private let appearance: EditorAppearance
  /// Pictures for block images. Without a store, images show as source text.
  private let images: ImageStore?

  /// Creates a renderer.
  ///
  /// - Parameters:
  ///   - typography: Typeface, sizes, line height, and list bullet. Options
  ///     that only affect an editor, such as the column width, are ignored.
  ///   - colors: Colors of each construct. A `colors` background is not drawn.
  ///   - appearance: With ``EditorAppearance/light`` or ``EditorAppearance/dark``,
  ///     adaptive colors are resolved for that appearance, so the result looks
  ///     the same in a view with the other appearance. With
  ///     ``EditorAppearance/system``, adaptive colors stay adaptive.
  ///   - customFontName: PostScript name of an installed font that replaces the
  ///     typeface, code included. See ``MarkdownEditor/editorCustomFont(_:)``.
  public convenience init(
    typography: EditorSettings = EditorSettings(),
    colors: EditorColorScheme = .standard,
    appearance: EditorAppearance = .system,
    customFontName: String? = nil
  ) {
    self.init(
      style: EditorStyle(
        settings: typography, colorScheme: colors, customFontName: customFontName),
      appearance: appearance)
  }

  init(style: EditorStyle, appearance: EditorAppearance, images: ImageStore? = nil) {
    var style = style
    // The highlighter finds tables only if this is on.
    style.tablesEnabled = true
    self.highlighter = MarkdownHighlighter(style: style)
    self.appearance = appearance
    self.images = images
  }

  /// The styled string for `markdown`, with syntax characters removed.
  public func attributedString(from markdown: String) -> NSAttributedString {
    let storage = NSTextStorage(string: markdown)
    highlighter.highlight(storage)
    let result = NSMutableAttributedString(attributedString: storage)
    layOutTables(in: result)
    attachImages(in: result)
    tagLinks(in: result)
    substituteBullets(in: result)
    removeMarkers(from: result)
    stripEditorAttributes(from: result)
    if let dark = appearance.override.map({ $0 == .dark }) {
      resolveColors(in: result, dark: dark)
    }
    return result
  }

  // MARK: Read-only output

  /// Replaces each table with its cell text, one paragraph per cell, header
  /// row first. The line break after the table ends the last cell.
  private func layOutTables(in string: NSMutableAttributedString) {
    var tables: [(range: NSRange, model: TableModel)] = []
    string.enumerateAttribute(.tableModel, in: fullRange(of: string)) { value, range, _ in
      if let model = value as? TableModel { tables.append((range, model)) }
    }
    let style = highlighter.style
    for (range, model) in tables.reversed() {
      let paragraph = (string.string as NSString).paragraphRange(
        for: NSRange(location: NSMaxRange(range), length: 0))
      let replaced = NSRange(
        location: range.location,
        length: max(NSMaxRange(range), NSMaxRange(paragraph)) - range.location)
      let endsWithBreak = NSMaxRange(replaced) > NSMaxRange(range)

      var cells: [[NSAttributedString]] = []
      for row in model.rows.indices {
        cells.append(
          (0..<model.columnCount).map { column in
            cellText(
              model.text(row: row, column: column), isHeader: row == 0,
              alignment: model.alignments[column])
          })
      }
      let emptySamples = model.rows.indices.map { row in
        NSAttributedString(
          string: "X",
          attributes: TableCellStyle.attributes(style: style, isHeader: row == 0, alignment: .none))
      }
      let table = TableTextLayout(cells: cells, emptySamples: emptySamples)

      let output = NSMutableAttributedString()
      for (row, texts) in cells.enumerated() {
        for (column, text) in texts.enumerated() {
          let cell = NSMutableAttributedString(attributedString: text)
          let isLast = row == cells.count - 1 && column == texts.count - 1
          if !isLast || endsWithBreak {
            cell.append(
              NSAttributedString(
                string: "\n",
                attributes: TableCellStyle.attributes(
                  style: style, isHeader: row == 0, alignment: model.alignments[column])))
          }
          cell.addAttribute(
            .tableTextCell, value: TableTextCell(table: table, row: row, column: column),
            range: NSRange(location: 0, length: cell.length))
          output.append(cell)
        }
      }
      string.replaceCharacters(in: replaced, with: output)
    }
  }

  /// Styled cell text with its syntax characters removed and its links tagged.
  private func cellText(
    _ text: String, isHeader: Bool, alignment: TableAlignment
  ) -> NSAttributedString {
    let storage = NSTextStorage(string: text)
    TableCellStyle.apply(
      to: storage, style: highlighter.style, isHeader: isHeader, alignment: alignment)
    let result = NSMutableAttributedString(attributedString: storage)
    tagLinks(in: result)
    removeMarkers(from: result)
    stripEditorAttributes(from: result)
    return result
  }

  /// Replaces each block image whose picture has loaded with an attachment.
  /// Other images keep their source text.
  private func attachImages(in string: NSMutableAttributedString) {
    guard let images else { return }
    var blocks: [(range: NSRange, source: String)] = []
    string.enumerateAttribute(.imageBlock, in: fullRange(of: string)) { value, range, _ in
      guard let source = value as? String else { return }
      var chip = NSRange()
      guard
        string.attribute(
          .imageChip, at: range.location, longestEffectiveRange: &chip,
          in: fullRange(of: string)) != nil
      else { return }
      blocks.append((chip, source))
    }
    for (range, source) in blocks.reversed() {
      guard let picture = images.image(for: source) else { continue }
      var attributes = string.attributes(at: range.location, effectiveRange: nil)
      for key in [
        NSAttributedString.Key.markdownMarker, .imageChip, .imageChipIcon, .imageBlock,
        .imageCaption, .linkDestination, .linkSyntax,
      ] {
        attributes.removeValue(forKey: key)
      }
      // The line is as tall as the picture. A line height multiple would add
      // space above it.
      let paragraph = NSMutableParagraphStyle()
      if let existing = attributes[.paragraphStyle] as? NSParagraphStyle {
        paragraph.setParagraphStyle(existing)
      }
      paragraph.lineHeightMultiple = 1
      attributes[.paragraphStyle] = paragraph
      let attachment = NSMutableAttributedString(
        attachment: ImageAttachment(picture: picture))
      attachment.addAttributes(attributes, range: NSRange(location: 0, length: attachment.length))
      string.replaceCharacters(in: range, with: attachment)
    }
  }

  /// Turns each link's destination into the `link` attribute.
  private func tagLinks(in string: NSMutableAttributedString) {
    string.enumerateAttribute(.linkDestination, in: fullRange(of: string)) { value, range, _ in
      guard let destination = value as? String, let url = URL(string: destination) else {
        return
      }
      string.addAttribute(.link, value: url, range: range)
    }
  }

  /// Replaces each unordered bullet with the glyph of the list bullet style.
  /// The glyph keeps the body font. The editor draws an enlarged glyph and
  /// pins the line height in its layout manager, which a text view lacks.
  private func substituteBullets(in string: NSMutableAttributedString) {
    let style = highlighter.style
    guard let scalar = style.listBulletStyle.markerScalar else { return }
    let glyph = String(scalar)
    var bullets: [NSRange] = []
    string.enumerateAttribute(.listBulletMarker, in: fullRange(of: string)) { value, range, _ in
      if value != nil { bullets.append(range) }
    }
    for range in bullets.reversed() {
      string.replaceCharacters(in: range, with: glyph)
      let glyphRange = NSRange(location: range.location, length: (glyph as NSString).length)
      string.addAttribute(.font, value: style.bodyFont, range: glyphRange)
      string.removeAttribute(.baselineOffset, range: glyphRange)
    }
  }

  /// Deletes the characters the editor conceals, and the whitespace inside a
  /// link's parentheses. An image keeps its markers, so it shows as source
  /// text.
  private func removeMarkers(from string: NSMutableAttributedString) {
    // Fence lines and link syntax first. They contain markers, which then
    // need no second look.
    delete(.fenceLine, from: string)
    delete(.linkSyntax, from: string)
    delete(.markdownMarker, from: string) { range in
      string.attribute(.imageChip, at: range.location, effectiveRange: nil) == nil
    }
  }

  /// Deletes each run that has `key`, and that `isRemovable` accepts.
  private func delete(
    _ key: NSAttributedString.Key, from string: NSMutableAttributedString,
    where isRemovable: (NSRange) -> Bool = { _ in true }
  ) {
    var runs: [NSRange] = []
    string.enumerateAttribute(key, in: fullRange(of: string)) { value, range, _ in
      if value != nil, isRemovable(range) { runs.append(range) }
    }
    for range in runs.reversed() {
      string.deleteCharacters(in: range)
    }
  }

  /// Attributes that only the editor reads.
  private static let editorAttributes: [NSAttributedString.Key] = [
    .blockBase, .markdownMarker, .listBulletMarker, .listContinuation, .linkDestination,
    .imageChip, .imageChipIcon, .imageBlock, .imageCaption, .linkChipIcon, .linkSyntax,
    .fenceLine, .tableModel,
  ]

  private func stripEditorAttributes(from string: NSMutableAttributedString) {
    let range = fullRange(of: string)
    for key in Self.editorAttributes {
      string.removeAttribute(key, range: range)
    }
  }

  /// Replaces each adaptive foreground color with its value in a fixed
  /// appearance.
  private func resolveColors(in string: NSMutableAttributedString, dark: Bool) {
    string.enumerateAttribute(.foregroundColor, in: fullRange(of: string)) { value, range, _ in
      guard let color = value as? PlatformColor else { return }
      string.addAttribute(.foregroundColor, value: Self.resolved(color, dark: dark), range: range)
    }
  }

  private static func resolved(_ color: PlatformColor, dark: Bool) -> PlatformColor {
    #if canImport(UIKit)
      return color.resolvedColor(with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light))
    #elseif canImport(AppKit)
      guard let appearance = NSAppearance(named: dark ? .darkAqua : .aqua) else { return color }
      var result = color
      appearance.performAsCurrentDrawingAppearance {
        result = PlatformColor(cgColor: color.cgColor) ?? color
      }
      return result
    #endif
  }

  private func fullRange(of string: NSAttributedString) -> NSRange {
    NSRange(location: 0, length: string.length)
  }
}
