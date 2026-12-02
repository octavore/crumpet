#if canImport(UIKit)
  import SwiftUI
  import UIKit
  import UniformTypeIdentifiers

  extension TextViewEditor {
    func makeUIView(context: Context) -> UITextView {
      // The TextKit 1 stack, assembled by hand so the layout manager is ours:
      // `EditorLayoutManager` draws image chips and link icons. Left to
      // itself a `UITextView` builds a TextKit 2 stack and only falls back to
      // TextKit 1 when something asks it for a `layoutManager`, which the
      // editor does (marker concealment is an `NSLayoutManagerDelegate`); this
      // makes the choice deliberate rather than a side effect of that access.
      let storage = NSTextStorage()
      let layoutManager = EditorLayoutManager()
      storage.addLayoutManager(layoutManager)
      let container = NSTextContainer(size: .zero)
      container.widthTracksTextView = true
      layoutManager.addTextContainer(container)
      layoutManager.images.provider = imageProvider
      layoutManager.images.onLoad = { [weak coordinator = context.coordinator] source in
        coordinator?.imageDidLoad(source)
      }
      context.coordinator.storage = storage

      let tv = EditorTextView(frame: .zero, textContainer: container)
      tv.delegate = context.coordinator
      tv.setEditorBackground(UIColor(syntaxColors.background))
      tv.alwaysBounceVertical = true
      // Dragging down in the text view moves the keyboard with the finger and
      // dismisses it once it is swept off screen.
      tv.keyboardDismissMode = .interactive
      // Markdown needs straight quotes, and typed quotes must reach
      // `handleSurroundInput` unchanged.
      tv.smartQuotesType = .no
      tv.textContainerInset = UIEdgeInsets(
        top: verticalPadding, left: horizontalPadding,
        bottom: verticalPadding, right: horizontalPadding)
      // Native bold/italic/underline in the selection edit menu. Note:
      // attribute-only edits made there bypass textViewDidChange, so the
      // binding catches up on the next text change.
      tv.allowsEditingTextAttributes = true
      tv.typingAttributes = TextStyle.body.attributes
      // The highlighter is the storage's delegate: every character edit routes
      // through its didProcessEditing, the single trigger for restyling.
      tv.textStorage.delegate = context.coordinator.highlighter
      // The coordinator is also the layout manager's delegate: it conceals
      // markdown markers at glyph-generation time. See `MarkerConcealment`.
      tv.layoutManager.delegate = context.coordinator
      context.coordinator.textView = tv
      context.coordinator.observeKeyboard(for: tv)
      // Seed the applied face and size so the first updateUIView only restyles
      // if the saved typography differs from the typing attributes set above.
      Typography.current = fontFamily
      Typography.customFontName = customFontName
      Typography.baseSize = fontSize
      Typography.titleRatio = titleRatio
      Typography.codeRatio = codeRatio
      Typography.lineHeightMultiple = lineHeightMultiple
      Typography.colorScheme = syntaxColors
      Typography.revealMode = markerRevealMode
      Typography.tablesEnabled = tablesEnabled
      Typography.listBulletStyle = listBulletStyle
      Typography.maxTextWidth = maxTextWidth
      Typography.horizontalPadding = horizontalPadding
      Typography.verticalPadding = verticalPadding
      context.coordinator.appliedFont = fontFamily
      context.coordinator.appliedCustomFontName = customFontName
      context.coordinator.appliedSize = fontSize
      context.coordinator.appliedTitleRatio = titleRatio
      context.coordinator.appliedCodeRatio = codeRatio
      context.coordinator.appliedLineHeightMultiple = lineHeightMultiple
      context.coordinator.appliedColorScheme = syntaxColors
      context.coordinator.appliedRevealMode = markerRevealMode
      context.coordinator.appliedTablesEnabled = tablesEnabled
      context.coordinator.appliedListBulletStyle = listBulletStyle
      context.coordinator.listIndent = listIndent
      context.coordinator.appliedMaxTextWidth = maxTextWidth
      context.coordinator.appliedHorizontalPadding = horizontalPadding
      context.coordinator.appliedVerticalPadding = verticalPadding
      context.coordinator.attach(to: settingsChannel)
      return tv
    }

    // Always called on the main thread; `assumeIsolated` because the protocol
    // requirement itself isn't isolated to it.
    static func dismantleUIView(_ tv: UITextView, coordinator: Coordinator) {
      MainActor.assumeIsolated { coordinator.dismantle() }
    }

    func updateUIView(_ tv: UITextView, context: Context) {
      context.coordinator.onScroll = onScroll
      context.coordinator.onScrollVelocity = onScrollVelocity
      context.coordinator.onPasteImage = onPasteImage
      (tv.layoutManager as? EditorLayoutManager)?.images.provider = imageProvider
      context.coordinator.attach(to: settingsChannel)
      context.coordinator.noteAppearance(appearance)
      let style: UIUserInterfaceStyle =
        switch appearanceOverride {
        case .dark: .dark
        case .light: .light
        default: .unspecified
        }
      if tv.overrideUserInterfaceStyle != style { tv.overrideUserInterfaceStyle = style }
      if abs(tv.contentInset.top - topContentInset) > 0.5 {
        tv.contentInset.top = topContentInset
        tv.verticalScrollIndicatorInsets.top = topContentInset
      }
      // A typeface change restyles the document in place; it doesn't touch the
      // Markdown source, so the text sync below still runs and finds no diff.
      context.coordinator.applyFont(
        fontFamily, size: fontSize, titleRatio: titleRatio, codeRatio: codeRatio,
        lineHeightMultiple: lineHeightMultiple, colorScheme: syntaxColors,
        customFontName: customFontName)
      context.coordinator.applyRevealMode(markerRevealMode)
      context.coordinator.applyTablesEnabled(tablesEnabled)
      context.coordinator.applyListBulletStyle(listBulletStyle)
      context.coordinator.listIndent = listIndent
      context.coordinator.applyMaxTextWidth(maxTextWidth)
      context.coordinator.applyHorizontalPadding(horizontalPadding)
      context.coordinator.applyVerticalPadding(verticalPadding)
      // While the text view is the live source of truth (typing in flight, its
      // binding sync still pending), don't feed the stale binding back into it.
      if context.coordinator.isSyncingFromTextView { return }
      context.coordinator.applyExternalText(text, to: tv.textStorage, in: tv)
    }
  }

  extension TextViewEditor.Coordinator: UITextViewDelegate {
    func textViewDidChange(_ textView: UITextView) {
      // The storage delegate has already restyled the text; coalesce the costly
      // binding conversion so it runs once typing settles, not per keystroke.
      scheduleBindingSync()
    }

    /// Intercept Return to continue a list, a hardware Tab to indent one or
    /// to insert spaces in leading whitespace, and
    /// Backspace to delete a marker. When we handle it ourselves (marker
    /// inserted or dropped, item indented), suppress the text view's own edit.
    func textView(
      _ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String
    ) -> Bool {
      if text.isEmpty, range.length == 1, handleListBackspace() { return false }
      switch text {
      case "\n": return !handleListNewline()
      case "\t": return !handleTab()
      default: return !handleSurroundInput(text, in: range)
      }
    }

    /// A caret move with no text edit (arrow keys, a tap) needs an explicit
    /// glyph invalidation to reveal or re-conceal nearby markers; an edit
    /// already gets one for free from `NSTextStorage`'s own edit-processing.
    func textViewDidChangeSelection(_ textView: UITextView) {
      // A caret in concealed table source moves focus into a table cell.
      // UIKit has no "will change" hook, so the editor caret is put back
      // afterwards. The correction re-enters here once and settles.
      if redirectCaretIntoTable(from: lastSelectedRange, to: textView.selectedRange) {
        textView.selectedRange = lastSelectedRange
        return
      }
      let new = textView.selectedRange
      updateRawTable(for: new)
      invalidateConcealment(from: lastSelectedRange, to: new)
      lastSelectedRange = new
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
      onScroll?(max(0, scrollView.contentOffset.y + scrollView.adjustedContentInset.top))
    }

    // UIKit reports drag velocity in points per millisecond; convert to
    // points per second, the more common unit for a velocity threshold.
    func scrollViewWillEndDragging(
      _ scrollView: UIScrollView, withVelocity velocity: CGPoint,
      targetContentOffset: UnsafeMutablePointer<CGPoint>
    ) {
      onScrollVelocity?(velocity.y * 1000)
    }

    func observeKeyboard(for tv: UITextView) {
      let center = NotificationCenter.default
      observerTokens.append(
        center.addObserver(
          forName: UIResponder.keyboardWillChangeFrameNotification,
          object: nil, queue: .main
        ) { [weak tv, weak self] note in
          let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
          let duration = Self.keyboardAnimationDuration(from: note)
          let curveRaw = Self.keyboardAnimationCurveRaw(from: note)
          // queue: .main guarantees this runs on the main thread already.
          MainActor.assumeIsolated {
            guard let tv,
              let frame,
              let window = tv.window
            else { return }
            // Convert keyboard frame to the text view's coordinate space so
            // the inset is correct regardless of safe-area or split-screen layout.
            let keyboardInView = tv.convert(frame, from: window.screen.coordinateSpace)
            let overlap = max(0, tv.bounds.maxY - keyboardInView.minY)
            Self.animateAlongsideKeyboard(duration: duration, curveRaw: curveRaw) {
              tv.contentInset.bottom = overlap
              tv.verticalScrollIndicatorInsets.bottom = overlap
            }
            if let cell = self?.focusedTableCellFrame {
              tv.scrollRectToVisible(cell, animated: false)
            } else {
              tv.scrollRangeToVisible(tv.selectedRange)
            }
          }
        })
      observerTokens.append(
        center.addObserver(
          forName: UIResponder.keyboardWillHideNotification,
          object: nil, queue: .main
        ) { [weak tv] note in
          let duration = Self.keyboardAnimationDuration(from: note)
          let curveRaw = Self.keyboardAnimationCurveRaw(from: note)
          MainActor.assumeIsolated {
            guard let tv else { return }
            Self.animateAlongsideKeyboard(duration: duration, curveRaw: curveRaw) {
              tv.contentInset.bottom = 0
              tv.verticalScrollIndicatorInsets.bottom = 0
            }
          }
        })
    }

    private nonisolated static func keyboardAnimationDuration(from note: Notification) -> Double {
      (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
    }

    private nonisolated static func keyboardAnimationCurveRaw(from note: Notification) -> Int {
      (note.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? Int)
        ?? UIView.AnimationCurve.easeInOut.rawValue
    }

    // A bottom-inset change made in one step shrinks the scrollable range
    // instantly, which clamps an in-flight deceleration to the new boundary
    // on its very next frame (it looks like the scroll stops dead). Animating
    // the change with the keyboard's own duration and curve eases the
    // boundary down in step with the keyboard instead.
    private static func animateAlongsideKeyboard(
      duration: Double, curveRaw: Int, _ changes: @escaping () -> Void
    ) {
      let options = UIView.AnimationOptions(rawValue: UInt(curveRaw) << 16)
      UIView.animate(withDuration: duration, delay: 0, options: options, animations: changes)
    }
  }

  /// A `UITextView` that normalizes pasted rich text into the editor's type
  /// system instead of dumping in foreign fonts and attachments, keeps the
  /// text in a centered, readable column on wide (iPad) layouts, and opts out
  /// of intrinsic content sizing so SwiftUI lets it scroll.
  final class EditorTextView: UITextView {
    override var intrinsicContentSize: CGSize {
      CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric)
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      updateTextContainerInset()
    }

    /// Text view gestures do not begin over a table widget, so a touch in a
    /// cell does not also move the editor caret. Scrolling still begins.
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
      if gestureRecognizer.view === self, gestureRecognizer !== panGestureRecognizer {
        let point = gestureRecognizer.location(in: self)
        if subviews.contains(where: { $0 is TableWidgetView && $0.frame.contains(point) }) {
          return false
        }
      }
      return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    /// Recomputes the centering inset from the current width and
    /// `Typography.maxTextWidth`. Called on every layout pass, and once more
    /// by `Coordinator.applyMaxTextWidth` when the max width itself changes
    /// without a layout pass behind it (e.g. a live settings change).
    func updateTextContainerInset() {
      let inset = max(Typography.horizontalPadding, (bounds.width - Typography.maxTextWidth) / 2)
      if abs(textContainerInset.left - inset) > 0.5
        || abs(textContainerInset.top - Typography.verticalPadding) > 0.5
      {
        textContainerInset = UIEdgeInsets(
          top: Typography.verticalPadding, left: inset,
          bottom: Typography.verticalPadding, right: inset)
      }
    }

    /// Shift-Tab from a hardware keyboard, which UIKit does not deliver as text.
    /// Outside a list item it does nothing.
    override var keyCommands: [UIKeyCommand]? {
      let dedent = UIKeyCommand(
        input: "\t", modifierFlags: .shift, action: #selector(dedentListItem))
      dedent.wantsPriorityOverSystemBehavior = true
      return (super.keyCommands ?? []) + [dedent]
    }

    @objc private func dedentListItem() {
      _ = (delegate as? TextViewEditor.Coordinator)?.shiftListIndent(outdent: true)
    }

    /// Cmd-B and Cmd-I (and the edit menu's B and I) insert Markdown markers
    /// instead of applying rich-text attributes. Markdown has no underline, so
    /// that command does nothing.
    override func toggleBoldface(_ sender: Any?) {
      (delegate as? TextViewEditor.Coordinator)?.handle(.toggleBold)
    }

    override func toggleItalics(_ sender: Any?) {
      (delegate as? TextViewEditor.Coordinator)?.handle(.toggleItalic)
    }

    override func toggleUnderline(_ sender: Any?) {}

    override func paste(_ sender: Any?) {
      if let image = UIPasteboard.general.pastedImage,
        (delegate as? TextViewEditor.Coordinator)?.pasteImage(image) == true
      {
        return
      }
      guard let pasted = UIPasteboard.general.editorAttributedString() else {
        super.paste(sender)
        return
      }
      let clean = TextStyle.sanitize(pasted: pasted)
      let range = selectedRange
      textStorage.replaceCharacters(in: range, with: clean)
      selectedRange = NSRange(location: range.location + clean.length, length: 0)
      delegate?.textViewDidChange?(self)
    }
  }

  extension UIPasteboard {
    /// Best available attributed representation of the pasteboard: RTF when
    /// present (attachments are stripped downstream), else plain text.
    fileprivate func editorAttributedString() -> NSAttributedString? {
      if let data = data(forPasteboardType: UTType.rtf.identifier),
        let attr = try? NSAttributedString(
          data: data,
          options: [.documentType: NSAttributedString.DocumentType.rtf],
          documentAttributes: nil)
      {
        return attr
      }
      return string.map { NSAttributedString(string: $0) }
    }
  }
#endif
