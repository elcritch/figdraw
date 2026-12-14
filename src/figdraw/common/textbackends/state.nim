## Text backend configuration and per-thread selection.

import std/atomics

type
  TextBackendKind* {.pure.} = enum
    Pixie
    Harfbuzzy
    Hybrid
    Uirelays
    Harfnim

  GlyphRasterBackend* {.pure.} = enum
    Automatic
    Pixie
    Harfbuzz
    Uirelays
    Harfnim

  TextHinting* {.pure.} = enum
    ## Grid fitting for glyph images. Only the HarfNim backend hints;
    ## other backends always rasterize unhinted outlines.
    None ## Rasterize unhinted outlines.
    Light
      ## Fit glyphs to the pixel grid vertically, with the font's TrueType
      ## bytecode when it has some and HarfNim's automatic hinter otherwise.
      ## Advances and horizontal positions stay unhinted.
    Full
      ## Fit both axes and place fitted glyphs at whole device pixels.
      ## Advances and layout geometry still come from shaping.

  TextLcdLayout* {.pure.} = enum
    ## Order of a display's subpixels from left to right, for LCD text.
    Rgb ## Red, green, blue: most LCD monitors.
    Bgr ## Blue, green, red.

when defined(feature.figdraw.textBackendHarfnimBidi) and
    not (defined(feature.harfbuzzy.harfnimBidi) or defined(features.harfbuzzy.harfnimBidi)):
  {.error: "Enable both Atlas features: figdraw.textBackendHarfnimBidi and harfbuzzy.harfnimBidi".}

const figdrawTextBackend* {.strdefine.} =
  when defined(feature.figdraw.textBackendHarfnim):
    "harfnim"
  elif defined(feature.figdraw.textBackendHarfbuzzy) or
    defined(feature.figdraw.textBackendHarfnimBidi):
    "harfbuzzy"
  elif defined(feature.figdraw.textBackendUirelays):
    "uirelays"
  elif defined(useNativeDynlib) or
    (defined(feature.figdraw.sharedlib) and defined(binnyNativeDynlibProducer)):
    "harfnim"
  elif defined(ios) or defined(harfbuzzyStatic) or defined(features.harfbuzzy.static):
    "pixie"
  else:
    "runtime"

const runtimeTextBackends* = figdrawTextBackend == "runtime"
const glyphIdRasterEnabled* =
  runtimeTextBackends or figdrawTextBackend in ["harfbuzzy", "harfnim"]

static:
  doAssert figdrawTextBackend in
    ["pixie", "harfbuzzy", "harfnim", "hybrid", "runtime", "uirelays"]

when runtimeTextBackends:
  import std/macros
  import pkg/harfbuzzy as hb
  import pkg/harfbuzzy/raw as hbRaw

  var selectedBackend {.threadvar.}: TextBackendKind
  var backendInitialized {.threadvar.}: bool

  macro allAvailable(symbols: varargs[untyped]): untyped =
    result = newLit(true)
    for symbol in symbols:
      let address = newTree(nnkCast, ident("pointer"), symbol)
      result = infix(result, "and", infix(address, "!=", newNilLit()))

  proc harfbuzzyAvailable*(): bool =
    ## Missing libraries and unsupported versions leave Pixie available.
    try:
      hb.loadHarfbuzz()
      when declared(hb.loadFribidi):
        try:
          hb.loadFribidi()
        except hb.FriBidiLoadError:
          return false
      if not allAvailable(
        hbRaw.hb_version_atleast, hbRaw.hb_blob_create, hbRaw.hb_blob_reference,
        hbRaw.hb_blob_destroy, hbRaw.hb_face_create, hbRaw.hb_face_reference,
        hbRaw.hb_face_destroy, hbRaw.hb_face_get_upem, hbRaw.hb_font_create,
        hbRaw.hb_font_reference, hbRaw.hb_font_destroy, hbRaw.hb_font_set_scale,
        hbRaw.hb_font_set_variations, hbRaw.hb_font_get_nominal_glyph,
        hbRaw.hb_font_get_glyph, hbRaw.hb_font_get_glyph_h_advance,
        hbRaw.hb_font_get_glyph_extents, hbRaw.hb_ot_font_set_funcs,
        hbRaw.hb_tag_from_string, hbRaw.hb_tag_to_string, hbRaw.hb_language_from_string,
        hbRaw.hb_language_get_default, hbRaw.hb_unicode_funcs_get_default,
        hbRaw.hb_unicode_script, hbRaw.hb_script_to_iso15924_tag,
        hbRaw.hb_buffer_create, hbRaw.hb_buffer_reference, hbRaw.hb_buffer_destroy,
        hbRaw.hb_buffer_set_direction, hbRaw.hb_buffer_set_script,
        hbRaw.hb_buffer_set_language, hbRaw.hb_buffer_set_flags,
        hbRaw.hb_buffer_guess_segment_properties, hbRaw.hb_buffer_set_cluster_level,
        hbRaw.hb_buffer_add_utf8, hbRaw.hb_buffer_get_length,
        hbRaw.hb_buffer_get_glyph_infos, hbRaw.hb_buffer_get_glyph_positions,
        hbRaw.hb_shape, hbRaw.hb_font_draw_glyph, hbRaw.hb_draw_funcs_create,
        hbRaw.hb_draw_funcs_destroy, hbRaw.hb_draw_funcs_set_move_to_func,
        hbRaw.hb_draw_funcs_set_line_to_func, hbRaw.hb_draw_funcs_set_quadratic_to_func,
        hbRaw.hb_draw_funcs_set_cubic_to_func, hbRaw.hb_draw_funcs_set_close_path_func,
        hbRaw.hb_draw_funcs_make_immutable,
      ):
        return false
      return hb.versionAtLeast(7, 0, 0)
    except hb.HarfBuzzLoadError:
      return false

elif figdrawTextBackend in ["harfbuzzy", "hybrid"] and defined(
  feature.harfbuzzy.runtime
) and not defined(harfbuzzyStatic) and not defined(features.harfbuzzy.static):
  import pkg/harfbuzzy as hb
  hb.loadHarfbuzz()
  when declared(hb.loadFribidi):
    hb.loadFribidi()

proc currentTextBackend*(): TextBackendKind =
  when runtimeTextBackends:
    if not backendInitialized:
      backendInitialized = true
      if harfbuzzyAvailable():
        selectedBackend = TextBackendKind.Harfbuzzy
    selectedBackend
  elif figdrawTextBackend == "harfbuzzy":
    TextBackendKind.Harfbuzzy
  elif figdrawTextBackend == "harfnim":
    TextBackendKind.Harfnim
  elif figdrawTextBackend == "uirelays":
    TextBackendKind.Uirelays
  elif figdrawTextBackend == "hybrid":
    TextBackendKind.Hybrid
  else:
    TextBackendKind.Pixie

proc selectTextBackend*(backend: TextBackendKind) =
  when runtimeTextBackends:
    backendInitialized = true
    selectedBackend = backend
  else:
    doAssert backend == currentTextBackend()

const defaultTextHinting* =
  when defined(ios): TextHinting.None
  else: TextHinting.Light

var textHintingMode: Atomic[TextHinting]
textHintingMode.store(defaultTextHinting, moRelaxed)

proc textHinting*(): TextHinting =
  ## Hinting for new layouts. Defaults to `None` on iOS and `Light` elsewhere.
  textHintingMode.load(moRelaxed)

proc setTextHinting*(hinting: TextHinting) =
  ## Sets the hinting for future layouts on every thread. Existing layouts
  ## retain their hinting so their glyph images match their image offsets.
  textHintingMode.store(hinting, moRelaxed)

var textLcdLayoutMode: Atomic[TextLcdLayout]
textLcdLayoutMode.store(TextLcdLayout.Rgb, moRelaxed)

proc textLcdLayout*(): TextLcdLayout =
  ## Subpixel order used for new LCD glyph images, `Rgb` by default.
  textLcdLayoutMode.load(moRelaxed)

proc setTextLcdLayout*(layout: TextLcdLayout) =
  ## Sets the subpixel order for LCD glyph images on every thread. Glyph
  ## images are cached per order, so existing text redraws correctly.
  textLcdLayoutMode.store(layout, moRelaxed)

proc currentGlyphRaster*(): GlyphRasterBackend =
  if currentTextBackend() == TextBackendKind.Harfbuzzy:
    GlyphRasterBackend.Harfbuzz
  elif currentTextBackend() == TextBackendKind.Harfnim:
    GlyphRasterBackend.Harfnim
  elif currentTextBackend() == TextBackendKind.Uirelays:
    GlyphRasterBackend.Uirelays
  else:
    GlyphRasterBackend.Pixie

proc effectiveGlyphRaster*(backend: GlyphRasterBackend): GlyphRasterBackend =
  if backend == GlyphRasterBackend.Automatic:
    when runtimeTextBackends:
      GlyphRasterBackend.Pixie
    else:
      currentGlyphRaster()
  else:
    backend
