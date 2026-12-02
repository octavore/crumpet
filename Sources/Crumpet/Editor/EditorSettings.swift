import SwiftUI

/// A bundle of the editor's user-tunable non-color options, ready to persist
/// as one value and apply to a ``MarkdownEditor`` in a single call.
///
/// It exists so a host app can offer a settings screen without wiring each
/// option by hand. Store one with `@AppStorage` (the type is
/// ``Swift/RawRepresentable`` as JSON), edit it with ``EditorSettingsForm``,
/// and pass it to ``MarkdownEditor/editorSettings(_:)``:
///
/// ```swift
/// struct EditorScreen: View {
///   @AppStorage("editorSettings") private var settings = EditorSettings()
///   @State private var text = ""
///   var body: some View {
///     MarkdownEditor(text: $text).editorSettings(settings)
///   }
/// }
///
/// struct SettingsScreen: View {
///   @AppStorage("editorSettings") private var settings = EditorSettings()
///   var body: some View {
///     Form { EditorSettingsForm(settings: $settings) }
///   }
/// }
/// ```
///
/// Colors are out of scope. Store an ``EditorTheme`` separately, edit it with
/// ``EditorThemeForm``, and apply it with
/// ``MarkdownEditor/editorTheme(_:customColors:)``.
public struct EditorSettings: Codable, Equatable, Sendable {
  /// The editor typeface.
  public var font: EditorFont
  /// Base body point size in points; titles, headings, and code scale from it.
  public var fontSize: Double
  /// Body line height as a multiple of the font's natural line height.
  public var lineHeight: Double
  /// Title size as a multiple of the base body size.
  public var titleRatio: Double
  /// Inline and block code size as a multiple of the base body size.
  public var codeRatio: Double
  /// Max width of the centered text column, in points.
  public var maxWidth: Double
  /// Minimum breathing room on each side of the text column, in points. Sets
  /// the side inset on narrow views and is the floor the centering inset never
  /// drops below on wide ones.
  public var horizontalPadding: Double
  /// Padding above and below the text column, in points.
  public var verticalPadding: Double
  /// When concealed markdown markers reveal themselves.
  public var markerRevealMode: MarkerRevealMode
  /// Experimental: render Markdown pipe tables as editable tables. Off by
  /// default; when off a table stays plain text with its `|` separators and
  /// `|---|` row visible.
  public var experimentalTables: Bool
  /// The glyph unordered list markers (`-`, `*`, `+`) render as. Defaults to
  /// ``ListBulletStyle/asTyped``, which leaves the author's character alone.
  public var listBullet: ListBulletStyle
  /// Spaces Tab adds to a list item's indentation, and Shift-Tab removes.
  public var listIndent: Int

  /// Creates settings. Every parameter defaults to the value the editor uses
  /// when the matching modifier is not applied.
  public init(
    font: EditorFont = .system,
    fontSize: Double = Double(Typography.defaultBaseSize),
    lineHeight: Double = Double(Typography.defaultLineHeightMultiple),
    titleRatio: Double = Double(Typography.defaultTitleRatio),
    codeRatio: Double = Double(Typography.defaultCodeRatio),
    maxWidth: Double = Double(Typography.defaultMaxTextWidth),
    horizontalPadding: Double = Double(Typography.defaultHorizontalPadding),
    verticalPadding: Double = Double(Typography.defaultVerticalPadding),
    markerRevealMode: MarkerRevealMode = .span,
    experimentalTables: Bool = Typography.defaultTablesEnabled,
    listBullet: ListBulletStyle = Typography.defaultListBulletStyle,
    listIndent: Int = Typography.defaultListIndent
  ) {
    self.font = font
    self.fontSize = fontSize
    self.lineHeight = lineHeight
    self.titleRatio = titleRatio
    self.codeRatio = codeRatio
    self.maxWidth = maxWidth
    self.horizontalPadding = horizontalPadding
    self.verticalPadding = verticalPadding
    self.markerRevealMode = markerRevealMode
    self.experimentalTables = experimentalTables
    self.listBullet = listBullet
    self.listIndent = listIndent
  }

  // An explicit `Codable` implementation, not the compiler-synthesized one.
  // Because the type is also `RawRepresentable` with a `Codable` `RawValue`,
  // the standard library would otherwise route `encode(to:)` through `rawValue`,
  // which itself calls `JSONEncoder().encode(self)`, recursing until the stack
  // overflows. Spelling the members out keeps encoding tied to the stored
  // properties.
  private enum CodingKeys: String, CodingKey {
    case font, fontSize, lineHeight, titleRatio, codeRatio, maxWidth, markerRevealMode
    case experimentalTables, listBullet, listIndent, horizontalPadding, verticalPadding
  }

  /// Decodes settings. A missing key takes the memberwise initializer's
  /// default, so JSON that lacks newer options still decodes.
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let d = EditorSettings()
    font = try c.decodeIfPresent(EditorFont.self, forKey: .font) ?? d.font
    fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? d.fontSize
    lineHeight = try c.decodeIfPresent(Double.self, forKey: .lineHeight) ?? d.lineHeight
    titleRatio = try c.decodeIfPresent(Double.self, forKey: .titleRatio) ?? d.titleRatio
    codeRatio = try c.decodeIfPresent(Double.self, forKey: .codeRatio) ?? d.codeRatio
    maxWidth = try c.decodeIfPresent(Double.self, forKey: .maxWidth) ?? d.maxWidth
    horizontalPadding =
      try c.decodeIfPresent(Double.self, forKey: .horizontalPadding) ?? d.horizontalPadding
    verticalPadding =
      try c.decodeIfPresent(Double.self, forKey: .verticalPadding) ?? d.verticalPadding
    markerRevealMode =
      try c.decodeIfPresent(MarkerRevealMode.self, forKey: .markerRevealMode) ?? d.markerRevealMode
    experimentalTables =
      try c.decodeIfPresent(Bool.self, forKey: .experimentalTables) ?? d.experimentalTables
    listBullet =
      try c.decodeIfPresent(ListBulletStyle.self, forKey: .listBullet) ?? d.listBullet
    let range = Typography.listIndentRange
    let indent = try c.decodeIfPresent(Int.self, forKey: .listIndent) ?? d.listIndent
    listIndent = min(max(indent, range.lowerBound), range.upperBound)
  }

  /// Encodes every option under its property name.
  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(font, forKey: .font)
    try c.encode(fontSize, forKey: .fontSize)
    try c.encode(lineHeight, forKey: .lineHeight)
    try c.encode(titleRatio, forKey: .titleRatio)
    try c.encode(codeRatio, forKey: .codeRatio)
    try c.encode(maxWidth, forKey: .maxWidth)
    try c.encode(horizontalPadding, forKey: .horizontalPadding)
    try c.encode(verticalPadding, forKey: .verticalPadding)
    try c.encode(markerRevealMode, forKey: .markerRevealMode)
    try c.encode(experimentalTables, forKey: .experimentalTables)
    try c.encode(listBullet, forKey: .listBullet)
    try c.encode(listIndent, forKey: .listIndent)
  }

  // An explicit `==`, not the compiler-synthesized one. The type also
  // conforms to `RawRepresentable` with an `Equatable` `RawValue`, and the
  // standard library's `extension RawRepresentable where Self: Equatable,
  // RawValue: Equatable` provides a competing `==` that compares `rawValue`
  // strings instead of fields. Which one the compiler picks as the
  // conformance witness isn't stable across Swift versions, and the
  // `rawValue`-string comparison is unreliable regardless, since
  // `JSONEncoder`'s key ordering isn't guaranteed stable across calls. Being
  // explicit here removes the ambiguity.
  public static func == (lhs: EditorSettings, rhs: EditorSettings) -> Bool {
    lhs.font == rhs.font && lhs.fontSize == rhs.fontSize && lhs.lineHeight == rhs.lineHeight
      && lhs.titleRatio == rhs.titleRatio && lhs.codeRatio == rhs.codeRatio
      && lhs.maxWidth == rhs.maxWidth && lhs.horizontalPadding == rhs.horizontalPadding
      && lhs.verticalPadding == rhs.verticalPadding
      && lhs.markerRevealMode == rhs.markerRevealMode
      && lhs.experimentalTables == rhs.experimentalTables && lhs.listBullet == rhs.listBullet
      && lhs.listIndent == rhs.listIndent
  }
}

extension EditorSettings: RawRepresentable {
  /// Decodes settings from the JSON in ``rawValue`` so the value can back an
  /// `@AppStorage` property. A missing key falls back to its default. Nil when
  /// the string is not valid JSON or a present key has the wrong type, which
  /// makes `@AppStorage` use its declared default.
  public init?(rawValue: String) {
    guard
      let data = rawValue.data(using: .utf8),
      let decoded = try? JSONDecoder().decode(EditorSettings.self, from: data)
    else { return nil }
    self = decoded
  }

  /// The settings encoded as a JSON object string, or `"{}"` if encoding fails.
  public var rawValue: String {
    guard
      let data = try? JSONEncoder().encode(self),
      let string = String(data: data, encoding: .utf8)
    else { return "{}" }
    return string
  }
}

/// A drop-in group of rows for editing an ``EditorSettings``: a font picker;
/// sliders for text size, line height, title size, code size, max width, and
/// horizontal and vertical padding; a marker-reveal picker; a tables toggle;
/// a list-bullet picker, and a list-indent stepper. The sliders cover the ranges in ``Typography``.
///
/// It renders bare rows, not a container, so place it inside your own `Form`,
/// `List`, or `Section` and it inherits that chrome. For restore buttons, add
/// ``EditorSettingsRestoreButtons``.
public struct EditorSettingsForm: View {
  @Binding private var settings: EditorSettings

  /// Creates the rows, writing every change to `settings`.
  public init(settings: Binding<EditorSettings>) {
    self._settings = settings
  }

  /// The settings rows, without a containing `Form`.
  public var body: some View {
    Picker("Editor Font", selection: $settings.font) {
      ForEach(EditorFont.allCases) { font in
        // Render each option in its own typeface so the menu previews it.
        Text(font.displayName).font(font.previewFont).tag(font)
      }
    }
    #if os(iOS)
      .pickerStyle(.inline)
    #endif

    SteppedSlider(
      "Text Size", value: $settings.fontSize, in: Typography.sizeRange, step: 1,
      format: { "\(Int($0)) pt" })
    SteppedSlider(
      "Line Height", value: $settings.lineHeight, in: Typography.lineHeightRange, step: 0.05,
      format: { String(format: "%.2f×", $0) })
    SteppedSlider(
      "Title Size", value: $settings.titleRatio, in: Typography.titleRatioRange, step: 0.05,
      format: { String(format: "%.2f×", $0) })
    SteppedSlider(
      "Code Size", value: $settings.codeRatio, in: Typography.codeRatioRange, step: 0.05,
      format: { String(format: "%.2f×", $0) })
    SteppedSlider(
      "Max Width", value: $settings.maxWidth, in: Typography.maxTextWidthRange, step: 20,
      format: { "\(Int($0)) pt" })
    SteppedSlider(
      "Horizontal Padding", value: $settings.horizontalPadding,
      in: Typography.horizontalPaddingRange, step: 4,
      format: { "\(Int($0)) pt" })
    SteppedSlider(
      "Vertical Padding", value: $settings.verticalPadding,
      in: Typography.verticalPaddingRange, step: 4,
      format: { "\(Int($0)) pt" })

    Picker("Reveal Markers", selection: $settings.markerRevealMode) {
      ForEach(MarkerRevealMode.allCases) { mode in
        Text(mode.displayName).tag(mode)
      }
    }
    #if os(iOS)
      .pickerStyle(.inline)
    #endif

    LabeledContent("Tables") {
      Toggle(
        "Render pipe tables as editable tables (experimental)", isOn: $settings.experimentalTables)
    }

    Picker("List Bullet", selection: $settings.listBullet) {
      ForEach(ListBulletStyle.allCases) { style in
        Text(style.displayName).tag(style)
      }
    }
    #if os(iOS)
      .pickerStyle(.inline)
    #endif

    Stepper(
      "List Indent: \(settings.listIndent) spaces", value: $settings.listIndent,
      in: Typography.listIndentRange)
  }
}

/// A Restore Defaults button and an Undo Restore button for an
/// ``EditorSettings``. Undo Restore puts back the settings from before the
/// last restore, and is available only while the settings still equal the
/// defaults.
///
/// It is separate from ``EditorSettingsForm`` so it can sit outside the `Form`,
/// e.g. centered below it.
public struct EditorSettingsRestoreButtons: View {
  @Binding private var settings: EditorSettings
  @State private var settingsBeforeRestore: EditorSettings?

  /// Creates the buttons, writing to `settings`.
  public init(settings: Binding<EditorSettings>) {
    self._settings = settings
  }

  public var body: some View {
    HStack {
      Button("Restore Defaults") {
        settingsBeforeRestore = settings
        settings = EditorSettings()
      }
      .disabled(settings == EditorSettings())

      Button("Undo Restore") {
        if let previous = settingsBeforeRestore {
          settings = previous
          settingsBeforeRestore = nil
        }
      }
      .disabled(settingsBeforeRestore == nil || settings != EditorSettings())
    }
  }
}

/// A `LabeledContent` row holding a `Slider` that snaps to `step` without
/// drawing tick marks, with the current value shown after the track. The label
/// sits in the form's leading label column like the picker rows.
private struct SteppedSlider: View {
  private let title: String
  @Binding private var value: Double
  private let range: ClosedRange<Double>
  private let step: Double
  private let format: (Double) -> String

  // The `Slider` drives this continuous value directly. It never reads back the
  // snapped value mid-drag, so it keeps publishing updates as you scrub. The
  // snapped result is written to `value` on every change.
  @State private var sliderValue: Double

  init(
    _ title: String, value: Binding<Double>, in range: ClosedRange<Double>, step: Double,
    format: @escaping (Double) -> String
  ) {
    self.title = title
    self._value = value
    self.range = range
    self.step = step
    self.format = format
    self._sliderValue = State(initialValue: value.wrappedValue)
  }

  private func snap(_ raw: Double) -> Double {
    min(max((raw / step).rounded() * step, range.lowerBound), range.upperBound)
  }

  var body: some View {
    LabeledContent(title) {
      HStack {
        Slider(value: $sliderValue, in: range)
          .onChange(of: sliderValue) { _, raw in
            let snapped = snap(raw)
            if snapped != value { value = snapped }
          }
          .onChange(of: value) { _, external in
            // Resync when the value changes from outside, e.g. Restore Defaults.
            if snap(sliderValue) != external { sliderValue = external }
          }
        Text(format(value))
          .foregroundStyle(.secondary)
          .monospacedDigit()
          .frame(minWidth: 52, alignment: .trailing)
      }
    }
  }
}
