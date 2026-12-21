import SwiftUI

/// A read-only SwiftUI view that displays Markdown, for example a chat message.
///
/// ```swift
/// MarkdownText("**Done.** See [the docs](https://example.com).")
///   .editorFontSize(15)
///   .editorColorScheme(.solarized)
/// ```
///
/// The view takes the typography and color modifiers of ``MarkdownEditor``.
/// Options that only affect editing do not exist here, such as the column
/// width, the padding, the marker reveal mode, and the tables flag.
///
/// The text does not scroll or edit, but it can be selected. The view wraps to
/// the width it is offered and takes the height of its content. It draws no
/// background and adds no padding.
///
/// Syntax characters are removed from the displayed text, and links are
/// tappable. See ``MarkdownRenderer`` for the details. Images that are alone on
/// their line display their picture once it loads, and show as Markdown source
/// until then. Table cells are laid out in columns that shrink to fit the
/// view's width, and their text can be selected.
///
/// Re-rendering as text grows, as in a streamed reply, parses the whole string
/// each time.
///
/// The view is backed by `NSTextView` or `UITextView`, because SwiftUI `Text`
/// drops the paragraph styles that carry list indents and line heights.
public struct MarkdownText: View {
  private let markdown: String
  private var settings = EditorSettings()
  private var customFontName: String?
  private var syntaxColors: EditorColorScheme = .standard
  private var darkSyntaxColors: EditorColorScheme?
  private var editorAppearance: EditorAppearance = .system
  private var imageProvider: (@Sendable (String) async -> Data?)?
  /// URLs that `loadsURLImages` loads. Nil loads none.
  private var urlImageFilter: (@Sendable (URL) -> Bool)?
  @State private var imageLoads = 0
  @Environment(\.colorScheme) private var systemAppearance

  /// Creates a view that displays `markdown`.
  public init(_ markdown: String) {
    self.markdown = markdown
  }

  /// The platform text view, configured from this view's modifiers.
  public var body: some View {
    let appearance = editorAppearance.resolved(systemAppearance)
    let colors = appearance == .dark ? (darkSyntaxColors ?? syntaxColors) : syntaxColors
    ReadOnlyTextView(
      markdown: markdown,
      style: EditorStyle(settings: settings, colorScheme: colors, customFontName: customFontName),
      appearance: editorAppearance,
      imageProvider: imageProvider ?? urlImageFilter.map(ImageStore.urlProvider(allowing:)),
      imageLoads: $imageLoads)
  }

  /// Sets how the view loads the picture for an image's destination. The
  /// provider receives the destination as written and returns the image bytes.
  /// Return nil to show the Markdown source.
  ///
  /// Without this modifier or ``loadsURLImages(_:)``, every image shows as
  /// Markdown source. Only images that are alone on their line display a
  /// picture.
  public func imageProvider(
    _ provider: @escaping @Sendable (String) async -> Data?
  ) -> MarkdownText {
    var copy = self
    copy.imageProvider = provider
    return copy
  }

  /// Loads `https` and `file` image destinations if `enabled`. Off by
  /// default, because loading sends network requests to the hosts in the
  /// Markdown and reads local files. Ignored if ``imageProvider(_:)`` is set.
  ///
  /// Requests do not send cookies or stored credentials. Responses over
  /// 10 MB, non-image responses, and images over 50 megapixels do not load.
  /// Only PNG, JPEG, GIF, WebP, and HEIC display.
  ///
  /// For Markdown you do not control, such as model output, prefer
  /// ``loadsURLImages(allowing:)``. Any image URL sends a request when the
  /// text renders, so a URL can carry data to its host.
  public func loadsURLImages(_ enabled: Bool = true) -> MarkdownText {
    var copy = self
    copy.urlImageFilter = enabled ? { @Sendable (_: URL) in true } : nil
    return copy
  }

  /// Loads the `https` and `file` image destinations that `allows` accepts.
  /// Redirects are followed only to `https` URLs that `allows` accepts. See
  /// ``loadsURLImages(_:)`` for the limits.
  ///
  /// ```swift
  /// MarkdownText(reply)
  ///   .loadsURLImages(allowing: { $0.host == "images.example.com" })
  /// ```
  public func loadsURLImages(
    allowing allows: @escaping @Sendable (URL) -> Bool
  ) -> MarkdownText {
    var copy = self
    copy.urlImageFilter = allows
    return copy
  }

  /// Applies the typography options of an ``EditorSettings``: typeface, base
  /// size, line height, title and code ratios, and the list-bullet style.
  /// Equivalent to calling the matching modifiers individually.
  public func editorSettings(_ settings: EditorSettings) -> MarkdownText {
    var copy = self
    copy.settings = settings
    return copy
  }

  /// Sets the typeface. Defaults to ``EditorFont/system``.
  public func editorFont(_ font: EditorFont) -> MarkdownText {
    var copy = self
    copy.settings.font = font
    return copy
  }

  /// Replaces the typeface, code included, with an installed font given by its
  /// PostScript name, or restores ``editorFont(_:)`` when nil. See
  /// ``MarkdownEditor/editorCustomFont(_:)``.
  public func editorCustomFont(_ postScriptName: String?) -> MarkdownText {
    var copy = self
    copy.customFontName = postScriptName
    return copy
  }

  /// Sets the base body point size. Titles, headings, and code scale from it.
  public func editorFontSize(_ size: CGFloat) -> MarkdownText {
    var copy = self
    copy.settings.fontSize = Double(size)
    return copy
  }

  /// Sets the title size as a multiple of the base body size.
  public func editorTitleRatio(_ ratio: CGFloat) -> MarkdownText {
    var copy = self
    copy.settings.titleRatio = Double(ratio)
    return copy
  }

  /// Sets inline and block code's size as a multiple of the base body size.
  public func editorCodeRatio(_ ratio: CGFloat) -> MarkdownText {
    var copy = self
    copy.settings.codeRatio = Double(ratio)
    return copy
  }

  /// Sets the body line height, as a multiple of the font's natural line
  /// height.
  public func editorLineHeight(_ multiple: CGFloat) -> MarkdownText {
    var copy = self
    copy.settings.lineHeight = Double(multiple)
    return copy
  }

  /// Sets the foreground colors used for markdown constructs. The background
  /// of the scheme is not drawn.
  public func editorColorScheme(_ colorScheme: EditorColorScheme) -> MarkdownText {
    var copy = self
    copy.syntaxColors = colorScheme
    copy.darkSyntaxColors = nil
    return copy
  }

  /// Sets one color scheme for light mode and another for dark mode, and
  /// switches between them as the appearance changes.
  public func editorColorScheme(
    light: EditorColorScheme, dark: EditorColorScheme
  ) -> MarkdownText {
    var copy = self
    copy.syntaxColors = light
    copy.darkSyntaxColors = dark
    return copy
  }

  /// Sets a color scheme pair from a built-in preset, using the preset's own
  /// light and dark variants. See ``EditorColorPreset/Family``.
  public func editorColorScheme(_ family: EditorColorPreset.Family) -> MarkdownText {
    editorColorScheme(light: EditorColorScheme(family.light), dark: EditorColorScheme(family.dark))
  }

  /// Sets the colors from an ``EditorTheme``. `customColors` supplies the
  /// colors for ``EditorTheme/custom`` and is ignored otherwise.
  public func editorTheme(
    _ theme: EditorTheme, customColors: EditorCustomColors = EditorCustomColors()
  ) -> MarkdownText {
    switch theme {
    case .system: editorColorScheme(.standard)
    case .preset(let family): editorColorScheme(family)
    case .custom: editorColorScheme(customColors.colorScheme)
    }
  }

  /// Sets whether the view follows the system appearance or stays light or
  /// dark. The appearance picks the scheme from a light and dark pair.
  public func editorAppearance(_ appearance: EditorAppearance) -> MarkdownText {
    var copy = self
    copy.editorAppearance = appearance
    return copy
  }
}
