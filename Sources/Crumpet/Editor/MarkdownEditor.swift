import SwiftUI

/// A SwiftUI Markdown editor.
///
/// Renders and edits Markdown text with live syntax highlighting on macOS and
/// iOS. The document is exposed as a plain `String` binding holding the Markdown
/// source; formatting is derived from that source on every edit rather than
/// stored as rich-text attributes, so the source is the whole document state.
///
/// ```swift
/// struct ContentView: View {
///   @State private var text = "# Hello\n\nStart typing…"
///   var body: some View {
///     MarkdownEditor(text: $text)
///       .editorFont(.serif)
///       .editorFontSize(18)
///       .editorLineHeight(1.4)
///   }
/// }
/// ```
///
/// To drive bold/italic/block-style formatting from your own menus or toolbar,
/// hold an ``EditorCommands`` and attach it with ``commands(_:)``, then call
/// `send(_:)` on it.
public struct MarkdownEditor: View {
  @Binding private var text: String
  private var commands: EditorCommands?
  private var font: EditorFont = .system
  private var customFontName: String?
  private var fontSize: CGFloat = Typography.defaultBaseSize
  private var titleRatio: CGFloat = Typography.defaultTitleRatio
  private var codeRatio: CGFloat = Typography.defaultCodeRatio
  private var lineHeightMultiple: CGFloat = Typography.defaultLineHeightMultiple
  private var markerRevealMode: MarkerRevealMode = .span
  private var tablesEnabled: Bool = Typography.defaultTablesEnabled
  private var listBulletStyle: ListBulletStyle = Typography.defaultListBulletStyle
  private var listIndent: Int = Typography.defaultListIndent
  // Named to avoid colliding with `View.colorScheme(_:)`, SwiftUI's own
  // environment-scheme modifier.
  private var syntaxColors: EditorColorScheme = .standard
  private var darkSyntaxColors: EditorColorScheme?
  private var editorAppearance: EditorAppearance = .system
  @Environment(\.colorScheme) private var systemAppearance
  private var onScroll: ((CGFloat) -> Void)?
  private var onScrollVelocity: ((CGFloat) -> Void)?
  private var onPasteImage: ((PastedImage) -> String?)?
  private var imageProvider: (@Sendable (String) async -> Data?)?
  /// URLs that `loadsURLImages` loads. Nil loads none.
  private var urlImageFilter: (@Sendable (URL) -> Bool)?
  private var topContentInset: CGFloat = 0
  private var maxTextWidth: CGFloat = Typography.defaultMaxTextWidth
  private var horizontalPadding: CGFloat = Typography.defaultHorizontalPadding
  private var verticalPadding: CGFloat = Typography.defaultVerticalPadding
  private var settingsChannel: EditorSettingsChannel?

  /// Creates an editor over `text`, the Markdown source.
  public init(text: Binding<String>) {
    self._text = text
  }

  /// The platform text view, configured from this editor's modifiers.
  public var body: some View {
    // `body` is main-actor isolated, so constructing the fallback commands here
    // (rather than as an `init` default) keeps the initializer non-isolated.
    var editor = TextViewEditor(text: $text, commands: commands ?? EditorCommands())
    editor.fontFamily = font
    editor.customFontName = customFontName
    editor.fontSize = fontSize
    editor.titleRatio = titleRatio
    editor.codeRatio = codeRatio
    editor.lineHeightMultiple = lineHeightMultiple
    editor.markerRevealMode = markerRevealMode
    editor.tablesEnabled = tablesEnabled
    editor.listBulletStyle = listBulletStyle
    editor.listIndent = listIndent
    let appearance = editorAppearance.resolved(systemAppearance)
    editor.syntaxColors = appearance == .dark ? (darkSyntaxColors ?? syntaxColors) : syntaxColors
    editor.appearance = appearance
    editor.appearanceOverride = editorAppearance.override
    editor.onScroll = onScroll
    editor.onScrollVelocity = onScrollVelocity
    editor.onPasteImage = onPasteImage
    editor.imageProvider = imageProvider ?? urlImageFilter.map(ImageStore.urlProvider(allowing:))
    editor.topContentInset = topContentInset
    editor.maxTextWidth = maxTextWidth
    editor.horizontalPadding = horizontalPadding
    editor.verticalPadding = verticalPadding
    editor.settingsChannel = settingsChannel
    // No SwiftUI `.background` here: the text view paints the page itself, which
    // is what keeps it opaque and lets AppKit/UIKit scroll it responsively.
    return editor
  }

  /// Routes formatting commands (bold, italic, block style) from your UI into
  /// this editor. Create one ``EditorCommands``, attach it here, and call
  /// `send(_:)` on it from a button or menu. The editor binds to the instance
  /// when its platform view is created, so pass the same instance for the
  /// editor's lifetime.
  public func commands(_ commands: EditorCommands) -> MarkdownEditor {
    var copy = self
    copy.commands = commands
    return copy
  }

  /// Applies every option in an ``EditorSettings`` at once: typeface, base
  /// size, line height, title and code ratios, max column width, horizontal
  /// and vertical padding, marker reveal mode, the experimental-tables flag,
  /// the list-bullet style, and the list indent.
  /// Equivalent to calling the matching modifiers individually.
  /// Colors are not included; use ``editorColorScheme(_:)`` for those.
  public func editorSettings(_ settings: EditorSettings) -> MarkdownEditor {
    var copy = self
    let style = EditorStyle(settings: settings)
    copy.font = style.family
    copy.fontSize = style.baseSize
    copy.lineHeightMultiple = style.lineHeightMultiple
    copy.titleRatio = style.titleRatio
    copy.codeRatio = style.codeRatio
    copy.maxTextWidth = style.maxTextWidth
    copy.horizontalPadding = style.horizontalPadding
    copy.verticalPadding = style.verticalPadding
    copy.markerRevealMode = style.revealMode
    copy.tablesEnabled = style.tablesEnabled
    copy.listBulletStyle = style.listBulletStyle
    copy.listIndent = settings.listIndent
    return copy
  }

  /// Subscribes this editor to an ``EditorSettingsChannel``, so a value sent on
  /// that channel restyles the document immediately rather than on the next
  /// SwiftUI update. Use it alongside ``editorSettings(_:)``, which stays the
  /// source of truth. The channel handles only the changes SwiftUI delivers
  /// late. Its purpose is to make a slider drag in another window visible while
  /// it happens.
  public func editorSettingsChannel(_ channel: EditorSettingsChannel) -> MarkdownEditor {
    var copy = self
    copy.settingsChannel = channel
    return copy
  }

  /// Sets the editor typeface. Defaults to ``EditorFont/system``.
  public func editorFont(_ font: EditorFont) -> MarkdownEditor {
    var copy = self
    copy.font = font
    return copy
  }

  /// Replaces the typeface, code included, with an installed font given by its
  /// PostScript name, or restores ``editorFont(_:)`` when nil. The host
  /// registers the font (for example with `CTFontManagerRegisterGraphicsFont`);
  /// a name that doesn't resolve leaves the editor on its ``EditorFont``.
  /// Bold and italic runs use the same font when it has no such variant.
  public func editorCustomFont(_ postScriptName: String?) -> MarkdownEditor {
    var copy = self
    copy.customFontName = postScriptName
    return copy
  }

  /// Sets the base body point size; titles, headings, and code scale from it.
  /// Defaults to ``Typography/defaultBaseSize``.
  public func editorFontSize(_ size: CGFloat) -> MarkdownEditor {
    var copy = self
    copy.fontSize = size
    return copy
  }

  /// Sets the title size as a multiple of the base body size. Defaults to
  /// ``Typography/defaultTitleRatio`` (28:17). Heading has a fixed 22:17
  /// proportion.
  public func editorTitleRatio(_ ratio: CGFloat) -> MarkdownEditor {
    var copy = self
    copy.titleRatio = ratio
    return copy
  }

  /// Sets inline and block code's size as a multiple of the base body size,
  /// applied regardless of the surrounding construct's own size. Defaults to
  /// ``Typography/defaultCodeRatio`` (1:1 with the body).
  public func editorCodeRatio(_ ratio: CGFloat) -> MarkdownEditor {
    var copy = self
    copy.codeRatio = ratio
    return copy
  }

  /// Sets the body line height, as a multiple of the font's natural line
  /// height. Defaults to ``Typography/defaultLineHeightMultiple``.
  public func editorLineHeight(_ multiple: CGFloat) -> MarkdownEditor {
    var copy = self
    copy.lineHeightMultiple = multiple
    return copy
  }

  /// Sets when a concealed markdown marker (the `**`, `*`, or `` ` `` around
  /// bold, italic, and inline code) reveals itself: when the caret touches its
  /// own delimiters, when the caret is anywhere on its line, or always.
  /// Defaults to ``MarkerRevealMode/span``.
  public func markerRevealMode(_ mode: MarkerRevealMode) -> MarkdownEditor {
    var copy = self
    copy.markerRevealMode = mode
    return copy
  }

  /// Enables experimental rendering of Markdown pipe tables as editable
  /// tables. Cells wrap, wide tables scroll horizontally, and edits are
  /// written back to the Markdown source. Off by default. If off, a table
  /// stays plain text with its markup visible.
  public func experimentalTables(_ enabled: Bool) -> MarkdownEditor {
    var copy = self
    copy.tablesEnabled = enabled
    return copy
  }

  /// Sets the foreground colors used for markdown constructs (body text,
  /// headings, code, bold, italic, list bullets) and the page background.
  /// Defaults to ``EditorColorScheme/standard``, which renders everything in
  /// the same adaptive text color on ``SwiftUI/Color/editorBackground``.
  public func editorColorScheme(_ colorScheme: EditorColorScheme) -> MarkdownEditor {
    var copy = self
    copy.syntaxColors = colorScheme
    copy.darkSyntaxColors = nil
    return copy
  }

  /// Sets one color scheme for light mode and another for dark mode, and
  /// switches between them as the system appearance changes.
  ///
  /// ```swift
  /// MarkdownEditor(text: $text)
  ///   .editorColorScheme(light: EditorColorScheme(.solarizedLight),
  ///                      dark: EditorColorScheme(.solarizedDark))
  /// ```
  public func editorColorScheme(
    light: EditorColorScheme, dark: EditorColorScheme
  ) -> MarkdownEditor {
    var copy = self
    copy.syntaxColors = light
    copy.darkSyntaxColors = dark
    return copy
  }

  /// Sets a color scheme pair from a built-in preset, using the preset's own
  /// light and dark variants. See ``EditorColorPreset/Family``.
  public func editorColorScheme(_ family: EditorColorPreset.Family) -> MarkdownEditor {
    editorColorScheme(light: EditorColorScheme(family.light), dark: EditorColorScheme(family.dark))
  }

  /// Sets the colors from an ``EditorTheme``. `customColors` supplies the
  /// colors for ``EditorTheme/custom`` and is ignored otherwise.
  public func editorTheme(
    _ theme: EditorTheme, customColors: EditorCustomColors = EditorCustomColors()
  ) -> MarkdownEditor {
    switch theme {
    case .system: editorColorScheme(.standard)
    case .preset(let family): editorColorScheme(family)
    case .custom: editorColorScheme(customColors.colorScheme)
    }
  }

  /// Sets whether the editor follows the system appearance or stays light or
  /// dark. The appearance picks the scheme from a light and dark pair, resolves
  /// adaptive colors such as ``SwiftUI/Color/editorBackground``, and styles the
  /// caret, selection, and scroll bars. Defaults to ``EditorAppearance/system``.
  public func editorAppearance(_ appearance: EditorAppearance) -> MarkdownEditor {
    var copy = self
    copy.editorAppearance = appearance
    return copy
  }

  /// Calls `action` with the vertical scroll offset (0 at the top, increasing
  /// downward) whenever the document scrolls. Useful for e.g. fading out a
  /// surrounding toolbar as the user scrolls into the document.
  public func onScroll(_ action: @escaping (CGFloat) -> Void) -> MarkdownEditor {
    var copy = self
    copy.onScroll = action
    return copy
  }

  /// Calls `action` with the vertical scroll velocity in points per second as
  /// a drag gesture ends, before deceleration begins. The value is positive
  /// when scrolling toward the end of the document and negative when
  /// scrolling toward the start. iOS only; never called on macOS.
  public func onScrollVelocity(_ action: @escaping (CGFloat) -> Void) -> MarkdownEditor {
    var copy = self
    copy.onScrollVelocity = action
    return copy
  }

  /// Calls `action` when the user pastes an image (pasteboard content with no
  /// text). The string it returns is inserted at the caret as Markdown text,
  /// typically an image link or a placeholder for one still uploading. Return
  /// nil to decline, which pastes nothing. Without this modifier, pasted
  /// images are dropped.
  public func onPasteImage(_ action: @escaping (PastedImage) -> String?) -> MarkdownEditor {
    var copy = self
    copy.onPasteImage = action
    return copy
  }

  /// Loads the pictures that images display. An image alone on its line
  /// (`![alt](destination)`) displays its picture while its syntax is
  /// concealed. `provider` receives the destination as written in the
  /// Markdown and returns the encoded image bytes, or nil to show the image
  /// as a chip. A destination is requested again if its load failed at least
  /// 30 seconds earlier.
  ///
  /// Without this modifier or ``loadsURLImages(_:)``, every image shows as a
  /// chip.
  public func imageProvider(
    _ provider: @escaping @Sendable (String) async -> Data?
  ) -> MarkdownEditor {
    var copy = self
    copy.imageProvider = provider
    return copy
  }

  /// Loads `https` and `file` image destinations if `enabled`. Any other
  /// destination, including an `http` URL or a relative path, shows as a chip.
  /// Off by default, because loading sends network requests to the hosts in
  /// the document and reads local files. Ignored if ``imageProvider(_:)`` is
  /// set.
  ///
  /// Requests do not send cookies or stored credentials. Responses over
  /// 10 MB, non-image responses, and images over 50 megapixels do not load.
  /// Only PNG, JPEG, GIF, WebP, and HEIC display.
  public func loadsURLImages(_ enabled: Bool = true) -> MarkdownEditor {
    var copy = self
    copy.urlImageFilter = enabled ? { @Sendable (_: URL) in true } : nil
    return copy
  }

  /// Loads the `https` and `file` image destinations that `allows` accepts.
  /// Redirects are followed only to `https` URLs that `allows` accepts. See
  /// ``loadsURLImages(_:)`` for the limits.
  ///
  /// ```swift
  /// MarkdownEditor(text: $text)
  ///   .loadsURLImages(allowing: { $0.host == "images.example.com" })
  /// ```
  public func loadsURLImages(
    allowing allows: @escaping @Sendable (URL) -> Bool
  ) -> MarkdownEditor {
    var copy = self
    copy.urlImageFilter = allows
    return copy
  }

  /// Insets the document's top edge by `inset` points without shrinking the
  /// scroll view, so the document starts below an overlaying bar of that
  /// height but still scrolls up underneath it. Offsets reported by
  /// ``onScroll(_:)`` stay 0-based at the top of the document.
  public func editorTopContentInset(_ inset: CGFloat) -> MarkdownEditor {
    var copy = self
    copy.topContentInset = inset
    return copy
  }

  /// Sets the max width of the centered text column the document lays out
  /// in; the editor itself still fills its container. Defaults to
  /// ``Typography/defaultMaxTextWidth``.
  public func editorMaxWidth(_ width: CGFloat) -> MarkdownEditor {
    var copy = self
    copy.maxTextWidth = width
    return copy
  }

  /// Sets the minimum breathing room on each side of the text column. It is
  /// the side inset on views narrower than the column, and the floor the
  /// centering inset never drops below on wider ones. Defaults to
  /// ``Typography/defaultHorizontalPadding``.
  public func editorHorizontalPadding(_ padding: CGFloat) -> MarkdownEditor {
    var copy = self
    copy.horizontalPadding = padding
    return copy
  }

  /// Sets the padding above and below the text column. Defaults to
  /// ``Typography/defaultVerticalPadding``.
  public func editorVerticalPadding(_ padding: CGFloat) -> MarkdownEditor {
    var copy = self
    copy.verticalPadding = padding
    return copy
  }
}
