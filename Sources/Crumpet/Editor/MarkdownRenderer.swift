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
/// Tables and images are not rendered. Both show as their Markdown source,
/// and emphasis inside a table cell loses its delimiters.
@MainActor
public final class MarkdownRenderer {
  private let highlighter: MarkdownHighlighter
  private let appearance: EditorAppearance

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

  init(style: EditorStyle, appearance: EditorAppearance) {
    var style = style
    // Tables are out of scope, so they stay plain text.
    style.tablesEnabled = false
    self.highlighter = MarkdownHighlighter(style: style)
    self.appearance = appearance
  }

  /// The styled string for `markdown`, with syntax characters removed.
  public func attributedString(from markdown: String) -> NSAttributedString {
    let storage = NSTextStorage(string: markdown)
    highlighter.highlight(storage)
    let result = NSMutableAttributedString(attributedString: storage)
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
    for range in bullets {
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
