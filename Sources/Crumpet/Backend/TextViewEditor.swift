import SwiftUI

/// The smallest single replacement that turns one string into another, found by
/// trimming the longest common prefix and suffix. Used to fold a change that
/// arrived through the binding into the text view as an ordinary edit, so it
/// costs what the edit is worth rather than what the document is worth.
enum TextDiff {
  struct Edit: Equatable {
    /// The range of the *current* text to replace.
    let replaced: NSRange
    /// The text to put there.
    let replacement: String
  }

  /// Nil when the two strings are already equal, so callers can treat "no diff"
  /// as "nothing to do" without touching the storage at all. That's the common
  /// case, since most update passes re-deliver text the editor itself just
  /// published.
  static func between(_ current: NSString, and new: NSString) -> Edit? {
    guard !current.isEqual(to: new as String) else { return nil }

    let shorter = min(current.length, new.length)
    var prefix = 0
    while prefix < shorter, current.character(at: prefix) == new.character(at: prefix) {
      prefix += 1
    }
    // Never cut a surrogate pair in half: back off onto the lead unit, so the
    // replaced range spans whole characters and the UTF-16 byte offsets the
    // highlighter hands tree-sitter stay on character boundaries.
    if prefix > 0, UTF16.isLeadSurrogate(current.character(at: prefix - 1)) { prefix -= 1 }

    var suffix = 0
    let maxSuffix = shorter - prefix
    while suffix < maxSuffix,
      current.character(at: current.length - 1 - suffix)
        == new.character(at: new.length - 1 - suffix)
    {
      suffix += 1
    }
    if suffix > 0, UTF16.isTrailSurrogate(current.character(at: current.length - suffix)) {
      suffix -= 1
    }

    return Edit(
      replaced: NSRange(location: prefix, length: current.length - prefix - suffix),
      replacement: new.substring(
        with: NSRange(location: prefix, length: new.length - prefix - suffix)))
  }
}

/// The AppKit/UIKit-backed editor behind the public `MarkdownEditor` view.
struct TextViewEditor: PlatformViewRepresentable {
  @Binding var text: String
  let commands: EditorCommands

  /// The user-selected typeface and body size. Set by `MarkdownEditor` after
  /// construction; the `init(text:commands:)` leaves them at the defaults.
  var fontFamily: EditorFont = .system
  /// PostScript name of a host-registered font that replaces the typeface, or nil.
  var customFontName: String?
  var fontSize: CGFloat = Typography.defaultBaseSize
  var titleRatio: CGFloat = Typography.defaultTitleRatio
  var codeRatio: CGFloat = Typography.defaultCodeRatio
  var lineHeightMultiple: CGFloat = Typography.defaultLineHeightMultiple
  var markerRevealMode: MarkerRevealMode = .span
  var tablesEnabled: Bool = Typography.defaultTablesEnabled
  var listBulletStyle: ListBulletStyle = Typography.defaultListBulletStyle
  var listIndent: Int = Typography.defaultListIndent
  var maxTextWidth: CGFloat = Typography.defaultMaxTextWidth
  var horizontalPadding: CGFloat = Typography.defaultHorizontalPadding
  var verticalPadding: CGFloat = Typography.defaultVerticalPadding
  // Named to avoid colliding with `View.colorScheme(_:)`, SwiftUI's own
  // environment-scheme modifier (`TextViewEditor` conforms to `View` via
  // `PlatformViewRepresentable`).
  var syntaxColors: EditorColorScheme = .standard
  /// The system's current light or dark appearance. A change forces the color
  /// scheme to be applied again, since an adaptive color in the scheme resolves
  /// to different values under each appearance.
  var appearance: ColorScheme = .light
  /// A fixed appearance for the platform view, or nil to inherit the window's.
  var appearanceOverride: ColorScheme?
  /// Called with the vertical scroll offset (0 at the top, increasing
  /// downward) whenever the document scrolls, so a host app can e.g. fade out
  /// its own chrome as the user scrolls into the document.
  var onScroll: ((CGFloat) -> Void)?
  /// Called with the vertical scroll velocity in points per second as a drag
  /// ends, before deceleration begins. Positive when scrolling toward the end
  /// of the document, negative when scrolling toward the start. iOS only.
  var onScrollVelocity: ((CGFloat) -> Void)?
  /// Called when an image is pasted; returns the Markdown to insert at the
  /// caret, or nil to paste nothing.
  var onPasteImage: ((PastedImage) -> String?)?
  /// Loads the bytes of an image from its destination as written in the
  /// Markdown. Nil uses `ImageStore.defaultLoad`.
  var imageProvider: ImageStore.Provider?
  /// Blank space held above the document's first line, inside the scroll view
  /// rather than around it, so content scrolls up under a host-supplied
  /// overlay bar of this height instead of stopping short of it.
  var topContentInset: CGFloat = 0
  /// Applies settings without waiting for a SwiftUI update, for a change this
  /// view would otherwise receive late. See ``EditorSettingsChannel``.
  var settingsChannel: EditorSettingsChannel?

  init(text: Binding<String>, commands: EditorCommands) {
    self._text = text
    self.commands = commands
  }

  func makeCoordinator() -> Coordinator { Coordinator(text: $text, commands: commands) }

  /// The style these properties describe.
  var style: EditorStyle {
    EditorStyle(
      family: fontFamily, customFontName: customFontName, baseSize: fontSize,
      colorScheme: syntaxColors, lineHeightMultiple: lineHeightMultiple,
      titleRatio: titleRatio, codeRatio: codeRatio, revealMode: markerRevealMode,
      tablesEnabled: tablesEnabled, listBulletStyle: listBulletStyle,
      maxTextWidth: maxTextWidth, horizontalPadding: horizontalPadding,
      verticalPadding: verticalPadding)
  }

  @MainActor
  final class Coordinator: NSObject {
    @Binding var text: String
    weak var textView: PlatformTextView?

    /// The current `onScroll` and `onScrollVelocity` callbacks, refreshed on
    /// every `updateXxxView` so they always reflect the latest closures the
    /// host view passed in.
    var onScroll: ((CGFloat) -> Void)?
    var onScrollVelocity: ((CGFloat) -> Void)?
    /// The current `onPasteImage` callback, refreshed like the scroll ones.
    var onPasteImage: ((PastedImage) -> String?)?

    // The typeface and size currently applied to the text view, so a no-op
    // `updateXxxView` (the common case) doesn't needlessly restyle the document.
    var appliedFont: EditorFont?
    var appliedCustomFontName: String?
    var appliedSize: CGFloat?
    var appliedTitleRatio: CGFloat?
    var appliedCodeRatio: CGFloat?
    var appliedLineHeightMultiple: CGFloat?
    var appliedColorScheme: EditorColorScheme?
    var appliedAppearance: ColorScheme?
    var appliedRevealMode: MarkerRevealMode?
    var appliedTablesEnabled: Bool?
    var appliedListBulletStyle: ListBulletStyle?
    /// Spaces Tab adds to a list item. Read when Tab is pressed, so a change
    /// needs no restyle.
    var listIndent = Typography.defaultListIndent
    var appliedMaxTextWidth: CGFloat?
    var appliedHorizontalPadding: CGFloat?
    var appliedVerticalPadding: CGFloat?

    // The selection as of the last `textViewDidChangeSelection`, so a caret
    // move can be diffed against where it came from. See `MarkerConcealment`.
    var lastSelectedRange = NSRange(location: 0, length: 0)

    // Derives formatting from the text as Markdown on every change.
    let highlighter = MarkdownHighlighter()

    /// Typography and colors in effect. Assigning it hands the new value to
    /// the highlighter, layout manager, and text view.
    var style = EditorStyle.fromDefaults() {
      didSet {
        highlighter.style = style
        (textView?.editorLayoutManager as? EditorLayoutManager)?.style = style
        (textView as? EditorTextView)?.style = style
      }
    }

    // Table widgets in document order, and the state that places them. See
    // `TableEditing`.
    var tableWidgets: [TableWidgetView] = []
    var tableSyncScheduled = false
    // True while a table widget writes to the storage, so the selection
    // changes that causes are not redirected into a table.
    var isApplyingTableEdit = false
    // Start of the table shown as Markdown source after "Edit as Markdown",
    // until the editor caret leaves it.
    var rawTableStart: Int?

    // The text storage of the TextKit 1 stack the editor builds by hand (see
    // `makeNSView` / `makeUIView`). Held here because nothing else does: a text
    // storage retains its layout managers, not the other way round, so a stack
    // assembled outside the text view's own initializer would otherwise lose
    // its storage the moment the local goes out of scope.
    var storage: NSTextStorage?

    // The binding carries only the Markdown source, so pushing it up is a cheap
    // string read rather than an attribute-run conversion. We still coalesce the
    // write: it re-renders the SwiftUI view tree, and there's no value in doing
    // that once per keystroke.
    private var bindingSyncTask: Task<Void, Never>?

    // True from a text-view edit until its debounced binding sync completes, so
    // updateXxxView won't rebuild the storage from the (stale) binding and
    // clobber in-progress typing.
    var isSyncingFromTextView = false

    // Block-based NotificationCenter tokens (iOS keyboard observers, macOS
    // scroll-offset observer) to unregister when the coordinator goes away.
    // Mutated only on the main actor; read once from the nonisolated deinit.
    nonisolated(unsafe) var observerTokens: [NSObjectProtocol] = []

    // The settings channel this editor is subscribed to, and the id that
    // identifies it there. Dropped in `dismantle`, which runs on the main
    // actor, unlike `deinit`.
    private var subscription: (channel: EditorSettingsChannel, id: UUID)?

    init(text: Binding<String>, commands: EditorCommands) {
      self._text = text
      super.init()
      commands.handler = { [weak self] in self?.handle($0) }
      commands.textProvider = { [weak self] in self?.textView?.optionalTextStorage?.string }
    }

    deinit {
      observerTokens.forEach(NotificationCenter.default.removeObserver)
    }

    // MARK: Typeface

    /// Records the system appearance. When it differs from the last one seen,
    /// clears the applied color scheme so the next `applyFont` restyles the
    /// document even though the scheme value itself is unchanged.
    func noteAppearance(_ appearance: ColorScheme) {
      if let previous = appliedAppearance, previous != appearance {
        appliedColorScheme = nil
      }
      appliedAppearance = appearance
    }

    /// Switches the editor to `family` at `size` with `lineHeightMultiple` and
    /// `colorScheme` if any of the four isn't already active: updates the
    /// style, restyles the document so every block picks up the new
    /// face/scale/spacing/colors, and resets the typing attributes to match.
    /// No-op if nothing changed.
    ///
    /// The binding holds only the Markdown source, which a typeface change leaves
    /// untouched, so unlike the old attributed binding there is nothing to push
    /// back up here.
    func applyFont(
      _ family: EditorFont, size: CGFloat, titleRatio: CGFloat, codeRatio: CGFloat,
      lineHeightMultiple: CGFloat, colorScheme: EditorColorScheme,
      customFontName: String? = nil
    ) {
      guard
        appliedFont != family || appliedCustomFontName != customFontName
          || appliedSize != size || appliedTitleRatio != titleRatio
          || appliedCodeRatio != codeRatio
          || appliedLineHeightMultiple != lineHeightMultiple
          || appliedColorScheme != colorScheme
      else { return }
      appliedFont = family
      appliedCustomFontName = customFontName
      appliedSize = size
      appliedTitleRatio = titleRatio
      appliedCodeRatio = codeRatio
      appliedLineHeightMultiple = lineHeightMultiple
      appliedColorScheme = colorScheme
      var next = style
      next.family = family
      next.customFontName = customFontName
      next.baseSize = size
      next.titleRatio = titleRatio
      next.codeRatio = codeRatio
      next.lineHeightMultiple = lineHeightMultiple
      next.colorScheme = colorScheme
      style = next
      guard let tv = textView, let storage = tv.optionalTextStorage else { return }
      tv.setEditorBackground(PlatformColor(colorScheme.background))
      tv.typingAttributes = style.bodyAttributes
      highlighter.highlight(storage)
    }

    /// Switches which markers reveal on caret proximity (the span itself vs.
    /// the whole line), if it isn't already active. Marker concealment is a
    /// glyph-generation decision, not a text attribute (see
    /// `MarkerConcealment`), so unlike `applyFont` this needs no restyle —
    /// just notifying the layout manager, via the same
    /// `NSTextStorage.edited(_:range:changeInLength:)` path
    /// `invalidateConcealment` uses, that every marker's concealment needs
    /// re-deciding against the new rule.
    func applyRevealMode(_ mode: MarkerRevealMode) {
      guard appliedRevealMode != mode else { return }
      appliedRevealMode = mode
      style.revealMode = mode
      guard let tv = textView, let storage = tv.optionalTextStorage, storage.length > 0 else {
        return
      }
      storage.beginEditing()
      storage.edited(
        .editedAttributes, range: NSRange(location: 0, length: storage.length), changeInLength: 0)
      storage.endEditing()
      tv.refreshEditorDisplay()
    }

    /// Switches the glyph unordered list markers render as, if it isn't already
    /// active. Two things move: which glyph the layout manager draws for the
    /// marker (a glyph-generation decision keyed off `.listBulletMarker`, see
    /// `MarkerConcealment`) and the marker's font, kern, and baseline offset for
    /// a scaled style (real text attributes `MarkdownHighlighter.tagUnorderedBullet`
    /// stamps during styling). So this restyles the whole document for the
    /// attributes, then invalidates every glyph so the new marker glyph is
    /// regenerated even on markers whose attributes did not change.
    func applyListBulletStyle(_ bullet: ListBulletStyle) {
      guard appliedListBulletStyle != bullet else { return }
      appliedListBulletStyle = bullet
      style.listBulletStyle = bullet
      guard let tv = textView, let storage = tv.optionalTextStorage, storage.length > 0 else {
        return
      }
      highlighter.highlight(storage)
      storage.beginEditing()
      storage.edited(
        .editedAttributes, range: NSRange(location: 0, length: storage.length), changeInLength: 0)
      storage.endEditing()
      tv.refreshEditorDisplay()
    }

    /// Turns table rendering on or off, if it isn't already in that state.
    /// Tables are a parse-time decision (`MarkdownHighlighter` reads
    /// `EditorStyle.tablesEnabled` as it styles each block), so this restyles
    /// the whole document to switch every table over.
    func applyTablesEnabled(_ enabled: Bool) {
      guard appliedTablesEnabled != enabled else { return }
      appliedTablesEnabled = enabled
      style.tablesEnabled = enabled
      guard let tv = textView, let storage = tv.optionalTextStorage else { return }
      highlighter.highlight(storage)
    }

    // MARK: Settings channel

    /// Subscribes to `channel`, replacing any previous subscription. Called
    /// when the platform view is made and again on every update, so an editor
    /// handed a different channel follows it. A nil channel just unsubscribes.
    func attach(to channel: EditorSettingsChannel?) {
      if let current = subscription {
        guard current.channel !== channel else { return }
        current.channel.unsubscribe(current.id)
        subscription = nil
      }
      guard let channel else { return }
      let id = channel.subscribe { [weak self] settings in self?.applySettings(settings) }
      subscription = (channel, id)
    }

    /// Unsubscribes. Called from the representable's `dismantle`, which runs on
    /// the main actor; `deinit` doesn't and so can't touch the channel.
    func dismantle() {
      guard let current = subscription else { return }
      current.channel.unsubscribe(current.id)
      subscription = nil
    }

    /// Applies a whole ``EditorSettings`` now, the same work `updateXxxView`
    /// does with the same values. The channel carries no colors, so the restyle
    /// reuses the scheme already in effect rather than reverting the document to
    /// the default one for the length of a drag.
    private func applySettings(_ settings: EditorSettings) {
      let target = EditorStyle(
        settings: settings, colorScheme: appliedColorScheme ?? style.colorScheme,
        customFontName: style.customFontName)
      applyFont(
        target.family, size: target.baseSize, titleRatio: target.titleRatio,
        codeRatio: target.codeRatio, lineHeightMultiple: target.lineHeightMultiple,
        colorScheme: target.colorScheme, customFontName: target.customFontName)
      applyRevealMode(target.revealMode)
      applyTablesEnabled(target.tablesEnabled)
      applyListBulletStyle(target.listBulletStyle)
      listIndent = settings.listIndent
      applyMaxTextWidth(target.maxTextWidth)
      applyHorizontalPadding(target.horizontalPadding)
      applyVerticalPadding(target.verticalPadding)
      redisplay()
    }

    /// Draws the restyle now. This runs while another window tracks the mouse,
    /// and a window other than the tracked one is not guaranteed a display pass
    /// out of that loop, so request one rather than wait.
    private func redisplay() {
      guard let tv = textView else { return }
      tv.refreshEditorDisplay()
      #if canImport(AppKit)
        tv.window?.displayIfNeeded()
      #endif
    }

    /// Changes the centered column's max width, if it isn't already active.
    /// `EditorTextView` recomputes its centering inset from
    /// `EditorStyle.maxTextWidth` on every resize/layout pass already; this
    /// just forces that recomputation once more for a width change with no
    /// resize behind it (e.g. a settings change while the window sits still).
    func applyMaxTextWidth(_ width: CGFloat) {
      guard appliedMaxTextWidth != width else { return }
      appliedMaxTextWidth = width
      style.maxTextWidth = width
      (textView as? EditorTextView)?.updateTextContainerInset()
    }

    /// Changes the minimum horizontal padding, if it isn't already active.
    /// Like `applyMaxTextWidth`, this forces `EditorTextView` to recompute its
    /// centering inset for a change with no resize behind it.
    func applyHorizontalPadding(_ padding: CGFloat) {
      guard appliedHorizontalPadding != padding else { return }
      appliedHorizontalPadding = padding
      style.horizontalPadding = padding
      (textView as? EditorTextView)?.updateTextContainerInset()
    }

    /// Changes the vertical padding, if it isn't already active. Like
    /// `applyHorizontalPadding`, this forces `EditorTextView` to recompute its
    /// text container inset for a change with no resize behind it.
    func applyVerticalPadding(_ padding: CGFloat) {
      guard appliedVerticalPadding != padding else { return }
      appliedVerticalPadding = padding
      style.verticalPadding = padding
      (textView as? EditorTextView)?.updateTextContainerInset()
    }

    // MARK: Binding sync

    /// Coalesces the binding write. Called on every text-view change; the write
    /// itself runs once typing settles, so a burst of keystrokes re-renders the
    /// surrounding SwiftUI view tree once rather than per character.
    func scheduleBindingSync() {
      isSyncingFromTextView = true
      bindingSyncTask?.cancel()
      bindingSyncTask = Task { @MainActor [weak self] in
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        self?.flushBindingSync()
      }
    }

    /// Pushes the text view's current content up through the binding now,
    /// cancelling any pending debounced sync. Harmless when nothing is pending.
    func flushBindingSync() {
      bindingSyncTask?.cancel()
      bindingSyncTask = nil
      defer { isSyncingFromTextView = false }
      guard let storage = textView?.optionalTextStorage else { return }
      text = storage.string
    }

    // MARK: External text sync

    /// Brings the text view in line with `incoming` (the binding), for a change
    /// that came from outside the editor. Replaces only the characters that
    /// actually differ, found by trimming the common prefix and suffix, so an
    /// external edit costs what the edit is worth instead of rebuilding the
    /// whole document, which would also reparse it from scratch and drop the
    /// selection.
    ///
    /// The replacement runs through `NSTextStorage`, so the highlighter's
    /// `didProcessEditing` restyles it like any other edit; a change big enough to
    /// span paragraphs is settled by flushing the deferred parse rather than
    /// leaving it mis-styled until the debounce elapses.
    func applyExternalText(_ incoming: String, to storage: NSTextStorage, in tv: PlatformTextView) {
      guard let edit = TextDiff.between(storage.mutableString, and: incoming as NSString)
      else { return }

      let selection = tv.selectedRange
      storage.beginEditing()
      storage.replaceCharacters(in: edit.replaced, with: edit.replacement)
      storage.endEditing()
      highlighter.flushPendingParse(storage)

      // Keep the caret where it was, clamped into the new text: an external change
      // can leave the document shorter than the old selection reached.
      let end = min(selection.location + selection.length, storage.length)
      let location = min(selection.location, end)
      tv.setEditorSelectedRange(NSRange(location: location, length: end - location))
    }

    func handle(_ command: EditorCommand) {
      switch command {
      case .toggleBold: toggleInlineMarker("**")
      case .toggleItalic: toggleInlineMarker("*")
      case .setBlockStyle(let style): applyBlockPrefix(style)
      case .insertText(let string): insertAtSelection(string)
      case .scrollToHeading(let item): scrollToHeading(item)
      case .scrollToRange(let range): scrollToRange(range)
      }
    }

    /// Selects `range`, clamped to the current text, scrolls it into view, and
    /// focuses the editor.
    private func scrollToRange(_ range: NSRange) {
      guard let tv = textView, let storage = tv.optionalTextStorage else { return }
      let location = min(range.location, storage.length)
      let length = min(range.length, storage.length - location)
      let selection = NSRange(location: location, length: length)
      tv.setEditorSelectedRange(selection)
      tv.scrollRangeToVisible(selection)
      tv.focusEditor()
    }

    /// Moves the caret to the start of the heading `item` refers to in the
    /// current text and scrolls it into view.
    private func scrollToHeading(_ item: OutlineItem) {
      guard let storage = textView?.optionalTextStorage else { return }
      let current = MarkdownOutline.items(in: storage.string)
      let match =
        current.indices.contains(item.id)
          && current[item.id].level == item.level && current[item.id].title == item.title
        ? current[item.id]
        : current.first { $0.level == item.level && $0.title == item.title }
      let target = match?.range ?? item.range
      scrollToRange(NSRange(location: target.location, length: 0))
    }

    /// Replaces the selection with `string` and publishes the result through
    /// the binding at once, since a host that inserts text on behalf of the
    /// user typically edits that text through the binding soon after.
    private func insertAtSelection(_ string: String) {
      guard let tv = textView else { return }
      let range = tv.selectedRange
      replaceText(
        string, in: range,
        thenSelect: NSRange(location: range.location + (string as NSString).length, length: 0))
      flushBindingSync()
    }

    // MARK: Inline markers

    /// Wraps the selection in `marker` on both sides, or removes the markers
    /// if the selection is already wrapped. With no selection, inserts the
    /// marker pair and places the cursor between them.
    private func toggleInlineMarker(_ marker: String) {
      guard let tv = textView, let storage = tv.optionalTextStorage else { return }
      let sel = tv.selectedRange
      let str = storage.mutableString
      let mLen = (marker as NSString).length

      guard sel.length > 0 else {
        // Caret: place a marker pair and put the cursor between them.
        replaceText(
          marker + marker, in: sel,
          thenSelect: NSRange(location: sel.location + mLen, length: 0))
        return
      }

      // Markers just outside the selection: remove them.
      if sel.location >= mLen, sel.location + sel.length + mLen <= str.length {
        let before = str.substring(with: NSRange(location: sel.location - mLen, length: mLen))
        let after = str.substring(with: NSRange(location: sel.location + sel.length, length: mLen))
        if before == marker && after == marker {
          let inner = str.substring(with: sel)
          let outerRange = NSRange(location: sel.location - mLen, length: sel.length + mLen * 2)
          replaceText(
            inner, in: outerRange,
            thenSelect: NSRange(location: sel.location - mLen, length: sel.length))
          return
        }
      }

      // Markers inside the selection: remove them.
      if sel.length >= mLen * 2 {
        let selectedStr = str.substring(with: sel)
        if selectedStr.hasPrefix(marker) && selectedStr.hasSuffix(marker) {
          let innerLen = sel.length - mLen * 2
          let inner = (selectedStr as NSString).substring(
            with: NSRange(location: mLen, length: innerLen))
          replaceText(inner, in: sel, thenSelect: NSRange(location: sel.location, length: innerLen))
          return
        }
      }

      // Wrap the selection.
      let selectedStr = str.substring(with: sel)
      replaceText(
        "\(marker)\(selectedStr)\(marker)", in: sel,
        thenSelect: NSRange(location: sel.location + mLen, length: sel.length))
    }

    // MARK: Block prefixes

    /// Replaces the heading prefix on the current paragraph with the one for
    /// `style` (e.g. `# ` for title, `## ` for heading, none for body).
    private func applyBlockPrefix(_ style: TextStyle) {
      guard let tv = textView, let storage = tv.optionalTextStorage else { return }
      let str = storage.mutableString
      let sel = tv.selectedRange
      let paraStart = str.paragraphRange(for: sel).location

      // Strip any existing heading prefix (longest first to avoid partial matches).
      let knownPrefixes = ["## ", "# "]
      var existingLen = 0
      for prefix in knownPrefixes {
        let pLen = (prefix as NSString).length
        guard paraStart + pLen <= str.length else { continue }
        if str.substring(with: NSRange(location: paraStart, length: pLen)) == prefix {
          existingLen = pLen
          break
        }
      }

      let newPrefix = style.markdownPrefix
      let newPrefixLen = (newPrefix as NSString).length
      let replacementRange = NSRange(location: paraStart, length: existingLen)

      // Keep the cursor in the content, not stranded inside the removed prefix.
      let delta = newPrefixLen - existingLen
      let adjustedSel: NSRange = {
        guard sel.location > paraStart + existingLen else {
          return NSRange(location: paraStart + newPrefixLen, length: 0)
        }
        return NSRange(location: sel.location + delta, length: sel.length)
      }()

      replaceText(newPrefix, in: replacementRange, thenSelect: adjustedSel)
    }

    // MARK: List continuation

    /// The list marker on a line, and what the *next* line should start with to
    /// continue the list.
    private struct ListItemPrefix {
      /// Characters from the line start through the marker and its trailing
      /// spacing (and any task checkbox): the run to drop when ending the list.
      let length: Int
      /// Text to open the continuation line: the same indentation and marker
      /// (an ordered number incremented, an unordered bullet repeated).
      let continuation: String
      /// Whether the item has no content after its marker, i.e. an empty bullet
      /// the user is pressing Enter on to leave the list.
      let contentEmpty: Bool
    }

    /// If the caret sits in a list item, handles Enter itself and returns true.
    /// On an empty item under another item it replaces the marker with the
    /// paragraph indent of that item. On an empty item with no item above it
    /// drops the marker so the list ends. Otherwise it splits
    /// the line and opens the next item with a fresh marker (the number bumped for
    /// an ordered list). On a paragraph line of a list item it keeps the line
    /// indent. Returns false for any other line, letting the text view insert
    /// an ordinary newline.
    func handleListNewline() -> Bool {
      guard let tv = textView, let storage = tv.optionalTextStorage else { return false }
      let str = storage.mutableString
      let sel = tv.selectedRange
      let para = str.paragraphRange(for: NSRange(location: sel.location, length: 0))

      // Parse the line without its trailing newline.
      var lineLength = para.length
      if lineLength > 0, str.character(at: para.location + lineLength - 1) == 0x0A {
        lineLength -= 1
      }
      let line =
        str.substring(with: NSRange(location: para.location, length: lineLength)) as NSString
      guard let prefix = parseListPrefix(line) else {
        return continueItemParagraph(line, at: para.location, selection: sel, in: str)
      }

      if prefix.contentEmpty {
        // Enter on an empty item under another item opens a paragraph of that
        // item: the marker is replaced by spaces up to its content column.
        // With no item above, the list ends: the marker is removed, leaving a
        // blank line with the caret where the marker was.
        let tab = clampedListIndent
        let column = leadingColumn(of: line as String, tab: tab)
        let owner = enclosingLevels(above: para.location, in: str, tab: tab)
          .last { $0.indent <= column }
        let replacement = String(repeating: " ", count: owner?.content ?? 0)
        replaceText(
          replacement, in: NSRange(location: para.location, length: lineLength),
          thenSelect: NSRange(location: para.location + (replacement as NSString).length, length: 0)
        )
        if owner == nil { resetTypingAttributes() }
        return true
      }

      let insert = "\n" + prefix.continuation
      replaceText(
        insert, in: sel,
        thenSelect: NSRange(location: sel.location + (insert as NSString).length, length: 0))
      return true
    }

    /// Resets the typing attributes to the body style. Used after Return
    /// leaves a list. The caret on an empty last line is drawn with the typing
    /// attributes, and the text view copies them from the item line above.
    private func resetTypingAttributes() {
      textView?.typingAttributes = style.bodyAttributes
    }

    /// `listIndent` clamped to `Typography.listIndentRange`.
    private var clampedListIndent: Int {
      let range = Typography.listIndentRange
      return min(max(listIndent, range.lowerBound), range.upperBound)
    }

    /// Handles Tab. Shifts the list items in the selection, or inserts
    /// `listIndent` spaces if the caret is in the leading whitespace of a
    /// line. Returns false otherwise, letting the text view insert a tab.
    func handleTab() -> Bool {
      shiftListIndent(outdent: false) || insertIndentSpaces()
    }

    /// Inserts `listIndent` spaces at the caret if it is in the leading
    /// whitespace of a line. Returns false for a selection or any other caret
    /// position.
    private func insertIndentSpaces() -> Bool {
      guard let tv = textView, let storage = tv.optionalTextStorage else { return false }
      let str = storage.mutableString
      let sel = tv.selectedRange
      guard sel.length == 0 else { return false }
      var index = str.paragraphRange(for: sel).location
      while index < sel.location,
        str.character(at: index) == 0x20 || str.character(at: index) == 0x09
      {
        index += 1
      }
      guard index == sel.location else { return false }
      let spaces = String(repeating: " ", count: clampedListIndent)
      replaceText(
        spaces, in: sel, thenSelect: NSRange(location: sel.location + spaces.count, length: 0))
      return true
    }

    /// Handles Enter on a paragraph line of a list item. A line with text is
    /// split at the selection, and the new line gets the same leading
    /// whitespace, so it stays in the item. A line of only whitespace is
    /// cleared, so the next text is outside the item. Returns false if the
    /// line has no leading whitespace, the selection starts in the leading
    /// whitespace of a line with text, or no list item above reaches the line
    /// indent.
    private func continueItemParagraph(
      _ line: NSString, at lineStart: Int, selection sel: NSRange, in str: NSString
    ) -> Bool {
      var whitespace = 0
      while whitespace < line.length,
        line.character(at: whitespace) == 0x20 || line.character(at: whitespace) == 0x09
      {
        whitespace += 1
      }
      let blank = whitespace == line.length
      guard whitespace > 0, NSMaxRange(sel) <= lineStart + line.length,
        blank || sel.location >= lineStart + whitespace
      else { return false }
      let tab = clampedListIndent
      let column = leadingColumn(of: line as String, tab: tab)
      guard
        enclosingLevels(above: lineStart, in: str, tab: tab).contains(where: {
          $0.content <= column
        })
      else { return false }
      if blank {
        replaceText(
          "", in: NSRange(location: lineStart, length: line.length),
          thenSelect: NSRange(location: lineStart, length: 0))
        resetTypingAttributes()
        return true
      }
      let insert = "\n" + line.substring(to: whitespace)
      replaceText(
        insert, in: sel,
        thenSelect: NSRange(location: sel.location + (insert as NSString).length, length: 0))
      return true
    }

    /// Backspace with the caret right after a list marker and its spacing
    /// (`- `, `1. `) deletes the whole marker and spacing, keeping the line's
    /// indentation. Returns false for any other caret position, a selection,
    /// a code block, and during undo or redo, leaving the input to the text view.
    func handleListBackspace() -> Bool {
      guard let tv = textView, let storage = tv.optionalTextStorage else { return false }
      let sel = tv.selectedRange
      guard sel.length == 0, sel.location > 0 else { return false }
      if let undo = tv.undoManager, undo.isUndoing || undo.isRedoing { return false }
      let str = storage.mutableString
      let lineStart = str.lineRange(for: NSRange(location: sel.location, length: 0)).location
      let before =
        str.substring(with: NSRange(location: lineStart, length: sel.location - lineStart))
        as NSString

      func isSpace(_ c: unichar) -> Bool { c == 0x20 || c == 0x09 }
      func isDigit(_ c: unichar) -> Bool { c >= 0x30 && c <= 0x39 }
      let length = before.length
      var i = 0
      while i < length, isSpace(before.character(at: i)) { i += 1 }
      let markerStart = i
      guard i < length else { return false }
      let first = before.character(at: i)
      if first == 0x2D || first == 0x2A || first == 0x2B {  // - * +
        i += 1
      } else if isDigit(first) {
        while i < length, isDigit(before.character(at: i)) { i += 1 }
        guard i < length, before.character(at: i) == 0x2E || before.character(at: i) == 0x29
        else { return false }
        i += 1
      } else {
        return false
      }
      // At least one space, and nothing but spacing up to the caret.
      let spacingStart = i
      while i < length, isSpace(before.character(at: i)) { i += 1 }
      guard i == length, i > spacingStart else { return false }
      guard !highlighter.isInCodeBlock(at: sel.location) else { return false }

      let start = lineStart + markerStart
      replaceText(
        "", in: NSRange(location: start, length: sel.location - start),
        thenSelect: NSRange(location: start, length: 0))
      return true
    }

    private static let surroundPairs: [String: String] = [
      "`": "`", "'": "'", "\"": "\"", "(": ")", "[": "]",
    ]

    /// Typing a quote, backtick, parenthesis, or bracket over a non-empty
    /// selection wraps the selection in the pair instead of replacing it, and
    /// keeps the original text selected. Returns false for any other input, an
    /// empty selection, and during undo or redo, leaving the input to the text
    /// view.
    func handleSurroundInput(_ string: String, in range: NSRange) -> Bool {
      guard range.length > 0, let close = Self.surroundPairs[string],
        let tv = textView, let storage = tv.optionalTextStorage
      else { return false }
      if let undo = tv.undoManager, undo.isUndoing || undo.isRedoing { return false }
      let inner = storage.mutableString.substring(with: range)
      let openLength = (string as NSString).length
      replaceText(
        string + inner + close, in: range,
        thenSelect: NSRange(location: range.location + openLength, length: range.length))
      return true
    }

    /// Indents or dedents the list items in the selection by `listIndent`
    /// spaces, as one edit. Lines nested under a shifted item move with it,
    /// including lines past the selection. A line is nested if it reaches the
    /// item content column.
    /// Dedent removes up to `listIndent` columns of leading indentation from
    /// a list item. Dedent moves a selected paragraph line of a list item to
    /// the item content column, or from there to the content column of the
    /// enclosing item, or to column 0. Other lines are left alone.
    /// Indent moves an item to the next deeper level among the list items that
    /// enclose it, and continues the numbering of that level. With no deeper
    /// level, the item becomes a child of the list item above, and an ordered
    /// child is renumbered to 1. An item already deeper than the list item
    /// above is not indented. `listIndent` is clamped to
    /// `Typography.listIndentRange`.
    /// Returns false when no selected line is a list item or a dedented
    /// paragraph line, so the text view can apply its default Tab behavior.
    func shiftListIndent(outdent: Bool) -> Bool {
      guard let tv = textView, let storage = tv.optionalTextStorage else { return false }
      let str = storage.mutableString
      let sel = tv.selectedRange
      let block = str.paragraphRange(for: sel)
      let pad = String(repeating: " ", count: clampedListIndent)

      struct Line {
        let start: Int
        let end: Int
        let delta: Int
      }
      var lines: [Line] = []
      var result = ""
      var handled = false
      // A fenced block is shifted as a unit, so the rewrite starts at its
      // opening line.
      let fences = fenceBlocks(in: str)
      let selectedFence = fences.first { NSLocationInRange(block.location, $0) }
      let start = selectedFence?.location ?? block.location
      var pos = start
      // End of the rewritten text. Grows past the selection to take in the
      // lines nested under the last shifted item.
      var end = max(NSMaxRange(block), selectedFence.map(NSMaxRange) ?? 0)
      // Columns the fenced block being rewritten moves, and where it ends.
      var fenceShift = 0
      var fenceOpenColumn = 0
      // List items that enclose the current line, outermost first. The last
      // is the list item above the line.
      var levels = enclosingLevels(above: start, in: str, tab: pad.count)
      // Original indent and content columns of the last shifted list item, and
      // the columns it moved. Lines nested under that item move with it.
      var carry: (indent: Int, content: Int, shift: Int)?
      repeat {
        let range = str.paragraphRange(for: NSRange(location: pos, length: 0))
        var contentLength = range.length
        if contentLength > 0, str.character(at: NSMaxRange(range) - 1) == 0x0A {
          contentLength -= 1
        }
        let text = str.substring(with: range)
        let content = str.substring(with: NSRange(location: range.location, length: contentLength))
        let column = leadingColumn(of: content, tab: pad.count)
        let blank = isBlank(content)
        // A line is nested under the shifted item if it reaches the item
        // content column. Lazy continuation lines are not supported.
        let nested = carry.map { !blank && column >= $0.content } ?? false
        let fence = fences.first { NSLocationInRange(range.location, $0) }
        if pos >= end {
          // A blank line past the selection is taken in only if a nested line follows it.
          if blank, let carry,
            let next = nextNonBlankColumn(after: NSMaxRange(range), in: str, tab: pad.count),
            next >= carry.content
          {
            end = NSMaxRange(range)
          } else {
            guard nested else { break }
            end = max(NSMaxRange(range), fence.map(NSMaxRange) ?? 0)
          }
        }
        if let fence {
          // Every line of a fenced block moves by the same columns. Its lines
          // are code, never list items.
          if range.location == fence.location {
            fenceOpenColumn = column
            fenceShift = 0
            if let carry, nested {
              fenceShift = carry.shift
            } else if fence == selectedFence, outdent {
              // The fence moves like a paragraph line of its item.
              handled = true
              if let owner = levels.lastIndex(where: { $0.content <= column }) {
                let target =
                  column > levels[owner].content
                  ? levels[owner].content : owner > 0 ? levels[owner - 1].content : 0
                fenceShift = target - column
              }
            }
          }
          let out = fenceShift == 0 ? text : shifted(text, by: fenceShift, tab: pad.count)
          lines.append(
            Line(
              start: range.location, end: NSMaxRange(range),
              delta: (out as NSString).length - (text as NSString).length))
          result += out
          pos = NSMaxRange(range)
          if pos >= NSMaxRange(fence) {
            let outColumn = max(0, fenceOpenColumn + fenceShift)
            levels.removeAll { $0.content > outColumn }
            if fenceShift == 0 { carry = nil }
          }
          continue
        }
        var out = text
        if blank {
          // Blank lines are left alone and do not end the carry.
        } else if nested, let carry {
          out = shifted(text, by: carry.shift, tab: pad.count)
        } else if parseListPrefix(content as NSString) != nil {
          handled = true
          if outdent {
            // The item moves to the indent of its parent, which makes it
            // the parent's sibling. Without a parent it moves one step left.
            let parent = columns(of: content, tab: pad.count).flatMap { current in
              levels.last { $0.indent < current.indent }
            }
            let step = parent.map { column - $0.indent } ?? pad.count
            out = shifted(text, by: -step, tab: pad.count)
          } else if let previous = levels.last,
            let current = columns(of: content, tab: pad.count), current.indent <= previous.indent
          {
            let target: Int
            let number: Int?
            if let sibling = levels.first(where: { $0.indent > current.indent }) {
              // The item moves to the next deeper level and continues its numbering.
              target = sibling.indent
              number = sibling.number.map { $0 + 1 }
            } else {
              // The item becomes a child of the item above. It must reach the
              // parent's content column, or it is not nested in Markdown. An
              // ordered child starts a new list at 1.
              target = max(current.indent + pad.count, previous.content)
              number = 1
            }
            out = String(repeating: " ", count: target - current.indent) + text
            if let number { out = renumbered(out, to: number) }
          }
          // An item that did not move does not carry its nested lines, so
          // selected nested items are still shifted on their own.
          let moved = leadingColumn(of: out, tab: pad.count) - column
          let contentColumn = columns(of: content, tab: pad.count)?.content ?? column
          carry = moved == 0 ? nil : (column, contentColumn, moved)
        } else {
          carry = nil
          if outdent, let owner = levels.lastIndex(where: { $0.content <= column }) {
            // A paragraph line of an item moves to the item content column,
            // or from there to the content column of the enclosing item.
            handled = true
            let target =
              column > levels[owner].content
              ? levels[owner].content : owner > 0 ? levels[owner - 1].content : 0
            out = shifted(text, by: target - column, tab: pad.count)
          }
        }
        let delta = (out as NSString).length - (text as NSString).length
        if interruptsList(out) {
          levels = []
        } else if let columns = columns(of: out, tab: pad.count) {
          levels.removeAll { $0.indent >= columns.indent }
          levels.append(
            ListLevel(
              indent: columns.indent, content: columns.content, number: orderedNumber(of: out)))
        } else if !blank {
          // A paragraph line ends the items it is not indented under.
          let outColumn = leadingColumn(of: out, tab: pad.count)
          levels.removeAll { $0.content > outColumn }
        }
        lines.append(Line(start: range.location, end: NSMaxRange(range), delta: delta))
        result += out
        pos = NSMaxRange(range)
      } while pos < str.length
      guard handled else { return false }
      let rewritten = NSRange(location: start, length: end - start)

      // Moves an original offset to where it lands in the rewritten block,
      // never before the start of its own line.
      func mapped(_ offset: Int) -> Int {
        var shift = 0
        for line in lines {
          if offset < line.end || line.end == end {
            return max(offset + shift + line.delta, line.start + shift)
          }
          shift += line.delta
        }
        return offset + shift
      }
      let newStart = mapped(sel.location)
      let newEnd = sel.length == 0 ? newStart : mapped(NSMaxRange(sel))
      replaceText(
        result, in: rewritten, thenSelect: NSRange(location: newStart, length: newEnd - newStart))
      return true
    }

    /// Ranges of the fenced code blocks in `str`, from the opening line to the
    /// end of the closing line. An unclosed fence runs to the end of the text.
    private func fenceBlocks(in str: NSString) -> [NSRange] {
      var blocks: [NSRange] = []
      var open: Int?
      var pos = 0
      while pos < str.length {
        let line = str.paragraphRange(for: NSRange(location: pos, length: 0))
        let text = str.substring(with: line).drop { $0 == " " }
        if text.hasPrefix("```") || text.hasPrefix("~~~") {
          if let start = open {
            blocks.append(NSRange(location: start, length: NSMaxRange(line) - start))
            open = nil
          } else {
            open = line.location
          }
        }
        pos = NSMaxRange(line)
      }
      if let start = open { blocks.append(NSRange(location: start, length: str.length - start)) }
      return blocks
    }

    /// Leading indentation of `line` in columns, counting a tab as `tab` columns.
    private func leadingColumn(of line: String, tab: Int) -> Int {
      var column = 0
      for c in line.utf16 {
        if c == 0x20 {
          column += 1
        } else if c == 0x09 {
          column += tab
        } else {
          break
        }
      }
      return column
    }

    /// `line` moved right by `shift` columns, or left by up to `-shift` columns
    /// of leading indentation. A tab counts as `tab` columns.
    private func shifted(_ line: String, by shift: Int, tab: Int) -> String {
      if shift >= 0 { return String(repeating: " ", count: shift) + line }
      let ns = line as NSString
      var removed = 0
      var i = 0
      while i < ns.length, removed < -shift {
        let c = ns.character(at: i)
        if c == 0x20 {
          removed += 1
        } else if c == 0x09 {
          removed += tab
        } else {
          break
        }
        i += 1
      }
      return ns.substring(from: i)
    }

    /// List item that encloses a line, as seen by `shiftListIndent`.
    private struct ListLevel {
      /// Indent column of the marker.
      let indent: Int
      /// Column where text after the marker starts.
      let content: Int
      /// Number of an ordered marker. Nil for a bullet.
      let number: Int?
    }

    /// Whether `line` is empty or only whitespace.
    private func isBlank(_ line: String) -> Bool {
      line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Leading column of the first non-blank line at or after `location`. Nil
    /// if only blank lines follow.
    private func nextNonBlankColumn(after location: Int, in str: NSString, tab: Int) -> Int? {
      var pos = location
      while pos < str.length {
        let line = str.paragraphRange(for: NSRange(location: pos, length: 0))
        let text = str.substring(with: line)
        if !isBlank(text) { return leadingColumn(of: text, tab: tab) }
        pos = NSMaxRange(line)
      }
      return nil
    }

    /// List items that enclose the line starting at `location`, outermost
    /// first. Scans up to the nearest line that ends a list. Blank lines are
    /// skipped. A paragraph line ends the items it is not indented under, since
    /// lazy continuation lines are not supported. The last item is the list
    /// item nearest above the line.
    private func enclosingLevels(above location: Int, in str: NSString, tab: Int) -> [ListLevel] {
      var levels: [ListLevel] = []
      // Largest content column of an item that can still enclose the line.
      var limit = Int.max
      var pos = location
      let fences = fenceBlocks(in: str)
      while pos > 0 {
        var line = str.paragraphRange(for: NSRange(location: pos - 1, length: 0))
        // A fenced block counts as one paragraph line at its opening line.
        if let fence = fences.first(where: { NSLocationInRange(line.location, $0) }) {
          line = str.paragraphRange(for: NSRange(location: fence.location, length: 0))
        }
        pos = line.location
        let text = str.substring(with: line).trimmingCharacters(in: .newlines)
        if isBlank(text) { continue }
        if interruptsList(text) { break }
        guard let columns = columns(of: text, tab: tab) else {
          limit = min(limit, leadingColumn(of: text, tab: tab))
          if limit == 0 { break }
          continue
        }
        if columns.content > limit { continue }
        if let inner = levels.first, columns.indent >= inner.indent { continue }
        levels.insert(
          ListLevel(
            indent: columns.indent, content: columns.content, number: orderedNumber(of: text)),
          at: 0)
        if columns.indent == 0 { break }
      }
      return levels
    }

    /// Whether `line` is an ATX heading, a code fence, or a thematic break at
    /// column 0. Such a line ends the list above it. The same lines indented
    /// under an item can belong to the item and are not checked.
    private func interruptsList(_ line: String) -> Bool {
      let text = line.trimmingCharacters(in: .newlines)
      guard let first = text.utf16.first else { return false }
      switch first {
      case 0x23:  // #
        let hashes = text.prefix { $0 == "#" }.count
        return hashes <= 6
          && (hashes == text.count || text.dropFirst(hashes).first?.isWhitespace == true)
      case 0x60, 0x7E:  // ` ~
        return text.hasPrefix("```") || text.hasPrefix("~~~")
      case 0x2D, 0x2A, 0x5F:  // - * _
        let marks = text.filter { $0 != " " && $0 != "\t" }
        return marks.count >= 3 && marks.allSatisfy { $0 == marks.first }
      default:
        return false
      }
    }

    /// Range of the number of an ordered marker (`1.`, `2)`) after the leading
    /// indentation of `line`. Nil if the line has no ordered marker.
    private func orderedNumberRange(in line: String) -> NSRange? {
      let ns = line as NSString
      var i = 0
      while i < ns.length, ns.character(at: i) == 0x20 || ns.character(at: i) == 0x09 { i += 1 }
      let start = i
      while i < ns.length, (0x30...0x39).contains(ns.character(at: i)) { i += 1 }
      guard i > start, i < ns.length, ns.character(at: i) == 0x2E || ns.character(at: i) == 0x29
      else { return nil }
      return NSRange(location: start, length: i - start)
    }

    /// Number of the ordered marker of `line`. Nil if the line has none.
    private func orderedNumber(of line: String) -> Int? {
      guard parseListPrefix(line as NSString) != nil, let range = orderedNumberRange(in: line)
      else { return nil }
      return Int((line as NSString).substring(with: range))
    }

    /// `line` with the number of its ordered marker replaced by `number`.
    /// Unchanged if the line has no ordered marker.
    private func renumbered(_ line: String, to number: Int) -> String {
      guard let range = orderedNumberRange(in: line) else { return line }
      return (line as NSString).replacingCharacters(in: range, with: String(number))
    }

    /// Indent column and content column of a list item line, counting a tab as
    /// `tab` spaces. The content column is where text after the marker starts.
    /// Nil if the line is not a list item.
    private func columns(of line: String, tab: Int) -> (indent: Int, content: Int)? {
      guard parseListPrefix(line as NSString) != nil else { return nil }
      let chars = Array(line.utf16)
      func isSpace(_ c: unichar) -> Bool { c == 0x20 || c == 0x09 }
      var column = 0
      var i = 0
      func skipSpace() {
        while i < chars.count, isSpace(chars[i]) {
          column += chars[i] == 0x09 ? tab : 1
          i += 1
        }
      }
      skipSpace()
      let indent = column
      while i < chars.count, !isSpace(chars[i]) {
        column += 1
        i += 1
      }
      skipSpace()
      return (indent, column)
    }

    /// Recognizes an ordered (`1.`, `2)`) or unordered (`-`, `*`, `+`) list marker
    /// at the start of `line`, optionally followed by a task checkbox, and returns
    /// how to continue it. Nil when the line isn't a list item. A bullet must be
    /// followed by whitespace (or end the line) so `---` or `-word` aren't mistaken
    /// for one.
    private func parseListPrefix(_ line: NSString) -> ListItemPrefix? {
      let length = line.length
      func isSpace(_ c: unichar) -> Bool { c == 0x20 || c == 0x09 }
      func isDigit(_ c: unichar) -> Bool { c >= 0x30 && c <= 0x39 }

      var i = 0
      while i < length, isSpace(line.character(at: i)) { i += 1 }
      let indentEnd = i
      guard i < length else { return nil }

      let first = line.character(at: i)
      var newMarker: String
      if first == 0x2D || first == 0x2A || first == 0x2B {  // - * +
        newMarker = line.substring(with: NSRange(location: i, length: 1))
        i += 1
      } else if isDigit(first) {
        let numberStart = i
        while i < length, isDigit(line.character(at: i)) { i += 1 }
        guard i < length else { return nil }
        let delim = line.character(at: i)
        guard delim == 0x2E || delim == 0x29 else { return nil }  // . )
        let number = Int(
          line.substring(with: NSRange(location: numberStart, length: i - numberStart)))
        i += 1
        newMarker = "\((number ?? 0) + 1)\(delim == 0x2E ? "." : ")")"
      } else {
        return nil
      }

      // A real marker is followed by whitespace or the line's end.
      guard i >= length || isSpace(line.character(at: i)) else { return nil }
      let markerEnd = i
      while i < length, isSpace(line.character(at: i)) { i += 1 }
      let spacingEnd = i

      // Optional task checkbox: [ ], [x], or [X]. A continued item starts unchecked.
      var task = ""
      if i + 2 < length, line.character(at: i) == 0x5B, line.character(at: i + 2) == 0x5D {
        let mark = line.character(at: i + 1)
        if mark == 0x20 || mark == 0x78 || mark == 0x58 {
          i += 3
          let boxEnd = i
          while i < length, isSpace(line.character(at: i)) { i += 1 }
          let boxSpacing = line.substring(with: NSRange(location: boxEnd, length: i - boxEnd))
          task = "[ ]" + (boxSpacing.isEmpty ? " " : boxSpacing)
        }
      }

      let indent = line.substring(with: NSRange(location: 0, length: indentEnd))
      var spacing = line.substring(
        with: NSRange(location: markerEnd, length: spacingEnd - markerEnd))
      if spacing.isEmpty { spacing = " " }  // "- " at end of line kept no run to copy

      return ListItemPrefix(
        length: i, continuation: indent + newMarker + spacing + task, contentEmpty: i >= length)
    }

    // MARK: Image paste

    /// Offers a pasted image to the host and inserts the Markdown it returns
    /// at the selection. Returns false when there is no handler or it
    /// declined, so the caller can fall back to its normal paste.
    func pasteImage(_ image: PastedImage) -> Bool {
      guard let onPasteImage, let markdown = onPasteImage(image) else { return false }
      insertAtSelection(markdown)
      return true
    }

    // MARK: Plumbing

    /// Replaces raw text in the storage with full undo support and binding sync.
    private func replaceText(_ string: String, in range: NSRange, thenSelect selectRange: NSRange) {
      guard let tv = textView, let storage = tv.optionalTextStorage else { return }
      #if canImport(AppKit)
        guard tv.shouldChangeText(in: range, replacementString: string) else { return }
      #endif
      storage.beginEditing()
      storage.replaceCharacters(in: range, with: string)
      storage.endEditing()
      #if canImport(AppKit)
        tv.setSelectedRange(selectRange)
        tv.didChangeText()
      #else
        tv.selectedRange = selectRange
        scheduleBindingSync()
      #endif
    }
  }
}
