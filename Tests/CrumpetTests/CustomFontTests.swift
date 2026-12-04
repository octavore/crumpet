import Testing

@testable import Crumpet

@MainActor
@Suite(.serialized)
struct CustomFontTests {
  @Test func customFontReplacesTypefaceAndCode() {
    var style = EditorStyle()
    style.customFontName = "Courier"

    #expect(style.bodyFont.fontName == "Courier")
    #expect(TextStyle.title.font(in: style).fontName == "Courier")
    #expect(style.codeFont(ofSize: 14).fontName == "Courier")
  }

  @Test func unknownCustomFontFallsBackToTypeface() {
    var style = EditorStyle()
    style.customFontName = "No Such Font"

    #expect(style.bodyFont.fontName != "No Such Font")
  }

  @Test func noCustomFontKeepsSystemFonts() {
    let style = EditorStyle()

    #expect(style.bodyFont.fontName != "Courier")
  }
}
