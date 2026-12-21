import SwiftUI

#if canImport(UIKit)
  import UIKit
#elseif canImport(AppKit)
  import AppKit
#endif

/// The platform text view behind `MarkdownText`. It shows the output of
/// `MarkdownRenderer`, does not scroll or edit, and sizes to its content.
///
/// A text view is used instead of SwiftUI `Text(AttributedString)` because
/// `Text` drops paragraph styles, which carry the list indents and line
/// heights, and it cannot select text across paragraphs.
struct ReadOnlyTextView: PlatformViewRepresentable {
  let markdown: String
  let style: EditorStyle
  let appearance: EditorAppearance
  let imageProvider: ImageStore.Provider?
  /// Incremented when a picture loads, so SwiftUI lays the view out again.
  @Binding var imageLoads: Int

  func makeCoordinator() -> Coordinator { Coordinator() }

  /// Holds what the text view does not retain, and what the last update drew.
  @MainActor
  final class Coordinator {
    /// A text storage retains its layout managers, not the other way round, so
    /// the hand-built stack needs an owner.
    var storage: NSTextStorage?
    var renderer: MarkdownRenderer?
    /// Pictures for block images. Kept across renderers, so a style change
    /// does not load them again.
    let images = ImageStore()
    var rendered: (markdown: String, style: EditorStyle, appearance: EditorAppearance)?

    /// Shows `markdown` in `storage`, unless it already shows this input.
    func render(
      _ markdown: String, style: EditorStyle, appearance: EditorAppearance,
      imageProvider: ImageStore.Provider?, imageLoads: Binding<Int>
    ) {
      images.provider = imageProvider
      images.onLoad = { [weak self] _ in
        // Draw the picture now. The binding makes SwiftUI measure the view again.
        self?.draw()
        imageLoads.wrappedValue += 1
      }
      if let rendered, rendered.markdown == markdown, rendered.style == style,
        rendered.appearance == appearance
      {
        return
      }
      if rendered?.style != style || rendered?.appearance != appearance || renderer == nil {
        renderer = MarkdownRenderer(style: style, appearance: appearance, images: images)
      }
      rendered = (markdown, style, appearance)
      draw()
    }

    /// Replaces the text storage contents with the render of the last input.
    private func draw() {
      guard let rendered else { return }
      storage?.setAttributedString(
        renderer?.attributedString(from: rendered.markdown) ?? NSAttributedString())
    }
  }

  /// Text container for the hand-built TextKit 1 stack, with no padding. The
  /// container and layout manager lay out tables.
  @MainActor
  private static func makeStack(coordinator: Coordinator) -> NSTextContainer {
    let storage = NSTextStorage()
    let layoutManager = TableTextLayoutManager()
    storage.addLayoutManager(layoutManager)
    let container = TableTextContainer(
      size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
    container.lineFragmentPadding = 0
    container.widthTracksTextView = true
    layoutManager.addTextContainer(container)
    coordinator.storage = storage
    return container
  }

  /// Size of the laid out text for a proposal. A nil or infinite width gives
  /// the text its natural width.
  @MainActor
  private static func size(
    of container: NSTextContainer?, proposal: ProposedViewSize
  ) -> CGSize? {
    guard let container, let layoutManager = container.layoutManager else { return nil }
    let proposed = proposal.width.flatMap { $0.isFinite ? $0 : nil }
    // SwiftUI also probes with other widths, such as zero for the minimum size.
    // The container returns to the text view's width afterwards, which the
    // view tracks.
    let previous = container.size
    defer { container.size = previous }
    container.size = CGSize(width: proposed ?? 1e7, height: CGFloat.greatestFiniteMagnitude)
    layoutManager.ensureLayout(for: container)
    let used = layoutManager.usedRect(for: container).size
    return CGSize(width: proposed ?? used.width.rounded(.up), height: used.height.rounded(.up))
  }

  private func linkAttributes() -> [NSAttributedString.Key: Any] {
    [
      .foregroundColor: PlatformColor(style.colorScheme.link),
      .underlineStyle: NSUnderlineStyle.single.rawValue,
    ]
  }

  #if canImport(UIKit)
    func makeUIView(context: Context) -> UITextView {
      let container = Self.makeStack(coordinator: context.coordinator)
      let tv = UITextView(frame: .zero, textContainer: container)
      tv.isEditable = false
      tv.isSelectable = true
      tv.isScrollEnabled = false
      tv.backgroundColor = .clear
      tv.textContainerInset = .zero
      return tv
    }

    func updateUIView(_ tv: UITextView, context: Context) {
      tv.overrideUserInterfaceStyle =
        switch appearance.override {
        case .light?: .light
        case .dark?: .dark
        default: .unspecified
        }
      tv.linkTextAttributes = linkAttributes()
      context.coordinator.render(
        markdown, style: style, appearance: appearance, imageProvider: imageProvider,
        imageLoads: $imageLoads)
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, uiView tv: UITextView, context: Context
    ) -> CGSize? {
      context.coordinator.render(
        markdown, style: style, appearance: appearance, imageProvider: imageProvider,
        imageLoads: $imageLoads)
      return Self.size(of: tv.textContainer, proposal: proposal)
    }
  #elseif canImport(AppKit)
    func makeNSView(context: Context) -> NSTextView {
      let container = Self.makeStack(coordinator: context.coordinator)
      let tv = NSTextView(frame: .zero, textContainer: container)
      tv.isEditable = false
      tv.isSelectable = true
      tv.drawsBackground = false
      tv.textContainerInset = .zero
      tv.isVerticallyResizable = false
      tv.isHorizontallyResizable = false
      return tv
    }

    func updateNSView(_ tv: NSTextView, context: Context) {
      let name = appearance.override.map { $0 == .dark ? NSAppearance.Name.darkAqua : .aqua }
      if tv.appearance?.name != name {
        tv.appearance = name.flatMap { NSAppearance(named: $0) }
      }
      tv.linkTextAttributes = linkAttributes().merging([.cursor: NSCursor.pointingHand]) { $1 }
      context.coordinator.render(
        markdown, style: style, appearance: appearance, imageProvider: imageProvider,
        imageLoads: $imageLoads)
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, nsView tv: NSTextView, context: Context
    ) -> CGSize? {
      context.coordinator.render(
        markdown, style: style, appearance: appearance, imageProvider: imageProvider,
        imageLoads: $imageLoads)
      return Self.size(of: tv.textContainer, proposal: proposal)
    }
  #endif
}
