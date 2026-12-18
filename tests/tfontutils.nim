import std/[hashes, math, options, os, tables, tempfiles, unicode, unittest]

from std/strutils import repeat

import figdraw
import thetos/box
from figdraw/common/textbackends/common import calcMinMaxContent
when figdrawTextBackend == "pixie":
  import figdraw/common/textbackends/pixie as pixieBackend
  import pkg/pixie/fonts as pixieFonts
when figdrawTextBackend == "harfnim":
  from figdraw/common/typefaces import sharedHarfnimTypeface
  from pkg/harfnim/font import ttTag, varCoords

proc resetFontState() =
  resetFontCache(clearStaticTypefaces = true)

proc drainImageMessages() =
  var msg: ImageMsg
  while tryRecvImageMsg(msg):
    discard

proc swapTtcFaceOffsets(data: var string, first, second: int) =
  let
    firstOffset = 12 + first * 4
    secondOffset = 12 + second * 4
  for index in 0 .. 3:
    swap(data[firstOffset + index], data[secondOffset + index])

type FontCacheThreadArgs = object
  typefaceId: TypefaceId
  fontId: FontId
  size: float32
  iterations: int

proc useCachedFontOnThread(args: FontCacheThreadArgs) {.thread.} =
  for _ in 0 ..< args.iterations:
    var cached = getFigFont(args.fontId)
    doAssert cached.typefaceId == args.typefaceId
    doAssert cached.size == args.size
    doAssert cached.variations.len == 1
    doAssert cached.variations[0].tag == "wght"

    cached.variations[0].tag[0] = 'X'
    doAssert getFigFont(args.fontId).variations[0].tag == "wght"

    var source = getTypefaceSource(args.typefaceId)
    source.name[0] = 'X'
    doAssert getTypefaceSource(args.typefaceId).name == "Ubuntu.ttf"

    var info = getTypefaceInfo(args.typefaceId)
    doAssert info.layoutScripts.len > 0
    info.layoutScripts[0] = "changed"
    doAssert "changed" notin getTypefaceInfo(args.typefaceId).layoutScripts

    var owner = fontRef(getFigFont(args.fontId))
    doAssert owner.fontId == args.fontId
    doAssert owner.font.variations[0].tag == "wght"

when figdrawTextBackend == "harfnim":
  proc useSharedHarfnimTypeface(args: tuple[id: TypefaceId, tag: int]) {.thread.} =
    {.cast(gcsafe).}:
      defer:
        clearThreadTextCaches()
      let font = fontWithSize(args.id, 32)
      doAssert font.sharedHarfnimTypeface().font.ttTag == args.tag
      let arrangement = typesetForMeasurement(
        rect(0, 0, 180, 60), [(fs(font), "A")], minContent = false, wrap = false
      )
      doAssert arrangement.arrangedGlyphs.len == 1
      for glyph in arrangement.glyphs():
        let image = glyph.generateGlyph(force = true, upload = false)
        doAssert image != nil and image.opaqueBounds().w > 0

proc recvImageMsg(kind: ImageMsgKind): ImageMsg =
  require tryRecvImageMsg(result)
  check result.kind == kind

template registerStaticDefaultSansTypeface(path: static[string]) =
  when defined(windows):
    registerStaticTypeface("Segoe UI", path, TTF)
  elif defined(macosx):
    registerStaticTypeface("Helvetica", path, TTF)
  elif defined(posix):
    registerStaticTypeface("Noto Sans", path, TTF)
  else:
    discard

proc firstLoadableSystemFontPath(candidates: openArray[string]): string =
  let preferred = findSystemFontFile(candidates)
  if preferred.len > 0 and canLoadTypeface(preferred):
    return preferred

  for path in systemFontFiles():
    if canLoadTypeface(path):
      return path

  ""

when figdrawTextBackend in ["harfbuzzy", "harfnim", "hybrid"]:
  proc firstLoadableNamedSystemFontPath(
      candidates: openArray[string], requiredText: string
  ): string =
    let preferred = findSystemFontFile(candidates)
    if preferred.len > 0 and canLoadTypeface(preferred, requiredText):
      return preferred

    for path in systemFontFiles():
      if canLoadTypeface(path, requiredText):
        return path
    ""

proc testGlyph(
    fontId: FontId, sourceRune: int, glyphId: uint32, box: Rect
): ArrangedGlyph =
  let rune = Rune(0x61'i32 + sourceRune.int32)
  ArrangedGlyph(
    fontId: fontId,
    glyphId: FontGlyphId(glyphId),
    source: GlyphSourceRange(
      byteStart: sourceRune,
      byteEnd: sourceRune + 1,
      runeStart: sourceRune,
      runeEnd: sourceRune + 1,
    ),
    rune: rune,
    pos: box.xy,
    rect: box,
  )

proc testGlyphRange(
    fontId: FontId, sourceRange: Slice[int], glyphId: uint32, box: Rect
): ArrangedGlyph =
  let rune = Rune(0x61'i32 + sourceRange.a.int32)
  ArrangedGlyph(
    fontId: fontId,
    glyphId: FontGlyphId(glyphId),
    source: GlyphSourceRange(
      byteStart: sourceRange.a,
      byteEnd: sourceRange.b + 1,
      runeStart: sourceRange.a,
      runeEnd: sourceRange.b + 1,
    ),
    rune: rune,
    pos: box.xy,
    rect: box,
  )

suite "fontutils":
  setup:
    resetFontState()
    setFigDataDir(getCurrentDir() / "data")

  test "UTF-8 rune storage preserves sparse indexed access and iteration":
    var source = newStringOfCap(900)
    for index in 0 ..< 300:
      source.add(
        if index mod 3 == 0:
          Rune(0x1f642)
        else:
          Rune(0x3b1)
      )

    let runes = initUtf8Runes(source)
    check runes.len == 300
    check runes.stringValue() == source
    check runes[0] == Rune(0x1f642)
    check runes[255] == Rune(0x1f642)
    check runes[256] == Rune(0x3b1)
    check runes[299] == Rune(0x3b1)
    check runes[254 .. 257].stringValue() == "α🙂αα"

    var iterated = 0
    for index, rune in runes:
      check rune == runes[index]
      inc iterated
    check iterated == runes.len
    let sourceRunes = source.toRunes()
    let converted: Utf8Runes = sourceRunes
    let arrangement = initGlyphArrangement(
      textLayout = FigTextLayout(sourceRunes: sourceRunes, runes: sourceRunes)
    )
    let materialized: seq[Rune] = runes
    proc legacyRuneCount(values: seq[Rune]): int =
      values.len

    check runes == sourceRunes
    check sourceRunes == runes
    check converted == sourceRunes
    check arrangement.sourceRunes == sourceRunes
    check arrangement.runes == sourceRunes
    check materialized == sourceRunes
    check legacyRuneCount(runes) == runes.len
    var nilRunes: Utf8Runes
    check nilRunes.runeIndexAtOrBeforeByte(0) == 0
    check nilRunes.runeIndexAtOrAfterByte(0) == 0

  test "ASCII indices and sparse checkpoints agree across checkpoint boundaries":
    for length in [0, 1, 15, 16, 17, 255, 256, 257, 512]:
      let runes = initUtf8Runes("x".repeat(length))
      check runes.len == length
      check runes.runeCheckpointCount == length div 256 + 1
      for index in 0 .. length:
        check runes.byteOffsetForRune(index) == index
        check runes.runeIndexAtOrBeforeByte(index) == index
        check runes.runeIndexAtOrAfterByte(index) == index

    for prefix in 247 .. 263:
      let text = "x".repeat(prefix) & "🙂" & "é中β".repeat(8) & "y".repeat(37)
      let runes = initUtf8Runes(text)
      var byteOffset = 0
      for index in 0 ..< runes.len:
        check runes.byteOffsetForRune(index) == byteOffset
        byteOffset += text.runeLenAt(byteOffset)
      check byteOffset == text.len
      check runes.byteOffsetForRune(runes.len) == text.len
      check runes.byteOffsetForRune(prefix + 1) == prefix + 4
      for byteOffset in prefix + 1 .. prefix + 3:
        check runes.runeIndexAtOrBeforeByte(byteOffset) == prefix
        check runes.runeIndexAtOrAfterByte(byteOffset) == prefix + 1

  test "UTF-8 glyph builder preserves source byte ranges":
    let
      runes = initArrangementRunes("a🙂β")
      fontId = FontId(Hash(1))
      glyphFont = GlyphFont(fontId: fontId, lineHeight: 14, descentAdj: 10)
      positions = @[vec2(0, 0), vec2(10, 0), vec2(20, 0)]
      selectionRects = @[rect(0, 0, 10, 14), rect(10, 0, 10, 14), rect(20, 0, 10, 14)]
      arranged =
        buildArrangedGlyphs(runes, positions, selectionRects, @[0 .. 2], @[glyphFont])

    check arranged.len == 3
    check arranged[0].source.byteStart == 0
    check arranged[0].source.byteEnd == 1
    check arranged[1].source.byteStart == 1
    check arranged[1].source.byteEnd == 5
    check arranged[2].source.byteStart == 5
    check arranged[2].source.byteEnd == 7

  test "arrangement fields use the shared layout storage":
    var arrangement = GlyphArrangement()
    arrangement.lines = @[0 .. 1]
    arrangement.edit().positions.add vec2(1, 2)
    arrangement.edit().textLayout.positions[0].x = 3
    check arrangement.textLayout.lines == @[0 .. 1]
    check arrangement.positions[0] == vec2(3, 2)

  test "content measurement uses the first covering font span":
    var layout = initGlyphArrangement(
      spans = @[0 .. 1, 0 .. 4, 3 .. 4, 10 .. 10],
      fonts = @[
        GlyphFont(lineHeight: 10),
        GlyphFont(lineHeight: 20),
        GlyphFont(lineHeight: 30),
        GlyphFont(lineHeight: 40),
      ],
      textLayout = FigTextLayout(runes: initUtf8Runes("AA BB CC DD")),
    )
    check layout.calcMinMaxContent().maxSize.y == 80
    swap(layout.edit().spans[1], layout.edit().spans[3])
    swap(layout.edit().fonts[1], layout.edit().fonts[3])
    check layout.calcMinMaxContent().maxSize.y == 90

  test "frozen glyph views share source and geometry across line slices":
    let
      source = initArrangementRunes("a🙂b")
      fontId = FontId(Hash(17))
      glyphFont = GlyphFont(fontId: fontId, lineHeight: 14, descentAdj: 10)
      positions = @[vec2(0, 0), vec2(10, 0), vec2(20, 0)]
      rects = @[rect(0, 0, 10, 14), rect(10, 0, 10, 14), rect(20, 0, 10, 14)]
    var layout = initGlyphArrangement(
      spans = @[0 .. 2],
      fonts = @[glyphFont],
      textLayout = FigTextLayout(
        lines: @[0 .. 2],
        sourceRunes: source,
        runes: source,
        positions: positions,
        selectionRects: rects,
        arrangedGlyphs:
          buildArrangedGlyphs(source, positions, rects, @[0 .. 2], @[glyphFont]),
      ),
    )

    var owner = shareGlyphArrangement(layout)
    check owner[].positions.len == 0
    check owner[].selectionRects.len == 0
    check owner[].sourceRunes.sameUtf8Runes(owner[].runes)
    # Immutable, atomically refcounted UTF-8 buffers are shared, not copied.
    check owner[].sourceRunes.sameUtf8Runes(source)

    let view = owner.glyphArrangementView(1 .. 2)
    check view.isGlyphView()
    check view.glyphCount() == 2
    check view.arrangedGlyphs.len == 0
    check view.runes.isNil
    check view.sourceRuneRange(0) == 1 .. 1
    check view.glyphRangeForRawBytes(1 .. 4) == 0 .. 0
    var sourceText: string
    for rune in view.sourceRunes(0):
      sourceText.add rune
    check sourceText == "🙂"
    var glyphBytes: seq[int]
    for glyph in view.glyphs():
      glyphBytes.add glyph.source.byteStart
    check glyphBytes == @[1, 5]

    layout.edit().arrangedGlyphs[1].pos.x = 999
    check view.arrangedGlyph(0).pos.x == 10
    owner.mget().edit().arrangedGlyphs[1].pos.x = 888
    check view.arrangedGlyph(0).pos.x == 10
    expect ValueError:
      discard owner.glyphArrangementView(0 .. 3)

  test "frozen layout keeps distinct equal buffers and legacy slices":
    let
      source = initArrangementRunes("abc")
      display = initArrangementRunes("abc")
      fontId = FontId(Hash(18))
      font = GlyphFont(fontId: fontId, lineHeight: 12)
      positions = @[vec2(0, 0), vec2(8, 0), vec2(16, 0)]
      rects = @[rect(0, 0, 8, 12), rect(8, 0, 8, 12), rect(16, 0, 8, 12)]
      modern = initGlyphArrangement(
        spans = @[0 .. 2],
        fonts = @[font],
        textLayout = FigTextLayout(
          sourceRunes: source,
          runes: display,
          arrangedGlyphs:
            buildArrangedGlyphs(display, positions, rects, @[0 .. 2], @[font]),
        ),
      )
      modernOwner = shareGlyphArrangement(modern)
    check modernOwner[].sourceRunes == modernOwner[].runes
    check not modernOwner[].sourceRunes.sameUtf8Runes(modernOwner[].runes)

    let legacyOwner = shareGlyphArrangement(
      initGlyphArrangement(
        spans = @[0 .. 2],
        fonts = @[font],
        textLayout =
          FigTextLayout(runes: display, positions: positions, selectionRects: rects),
      )
    )
    let legacyView = legacyOwner.glyphArrangementView(1 .. 2)
    check not legacyView.isGlyphView()
    check legacyView.runes.stringValue() == "bc"
    check legacyView.positions.len == 2
    var count = 0
    for glyph in legacyView.glyphs():
      check glyph.rect.w == 8
      inc count
    check count == 2

  test "load typeface from buffer":
    let fontData = readFile(figDataDir() / "Ubuntu.ttf")
    let id1 = loadTypeface("Ubuntu.ttf", fontData, TTF)
    let id2 = loadTypeface("Ubuntu.ttf", fontData, TTF)

    check id1.int != 0
    check id1 == id2
    check hasTypeface(id1)
    check getTypefaceSource(id1).data == fontData

  test "typeface metadata is parsed and cached with the registered face":
    let
      fontData = readFile(figDataDir() / "Ubuntu.ttf")
      typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
      info = getTypefaceInfo(typefaceId)

    check info.family == "Ubuntu"
    check info.subfamily == "Regular"
    check info.fullName.len > 0
    check info.postScriptName.len > 0
    check info.faceIndex == 0
    check info.weightClass == 400
    check info.widthClass == 5
    check info.regular
    check not info.bold
    check not info.italic
    check info.localizedNames.len > 0
    check "latn" in info.layoutScripts
    check info.supportsCodepoint('A'.uint32)
    check info.supportedCodepointCount('A'.uint32, 'Z'.uint32) == 26
    check not info.supportsCodepoint(0x0627'u32)

    var hasEnglishName = false
    for name in info.localizedNames:
      if name.languageTag == "en-US":
        hasEnglishName = true
    check hasEnglishName

    let originalCodepointRangeStart = info.codepointRanges[0].first
    var changed = info
    changed.layoutScripts[0] = "changed"
    changed.codepointRanges[0].first = originalCodepointRangeStart + 1
    check "changed" notin getTypefaceInfo(typefaceId).layoutScripts
    check getTypefaceInfo(typefaceId).codepointRanges[0].first ==
      originalCodepointRangeStart

  test "typeface metadata exposes variable axes and shaping scripts":
    let
      fontPath = getCurrentDir() / "examples/fonts/NotoNaskhArabic-wght.ttf"
      typefaceId = loadTypeface(fontPath)
      info = getTypefaceInfo(typefaceId)

    check info.family == "Noto Naskh Arabic"
    check info.variationAxes.len == 1
    check info.variationAxes[0].tag == "wght"
    check info.variationAxes[0].name == "Weight"
    check info.variationAxes[0].minValue == 400.0'f32
    check info.variationAxes[0].defaultValue == 400.0'f32
    check info.variationAxes[0].maxValue == 700.0'f32
    check "arab" in info.layoutScripts
    check info.supportsCodepoint(0x0627'u32)
    check not info.supportsCodepoint(0x05d0'u32)

  test "typeface collection selects regular after a bold first face":
    let
      tempDir = getTempDir() / "figdraw-regular-collection-test"
      sourcePath = getCurrentDir() / "deps/pixie/tests/fonts/PTSans.ttc"
      collectionPath = tempDir / "PTSans.ttc"
    if not dirExists(tempDir):
      createDir(tempDir)
    defer:
      if dirExists(tempDir):
        removeDir(tempDir)

    var collectionData = readFile(sourcePath)
    collectionData.swapTtcFaceOffsets(0, 1)
    writeFile(collectionPath, collectionData)

    let typefaceId = loadTypeface(collectionPath)
    let info = getTypefaceInfo(typefaceId)

    check getTypefaceSource(typefaceId).faceIndex == 1
    check info.family == "PT Sans"
    check info.regular

    check not info.bold
    check not info.italic

    when figdrawTextBackend == "harfnim":
      let boldId = loadTypeface(SystemTypefaceFile(path: collectionPath, faceIndex: 0))
      let regular = fontWithSize(typefaceId, 20).sharedHarfnimTypeface()
      let bold = fontWithSize(boldId, 20).sharedHarfnimTypeface()
      check regular.font.ttTag != bold.font.ttTag

  test "system typeface result loads the selected collection face":
    let
      tempDir = createTempDir("figdraw-system-font-test-", "")
      sourcePath = getCurrentDir() / "deps/pixie/tests/fonts/PTSans.ttc"
      collectionPath = tempDir / "unrelated-name.otc"
    defer:
      refreshSystemFontMetadata()
      if dirExists(tempDir):
        removeDir(tempDir)

    var collectionData = readFile(sourcePath)
    collectionData.swapTtcFaceOffsets(0, 1)
    writeFile(collectionPath, collectionData)
    refreshSystemFontMetadata()

    let systemTypeface = findSystemTypeface(["PT Sans"], [collectionPath])
    require systemTypeface.isSome
    let resolvedTypefaceId = loadTypeface(systemTypeface.get().file)
    let resolvedInfo = getTypefaceInfo(resolvedTypefaceId)
    check getTypefaceSource(resolvedTypefaceId).faceIndex == 1
    check resolvedInfo.family == "PT Sans"
    check resolvedInfo.regular

    let arrangement = typeset(
      rect(0, 0, 120, 50),
      FigFont(typefaceId: resolvedTypefaceId, size: 24.0'f32),
      "A",
      minContent = false,
      wrap = false,
    )
    require arrangement.arrangedGlyphs.len == 1
    for glyph in arrangement.glyphs():
      check getFigFont(glyph.fontId).typefaceId == resolvedTypefaceId
      check glyph.glyphId != FontGlyphId(0)
      let image = glyph.generateGlyph(force = true, upload = false)
      require image != nil
      check image.opaqueBounds().w > 0
      check image.opaqueBounds().h > 0

  test "exact system typeface applies variable coordinates to its font":
    let
      path = getCurrentDir() / "examples/fonts/NotoNaskhArabic-wght.ttf"
      typeface =
        initSystemTypeface(path, variations = [fontVariation("wght", 650.0'f32)])
      font = typeface.fontWithSize(18.0'f32)
      source = getTypefaceSource(font.typefaceId)
    check source.name == path
    check source.faceIndex == 0
    check font.size == 18.0'f32
    check font.variations == typeface.variations

  test "unknown typeface metadata lookup raises ValueError":
    expect ValueError:
      discard getTypefaceInfo(TypefaceId(Hash(9_999_999)))

  test "typeface ids distinguish different bytes with the same name":
    let
      ubuntuData = readFile(figDataDir() / "Ubuntu.ttf")
      hackData = readFile(figDataDir() / "HackNerdFont-Regular.ttf")
      ubuntuId = loadTypeface("same-name.ttf", ubuntuData, TTF)
      hackId = loadTypeface("same-name.ttf", hackData, TTF)

    check ubuntuId != hackId
    check getTypefaceSource(ubuntuId).data == ubuntuData
    check getTypefaceSource(hackId).data == hackData

  test "typeface ids reuse identical bytes loaded through aliases":
    let
      fontData = readFile(figDataDir() / "Ubuntu.ttf")
      firstId = loadTypeface("first-name.ttf", fontData, TTF)
      secondId = loadTypeface("second-name.ttf", fontData, TTF)

    check firstId == secondId

  test "cacheFont reuses raster font identity":
    let fontData = readFile(figDataDir() / "Ubuntu.ttf")
    let typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
    let uiFont = FigFont(typefaceId: typefaceId, size: 20.0'f32)

    let fontId1 = uiFont.cacheFont()
    let fontId2 = uiFont.cacheFont()

    check fontId1 == fontId2
    check hasFont(fontId1)

  test "font caches are isolated across plain ARC threads":
    drainImageMessages()
    let
      fontData = readFile(figDataDir() / "Ubuntu.ttf")
      typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
      uiFont = FigFont(
        typefaceId: typefaceId,
        size: 20.0'f32,
        variations: @[fontVariation("wght", 500.0'f32)],
      )
      fontId = uiFont.cacheFont()
      args = FontCacheThreadArgs(
        typefaceId: typefaceId, fontId: fontId, size: uiFont.size, iterations: 20
      )
    var workers: array[4, Thread[FontCacheThreadArgs]]

    for worker in workers.mitems:
      createThread(worker, useCachedFontOnThread, args)
    for worker in workers.mitems:
      joinThread(worker)

    check getFigFont(fontId).variations[0].tag == "wght"
    check getTypefaceSource(typefaceId).name == "Ubuntu.ttf"
    check "changed" notin getTypefaceInfo(typefaceId).layoutScripts
    drainImageMessages()

  when figdrawTextBackend == "harfnim":
    test "render threads reuse a HarfNim shaper until the font registry resets":
      let
        data = readFile(figDataDir() / "Ubuntu.ttf")
        id = loadTypeface("Ubuntu.ttf", data, TTF)
        font = fontWithSize(id, 20)
        tag = font.sharedHarfnimTypeface().font.ttTag
      var workers: array[4, Thread[tuple[id: TypefaceId, tag: int]]]
      for worker in workers.mitems:
        createThread(worker, useSharedHarfnimTypeface, (id, tag))
      joinThreads(workers)
      check font.sharedHarfnimTypeface().font.ttTag == tag

      resetFontCache()
      expect ValueError:
        discard font.sharedHarfnimTypeface()
      check loadTypeface("Ubuntu.ttf", data, TTF) == id
      check font.sharedHarfnimTypeface().font.ttTag != tag

    test "HarfNim rejects nonfinite variations before caching a font":
      let
        id = loadTypeface("Ubuntu.ttf")
        font =
          FigFont(typefaceId: id, variations: @[fontVariation("wght", NaN.float32)])
      expect ValueError:
        discard font.cacheFont()
      expect ValueError:
        discard font.sharedHarfnimTypeface()

  test "raster font ids ignore shaping-only settings":
    let
      fontData = readFile(figDataDir() / "Ubuntu.ttf")
      typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
      baseFont = FigFont(typefaceId: typefaceId, size: 20.0'f32)
      shapingFont = FigFont(
        typefaceId: typefaceId,
        size: 20.0'f32,
        fallbackTypefaceIds: @[typefaceId],
        language: "ja-JP",
        features: @[fontFeature("liga", 0)],
        noKerningAdjustments: true,
        underline: true,
      )

    check baseFont.cacheFont() == shapingFont.cacheFont()

  test "layout content hashes include wrapping policy":
    let
      fontData = readFile(figDataDir() / "Ubuntu.ttf")
      typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
      uiFont = FigFont(typefaceId: typefaceId, size: 20.0'f32)
      spans = [(fs(uiFont), "alpha beta")]
      size = vec2(100, 40)

    check getContentHash(size, spans, Left, Top, false, false) !=
      getContentHash(size, spans, Left, Top, false, true)
    check getContentHash(size, spans, Left, Top, false, true) !=
      getContentHash(size, spans, Left, Top, true, true)

  test "lineHeight affects computed lineHeight":
    let fontData = readFile(figDataDir() / "Ubuntu.ttf")
    let typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
    let uiFont = FigFont(typefaceId: typefaceId, size: 32.0'f32)

    let expected = defaultFontLineHeight(uiFont)
    check abs(getLineHeightImpl(uiFont) - expected) < 0.01'f32

  test "text decorations are carried into glyph font spans":
    let
      fontData = readFile(figDataDir() / "Ubuntu.ttf")
      typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
      uiFont = FigFont(
        typefaceId: typefaceId, size: 24.0'f32, underline: true, strikethrough: true
      )
      arrangement = typeset(
        rect(0, 0, 200, 60), [(fs(uiFont), "Decorated")], Left, Top, false, false
      )

    check arrangement.fonts.len > 0
    for font in arrangement.fonts:
      check font.size == uiFont.size
      check font.underline
      check font.strikethrough

  test "source runs retain one UTF-8 source across styles and newlines":
    check sizeof(StyledTextRun) == 20
    let
      fontData = readFile(figDataDir() / "Ubuntu.ttf")
      typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
      uiFont = FigFont(typefaceId: typefaceId, size: 18.0'f32)
      source = initUtf8Runes("éA\n中")
      firstStyle = fs(uiFont, fill(rgba(255, 0, 0, 255)))
      secondStyle = fs(uiFont, fill(rgba(0, 0, 255, 255)))
      styles = [firstStyle, secondStyle]
      runs = [
        StyledTextRun(
          byteStart: 0, byteEnd: 2, runeStart: 0, runeEnd: 1, styleId: TextStyleId(0)
        ),
        StyledTextRun(
          byteStart: 2, byteEnd: 7, runeStart: 1, runeEnd: 4, styleId: TextStyleId(1)
        ),
      ]
      box = rect(0, 0, 240, 90)
      borrowed =
        typesetSourceSpans(box, source, runs, styles, minContent = false, wrap = false)
      owned = typeset(
        box,
        [(firstStyle, "é"), (secondStyle, "A\n中")],
        minContent = false,
        wrap = false,
      )
    check cast[pointer](borrowed.sourceRunes) == cast[pointer](source)
    when figdrawTextBackend == "pixie":
      check cast[pointer](borrowed.runes) == cast[pointer](source)
    check borrowed.sourceRunes == owned.sourceRunes
    check borrowed.arrangedGlyphs.len == owned.arrangedGlyphs.len
    check borrowed.lines.len == owned.lines.len
    for index, glyph in borrowed.arrangedGlyphs:
      check glyph.source == owned.arrangedGlyphs[index].source
    check source.byteOffsetForRune(3) == 4
    check source.runeIndexAtOrBeforeByte(6) == 3
    check source.runeIndexAtOrAfterByte(6) == 4

    when not defined(useNativeDynlib):
      let missing = default(Utf8Runes)
      check missing.bytes.len == 0

    expect ValueError:
      discard typesetSourceSpans(
        box,
        source,
        [
          StyledTextRun(
            byteStart: 0, byteEnd: 3, runeStart: 0, runeEnd: 2, styleId: TextStyleId(0)
          )
        ],
        styles,
        minContent = false,
        wrap = false,
      )

    expect ValueError:
      discard typesetSourceSpans(
        box,
        source,
        [
          StyledTextRun(
            byteStart: 0, byteEnd: 7, runeStart: 0, runeEnd: 4, styleId: TextStyleId(2)
          )
        ],
        styles,
        minContent = false,
        wrap = false,
      )

    expect ValueError:
      discard typesetSourceSpans(
        box,
        source,
        [
          StyledTextRun(
            byteStart: 0, byteEnd: 1, runeStart: 0, runeEnd: 1, styleId: TextStyleId(0)
          ),
          StyledTextRun(
            byteStart: 1, byteEnd: 7, runeStart: 1, runeEnd: 4, styleId: TextStyleId(1)
          ),
        ],
        styles,
        minContent = false,
        wrap = false,
      )

  test "source runs preserve empty and width-changing case conversions":
    let
      fontData = readFile(figDataDir() / "Ubuntu.ttf")
      typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
      plain = FigFont(typefaceId: typefaceId, size: 18.0'f32)
      uppercase = FigFont(typefaceId: typefaceId, size: 18.0'f32, fontCase: UpperCase)
      emptySource = initUtf8Runes("")
      caseSource = initUtf8Runes("ıA")
      plainStyle = fs(plain, fill(rgba(255, 0, 0, 255)))
      caseStyle = fs(uppercase, fill(rgba(255, 0, 0, 255)))
      box = rect(0, 0, 240, 90)
      empty = typesetSourceSpansForMeasurement(
        box,
        emptySource,
        [StyledTextRun(styleId: TextStyleId(0))],
        [plainStyle],
        minContent = false,
        wrap = false,
      )
      transformed = typesetSourceSpansForMeasurement(
        box,
        caseSource,
        [
          StyledTextRun(
            byteStart: 0, byteEnd: 3, runeStart: 0, runeEnd: 2, styleId: TextStyleId(0)
          )
        ],
        [caseStyle],
        minContent = false,
        wrap = false,
      )
      owned = typesetForMeasurement(
        box, [(caseStyle, "ıA")], minContent = false, wrap = false
      )
    check cast[pointer](empty.sourceRunes) == cast[pointer](emptySource)
    check empty.sourceRunes.len == 0
    check cast[pointer](transformed.sourceRunes) == cast[pointer](caseSource)
    check transformed.sourceRunes.byteLength == 3
    when figdrawTextBackend == "pixie":
      check transformed.runes.stringValue() == "IA"
    check transformed.arrangedGlyphs.len == owned.arrangedGlyphs.len
    when figdrawTextBackend != "pixie":
      for index, glyph in transformed.arrangedGlyphs:
        check glyph.source == owned.arrangedGlyphs[index].source
    check transformed.arrangedGlyphs[0].source.byteEnd == 2
    check transformed.arrangedGlyphs[1].source.byteStart == 2

  when figdrawTextBackend == "pixie":
    test "legacy Pixie proc signatures remain assignable":
      type
        LegacyPixieTypeset = proc(
          box: Rect,
          uiSpans: openArray[(FontStyle, string)],
          hAlign: FontHorizontal,
          vAlign: FontVertical,
          minContent, wrap, rasterize: bool,
        ): GlyphArrangement
        LegacyConvertArrangement = proc(
          arrangement: pixieFonts.Arrangement,
          box: Rect,
          uiSpans: openArray[(FontStyle, string)],
          hAlign: FontHorizontal,
          vAlign: FontVertical,
          gfonts: seq[GlyphFont],
          minContent, wrap: bool,
        ): GlyphArrangement

      let
        legacyTypeset: LegacyPixieTypeset = pixieBackend.typeset
        legacyConvert: LegacyConvertArrangement = convertArrangement
      check not legacyTypeset.isNil
      check not legacyConvert.isNil

    test "source runs retain visible styles around filtered control spans":
      let
        fontData = readFile(figDataDir() / "Ubuntu.ttf")
        typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
        source = initUtf8Runes("A\tB")
        first = fs(
          FigFont(typefaceId: typefaceId, size: 18.0'f32), fill(rgba(255, 0, 0, 255))
        )
        hidden = fs(
          FigFont(typefaceId: typefaceId, size: 20.0'f32), fill(rgba(0, 255, 0, 255))
        )
        last = fs(
          FigFont(typefaceId: typefaceId, size: 22.0'f32), fill(rgba(0, 0, 255, 255))
        )
        box = rect(0, 0, 240, 90)
        borrowed = typesetSourceSpansForMeasurement(
          box,
          source,
          [
            StyledTextRun(
              byteStart: 0,
              byteEnd: 1,
              runeStart: 0,
              runeEnd: 1,
              styleId: TextStyleId(0),
            ),
            StyledTextRun(
              byteStart: 1,
              byteEnd: 2,
              runeStart: 1,
              runeEnd: 2,
              styleId: TextStyleId(1),
            ),
            StyledTextRun(
              byteStart: 2,
              byteEnd: 3,
              runeStart: 2,
              runeEnd: 3,
              styleId: TextStyleId(2),
            ),
          ],
          [first, hidden, last],
          minContent = false,
          wrap = false,
        )
        owned = typesetForMeasurement(
          box,
          [(first, "A"), (hidden, "\t"), (last, "B")],
          minContent = false,
          wrap = false,
        )
      for arrangement in [borrowed, owned]:
        check arrangement.spans.len == 2
        check arrangement.fonts.len == 2
        check arrangement.spanColors == @[first.color, last.color]
        check arrangement.fonts[0].size == 18.0'f32
        check arrangement.fonts[1].size == 22.0'f32
      check borrowed.arrangedGlyphs[1].source.byteStart == 2

    test "source runs map around controls removed by Pixie":
      let
        fontData = readFile(figDataDir() / "Ubuntu.ttf")
        typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
        uiFont = FigFont(typefaceId: typefaceId, size: 18.0'f32)
        source = initUtf8Runes("A\tB")
        style = fs(uiFont)
        arrangement = typesetSourceSpansForMeasurement(
          rect(0, 0, 240, 90),
          source,
          [
            StyledTextRun(
              byteStart: 0,
              byteEnd: 3,
              runeStart: 0,
              runeEnd: 3,
              styleId: TextStyleId(0),
            )
          ],
          [style],
          minContent = false,
          wrap = false,
        )
      check cast[pointer](arrangement.sourceRunes) == cast[pointer](source)
      check arrangement.runes.stringValue() == "AB"
      check arrangement.arrangedGlyphs.len == 2
      check arrangement.arrangedGlyphs[0].source.byteStart == 0
      check arrangement.arrangedGlyphs[1].source.byteStart == 2
  test "getTypesetImpl returns consistent hashes and generated glyph images":
    let fontData = readFile(figDataDir() / "Ubuntu.ttf")
    let typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
    let uiFont = FigFont(typefaceId: typefaceId, size: 18.0'f32)
    let box = rect(0, 0, 240, 60)
    let spans = [(fs(uiFont), "Hello world")]

    let arrangement =
      typeset(box, spans, hAlign = Left, vAlign = Top, minContent = false, wrap = false)

    var expectedHash = block:
      var h = Hash(0)
      h = h !& getContentHash(box.wh, spans, Left, Top)
      h = h !& hash(figUiScale())
      !$h
    if textBackend() == "harfnim":
      expectedHash = hash((expectedHash, @[uiFont], textHinting()))
    elif textBackend() in ["harfbuzzy", "hybrid"]:
      expectedHash = hash((expectedHash, @[uiFont]))
    check arrangement.contentHash == expectedHash
    check arrangement.spans.len == spans.len
    check arrangement.fonts.len == spans.len
    check arrangement.spanColors.len == spans.len
    check arrangement.runes.len == arrangement.positions.len
    check arrangement.runes.len == arrangement.selectionRects.len
    check arrangement.sourceRunes == arrangement.runes
    check arrangement.arrangedGlyphs.len == arrangement.runes.len
    check arrangement.maxSize.x >= arrangement.minSize.x
    check arrangement.maxSize.y >= arrangement.minSize.y
    check arrangement.bounding.w > 0'f32
    check arrangement.bounding.h > 0'f32

    for i in 0 ..< arrangement.arrangedGlyphs.len:
      let arranged = arrangement.arrangedGlyphs[i]
      check arranged.rune == arrangement.runes[i]
      check arranged.pos == arrangement.positions[i]
      check arranged.rect == arrangement.selectionRects[i]
      if textBackend() == "pixie":
        check arranged.glyphId == syntheticFontGlyphId(arranged.fontId, arranged.rune)
      else:
        check arranged.glyphId != FontGlyphId(0)
      check arrangement.sourceRune(i) == arrangement.runes[i]
      check arrangement.sourceRuneRange(i) == i .. i

      var sourceCount = 0
      for sourceRune in sourceRunes(arrangement, i):
        check sourceRune == arrangement.runes[i]
        inc sourceCount
      check sourceCount == 1

    var foundNonWhitespace = false
    for glyph in arrangement.glyphs():
      if not glyph.rune.isWhiteSpace:
        foundNonWhitespace = true
        if textBackend() == "pixie":
          check glyph.glyphId == syntheticFontGlyphId(glyph.fontId, glyph.rune)
        else:
          check glyph.glyphId != FontGlyphId(0)
        check glyph.source.runeStart >= 0
        check glyph.source.runeEnd == glyph.source.runeStart + 1
        if textBackend() notin ["harfbuzzy", "harfnim"]:
          check hasImage(glyph.hash().ImageId)
        break
    check foundNonWhitespace

  test "text measurements report unpadded glyph bounds":
    let
      typeface = loadTypeface("Ubuntu.ttf")
      font = FigFont(typefaceId: typeface, size: 12.0'f32)
      box = rect(0, 0, 1000, 100)
      measured = typesetForMeasurement(
        box, font, "declarative-direct-views.md", minContent = false, wrap = false
      )
      drawn = typeset(
        box, [(font, "declarative-direct-views.md")], minContent = false, wrap = false
      )
      content = measured.calcMinMaxContent()
    require content.bounding.w > 0
    check measured.minSize == content.minSize
    check measured.maxSize == content.maxSize
    check measured.bounding == content.bounding
    check drawn.bounding == measured.bounding
    check drawn.maxSize == measured.maxSize

  test "measurement-only typesetting does not publish glyph images":
    let
      fontData = readFile(figDataDir() / "Ubuntu.ttf")
      typefaceId = loadTypeface("measurement-only.ttf", fontData, TTF)
      uiFont = FigFont(typefaceId: typefaceId, size: 19.0'f32)
    clearImageCache()
    let messages = newImageMessageSubscription()
    let arrangement = typesetForMeasurement(
      rect(0, 0, 240, 60), uiFont, "Measure me", Left, Top, false, false
    )

    check arrangement.bounding.w > 0.0'f32
    var msg: ImageMsg
    check not messages.tryRecvImageMsg(msg)

  test "source selection bands use full line height":
    let
      fontId = FontId(Hash(42))
      glyphFont = GlyphFont(fontId: fontId, lineHeight: 14, descentAdj: 10)
      sourceRunes = @["a".runeAt(0), "b".runeAt(0), "c".runeAt(0), "d".runeAt(0)]
      arrangement = initGlyphArrangement(
        spans = @[0 .. 3],
        fonts = @[glyphFont],
        textLayout = FigTextLayout(
          lines: @[0 .. 3],
          sourceRunes: sourceRunes,
          arrangedGlyphs: @[
            testGlyph(fontId, 0, 10, rect(0, 2, 12, 10)),
            testGlyph(fontId, 1, 11, rect(12, 4, 8, 6)),
            testGlyph(fontId, 2, 12, rect(20, 0, 10, 14)),
            testGlyph(fontId, 3, 13, rect(30, 2, 10, 10)),
          ],
          runes: sourceRunes,
          selectionRects: @[
            rect(0, 2, 12, 10),
            rect(12, 4, 8, 6),
            rect(20, 0, 10, 14),
            rect(30, 2, 10, 10),
          ],
        ),
      )

    let rawRects = arrangement.glyphSelectionRectsFor(1 .. 2)
    check rawRects == @[rect(12, 4, 8, 6), rect(20, 0, 10, 14)]

    let bands = arrangement.selectionRectsFor(1 .. 2)
    check bands == @[rect(12, 0, 18, 14)]
    check arrangement.selectionBandsFor(1 .. 2) == bands
    check arrangement.selectionRectsForRawBytes(1 .. 2) == bands

  test "source selection bands split separated visual fragments":
    let
      fontId = FontId(Hash(43))
      glyphFont = GlyphFont(fontId: fontId, lineHeight: 14, descentAdj: 10)
      sourceRunes =
        @["a".runeAt(0), "b".runeAt(0), "c".runeAt(0), "d".runeAt(0), "e".runeAt(0)]
      arrangement = initGlyphArrangement(
        spans = @[0 .. 4],
        fonts = @[glyphFont],
        textLayout = FigTextLayout(
          lines: @[0 .. 4],
          sourceRunes: sourceRunes,
          arrangedGlyphs: @[
            testGlyph(fontId, 0, 10, rect(0, 0, 10, 14)),
            testGlyph(fontId, 1, 11, rect(10, 0, 10, 14)),
            testGlyph(fontId, 3, 13, rect(20, 0, 10, 14)),
            testGlyph(fontId, 2, 12, rect(30, 0, 10, 14)),
            testGlyph(fontId, 4, 14, rect(40, 0, 10, 14)),
          ],
          runes: sourceRunes,
          selectionRects: @[
            rect(0, 0, 10, 14),
            rect(10, 0, 10, 14),
            rect(20, 0, 10, 14),
            rect(30, 0, 10, 14),
            rect(40, 0, 10, 14),
          ],
        ),
      )

    let rawRects = arrangement.glyphSelectionRectsFor(1 .. 2)
    check rawRects == @[rect(10, 0, 10, 14), rect(30, 0, 10, 14)]
    check arrangement.selectionRectsFor(1 .. 2) ==
      @[rect(10, 0, 10, 14), rect(30, 0, 10, 14)]

  test "source selection bands clip partial ligature ranges":
    let
      fontId = FontId(Hash(44))
      glyphFont = GlyphFont(fontId: fontId, lineHeight: 14, descentAdj: 10)
      sourceRunes = @["a".runeAt(0), "b".runeAt(0), "c".runeAt(0), "d".runeAt(0)]
      arrangement = initGlyphArrangement(
        spans = @[0 .. 0],
        fonts = @[glyphFont],
        textLayout = FigTextLayout(
          lines: @[0 .. 0],
          sourceRunes: sourceRunes,
          arrangedGlyphs: @[testGlyphRange(fontId, 0 .. 3, 20, rect(10, 2, 40, 10))],
          runes: sourceRunes,
          selectionRects: @[rect(10, 2, 40, 10)],
        ),
      )

    check arrangement.glyphSelectionRectsFor(1 .. 1) == @[rect(10, 2, 40, 10)]
    check arrangement.selectionRectsFor(1 .. 1) == @[rect(20, 2, 10, 10)]
    check arrangement.selectionRectsFor(1 .. 2) == @[rect(20, 2, 20, 10)]

  test "source selection bands clip rtl partial ligature ranges from right edge":
    let
      fontId = FontId(Hash(45))
      glyphFont = GlyphFont(fontId: fontId, lineHeight: 14, descentAdj: 10)
      sourceRunes =
        @["a".runeAt(0), "b".runeAt(0), "c".runeAt(0), "d".runeAt(0), "e".runeAt(0)]
      arrangement = initGlyphArrangement(
        spans = @[0 .. 2],
        fonts = @[glyphFont],
        textLayout = FigTextLayout(
          lines: @[0 .. 2],
          sourceRunes: sourceRunes,
          arrangedGlyphs: @[
            testGlyph(fontId, 4, 24, rect(0, 0, 10, 14)),
            testGlyphRange(fontId, 1 .. 3, 21, rect(10, 0, 30, 14)),
            testGlyph(fontId, 0, 20, rect(40, 0, 10, 14)),
          ],
          runes: sourceRunes,
          selectionRects:
            @[rect(0, 0, 10, 14), rect(10, 0, 30, 14), rect(40, 0, 10, 14)],
        ),
      )

    check arrangement.selectionRectsFor(1 .. 1) == @[rect(30, 0, 10, 14)]
    check arrangement.selectionRectsFor(2 .. 3) == @[rect(10, 0, 20, 14)]

  test "caret positions collapse ltr shaped cluster fragments":
    let
      fontId = FontId(Hash(46))
      glyphFont = GlyphFont(fontId: fontId, lineHeight: 14, descentAdj: 10)
      sourceRunes = @["a".runeAt(0), "b".runeAt(0), "c".runeAt(0), "d".runeAt(0)]
      arrangement = initGlyphArrangement(
        spans = @[0 .. 3],
        fonts = @[glyphFont],
        textLayout = FigTextLayout(
          lines: @[0 .. 3],
          sourceRunes: sourceRunes,
          arrangedGlyphs: @[
            testGlyph(fontId, 0, 10, rect(0, 0, 10, 14)),
            testGlyphRange(fontId, 1 .. 2, 21, rect(22, 0, 0, 14)),
            testGlyphRange(fontId, 1 .. 2, 22, rect(10, 0, 20, 14)),
            testGlyph(fontId, 3, 13, rect(30, 0, 10, 14)),
          ],
          runes: sourceRunes,
          selectionRects: @[
            rect(0, 0, 10, 14),
            rect(22, 0, 0, 14),
            rect(10, 0, 20, 14),
            rect(30, 0, 10, 14),
          ],
        ),
      )

    let
      startCarets = arrangement.caretPositionsFor(1)
      insideCarets = arrangement.caretPositionsFor(2)
      endCarets = arrangement.caretPositionsFor(3)

    check startCarets.len == 1
    check abs(startCarets[0].pos.x - 10.0'f32) < 0.01'f32
    check insideCarets.len == 1
    check abs(insideCarets[0].pos.x - 20.0'f32) < 0.01'f32
    check endCarets.len == 1
    check abs(endCarets[0].pos.x - 30.0'f32) < 0.01'f32
    check arrangement.selectionRectsFor(1 .. 1) == @[rect(10, 0, 10, 14)]

  test "caret positions collapse rtl shaped cluster fragments":
    let
      fontId = FontId(Hash(47))
      glyphFont = GlyphFont(fontId: fontId, lineHeight: 14, descentAdj: 10)
      sourceRunes =
        @["a".runeAt(0), "b".runeAt(0), "c".runeAt(0), "d".runeAt(0), "e".runeAt(0)]
      arrangement = initGlyphArrangement(
        spans = @[0 .. 3],
        fonts = @[glyphFont],
        textLayout = FigTextLayout(
          lines: @[0 .. 3],
          sourceRunes: sourceRunes,
          arrangedGlyphs: @[
            testGlyph(fontId, 4, 14, rect(0, 0, 10, 14)),
            testGlyphRange(fontId, 1 .. 2, 21, rect(22, 0, 0, 14)),
            testGlyphRange(fontId, 1 .. 2, 22, rect(10, 0, 20, 14)),
            testGlyph(fontId, 0, 10, rect(30, 0, 10, 14)),
          ],
          runes: sourceRunes,
          selectionRects: @[
            rect(0, 0, 10, 14),
            rect(22, 0, 0, 14),
            rect(10, 0, 20, 14),
            rect(30, 0, 10, 14),
          ],
        ),
      )

    let
      startCarets = arrangement.caretPositionsFor(1)
      insideCarets = arrangement.caretPositionsFor(2)
      endCarets = arrangement.caretPositionsFor(3)

    check startCarets.len == 1
    check abs(startCarets[0].pos.x - 30.0'f32) < 0.01'f32
    check insideCarets.len == 1
    check abs(insideCarets[0].pos.x - 20.0'f32) < 0.01'f32
    check endCarets.len == 1
    check abs(endCarets[0].pos.x - 10.0'f32) < 0.01'f32
    check arrangement.selectionRectsFor(2 .. 2) == @[rect(10, 0, 10, 14)]

  when figdrawTextBackend in ["harfbuzzy", "harfnim", "hybrid"]:
    test "shaping backend emits shaped glyph ids and source ranges":
      let fontData = readFile(figDataDir() / "Ubuntu.ttf")
      let typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
      let uiFont = FigFont(typefaceId: typefaceId, size: 18.0'f32)
      let box = rect(0, 0, 240, 60)
      let spans = [(fs(uiFont), "Hello")]

      let arrangement = typeset(
        box, spans, hAlign = Left, vAlign = Top, minContent = false, wrap = false
      )

      check arrangement.sourceRunes.len == 5
      check arrangement.arrangedGlyphs.len == 5

      var foundShapedId = false
      for i, glyph in arrangement.arrangedGlyphs:
        check glyph.source.runeStart == i
        check glyph.source.runeEnd == i + 1
        if glyph.glyphId != syntheticFontGlyphId(glyph.fontId, glyph.rune):
          foundShapedId = true
      check foundShapedId

    test "source range helpers map ligatures back to source runes":
      let fontData = readFile(figDataDir() / "Ubuntu.ttf")
      let typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
      let uiFont = FigFont(typefaceId: typefaceId, size: 32.0'f32)
      let box = rect(0, 0, 300, 80)
      let spans = [(fs(uiFont), "office")]

      let arrangement = typeset(
        box, spans, hAlign = Left, vAlign = Top, minContent = false, wrap = false
      )

      check arrangement.sourceRunes.len == 6
      check arrangement.arrangedGlyphs.len < arrangement.sourceRunes.len

      let ligatureGlyphRange = arrangement.glyphRangeFor(1 .. 3)
      check ligatureGlyphRange.a == ligatureGlyphRange.b

      let ligatureGlyph = ligatureGlyphRange.a
      check arrangement.sourceRuneRange(ligatureGlyph) == 1 .. 3

      var source = ""
      for rune in sourceRunes(arrangement, ligatureGlyph):
        source.add $rune
      check source == "ffi"

      let rects = arrangement.glyphSelectionRectsFor(2 .. 2)
      check rects.len == 1
      check rects[0] == arrangement.arrangedGlyphs[ligatureGlyph].rect
      check arrangement.selectionRectsFor(2 .. 2).len == 1

      let hitPoint = vec2(rects[0].x + rects[0].w / 2, rects[0].y + rects[0].h / 2)
      check arrangement.glyphIndexAt(hitPoint) == ligatureGlyph
      check arrangement.sourceRuneRangeAt(hitPoint) == 1 .. 3

    test "paint-only span boundaries preserve shaping continuity":
      let
        fontData = readFile(figDataDir() / "Ubuntu.ttf")
        typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
        uiFont = FigFont(typefaceId: typefaceId, size: 32.0'f32)
        box = rect(0, 0, 300, 80)
        whole = typeset(box, [(fs(uiFont), "office")], Left, Top, false, false)
        split = typeset(
          box,
          [
            (fs(uiFont, rgba(220, 40, 40, 255).color), "of"),
            (fs(uiFont, rgba(40, 90, 220, 255).color), "fice"),
          ],
          Left,
          Top,
          false,
          false,
        )

      check split.arrangedGlyphs.len == whole.arrangedGlyphs.len
      check split.glyphRangeFor(1 .. 3).len == 1
      check split.spans.len == 2
      check split.spanColors.len == 2

    test "font case preserves original source text and byte ranges":
      let
        fontData = readFile(figDataDir() / "Ubuntu.ttf")
        typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
        source = "a" & $Rune(0x017f) & "b"
        uiFont = FigFont(typefaceId: typefaceId, size: 28.0'f32, fontCase: UpperCase)
        arrangement =
          typeset(rect(0, 0, 240, 60), [(fs(uiFont), source)], Left, Top, false, false)

      check arrangement.sourceRunes == source.toRunes()
      check arrangement.glyphRangeForRawBytes(1 .. 2).len > 0

    test "OpenType features can disable discretionary ligature shaping":
      let fontData = readFile(figDataDir() / "Ubuntu.ttf")
      let typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
      let uiFont = FigFont(
        typefaceId: typefaceId,
        size: 32.0'f32,
        features: @[fontFeature("liga", 0), fontFeature("clig", 0)],
      )
      let box = rect(0, 0, 300, 80)
      let spans = [(fs(uiFont), "office")]

      let arrangement = typeset(
        box, spans, hAlign = Left, vAlign = Top, minContent = false, wrap = false
      )

      check arrangement.sourceRunes.len == 6
      check arrangement.arrangedGlyphs.len == arrangement.sourceRunes.len

      let glyphRange = arrangement.glyphRangeFor(1 .. 3)
      check glyphRange.b - glyphRange.a + 1 == 3

    test "shaping backend fallback stores fallback font ids on shaped runs":
      let
        primaryId = loadTypeface(
          getCurrentDir() / "examples/fonts" / "NotoSansHebrew-wdth-wght.ttf"
        )
        arabicId =
          loadTypeface(getCurrentDir() / "examples/fonts" / "NotoNaskhArabic-wght.ttf")
        uiFont = FigFont(
          typefaceId: primaryId, size: 32.0'f32, fallbackTypefaceIds: @[arabicId]
        )
        box = rect(0, 0, 360, 90)
        spans = [(fs(uiFont), "abc سلام")]

      let arrangement = typeset(
        box, spans, hAlign = Left, vAlign = Top, minContent = false, wrap = false
      )

      check arrangement.spans.len == arrangement.fonts.len
      check arrangement.spans.len == arrangement.spanColors.len

      var sawArabicFallback = false
      for glyph in arrangement.arrangedGlyphs:
        var sourceHasArabic = false
        for sourceIndex in glyph.source.runeStart ..< glyph.source.runeEnd:
          let codepoint = arrangement.sourceRunes[sourceIndex].uint32
          if codepoint in 0x0600'u32 .. 0x06ff'u32:
            sourceHasArabic = true
            break

        if sourceHasArabic:
          check getFigFont(glyph.fontId).typefaceId == arabicId
          sawArabicFallback = true

      check sawArabicFallback

    test "harfbuzzy wrapping preserves joining across RTL clusters with marks":
      let
        path = getCurrentDir() / "examples/fonts/NotoNaskhArabic-wght.ttf"
        uiFont = FigFont(typefaceId: loadTypeface(path), size: 30.0'f32)
        box = rect(0, 0, 1, 200)
      let arrangement = typeset(
        box,
        [(fs(uiFont), "ببِب")],
        hAlign = Left,
        vAlign = Top,
        minContent = false,
        wrap = true,
      )

      require arrangement.arrangedGlyphs.len > 3
      check arrangement.lines == @[0 .. arrangement.arrangedGlyphs.high]

    test "variable axes are carried by shaped font ids":
      let typefaceId = loadTypeface(
        getCurrentDir() / "examples/fonts" / "NotoSansHebrew-wdth-wght.ttf"
      )
      let lightFont = FigFont(
        typefaceId: typefaceId,
        size: 32.0'f32,
        variations: @[fontVariation("wght", 300.0'f32), fontVariation("wdth", 90.0'f32)],
      )
      let boldFont = FigFont(
        typefaceId: typefaceId,
        size: 32.0'f32,
        variations:
          @[fontVariation("wght", 800.0'f32), fontVariation("wdth", 100.0'f32)],
      )
      let box = rect(0, 0, 300, 80)

      let
        lightArrangement = typeset(
          box,
          [(fs(lightFont), "שלום")],
          hAlign = Left,
          vAlign = Top,
          minContent = false,
          wrap = false,
        )
        boldArrangement = typeset(
          box,
          [(fs(boldFont), "שלום")],
          hAlign = Left,
          vAlign = Top,
          minContent = false,
          wrap = false,
        )

      check lightArrangement.arrangedGlyphs.len == boldArrangement.arrangedGlyphs.len
      check lightArrangement.arrangedGlyphs.len > 0
      check lightArrangement.arrangedGlyphs[0].fontId !=
        boldArrangement.arrangedGlyphs[0].fontId
      check getFigFont(lightArrangement.arrangedGlyphs[0].fontId).variations ==
        lightFont.variations
      check getFigFont(boldArrangement.arrangedGlyphs[0].fontId).variations ==
        boldFont.variations

      when figdrawTextBackend == "harfnim":
        let light = lightFont.sharedHarfnimTypeface()
        let bold = boldFont.sharedHarfnimTypeface()
        var larger = lightFont
        larger.size *= 2
        let sameVariation = larger.sharedHarfnimTypeface()
        check light.font.varCoords != bold.font.varCoords
        check light.font.varCoords[0].unsafeAddr ==
          sameVariation.font.varCoords[0].unsafeAddr

    test "shaping backend wrap creates line slices at shaped glyph boundaries":
      let fontData = readFile(figDataDir() / "Ubuntu.ttf")
      let typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
      let uiFont = FigFont(typefaceId: typefaceId, size: 24.0'f32)
      let box = rect(0, 0, 95, 200)
      let spans = [(fs(uiFont), "alpha beta gamma")]

      let arrangement = typeset(
        box, spans, hAlign = Left, vAlign = Top, minContent = false, wrap = true
      )

      check arrangement.lines.len > 1

      var covered = 0
      var previousStop = -1
      var previousY = -1.0'f32
      for line in arrangement.lines:
        check line.a == previousStop + 1
        check line.a <= line.b
        check line.b < arrangement.arrangedGlyphs.len

        var
          minX = float32.high
          maxX = -float32.high
          maxGlyphWidth = 0.0'f32
          minY = float32.high
        for glyphIndex in line:
          let glyph = arrangement.arrangedGlyphs[glyphIndex]
          minX = min(minX, glyph.rect.x)
          maxX = max(maxX, glyph.rect.x + glyph.rect.w)
          maxGlyphWidth = max(maxGlyphWidth, glyph.rect.w)
          minY = min(minY, glyph.rect.y)
          check glyph.source.runeStart >= 0
          check glyph.source.runeEnd <= arrangement.sourceRunes.len
          inc covered

        let lineWidth = maxX - minX
        check lineWidth <= box.w + 0.1'f32 or maxGlyphWidth > box.w
        check minY > previousY
        previousY = minY
        previousStop = line.b

      check covered == arrangement.arrangedGlyphs.len

    test "shaping backend wraps long text to fit the layout box":
      let fontData = readFile(figDataDir() / "Ubuntu.ttf")
      let typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
      let uiFont = FigFont(typefaceId: typefaceId, size: 18.0'f32)
      let box = rect(0, 0, 160, 400)
      let spans = [
        (
          fs(uiFont),
          "This is a long sentence that should wrap across several lines " &
            "when the layout box is much narrower than the unwrapped text.",
        )
      ]

      let wrapped = typeset(
        box, spans, hAlign = Left, vAlign = Top, minContent = false, wrap = true
      )
      let unwrapped = typeset(
        box, spans, hAlign = Left, vAlign = Top, minContent = false, wrap = false
      )

      check unwrapped.lines.len == 1
      check wrapped.lines.len > 1
      check wrapped.bounding.w <= box.w + 0.1'f32
      check wrapped.bounding.h > unwrapped.bounding.h

      for line in wrapped.lines:
        var
          minX = float32.high
          maxX = -float32.high
          glyphCount = 0

        for glyphIndex in line:
          let glyph = wrapped.arrangedGlyphs[glyphIndex]
          minX = min(minX, glyph.rect.x)
          maxX = max(maxX, glyph.rect.x + glyph.rect.w)
          inc glyphCount

        check glyphCount > 0
        check maxX - minX <= box.w + 0.1'f32

    test "shaping backend hard line breaks do not render newline glyphs":
      let fontData = readFile(figDataDir() / "Ubuntu.ttf")
      let typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
      let uiFont = FigFont(typefaceId: typefaceId, size: 24.0'f32)
      let box = rect(0, 0, 260, 120)
      let text = "alpha\nbeta"

      let arrangement = typeset(
        box,
        [(fs(uiFont), text)],
        hAlign = Left,
        vAlign = Top,
        minContent = false,
        wrap = false,
      )

      check arrangement.sourceRunes.len == 10
      check arrangement.lines.len == 2
      for glyph in arrangement.arrangedGlyphs:
        check glyph.rune != Rune(10)

      var lineY: array[2, float32]
      for i, line in arrangement.lines:
        lineY[i] = float32.high
        for glyphIndex in line:
          lineY[i] = min(lineY[i], arrangement.arrangedGlyphs[glyphIndex].rect.y)
      check lineY[0] < lineY[1]

    test "shaping backend preserves empty hard-break lines":
      let
        fontData = readFile(figDataDir() / "Ubuntu.ttf")
        typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
        uiFont = FigFont(typefaceId: typefaceId, size: 24.0'f32)
        arrangement = typeset(
          rect(0, 0, 260, 180), [(fs(uiFont), "a\n\nb")], Left, Top, false, false
        )

      check arrangement.lines.len == 3
      check arrangement.lines[1].len == 1
      let
        firstLine = arrangement.arrangedGlyphs[arrangement.lines[0].a].rect
        emptyLine = arrangement.arrangedGlyphs[arrangement.lines[1].a].rect
        lastLine = arrangement.arrangedGlyphs[arrangement.lines[2].a].rect
      check emptyLine.w == 0
      check emptyLine.h > 0
      check firstLine.y < emptyLine.y
      check emptyLine.y < lastLine.y

    test "noKerningAdjustments disables kerning":
      let
        fontData = readFile(figDataDir() / "Ubuntu.ttf")
        typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
        defaultFont = FigFont(typefaceId: typefaceId, size: 32.0'f32)
        noKerningFont =
          FigFont(typefaceId: typefaceId, size: 32.0'f32, noKerningAdjustments: true)
        box = rect(0, 0, 240, 80)
        defaultLayout = typeset(box, [(fs(defaultFont), "AV")], Left, Top, false, false)
        noKerningLayout =
          typeset(box, [(fs(noKerningFont), "AV")], Left, Top, false, false)

      check noKerningLayout.bounding.w > defaultLayout.bounding.w

    test "shaping backend wrapped Hebrew lines stay in logical order":
      let fontPath =
        getCurrentDir() / "examples" / "fonts" / "NotoSansHebrew-wdth-wght.ttf"
      require fileExists(fontPath)

      let typefaceId = loadTypeface(fontPath)
      let uiFont = FigFont(typefaceId: typefaceId, size: 24.0'f32)
      let box = rect(0, 0, 145, 260)
      let spans = [
        (
          fs(uiFont),
          "אחד שנים שלשה ארבעה חמשה ששה שבעה שמונה תשעה עשרה",
        )
      ]

      let arrangement = typeset(
        box, spans, hAlign = Right, vAlign = Top, minContent = false, wrap = true
      )

      check arrangement.lines.len > 1

      var previousLineStart = -1
      for line in arrangement.lines:
        var
          lineStart = high(int)
          lineY = float32.high
        for glyphIndex in line:
          let glyph = arrangement.arrangedGlyphs[glyphIndex]
          if glyph.source.runeStart < glyph.source.runeEnd:
            lineStart = min(lineStart, glyph.source.runeStart)
          lineY = min(lineY, glyph.rect.y)

        check lineStart >= previousLineStart
        check lineY < float32.high
        previousLineStart = lineStart

    test "shaping backend Hebrew hard line breaks stay in logical order":
      let fontPath =
        getCurrentDir() / "examples" / "fonts" / "NotoSansHebrew-wdth-wght.ttf"
      require fileExists(fontPath)

      let typefaceId = loadTypeface(fontPath)
      let uiFont = FigFont(
        typefaceId: typefaceId,
        size: 24.0'f32,
        features: @[fontFeature("kern"), fontFeature("liga"), fontFeature("mark")],
      )
      let box = rect(0, 0, 145, 260)
      let spans = [
        (
          fs(uiFont),
          "אחד שנים שלשה\nארבעה חמשה ששה שבעה שמונה",
        )
      ]

      let arrangement = typeset(
        box, spans, hAlign = Right, vAlign = Top, minContent = false, wrap = true
      )

      check arrangement.lines.len > 1

      var previousLineStart = -1
      for line in arrangement.lines:
        var lineStart = high(int)
        for glyphIndex in line:
          let glyph = arrangement.arrangedGlyphs[glyphIndex]
          check glyph.rune != Rune(10)
          if glyph.source.runeStart < glyph.source.runeEnd:
            lineStart = min(lineStart, glyph.source.runeStart)

        check lineStart >= previousLineStart
        previousLineStart = lineStart

    test "shaping backend wrap keeps ligature source ranges on one line":
      let fontData = readFile(figDataDir() / "Ubuntu.ttf")
      let typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
      let uiFont = FigFont(typefaceId: typefaceId, size: 32.0'f32)
      let box = rect(0, 0, 78, 160)
      let spans = [(fs(uiFont), "office office")]

      let arrangement = typeset(
        box, spans, hAlign = Left, vAlign = Top, minContent = false, wrap = true
      )

      check arrangement.lines.len > 1
      let ligatureGlyph = arrangement.glyphRangeFor(1 .. 3).a
      check ligatureGlyph >= 0
      check arrangement.sourceRuneRange(ligatureGlyph) == 1 .. 3

      var lineIndex = -1
      for i, line in arrangement.lines:
        if ligatureGlyph >= line.a and ligatureGlyph <= line.b:
          lineIndex = i
          break
      check lineIndex >= 0

      for glyphIndex in arrangement.glyphRangeFor(1 .. 3):
        var glyphLineIndex = -1
        for i, line in arrangement.lines:
          if glyphIndex >= line.a and glyphIndex <= line.b:
            glyphLineIndex = i
            break
        check glyphLineIndex == lineIndex

    test "shaping backend minContent keeps bottom-aligned wrapped text in bounds":
      let fontData = readFile(figDataDir() / "Ubuntu.ttf")
      let typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
      let uiFont = FigFont(typefaceId: typefaceId, size: 24.0'f32)
      let box = rect(0, 0, 82, 20)
      let spans = [(fs(uiFont), "alpha beta gamma delta")]

      let arrangement = typeset(
        box, spans, hAlign = Left, vAlign = Bottom, minContent = true, wrap = true
      )

      check arrangement.lines.len > 1
      check arrangement.bounding.y >= -0.01'f32
      check arrangement.minSize.y > box.h

    test "shaping backend mixed direction text preserves source hit ranges":
      let fontData = readFile(figDataDir() / "Ubuntu.ttf")
      let typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
      let uiFont = FigFont(typefaceId: typefaceId, size: 28.0'f32)
      let box = rect(0, 0, 420, 80)
      let spans = [(fs(uiFont), "abc שלום xyz")]

      let arrangement = typeset(
        box, spans, hAlign = Left, vAlign = Top, minContent = false, wrap = false
      )

      check arrangement.sourceRunes.len == 12
      let hebrewGlyphRange = arrangement.glyphRangeFor(4 .. 7)
      check hebrewGlyphRange.a >= 0
      check hebrewGlyphRange.b >= hebrewGlyphRange.a

      let rects = arrangement.glyphSelectionRectsFor(4 .. 7)
      check rects.len == hebrewGlyphRange.b - hebrewGlyphRange.a + 1
      check arrangement.selectionRectsFor(4 .. 7).len > 0
      for rect in rects:
        let point = vec2(rect.x + rect.w / 2, rect.y + rect.h / 2)
        let sourceRange = arrangement.sourceRuneRangeAt(point)
        check sourceRange.a >= 4
        check sourceRange.b <= 7

    test "shaping backend wraps CJK text without whitespace":
      let fontPath = "deps/pixie/tests/fonts/NotoSansJP-Regular.ttf"
      if not fileExists(fontPath):
        check true
      else:
        let typefaceId = loadTypeface(fontPath)
        let uiFont = FigFont(typefaceId: typefaceId, size: 24.0'f32)
        let box = rect(0, 0, 72, 200)
        let spans = [(fs(uiFont), "日本語日本語日本語")]

        let arrangement = typeset(
          box, spans, hAlign = Left, vAlign = Top, minContent = false, wrap = true
        )

        check arrangement.lines.len > 1
        var previousStop = -1
        for line in arrangement.lines:
          check line.a == previousStop + 1
          check line.a <= line.b
          check line.b < arrangement.arrangedGlyphs.len

          var
            minX = float32.high
            maxX = -float32.high
          for glyphIndex in line:
            let glyph = arrangement.arrangedGlyphs[glyphIndex]
            minX = min(minX, glyph.rect.x)
            maxX = max(maxX, glyph.rect.x + glyph.rect.w)
            check not glyph.rune.isWhiteSpace

          check maxX - minX <= box.w + 0.1'f32
          previousStop = line.b

    test "shaping backend source helpers cover combining marks":
      let fontData = readFile(figDataDir() / "Ubuntu.ttf")
      let typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
      let uiFont = FigFont(typefaceId: typefaceId, size: 32.0'f32)
      let acute = $Rune(0x0301)
      let box = rect(0, 0, 260, 80)
      let spans = [(fs(uiFont), "Cafe" & acute & " test")]

      let arrangement = typeset(
        box, spans, hAlign = Left, vAlign = Top, minContent = false, wrap = false
      )

      check arrangement.sourceRunes.len == 10
      let markGlyphRange = arrangement.glyphRangeFor(4 .. 4)
      check markGlyphRange.a >= 0
      check markGlyphRange.b >= markGlyphRange.a

      let markRects = arrangement.glyphSelectionRectsFor(4 .. 4)
      check markRects.len > 0
      check arrangement.selectionRectsFor(4 .. 4).len > 0
      for rect in markRects:
        let point = vec2(rect.x + rect.w / 2, rect.y + rect.h / 2)
        let sourceRange = arrangement.sourceRuneRangeAt(point)
        check sourceRange.a <= 4
        check sourceRange.b >= 4

      let carets = arrangement.caretPositionsFor(4)
      check carets.len > 0
      check arrangement.nearestSourceRuneForCaretPoint(carets[0].pos) == 4

    test "shaping backend source helpers cover Hebrew marks":
      let fontData = readFile(figDataDir() / "Ubuntu.ttf")
      let typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
      let uiFont = FigFont(typefaceId: typefaceId, size: 32.0'f32)
      let text = "ש" & $Rune(0x05b8) & $Rune(0x05c1) & "לו" & $Rune(0x05b9) & "ם"
      let box = rect(0, 0, 260, 80)
      let spans = [(fs(uiFont), text)]

      let arrangement = typeset(
        box, spans, hAlign = Left, vAlign = Top, minContent = false, wrap = false
      )

      check arrangement.sourceRunes.len == 7
      for markIndex in [1, 2, 5]:
        let markGlyphRange = arrangement.glyphRangeFor(markIndex .. markIndex)
        check markGlyphRange.a >= 0
        check markGlyphRange.b >= markGlyphRange.a

        let markRects = arrangement.glyphSelectionRectsFor(markIndex .. markIndex)
        check markRects.len > 0
        check arrangement.selectionRectsFor(markIndex .. markIndex).len > 0
        for rect in markRects:
          if rect.w > 0 and rect.h > 0:
            let point = vec2(rect.x + rect.w / 2, rect.y + rect.h / 2)
            let sourceRange = arrangement.sourceRuneRangeAt(point)
            check sourceRange.a <= markIndex
            check sourceRange.b >= markIndex

        let carets = arrangement.caretPositionsFor(markIndex)
        check carets.len > 0

    test "shaping backend caret helpers expose split mixed-direction positions":
      let fontData = readFile(figDataDir() / "Ubuntu.ttf")
      let typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
      let uiFont = FigFont(typefaceId: typefaceId, size: 28.0'f32)
      let box = rect(0, 0, 420, 80)
      let spans = [(fs(uiFont), "abc שלום xyz")]

      let arrangement = typeset(
        box, spans, hAlign = Left, vAlign = Top, minContent = false, wrap = false
      )

      let hebrewStartCarets = arrangement.caretPositionsFor(4)
      check hebrewStartCarets.len > 0
      for caret in hebrewStartCarets:
        check caret.sourceRune == 4
        check caret.glyphIndex >= 0
        check caret.lineIndex == 0
        check arrangement.nearestSourceRuneForCaretPoint(caret.pos) == 4

      let hebrewEndCarets = arrangement.caretPositionsFor(8)
      check hebrewEndCarets.len > 0
      for caret in hebrewEndCarets:
        check caret.sourceRune == 8

    test "shapes Arabic when a system Arabic font is available":
      const arabicText = "سلام"
      let fontPath = firstLoadableNamedSystemFontPath(
        [
          "Noto Naskh Arabic", "Noto Sans Arabic", "Geeza Pro", "Arial Unicode",
          "Arial", "DejaVu Sans",
        ],
        arabicText,
      )
      if fontPath.len == 0:
        check true
      else:
        let typefaceId = loadTypeface(fontPath)
        let uiFont = FigFont(typefaceId: typefaceId, size: 32.0'f32)
        let box = rect(0, 0, 320, 90)
        let spans = [(fs(uiFont), arabicText)]

        let arrangement = typeset(
          box, spans, hAlign = Left, vAlign = Top, minContent = false, wrap = false
        )

        check arrangement.sourceRunes.len == 4
        check arrangement.arrangedGlyphs.len > 0
        check arrangement.arrangedGlyphs.len <= arrangement.sourceRunes.len
        for glyph in arrangement.arrangedGlyphs:
          check glyph.glyphId != FontGlyphId(0)
          check glyph.source.runeStart >= 0
          check glyph.source.runeEnd <= arrangement.sourceRunes.len

  when figdrawTextBackend in ["harfbuzzy", "harfnim"]:
    test "shaping backend glyph id raster provider renders shaped glyph images":
      let fontData = readFile(figDataDir() / "Ubuntu.ttf")
      let typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
      let uiFont = FigFont(typefaceId: typefaceId, size: 32.0'f32)
      let box = rect(0, 0, 300, 80)
      let spans = [(fs(uiFont), "office")]

      let arrangement = typeset(
        box, spans, hAlign = Left, vAlign = Top, minContent = false, wrap = false
      )
      let glyphIndex = arrangement.glyphRangeFor(1 .. 3).a

      var glyphs = newSeq[GlyphPosition]()
      for glyph in arrangement.glyphs():
        glyphs.add glyph

      check glyphIndex >= 0
      check glyphIndex < glyphs.len
      let image = glyphs[glyphIndex].generateGlyph(force = true, upload = false)

      check image != nil
      check image.width > 0
      check image.height > 0
      check image.opaqueBounds().w > 0
      check image.opaqueBounds().h > 0

  when figdrawTextBackend == "harfnim":
    proc edgeRowAlpha(image: Image): tuple[top, belowTop, aboveBottom, bottom: uint8] =
      ## Strongest alpha in the first two and last two inked rows.
      var rows: seq[uint8]
      for y in 0 ..< image.height:
        var strongest = 0'u8
        for x in 0 ..< image.width:
          strongest = max(strongest, image[x, y].a)
        if strongest > 0:
          rows.add strongest
      if rows.len >= 2:
        result = (rows[0], rows[1], rows[^2], rows[^1])

    proc ubuntuFontAt(size: float32): FigFont =
      let fontData = readFile(figDataDir() / "Ubuntu.ttf")
      let typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
      FigFont(typefaceId: typefaceId, size: size)

    proc typesetGlyph(font: FigFont, rune: string): GlyphArrangement =
      typeset(
        rect(0, 0, 200, 60),
        [(fs(font), rune)],
        hAlign = Left,
        vAlign = Top,
        minContent = false,
        wrap = false,
      )

    proc visibleGlyph(arrangement: GlyphArrangement): GlyphPosition =
      for glyph in arrangement.glyphs():
        if not glyph.isWhitespace:
          return glyph
      raise newException(ValueError, "test layout has no visible glyph")

    proc glyphImageFor(rune: string, size: float32): Image =
      typesetGlyph(ubuntuFontAt(size), rune).visibleGlyph().generateGlyph(
        force = true, upload = false
      )

    test "light hinting puts horizontal glyph edges on the pixel grid":
      # Unhinted, the cap height or baseline of 'H' falls between pixels at
      # these sizes, so an edge row is lighter than the stem row next to it.
      # Hinted, both edge rows are as dark as their neighbours. Horizontal
      # positions stay unhinted, so stems may not reach full alpha.
      let originalHinting = textHinting()
      defer:
        setTextHinting(originalHinting)
      var unhintedSoftEdges = 0
      for size in [11.0'f32, 12.5'f32, 15.0'f32]:
        setTextHinting(TextHinting.None)
        let plain = glyphImageFor("H", size).edgeRowAlpha()
        if plain.top.int < plain.belowTop.int - 16 or
            plain.bottom.int < plain.aboveBottom.int - 16:
          inc unhintedSoftEdges
        setTextHinting(TextHinting.Light)
        let hinted = glyphImageFor("H", size).edgeRowAlpha()
        check hinted.top > 0
        check hinted.top == hinted.belowTop
        check hinted.bottom == hinted.aboveBottom
      check unhintedSoftEdges == 3

    test "shaped and explicitly placed layouts keep their glyph images across mode changes":
      let
        originalHinting = textHinting()
        font = ubuntuFontAt(12.5'f32)
        positions = [(Rune(0xC1), vec2(0, 0))]
      defer:
        setTextHinting(originalHinting)

      setTextHinting(TextHinting.None)
      let plainLayouts = [typesetGlyph(font, "Á"), placeGlyphs(fs(font), positions)]
      let plainGlyph = plainLayouts[0].visibleGlyph()
      let plainHash = plainGlyph.hash()
      let plainImage = plainGlyph.generateGlyph(force = true, upload = false)
      require plainImage != nil

      setTextHinting(TextHinting.Light)
      let lightLayouts = [typesetGlyph(font, "Á"), placeGlyphs(fs(font), positions)]
      let lightGlyph = lightLayouts[0].visibleGlyph()
      let lightHash = lightGlyph.hash()
      let lightImage = lightGlyph.generateGlyph(force = true, upload = false)
      require lightImage != nil
      check plainHash != lightHash
      check plainGlyph.imageOffset != lightGlyph.imageOffset
      check plainImage.data != lightImage.data

      for index in 0 ..< plainLayouts.len:
        check plainLayouts[index].contentHash != lightLayouts[index].contentHash
        let retained = plainLayouts[index].visibleGlyph()
        check retained.hash() == plainHash
        let image = retained.generateGlyph(force = true, upload = false)
        require image != nil
        check image.data == plainImage.data

      setTextHinting(TextHinting.None)
      for layout in lightLayouts:
        let retained = layout.visibleGlyph()
        check retained.hash() == lightHash
        let image = retained.generateGlyph(force = true, upload = false)
        require image != nil
        check image.data == lightImage.data

    test "hinting fallback preserves unhinted pixels at fractional UI scale":
      let
        originalHinting = textHinting()
        originalScale = figUiScale()
      defer:
        setTextHinting(originalHinting)
        setFigUiScale(originalScale)

      # At 7.5 ppem, Ubuntu's gasp table requests grayscale without grid fitting.
      setFigUiScale(1.25'f32)
      let font = ubuntuFontAt(6.0'f32)
      var sawPadding = false
      for rune in ["H", "Á"]:
        setTextHinting(TextHinting.None)
        let plainGlyph = typesetGlyph(font, rune).visibleGlyph()
        let plainImage = plainGlyph.generateGlyph(force = true, upload = false)
        setTextHinting(TextHinting.Light)
        let lightGlyph = typesetGlyph(font, rune).visibleGlyph()
        let lightImage = lightGlyph.generateGlyph(force = true, upload = false)
        require plainImage != nil and lightImage != nil
        let paddingPx = (plainGlyph.imageOffset.y - lightGlyph.imageOffset.y).scaled()
        let paddingRows = paddingPx.int
        check paddingPx == paddingRows.float32
        sawPadding = sawPadding or paddingRows > 0
        require lightImage.width == plainImage.width
        require lightImage.height == plainImage.height + paddingRows
        let padding = paddingRows * lightImage.width
        check lightImage.data[padding .. ^1] == plainImage.data
        setTextHinting(TextHinting.Full)
        let fullGlyph = typesetGlyph(font, rune).visibleGlyph()
        check fullGlyph.hinting == TextHinting.None
        check fullGlyph.imageOffset == plainGlyph.imageOffset
        check fullGlyph.hash(subpixelVariant = 3) == plainGlyph.hash(
          subpixelVariant = 3
        )
        check fullGlyph.hash(subpixelVariant = 3) != fullGlyph.hash()
        let fullImage = fullGlyph.generateGlyph(force = true, upload = false)
        require fullImage != nil
        check fullImage.data == plainImage.data
      check sawPadding

    test "full hinting uses whole-pixel bitmap origins and retains layout advances":
      let
        originalHinting = textHinting()
        originalScale = figUiScale()
      defer:
        setTextHinting(originalHinting)
        setFigUiScale(originalScale)

      setFigUiScale(1.25'f32)
      let font = ubuntuFontAt(10.0'f32)
      let position = [(Rune('j'), vec2(3.21'f32, 7.34'f32))]
      setTextHinting(TextHinting.None)
      let plain = placeGlyphs(fs(font), position, origin = GlyphBaseline)
      setTextHinting(TextHinting.Full)
      let full = placeGlyphs(fs(font), position, origin = GlyphBaseline)
      check plain.contentHash != full.contentHash
      check plain.positions[0] == full.positions[0]
      check plain.arrangedGlyphs[0].advance == full.arrangedGlyphs[0].advance
      check plain.selectionRects[0] == full.selectionRects[0]

      setTextHinting(TextHinting.Light)
      let glyph = full.visibleGlyph()
      check glyph.hinting == TextHinting.Full
      check glyph.hash() != plain.visibleGlyph().hash()
      check glyph.hash(subpixelVariant = 3) == glyph.hash()
      let origin =
        vec2(glyph.imageOffset.x, glyph.imageOffset.y - glyph.descent).scaled()
      check origin.x < 0
      check abs(origin.x - round(origin.x)) < 0.0001'f32
      check abs(origin.y - round(origin.y)) < 0.0001'f32
      let image = glyph.generateGlyph(force = true, upload = false)
      let variant =
        glyph.generateGlyph(force = true, upload = false, subpixelVariant = 3)
      require image != nil and variant != nil
      check image.opaqueBounds().w > 0
      check variant.data == image.data

  test "glyph hash separates lcd filtering variants":
    let fontData = readFile(figDataDir() / "Ubuntu.ttf")
    let typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
    let uiFont = FigFont(typefaceId: typefaceId, size: 18.0'f32)
    let box = rect(0, 0, 240, 60)
    let spans = [(fs(uiFont), "A")]
    let arrangement =
      typeset(box, spans, hAlign = Left, vAlign = Top, minContent = false, wrap = false)

    var checked = false
    for glyph in arrangement.glyphs():
      if glyph.rune.isWhiteSpace:
        continue
      check glyph.hash(lcdFiltering = false) != glyph.hash(lcdFiltering = true)
      checked = true
      break
    check checked

  test "glyph hash separates glyph-variant subpixel steps":
    let fontData = readFile(figDataDir() / "Ubuntu.ttf")
    let typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
    let uiFont = FigFont(typefaceId: typefaceId, size: 18.0'f32)
    let box = rect(0, 0, 240, 60)
    let spans = [(fs(uiFont), "A")]
    let arrangement =
      typeset(box, spans, hAlign = Left, vAlign = Top, minContent = false, wrap = false)

    var checked = false
    for glyph in arrangement.glyphs():
      if glyph.rune.isWhiteSpace:
        continue
      check glyph.hash(subpixelVariant = 0) != glyph.hash(subpixelVariant = 1)
      checked = true
      break
    check checked

  test "glyph hash uses glyph id for cache identity":
    let fontData = readFile(figDataDir() / "Ubuntu.ttf")
    let typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
    let uiFont = FigFont(typefaceId: typefaceId, size: 18.0'f32)
    let box = rect(0, 0, 240, 60)
    let spans = [(fs(uiFont), "A")]
    let arrangement =
      typeset(box, spans, hAlign = Left, vAlign = Top, minContent = false, wrap = false)

    let b = "B".runeAt(0)
    var checked = false
    for glyph in arrangement.glyphs():
      if glyph.rune.isWhiteSpace:
        continue
      let sameGlyphDifferentRune = GlyphPosition(
        rasterBackend: glyph.rasterBackend,
        fontId: glyph.fontId,
        glyphId: glyph.glyphId,
        rune: b,
      )
      let differentGlyphSameRune = GlyphPosition(
        rasterBackend: glyph.rasterBackend,
        fontId: glyph.fontId,
        glyphId: syntheticFontGlyphId(glyph.fontId, b),
        rune: glyph.rune,
      )

      check glyph.hash() == sameGlyphDifferentRune.hash()
      check glyph.hash() != differentGlyphSameRune.hash()
      checked = true
      break
    check checked

  test "glyph iterator skips empty spans before assigning style":
    let
      rune = "A".runeAt(0)
      fontId = FontId(Hash(1))
      glyphFont = GlyphFont(fontId: fontId, lineHeight: 12, descentAdj: 3)
      firstFill = fill(rgba(220, 40, 40, 255))
      secondFill = fill(rgba(40, 90, 220, 255))
      arrangement = initGlyphArrangement(
        spans = @[0 .. -1, 0 .. 0],
        fonts = @[glyphFont, glyphFont],
        spanColors = @[firstFill, secondFill],
        textLayout = FigTextLayout(
          lines: @[0 .. 0],
          sourceRunes: @[rune],
          arrangedGlyphs: @[
            ArrangedGlyph(
              fontId: fontId,
              glyphId: FontGlyphId(65),
              cluster: 0,
              source:
                GlyphSourceRange(byteStart: 0, byteEnd: 1, runeStart: 0, runeEnd: 1),
              rune: rune,
              pos: vec2(10, 12),
              rect: rect(10, 0, 8, 12),
            )
          ],
        ),
      )

    var glyphs = newSeq[GlyphPosition]()
    for glyph in arrangement.glyphs():
      glyphs.add glyph

    check glyphs.len == 1
    check glyphs[0].fill == secondFill
    check glyphs[0].lineHeight == glyphFont.lineHeight

  test "glyph-variant subpixel step maps fractional x to 10 steps":
    check toGlyphVariantSubpixelStep(0.0'f32) == 0
    check toGlyphVariantSubpixelStep(0.09'f32) == 0
    check toGlyphVariantSubpixelStep(0.10'f32) == 1
    check toGlyphVariantSubpixelStep(0.59'f32) == 5
    check toGlyphVariantSubpixelStep(0.999'f32) == 9
    check toGlyphVariantSubpixelStep(1.25'f32) == 9

  test "Pixie glyph bitmaps apply the display scale once":
    let
      originalScale = figUiScale()
      face = loadTypeface("Ubuntu.ttf", readFile(figDataDir() / "Ubuntu.ttf"), TTF)
    defer:
      setFigUiScale(originalScale)

    proc rasterize(scale: float32): Image =
      setFigUiScale(scale)
      let glyph = GlyphPosition(
        rasterBackend: GlyphRasterBackend.Pixie,
        fontId: face.fontWithSize(120 / scale).cacheFont(),
        rune: Rune('F'),
        rect: rect(0, 0, 72 / scale, 144 / scale),
      )
      glyph.generateGlyph(force = true, upload = false)

    let reference = rasterize(1)
    require reference != nil
    for scale in [1.5'f32, 2, 3]:
      let image = rasterize(scale)
      require image != nil
      check image.width == reference.width
      check image.height == reference.height

  test "Pixie glyph bitmaps preserve descenders beyond the line height at 3x":
    let originalScale = figUiScale()
    defer:
      setFigUiScale(originalScale)
    setFigUiScale(3)

    # These glyphs extend below their fonts' 62 and 140 pixel line boxes.
    for (name, text, size, inkBottom) in [
      ("Ubuntu.ttf", "g", 18'f32, 63), ("HackNerdFont-Regular.ttf", "Ģ", 40'f32, 146)
    ]:
      let
        face = loadTypeface(name, readFile(figDataDir() / name), TTF)
        glyph = GlyphPosition(
          rasterBackend: GlyphRasterBackend.Pixie,
          fontId: face.fontWithSize(size).cacheFont(),
          rune: text.runeAt(0),
          rect: rect(0, 0, size, size * 2),
        )
      for lcd in [false, true]:
        checkpoint name & " " & text & " lcd=" & $lcd
        let image =
          glyph.generateGlyph(lcdFiltering = lcd, force = true, upload = false)
        require image != nil
        let ink = image.opaqueBounds()
        check image.height == inkBottom
        check (ink.y + ink.h).int == inkBottom

  test "lcd coverage spreads one subpixel with the freetype 5-tap kernel":
    # One covered subpixel: the middle one of the third output pixel.
    var coverage = newImage(15, 1)
    coverage.data[7] = rgbx(255, 255, 255, 255)
    let image = lcdFromCoverage(coverage)
    check image.width == 5
    # Subpixels 5..9 receive 8, 77, 86, 77, 8.
    let expected =
      [[0'u8, 0, 0], [0'u8, 0, 8], [77'u8, 86, 77], [8'u8, 0, 0], [0'u8, 0, 0]]
    for x in 0 ..< expected.len:
      let px = image.data[x]
      checkpoint "x=" & $x
      check [px.r, px.g, px.b] == expected[x]
      check px.a == max(expected[x])

  test "lcd coverage keeps solid ink opaque in every channel":
    var coverage = newImage(30, 1)
    for x in 9 ..< 21:
      coverage.data[x] = rgbx(255, 255, 255, 255)
    let image = lcdFromCoverage(coverage)
    for x in 4 .. 5:
      let px = image.data[x]
      check px.r == 255 and px.g == 255 and px.b == 255 and px.a == 255
    # The edges are colored: the left edge pixel's blue leads its red.
    check image.data[2].b > image.data[2].r
    check image.data[7].r > image.data[7].b

  test "lcd coverage swaps red and blue for bgr panels":
    var coverage = newImage(9, 1)
    coverage.data[3] = rgbx(255, 255, 255, 255)
    let
      rgb = lcdFromCoverage(coverage, TextLcdLayout.Rgb)
      bgr = lcdFromCoverage(coverage, TextLcdLayout.Bgr)
    for x in 0 ..< rgb.width:
      check rgb.data[x].r == bgr.data[x].b
      check rgb.data[x].g == bgr.data[x].g
      check rgb.data[x].b == bgr.data[x].r

  test "lcd glyph images pad the filter spread and keep the glyph origin":
    let fontData = readFile(figDataDir() / "Ubuntu.ttf")
    let typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
    let uiFont = FigFont(typefaceId: typefaceId, size: 16.0'f32)
    let arrangement =
      typeset(rect(0, 0, 200, 40), [(fs(uiFont), "l")], Left, Top, false, false)
    var glyph: GlyphPosition
    for g in arrangement.glyphs():
      glyph = g
    let
      gray = glyph.generateGlyph(force = true, upload = false)
      lcd = glyph.generateGlyph(lcdFiltering = true, force = true, upload = false)
    check gray != nil and lcd != nil
    check lcd.width == gray.width + 2 * lcdPadding
    check lcd.height == gray.height
    check lcdImagePadding(true) == lcdPadding.float32
    check lcdImagePadding(false) == 0.0'f32
    # Columns of ink line up once the padding is removed.
    var grayInk, lcdInk = -1
    for x in 0 ..< gray.width:
      for y in 0 ..< gray.height:
        if gray[x, y].a > 128 and grayInk < 0:
          grayInk = x
    for x in 0 ..< lcd.width:
      for y in 0 ..< lcd.height:
        if lcd[x, y].g > 128 and lcdInk < 0:
          lcdInk = x
    check lcdInk - lcdPadding == grayInk
    var colored = false
    for px in lcd.data:
      if abs(px.r.int - px.b.int) > 32:
        colored = true
    check colored

  test "lcd subpixel order stays consistent across glyph key, raster and upload":
    let fontData = readFile(figDataDir() / "Ubuntu.ttf")
    let typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
    let uiFont = FigFont(typefaceId: typefaceId, size: 16.0'f32)
    let arrangement =
      typeset(rect(0, 0, 200, 40), [(fs(uiFont), "a")], Left, Top, false, false)
    var glyph: GlyphPosition
    for g in arrangement.glyphs():
      glyph = g
    let original = textLcdLayout()
    defer:
      setTextLcdLayout(original)
    setTextLcdLayout(TextLcdLayout.Rgb)
    let rgbHash = glyph.hash(lcdFiltering = true)
    let grayHash = glyph.hash(lcdFiltering = false)
    let rgb = glyph.generateGlyph(lcdFiltering = true, force = true, upload = false)
    setTextLcdLayout(TextLcdLayout.Bgr)
    check glyph.hash(lcdFiltering = true) != rgbHash
    check glyph.hash(lcdFiltering = false) == grayHash
    check glyph.glyphImageHash(true, TextLcdLayout.Rgb) == rgbHash
    let messages = newImageMessageSubscription()
    var msg: ImageMsg
    while messages.tryRecvImageMsg(msg):
      discard
    discard glyph.generateGlyphWithLcdLayout(true, TextLcdLayout.Rgb, force = true)
    require messages.tryRecvImageMsg(msg)
    require msg.kind == ImkPutGlyphPixie
    check msg.id == rgbHash.ImageId
    check msg.pimg.data == rgb.data

  test "typeset preserves gradient span fills":
    let fontData = readFile(figDataDir() / "Ubuntu.ttf")
    let typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
    let uiFont = FigFont(typefaceId: typefaceId, size: 18.0'f32)
    let box = rect(0, 0, 240, 60)
    let spans = [
      (
        fs(uiFont, linear(rgba(220, 40, 40, 255), rgba(40, 90, 220, 255), axis = fgaX)),
        "Gradient text",
      )
    ]

    let arrangement =
      typeset(box, spans, hAlign = Left, vAlign = Top, minContent = false, wrap = false)

    check arrangement.spanColors.len == 1
    check arrangement.spanColors[0].kind == flLinear2
    check arrangement.spanColors[0].lin2.axis == fgaX
    check arrangement.spanColors[0].lin2.start == rgba(220, 40, 40, 255)
    check arrangement.spanColors[0].lin2.stop == rgba(40, 90, 220, 255)

  test "placeGlyphs respects positions and caches glyphs":
    let fontData = readFile(figDataDir() / "Ubuntu.ttf")
    let typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
    let uiFont = FigFont(typefaceId: typefaceId, size: 18.0'f32)
    setFigUiScale 1.0

    let a = "A".runeAt(0)
    let b = "B".runeAt(0)
    let positions = [(a, vec2(12, 16)), (b, vec2(40, 16))]

    let arrangement = placeGlyphs(uiFont, positions, origin = GlyphTopLeft)

    check arrangement.runes.len == positions.len
    check arrangement.sourceRunes == arrangement.runes
    check arrangement.arrangedGlyphs.len == positions.len
    check arrangement.spans.len == 1
    check arrangement.fonts.len == 1

    var idx = 0
    for glyph in arrangement.glyphs():
      let expected = positions[idx][1]
      let charPos = vec2(glyph.pos.x, glyph.pos.y - glyph.descent)
      check abs(charPos.x - expected.x) < 0.01'f32
      check abs(charPos.y - expected.y) < 0.01'f32
      if textBackend() in ["harfbuzzy", "harfnim", "hybrid"]:
        let shaped = typeset(
          rect(0, 0, 80, 40), uiFont, $glyph.rune, minContent = false, wrap = false
        )
        require shaped.arrangedGlyphs.len == 1
        check glyph.glyphId == shaped.arrangedGlyphs[0].glyphId
      else:
        check glyph.glyphId == syntheticFontGlyphId(glyph.fontId, glyph.rune)
      check arrangement.sourceRune(idx) == positions[idx][0]
      check arrangement.sourceRuneRange(idx) == idx .. idx
      if not glyph.rune.isWhiteSpace:
        check hasImage(glyph.hash().ImageId)
      inc idx
    check idx == positions.len

  when figdrawTextBackend in ["harfbuzzy", "harfnim", "hybrid"]:
    test "placeGlyphs resolves fallback font and glyph ids":
      let
        primaryData = readFile(figDataDir() / "Ubuntu.ttf")
        fallbackPath = "deps/pixie/tests/fonts/NotoEmoji.otf"
        primaryId = loadTypeface("Ubuntu.ttf", primaryData, TTF)
        fallbackId = loadTypeface(fallbackPath)
        coffee = "☕".runeAt(0)
        positions = [("A".runeAt(0), vec2(12, 16)), (coffee, vec2(40, 16))]
      var uiFont = FigFont(typefaceId: primaryId, size: 18.0'f32)
      uiFont.fallbackTypefaceIds = @[fallbackId]

      let
        arrangement = placeGlyphs(uiFont, positions, origin = GlyphTopLeft)
        shapedCoffee =
          typeset(rect(0, 0, 80, 40), uiFont, $coffee, minContent = false, wrap = false)

      require arrangement.arrangedGlyphs.len == 2
      require shapedCoffee.arrangedGlyphs.len == 1
      check getFigFont(arrangement.arrangedGlyphs[0].fontId).typefaceId == primaryId
      check getFigFont(arrangement.arrangedGlyphs[1].fontId).typefaceId == fallbackId
      check arrangement.arrangedGlyphs[1].glyphId ==
        shapedCoffee.arrangedGlyphs[0].glyphId

  test "clearImageCache clears glyph markers and allows regeneration":
    let fontData = readFile(figDataDir() / "Ubuntu.ttf")
    let typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
    let uiFont = FigFont(typefaceId: typefaceId, size: 18.0'f32)
    let arrangement = placeGlyphs(uiFont, [("A".runeAt(0), vec2(12, 16))])

    var glyphImageId = ImageId(0)
    for glyph in arrangement.glyphs():
      glyphImageId = glyph.hash().ImageId
      break
    require glyphImageId != ImageId(0)
    require hasImage(glyphImageId)

    clearImageCache()
    check not hasImage(glyphImageId)

    for glyph in arrangement.glyphs():
      discard glyph.generateGlyph()
      break
    check hasImage(glyphImageId)

  test "targeted glyph clears remove glyph markers and allow regeneration":
    let fontData = readFile(figDataDir() / "Ubuntu.ttf")
    let typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
    let uiFont = FigFont(typefaceId: typefaceId, size: 18.0'f32)
    let arrangement = placeGlyphs(uiFont, [("B".runeAt(0), vec2(12, 16))])

    var glyphImageId = ImageId(0)
    for glyph in arrangement.glyphs():
      glyphImageId = glyph.hash().ImageId
      break
    require glyphImageId != ImageId(0)
    require hasImage(glyphImageId)

    clearFontGlyphs(uiFont)
    check not hasImage(glyphImageId)

    for glyph in arrangement.glyphs():
      discard glyph.generateGlyph()
      break
    require hasImage(glyphImageId)

    clearTypefaceGlyphs(typefaceId)
    check not hasImage(glyphImageId)

    for glyph in arrangement.glyphs():
      discard glyph.generateGlyph()
      break
    check hasImage(glyphImageId)

  test "FontRef copies share one retained handle":
    drainImageMessages()
    let fontData = readFile(figDataDir() / "Ubuntu.ttf")
    let typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
    let uiFont = FigFont(typefaceId: typefaceId, size: 18.0'f32)

    var owner = fontRef(uiFont)
    let retain = recvImageMsg(ImkRetainFont)
    check retain.fontId == owner.fontId

    var copied = owner
    check copied == owner
    var msg: ImageMsg
    check not tryRecvImageMsg(msg)

    var moved = move(copied)
    check copied.isNil
    check not tryRecvImageMsg(msg)

    owner = nil
    check not tryRecvImageMsg(msg)

    moved = nil
    let release = recvImageMsg(ImkReleaseFont)
    check release.fontId == retain.fontId
    check release.ownerToken == retain.ownerToken

  test "FontRefs for the same ID share backend ownership":
    drainImageMessages()
    let fontData = readFile(figDataDir() / "Ubuntu.ttf")
    let typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
    let uiFont = FigFont(typefaceId: typefaceId, size: 18.0'f32)

    var first = fontRef(uiFont)
    let retain = recvImageMsg(ImkRetainFont)

    var second = fontRef(uiFont)
    var msg: ImageMsg
    check not tryRecvImageMsg(msg)

    first = nil
    check not tryRecvImageMsg(msg)

    second = nil
    let release = recvImageMsg(ImkReleaseFont)
    check release.fontId == retain.fontId
    check release.ownerToken == retain.ownerToken

  test "FontRef works with text helper overloads":
    drainImageMessages()
    let fontData = readFile(figDataDir() / "Ubuntu.ttf")
    let typefaceId = loadTypeface("Ubuntu.ttf", fontData, TTF)
    var owner = fontRef(typefaceId, 18.0'f32)

    let
      style = fs(owner, fill(rgba(20, 30, 40, 255)))
      fontSpan = span(owner, fill(rgba(50, 60, 70, 255)), "Hello")
      fontStyleSpan = fsp(owner, fill(rgba(80, 90, 100, 255)), "World")
      layout = typeset(
        rect(0, 0, 200, 40),
        [span(owner, fill(rgba(20, 20, 20, 255)), "Hello")],
        minContent = false,
        wrap = true,
      )
      directLayout = typeset(
        rect(0, 0, 200, 40), [(owner, "Hello")], minContent = false, wrap = true
      )
      placed = placeGlyphs(owner, [("A".runeAt(0), vec2(0, 0))])

    check style.font == owner.font
    check style.color == fill(rgba(20, 30, 40, 255))
    check fontSpan[0].font == owner.font
    check fontSpan[1] == "Hello"
    check fontStyleSpan[0].font == owner.font
    check fontStyleSpan[1] == "World"
    check layout.runes.len > 0
    check directLayout.runes.len > 0
    check placed.runes.len == 1

    clearFontGlyphs(owner)
    owner = nil
    drainImageMessages()

  test "loadTypeface prefers figDataDir over other paths":
    let oldDataDir = figDataDir()
    let tempDir = getTempDir() / "figdraw-font-priority-test"
    let fontName = "Ubuntu.ttf"
    let tempFontPath = tempDir / fontName
    if not dirExists(tempDir):
      createDir(tempDir)

    copyFile(oldDataDir / fontName, tempFontPath)
    setFigDataDir(tempDir)
    defer:
      setFigDataDir(oldDataDir)
      if fileExists(tempFontPath):
        removeFile(tempFontPath)
      if dirExists(tempDir):
        removeDir(tempDir)

    let id = loadTypeface(fontName)
    check id.int != 0
    check getTypefaceSource(id).name == tempFontPath

  test "loadTypeface falls back to system fonts":
    let oldDataDir = figDataDir()
    let emptyDir = getTempDir() / "figdraw-font-system-fallback-test"
    if not dirExists(emptyDir):
      createDir(emptyDir)
    setFigDataDir(emptyDir)
    defer:
      setFigDataDir(oldDataDir)
      if dirExists(emptyDir):
        removeDir(emptyDir)

    var candidates: seq[string]
    when defined(windows):
      candidates = @["Arial", "Segoe UI", "Tahoma", "Verdana", "Calibri"]
    elif defined(macosx):
      candidates = @["Helvetica", "Arial", "Menlo", "SFNS"]
    elif defined(linux) or defined(bsd):
      candidates = @["DejaVu Sans", "Noto Sans", "Liberation Sans", "Ubuntu"]

    let systemPath = firstLoadableSystemFontPath(candidates)
    if systemPath.len == 0:
      check true
    else:
      let requestName = extractFilename(systemPath)
      let id = loadTypeface(requestName)
      check id.int != 0
      check getTypefaceSource(id).name.len > 0

  test "loadTypeface falls back to platform default font names":
    if systemDefaultFontNames().len == 0:
      check true
    else:
      let oldDataDir = figDataDir()
      let emptyDir = getTempDir() / "figdraw-font-default-fallback-test"
      if not dirExists(emptyDir):
        createDir(emptyDir)
      setFigDataDir(emptyDir)
      defer:
        setFigDataDir(oldDataDir)
        if dirExists(emptyDir):
          removeDir(emptyDir)

      registerStaticDefaultSansTypeface("../data/Ubuntu.ttf")

      let missingName = "__figdraw_missing_font_for_platform_default__.ttf"
      let id = loadTypeface(missingName)
      check id.int != 0
      check getTypefaceSource(id).name != missingName

  test "loadTypeface searches static registry via fallbackNames":
    let oldDataDir = figDataDir()
    let emptyDir = getTempDir() / "figdraw-font-embedded-fallback-test"
    if not dirExists(emptyDir):
      createDir(emptyDir)
    setFigDataDir(emptyDir)
    defer:
      setFigDataDir(oldDataDir)
      if dirExists(emptyDir):
        removeDir(emptyDir)

    registerStaticDefaultSansTypeface("../data/Ubuntu.ttf")
    registerStaticTypeface("test-ubuntu.ttf", "../data/Ubuntu.ttf", TTF)

    let missingName = "__figdraw_missing_font_for_embedded_fallback__.ttf"
    let id = loadTypeface(missingName, ["test-ubuntu.ttf"])
    check id.int != 0
    check getTypefaceSource(id).name == "test-ubuntu.ttf"
