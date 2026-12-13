import std/unittest

import figdraw/common/fonttypes

suite "text backend information":
  test "font hinting defaults to off on iOS and light elsewhere":
    when defined(ios):
      check textHinting() == TextHinting.None
    else:
      check textHinting() == TextHinting.Light
    check ArrangedGlyph().hinting == textHinting()

  test "reports the selected text backend":
    when runtimeTextBackends:
      check textBackend() in ["pixie", "harfbuzzy"]
    else:
      check textBackend() == figdrawTextBackend

  test "reports backend-specific text features":
    case textBackend()
    of "pixie":
      check textBackendFeatures() == @["pixie-typesetting", "pixie-rasterization"]
    of "harfbuzzy":
      check textBackendFeatures() ==
        @[
          "harfbuzz-shaping", "glyph-id-rasterization", "bidirectional-text",
          "font-fallback", "opentype-features", "font-variations",
        ]
    of "harfnim":
      check textBackendFeatures() ==
        @[
          "harfnim-shaping", "glyph-id-rasterization", "bidirectional-text",
          "font-fallback", "opentype-features", "font-variations",
        ]
    of "hybrid":
      check textBackendFeatures() ==
        @[
          "harfbuzz-shaping", "pixie-rasterization", "bidirectional-text",
          "font-fallback", "opentype-features", "font-variations",
        ]
    of "uirelays":
      check textBackendFeatures() == @["platform-measurement", "platform-rasterization"]
    else:
      discard

  test "reports supported typeface file extensions":
    check supportedFontFileExtensions() == @[".ttf", ".otf", ".ttc", ".svg", ".otc"]

when defined(feature.figdraw.textBackendHarfnimBidi):
  import std/[os, unicode]
  import figdraw
  import pkg/harfbuzzy as hb

  test "lays out mixed-direction text with native HarfBuzz and HarfNim bidi":
    check textBackend() == "harfbuzzy"
    check not hb.paragraphUsesFriBidi
    let latin = loadTypeface("Ubuntu.ttf", readFile(figDataDir() / "Ubuntu.ttf"), TTF)
    let hebrewPath =
      currentSourcePath().parentDir.parentDir / "examples" / "fonts" /
      "NotoSansHebrew-wdth-wght.ttf"
    let hebrew = loadTypeface("NotoSansHebrew", readFile(hebrewPath), TTF)
    let font = FigFont(typefaceId: latin, size: 16, fallbackTypefaceIds: @[hebrew])
    let layout = typesetForMeasurement(
      rect(0, 0, 300, 100),
      font,
      "A \u05d0\u05d1\u05d2 Z",
      minContent = false,
      wrap = false,
    )
    var visual = ""
    for glyph in layout.arrangedGlyphs:
      visual.add glyph.rune.toUTF8
    check visual == "A \u05d2\u05d1\u05d0 Z"
