import std/[strutils, unicode, unittest]
import thetos/box
import figdraw/common/[fontglyphs, fonttypes, fontutils, typefaces]

proc fixture(): GlyphArrangement =
  var glyphs = newSeq[ArrangedGlyph](192)
  for i in 0 ..< glyphs.len:
    let
      byteStart = 400 - (i mod 48) * 4
      runeStart = 100 - (i mod 48)
      x = float32((i mod 48) * 7) + (if i mod 4 == 0: 0.125'f32 else: 0)
      y = float32((i div 48) * 16)
    glyphs[i] = ArrangedGlyph(
      rasterBackend: GlyphRasterBackend.Harfnim,
      fontId: FontId(i mod 2 + 1),
      glyphId: FontGlyphId(uint32(i mod 4 + 30)),
      cluster: uint32(byteStart - 400 + ((i div 48) + 1) * 192),
      source: GlyphSourceRange(
        byteStart: byteStart,
        byteEnd: byteStart + 4,
        runeStart: runeStart,
        runeEnd: runeStart + 1,
      ),
      rune: Rune(0x1F642),
      hinting: TextHinting.Light,
      lightHinted: i mod 4 == 0,
      isWhitespace: i mod 4 == 3,
      pos: vec2(x, y + 12),
      advance: vec2(7, 0),
      offset: vec2(-0.25'f32, 0.375'f32),
      imageOffset: vec2(-1, -3),
      rect: rect((if i mod 4 == 0: x + 0.25'f32 else: x), y, 7, 16),
    )
  # A repeated template with different float bits, a repeated source cluster,
  # and full-width source fields on both sides of a block boundary.
  glyphs[1].advance.y = cast[float32](0x80000000'u32)
  glyphs[30].cluster = glyphs[29].cluster
  glyphs[30].source = glyphs[29].source
  glyphs[31].source.byteStart = -1
  glyphs[32].source.runeEnd = glyphs[32].source.runeStart + 100_000

  initGlyphArrangement(
    FigTextLayout(
      lines: @[0 .. 47, 48 .. 95, 96 .. 143, 144 .. 191], arrangedGlyphs: move glyphs
    ),
    spans = @[0 .. 191],
    fonts = @[GlyphFont(fontId: FontId(1), lineHeight: 16, descentAdj: 12)],
  )

suite "packed glyph arrangements":
  test "random reads, nested span iteration and range views preserve all fields":
    let
      expanded = fixture()
      frozenOwner = shareGlyphArrangement(expanded)
      frozen = frozenOwner.unsafeGet()
      range = 29 .. 69
      view = glyphArrangementView(frozenOwner, range)
    check frozen.arrangedGlyphStorageBytes() < expanded.arrangedGlyphStorageBytes() div 2
    check frozen.arrangedGlyphs == expanded.arrangedGlyphs
    check frozen.arrangedGlyphs[range] == expanded.arrangedGlyphs[range]
    check frozen.arrangedGlyphs[^1] == expanded.arrangedGlyphs[^1]
    check cast[uint32](frozen.arrangedGlyph(1).advance.y) == 0x80000000'u32
    for i, glyph in frozen.arrangedGlyphs:
      check glyph == expanded.arrangedGlyph(i)
    for i in 0 ..< view.glyphCount():
      check view.arrangedGlyph(i) == expanded.arrangedGlyph(i + range.a)
    for i in [0, 2, 3, 5, 37]:
      let r = view.arrangedGlyph(i).rect
      check view.glyphIndexAt(vec2(r.x + 1, r.y + 1)) == i
    var index = range.a
    for glyph in view.glyphs():
      let expected = expanded.arrangedGlyph(index)
      check glyph.source == expected.source
      check glyph.pos == expected.pos
      check glyph.rect == expected.rect
      check glyph.fontId == expected.fontId
      inc index
    check index == range.b + 1

  test "copy-on-write expands glyph edits and leaves range owners intact":
    let original = fixture()
    var owner = shareGlyphArrangement(original)
    let
      records = owner.unsafeGet().arrangedGlyphs
      view = glyphArrangementView(owner, 31 .. 33)
      before = view.arrangedGlyph(1)
      bytes = owner.unsafeGet().arrangedGlyphStorageBytes()
    owner.mget().edit().spans[0] = 2 .. 190
    check owner.unsafeGet().arrangedGlyphStorageBytes() == bytes
    owner.mget().edit().arrangedGlyphs[32].pos.x = 700
    check owner.unsafeGet().arrangedGlyph(32).pos.x == 700
    check view.arrangedGlyph(1) == before
    check records[32] == before
    check original.arrangedGlyph(32) == before

  test "retained records and explicit conversions survive owner changes":
    let
      original = fixture()
      frozenOwner = shareGlyphArrangement(original)
      frozen = frozenOwner.unsafeGet()
      again = shareGlyphArrangement(frozen)
    check frozen.sameGlyphStorage(again.unsafeGet())
    check @(frozen.glyphData().arrangedGlyphs) == original.arrangedGlyphs
    check frozen.textLayout.arrangedGlyphs == @(original.arrangedGlyphs)
    var copy = frozen
    copy.arrangedGlyphs = @(original.arrangedGlyphs)
    copy.edit().arrangedGlyphs[0].pos.x = 42
    check copy.arrangedGlyph(0).pos.x == 42
    check frozen.arrangedGlyph(0) == original.arrangedGlyph(0)
    copy.arrangedGlyphs = frozen.arrangedGlyphs
    check copy.arrangedGlyphs == original.arrangedGlyphs
    check copy.arrangedGlyphStorageBytes() == frozen.arrangedGlyphStorageBytes()
    var refs: seq[GlyphPosition]
    for glyph in frozen.glyphs():
      refs.add glyph
    check refs.len == original.glyphCount()
    check refs[0] != refs[1]
    var count = 0
    for glyph in frozen.glyphValues():
      check glyph == refs[count][]
      inc count
    check count == refs.len

  test "full template dictionary escapes new keys and reuses existing keys":
    var glyphs = newSeq[ArrangedGlyph](67_000)
    for i, glyph in glyphs.mpairs:
      glyph.glyphId = FontGlyphId(i)
      glyph.pos.x = float32(i)
      glyph.rect.x = glyph.pos.x
    glyphs[^1].glyphId = FontGlyphId(1)
    let
      expanded = initGlyphArrangement(FigTextLayout(arrangedGlyphs: move glyphs))
      owner = shareGlyphArrangement(expanded)
      frozen = owner.unsafeGet()
    check frozen.arrangedGlyphStorageBytes() < expanded.arrangedGlyphStorageBytes()
    for i in [0, 65_534, 65_535, 65_536, 65_791, 66_998, 66_999]:
      check frozen.arrangedGlyph(i) == expanded.arrangedGlyph(i)

  test "records with no packing benefit remain expanded":
    var glyphs = newSeq[ArrangedGlyph](128)
    for i, glyph in glyphs.mpairs:
      glyph.source.byteStart = -i - 1
      glyph.rune = Rune(i)
    let
      expanded = initGlyphArrangement(FigTextLayout(arrangedGlyphs: move glyphs))
      owner = shareGlyphArrangement(expanded)
    check owner.unsafeGet().sameGlyphStorage(expanded)
    check owner.unsafeGet().arrangedGlyphs == expanded.arrangedGlyphs

  test "wrapped mixed scripts preserve source mapping, hit testing and selection":
    let
      face = loadTypeface("data/Ubuntu.ttf")
      font = FigFont(
        typefaceId: face,
        size: 15,
        fallbackTypefaceIds: @[
          loadTypeface("examples/fonts/NotoNaskhArabic-wght.ttf"),
          loadTypeface("examples/fonts/NotoSansHebrew-wdth-wght.ttf"),
        ],
      )
      other = FigFont(typefaceId: face, size: 17)
      text = "AV office A\u0301 שלום العربية 👩🏽‍💻".repeat(12)
      expanded = typesetForMeasurement(
        rect(0, 0, 165, 600),
        [(fs(font), text), (fs(other, fill(rgba(40, 75, 120, 255))), "\n" & text)],
        minContent = false,
        wrap = true,
      )
      owner = shareGlyphArrangement(expanded)
      frozen = owner.unsafeGet()
    check frozen.arrangedGlyphStorageBytes() < expanded.arrangedGlyphStorageBytes()
    check frozen.lineGlyphRanges() == expanded.lineGlyphRanges()
    check frozen.sourceRunes.sameUtf8Runes(expanded.sourceRunes)
    when figdrawTextBackend in ["harfbuzzy", "harfnim"]:
      check frozen.glyphRangeFor(4 .. 6).len == 1 # ffi in office
      let arabic = frozen.glyphRangeFor(18 .. 19)
      require arabic.len > 0
      check getFigFont(frozen.arrangedGlyph(arabic.a).fontId).typefaceId ==
        font.fallbackTypefaceIds[0]
    for i in 0 ..< expanded.glyphCount():
      check frozen.arrangedGlyph(i) == expanded.arrangedGlyph(i)
      let r = expanded.glyphRect(i)
      let point = vec2(r.x + r.w / 2, r.y + r.h / 2)
      check frozen.glyphIndexAt(point) == expanded.glyphIndexAt(point)
    for source in [0 .. 8, 3 .. 20, 40 .. 63, 53 .. 101]:
      let first = source.a
      check frozen.selectionBandsFor(source) == expanded.selectionBandsFor(source)
      check frozen.glyphRangeFor(source) == expanded.glyphRangeFor(source)
      check frozen.glyphRangeForRawBytes(source) ==
        expanded.glyphRangeForRawBytes(source)
      check frozen.caretPositionsFor(first) == expanded.caretPositionsFor(first)
      check frozen.selectionBandsForRawBytes(source) ==
        expanded.selectionBandsForRawBytes(source)
