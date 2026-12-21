import CoreText
import SwiftUI

// One name for the platform's representable + font so the editor backend
// reads the same on macOS (AppKit) and iOS (UIKit).
#if canImport(UIKit)
  import UIKit
  typealias PlatformViewRepresentable = UIViewRepresentable
  typealias PlatformFont = UIFont
  typealias PlatformColor = UIColor
  typealias PlatformImage = UIImage
  typealias PlatformTextView = UITextView
  typealias FontTraits = UIFontDescriptor.SymbolicTraits
  typealias FontDesign = UIFontDescriptor.SystemDesign

  extension FontTraits {
    static let boldTrait = traitBold
    static let italicTrait = traitItalic
  }

  extension PlatformColor {
    /// High-contrast body text and the page it sits on. Both adapt to light
    /// and dark mode so the editor is always readable.
    static var editorText: PlatformColor { .label }
    static var editorBackground: PlatformColor { .systemBackground }

    /// Table border and cell lines, and the tint behind the header row. System
    /// colors rather than part of `EditorColorScheme`: a table's
    /// chrome is furniture, and should follow the platform's separators even
    /// when the document's text colors come from a pasted theme.
    static var tableGrid: PlatformColor { .separator }
    static var tableHeaderFill: PlatformColor { .quaternarySystemFill }
  }

  /// Context the current draw is going into, under one name so image chips
  /// can be drawn by shared code.
  var currentGraphicsContext: CGContext? { UIGraphicsGetCurrentContext() }
#elseif canImport(AppKit)
  import AppKit
  typealias PlatformViewRepresentable = NSViewRepresentable
  typealias PlatformFont = NSFont
  typealias PlatformColor = NSColor
  typealias PlatformImage = NSImage
  typealias PlatformTextView = NSTextView
  typealias FontTraits = NSFontDescriptor.SymbolicTraits
  typealias FontDesign = NSFontDescriptor.SystemDesign

  extension FontTraits {
    static let boldTrait = bold
    static let italicTrait = italic
  }

  extension PlatformColor {
    /// High-contrast body text and the page it sits on. Both adapt to light
    /// and dark mode so the editor is always readable.
    static var editorText: PlatformColor { .labelColor }
    static var editorBackground: PlatformColor { .textBackgroundColor }

    /// Table border and cell lines, and the tint behind the header row. System
    /// colors rather than part of `EditorColorScheme`: a table's
    /// chrome is furniture, and should follow the platform's separators even
    /// when the document's text colors come from a pasted theme.
    static var tableGrid: PlatformColor { .separatorColor }
    static var tableHeaderFill: PlatformColor { .quaternarySystemFill }
  }

  /// Context the current draw is going into, under one name so image chips
  /// can be drawn by shared code.
  var currentGraphicsContext: CGContext? { NSGraphicsContext.current?.cgContext }
#endif

extension PlatformFont {
  /// Registered font with the system font as its cascade fallback. Characters
  /// the font lacks render from the system font without relying on attribute
  /// fixing. Returns nil if the font is not found.
  static func custom(named name: String, size: CGFloat) -> PlatformFont? {
    guard PlatformFont(name: name, size: size) != nil else { return nil }
    let system = CTFontCreateUIFontForLanguage(.system, size, nil)
    let fallbacks = system.map { [CTFontCopyFontDescriptor($0)] } ?? []
    let descriptor = CTFontDescriptorCreateWithAttributes(
      [
        kCTFontNameAttribute: name,
        kCTFontSizeAttribute: size,
        kCTFontCascadeListAttribute: fallbacks,
      ] as CFDictionary)
    return unsafeBitCast(
      CTFontCreateWithFontDescriptor(descriptor, size, nil), to: PlatformFont.self)
  }
}

extension PlatformTextView {
  // UITextView.textStorage is non-optional; NSTextView.textStorage is optional.
  // Declaring the return as Optional? lets shared code bind both uniformly.
  var optionalTextStorage: NSTextStorage? { textStorage }

  // UITextView assigns the selection; NSTextView goes through setSelectedRange,
  // which also scrolls and notifies. One name so shared code can move the caret.
  func setEditorSelectedRange(_ range: NSRange) {
    #if canImport(UIKit)
      selectedRange = range
    #elseif canImport(AppKit)
      setSelectedRange(range)
    #endif
  }

  // Makes the text view the first responder. One name so shared code can
  // focus the editor without an #if.
  func focusEditor() {
    #if canImport(UIKit)
      becomeFirstResponder()
    #elseif canImport(AppKit)
      window?.makeFirstResponder(self)
    #endif
  }

  // Paints `color` as the page, in the text view itself rather than behind it.
  // Drawing it here is what keeps the view opaque, and an opaque document view
  // is what lets AppKit scroll responsively: a transparent one opts out of
  // overdraw, so every scroll frame has to redraw the newly exposed band and
  // recomposite whatever is underneath. One name so shared code can set it
  // without an #if.
  func setEditorBackground(_ color: PlatformColor) {
    #if canImport(UIKit)
      backgroundColor = color
      isOpaque = true
    #elseif canImport(AppKit)
      drawsBackground = true
      backgroundColor = color
    #endif
  }

  // Forces a repaint of the currently visible text. Concealing or revealing a
  // marker changes glyph widths, which can reflow a wrapped line's soft breaks
  // and shift every visual line below it; the layout manager's own display
  // invalidation for an attribute-only edit doesn't always cover that shift,
  // leaving stale pixels (lines that look duplicated) until the next draw. One
  // name so shared concealment code can force the redraw without an #if.
  func refreshEditorDisplay() {
    #if canImport(UIKit)
      setNeedsDisplay()
    #elseif canImport(AppKit)
      setNeedsDisplay(visibleRect)
    #endif
  }

  // UITextView.selectedRange is a property; NSTextView reads it via the
  // NSText-era selectedRange() method. One name so shared code can read the
  // caret without an #if.
  var editorSelectedRange: NSRange {
    #if canImport(UIKit)
      selectedRange
    #elseif canImport(AppKit)
      selectedRange()
    #endif
  }
}

extension Color {
  /// The editor's page background, adapting to light and dark mode. Match your
  /// surrounding chrome to it so the editor blends into the window.
  public static var editorBackground: Color { Color(PlatformColor.editorBackground) }

  /// Parses a `#RGB`, `#RRGGBB`, or `#RRGGBBAA` hex string. The `#` is
  /// optional and surrounding spaces and tabs are trimmed. A string whose
  /// length falls between those widths uses its leading 8, 6, or 3 digits, so
  /// `#RRGGBBA` parses as `#RRGGBB`. Nil when the string contains a non-hex
  /// character or has fewer than three digits.
  public init?(hex raw: String) {
    var hex = raw.trimmingCharacters(in: .whitespaces)
    if hex.hasPrefix("#") { hex.removeFirst() }
    guard !hex.isEmpty, hex.allSatisfy(\.isHexDigit) else { return nil }

    guard
      let width = [8, 6, 3].first(where: { hex.count >= $0 }),
      let value = UInt64(hex.prefix(width), radix: 16)
    else { return nil }

    let r: Double
    let g: Double
    let b: Double
    let a: Double
    switch width {
    case 3:  // RGB, each digit doubled to a byte.
      r = Double((value >> 8) & 0xF) / 15
      g = Double((value >> 4) & 0xF) / 15
      b = Double(value & 0xF) / 15
      a = 1
    case 6:  // RRGGBB
      r = Double((value >> 16) & 0xFF) / 255
      g = Double((value >> 8) & 0xFF) / 255
      b = Double(value & 0xFF) / 255
      a = 1
    default:  // 8: RRGGBBAA
      r = Double((value >> 24) & 0xFF) / 255
      g = Double((value >> 16) & 0xFF) / 255
      b = Double((value >> 8) & 0xFF) / 255
      a = Double(value & 0xFF) / 255
    }
    self.init(red: r, green: g, blue: b, opacity: a)
  }
}

extension PlatformFont {
  var traits: FontTraits { fontDescriptor.symbolicTraits }

  /// The line height the layout manager gives this font before a paragraph
  /// style's line-height multiple. UIKit exposes it directly; AppKit computes
  /// it through the layout manager, so the result is cached per font.
  var naturalLineHeight: CGFloat {
    #if canImport(UIKit)
      return lineHeight
    #elseif canImport(AppKit)
      return Self.cachedNaturalLineHeight(for: self)
    #endif
  }

  #if canImport(AppKit)
    // `NSCache` is internally synchronized; the compiler cannot see that.
    nonisolated(unsafe) private static let naturalLineHeightCache = NSCache<NSFont, NSNumber>()

    private static func cachedNaturalLineHeight(for font: NSFont) -> CGFloat {
      if let cached = naturalLineHeightCache.object(forKey: font) {
        return CGFloat(cached.doubleValue)
      }
      let height = NSLayoutManager().defaultLineHeight(for: font)
      naturalLineHeightCache.setObject(NSNumber(value: Double(height)), forKey: font)
      return height
    }
  #endif

  /// The glyph for `scalar` in this font, or nil when the face has no glyph for
  /// it.
  func glyph(for scalar: Unicode.Scalar) -> CGGlyph? {
    var utf16 = Array(String(scalar).utf16)
    var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
    guard CTFontGetGlyphsForCharacters(self as CTFont, &utf16, &glyphs, utf16.count),
      let first = glyphs.first, first != 0
    else { return nil }
    return first
  }

  /// The bounding rect of `scalar`'s glyph in this font, in text-space points
  /// with the origin on the baseline. `.zero` when the face has no glyph for
  /// the scalar.
  func glyphBoundingRect(for scalar: Unicode.Scalar) -> CGRect {
    guard var glyph = glyph(for: scalar) else { return .zero }
    return CTFontGetBoundingRectsForGlyphs(self as CTFont, .horizontal, &glyph, nil, 1)
  }

  /// Same face and size with exactly `traits`. Falls back to `self` when the
  /// face has no variant for the requested traits.
  func with(traits: FontTraits) -> PlatformFont {
    #if canImport(UIKit)
      guard let descriptor = fontDescriptor.withSymbolicTraits(traits) else { return self }
      return PlatformFont(descriptor: descriptor, size: pointSize)
    #elseif canImport(AppKit)
      let descriptor = fontDescriptor.withSymbolicTraits(traits)
      return PlatformFont(descriptor: descriptor, size: pointSize) ?? self
    #endif
  }

  func toggling(_ trait: FontTraits) -> PlatformFont {
    with(traits: traits.symmetricDifference(trait))
  }

  /// A system font of the given size and weight in one of the built-in system
  /// *designs* (default, serif, rounded, monospaced). Falls back to the plain
  /// system font if the design has no variant at this size/weight.
  static func designed(ofSize size: CGFloat, weight: Weight, design: FontDesign) -> PlatformFont {
    let base = systemFont(ofSize: size, weight: weight)
    guard let descriptor = base.fontDescriptor.withDesign(design) else { return base }
    #if canImport(UIKit)
      return PlatformFont(descriptor: descriptor, size: size)
    #elseif canImport(AppKit)
      return PlatformFont(descriptor: descriptor, size: size) ?? base
    #endif
  }
}
