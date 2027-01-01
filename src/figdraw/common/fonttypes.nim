import std/[hashes, unicode]
import pkg/harfbuzzy/layout
export layout
import thetos/box
import uimaths
import filltypes
import ./textbackends/state
import ./textbytes

export TextBackendKind, GlyphRasterBackend, figdrawTextBackend, runtimeTextBackends
export TextHinting, defaultTextHinting, textHinting, setTextHinting
export TextLcdLayout, textLcdLayout, setTextLcdLayout

export uimaths
export filltypes

import pkg/chroma
export chroma

const Utf8RuneIndexStride = 256

type
  TypefaceId* = distinct Hash
  FontId* = distinct Hash
  GlyphId* = distinct Hash
  FontGlyphId* = distinct uint32
  FontName* = distinct string

  FontCase* = enum
    NormalCase
    UpperCase
    LowerCase
    TitleCase

  GlyphOrigin* = enum
    GlyphTopLeft
    GlyphBaseline

  GlyphFont* = object
    fontId*: FontId
    size*: float32 ## Font size in pixels.
    lineHeight*: float32
    descentAdj*: float32
    underline*: bool
    strikethrough*: bool
      ## The line height in pixels or autoLineHeight for the font's default line height.

  FontFeature* = object
    tag*: string ## OpenType feature tag, for example "liga" or "kern".
    value*: uint32 ## Feature value. Most boolean features use 0 or 1.
    start*: uint32 ## Inclusive glyph-range start for the feature.
    ending*: uint32 ## Exclusive glyph-range end for the feature.

  FontVariation* = object
    tag*: string ## OpenType variation axis tag, for example "wght" or "wdth".
    value*: float32 ## Axis coordinate in the font's design-space units.

  FigFont* = object
    typefaceId*: TypefaceId
    size*: float32 = 12.0'f32 ## Font size in pixels.
    lineHeight*: float32 ## The line height in pixels
    lineHeightDefault*: float32
    fontCase*: FontCase
    underline*: bool ## Apply an underline.
    strikethrough*: bool ## Apply a strikethrough.
    noKerningAdjustments*: bool ## Optionally disable kerning pair adjustments
    fallbackTypefaceIds*: seq[TypefaceId] ## Ordered font fallback chain.
    language*: string ## Optional BCP 47 language used while shaping.
    features*: seq[FontFeature] ## OpenType features applied while shaping.
    variations*: seq[FontVariation] ## OpenType variable-axis coordinates.

  FontStyle* = object
    font*: FigFont
    color*: Fill
    paragraph*: ParagraphStyle

  TextStyleId* = distinct uint32

  StyledTextRun* = object
    ## Source range and compact style-table index for one borrowed text run.
    byteStart*: uint32
    byteEnd*: uint32
    runeStart*: uint32
    runeEnd*: uint32
    styleId*: TextStyleId

  ArrangedGlyph* = object
    rasterBackend*: GlyphRasterBackend ## Rasterizer retained across backend switches.
    fontId*: FontId
    glyphId*: FontGlyphId
    cluster*: uint32
    source*: GlyphSourceRange
    rune*: Rune ## Cheap first/source rune for compatibility and diagnostics.
    isWhitespace*: bool
    hinting*: TextHinting = defaultTextHinting ## Hinting used by the HarfNim rasterizer.
    lightHinted*: bool ## The Light hinter grid-fitted the glyph at the layout scale.
    pos*: Vec2
    advance*: Vec2
    offset*: Vec2
    imageOffset*: Vec2 ## Offset from baseline top-left to the raster image origin.
    rect*: Rect

proc `==`*(a, b: FontId): bool {.borrow.}

proc `==`*(a, b: FontGlyphId): bool {.borrow.}

include ./packedglyphs

type
  Utf8RunesData = object
    text: string
    runeLength: uint32
    runeByteOffsets: seq[uint32]

  Utf8Runes* = object
    ## UTF-8 text with rune indexing backed by sparse byte checkpoints.
    ##
    ## Layout code keeps positions in runes, but storing a UTF-32-sized value
    ## for every source or display rune wastes substantial memory for ordinary
    ## document text. Checkpoints bound indexed reads without retaining a
    ## decoded copy of the full string. The immutable buffer lives in an
    ## atomically refcounted `Box`, so copies share it and may cross threads.
    ## A default value is empty and reports `isNil`.
    data: Box[Utf8RunesData]

  ArrangementRunes = Utf8Runes

type
  FigTextLayout* = TextLayout[ArrangedGlyph, Utf8Runes, Vec2, Rect]
    ## Shared geometry and source storage specialized for FigDraw glyphs.

  GlyphBuffer* = object
    ## Indexed glyph records. An expanded builder and a packed snapshot have
    ## the same read interface. Only the builder has editable glyphs.
    layout: FigTextLayout
    packed: Box[PackedGlyphs]

  GlyphArrangementData* = object
    ## Glyph and span storage shared between copies of a `GlyphArrangement`.
    records: GlyphBuffer
    spans*: seq[Slice[int]] ## The (start, stop) of the spans in the text.
    fonts*: seq[GlyphFont] ## The font for each span.
    spanColors*: seq[Fill] ## The fill for each span.

  ArrangedGlyphs* = object
    ## A read-only snapshot that keeps the immutable owner alive when saved
    ## or captured by an iterator. Copying it only increments a reference count.
    storage: Box[GlyphArrangementData]

  GlyphArrangement* = object
    ## Views retain immutable complete layouts; owners never retain their views.
    ##
    ## Glyph, rune and span storage is boxed: copying an arrangement costs a
    ## refcount increment, and the field accessors copy the storage only when
    ## a shared arrangement is written through a `var`.
    records: ArrangedGlyphs
    shared*: Box[GlyphArrangement] ## Immutable owner for a glyph-range view.
    viewGlyphStart*: uint32 ## Inclusive glyph offset in `shared`.
    viewGlyphEnd*: uint32 ## Exclusive glyph offset in `shared`.
    contentHash*: Hash

  TextCaretAffinity* = enum
    CaretLeading
    CaretInside
    CaretTrailing

  TextCaretPosition* = object
    sourceRune*: int ## Source insertion index in `GlyphArrangement.sourceRunes`.
    glyphIndex*: int ## Visual glyph index that produced this caret position.
    lineIndex*: int
    affinity*: TextCaretAffinity
    pos*: Vec2 ## Local caret top position.
    rect*: Rect ## Local caret rectangle.

  SelectionSourceKind = enum
    sskRunes
    sskBytes

let
  # Plain globals, not threadvars: they are never written, and reading a
  # threadvar costs a thread-local lookup on every empty read.
  emptyUtf8RunesData = Utf8RunesData()
  emptyGlyphArrangementData = GlyphArrangementData()

func rdata(runes: Utf8Runes): lent Utf8RunesData {.inline.} =
  # `unsafeGet` after the empty check: `[]` can raise, which makes every
  # caller fetch the thread-local error flag under `--exceptions:goto`.
  if runes.data.isEmpty:
    {.cast(gcsafe), cast(noSideEffect).}:
      return emptyUtf8RunesData
  runes.data.unsafeGet()

template utf8(runes: Utf8Runes): string =
  ## The UTF-8 bytes; empty for a default value.
  runes.rdata.text

template checkpoints(runes: Utf8Runes): seq[uint32] =
  ## Byte offsets of every rune checkpoint; empty for a default value.
  runes.rdata.runeByteOffsets

template runeCount(runes: Utf8Runes): int =
  ## Number of runes; zero for a default value.
  int(runes.rdata.runeLength)

func glyphData*(arrangement: GlyphArrangement): lent GlyphArrangementData {.inline.} =
  ## Borrows the shared glyph storage; an empty arrangement reads as empty.
  if arrangement.records.storage.isEmpty:
    {.cast(gcsafe), cast(noSideEffect).}:
      return emptyGlyphArrangementData
  arrangement.records.storage.unsafeGet()

proc edit*(arrangement: var GlyphArrangement): var GlyphArrangementData {.inline.} =
  ## Copy-on-write access for in-place changes, such as
  ## `arrangement.edit().spans.add span`. Copies the storage first when other
  ## arrangements share it. Field getters never copy; they are read-only.
  arrangement.records.storage.mget()

func sameGlyphStorage*(a, b: GlyphArrangement): bool {.inline.} =
  ## True when both arrangements share one storage snapshot. O(1).
  a.records.storage.sameBox(b.records.storage)

proc initGlyphArrangement*(
    textLayout: sink FigTextLayout = FigTextLayout(),
    spans: sink seq[Slice[int]] = @[],
    fonts: sink seq[GlyphFont] = @[],
    spanColors: sink seq[Fill] = @[],
    contentHash = Hash(0),
): GlyphArrangement =
  ## Builds a complete arrangement that owns its glyph storage.
  GlyphArrangement(
    records: ArrangedGlyphs(
      storage: box(
        GlyphArrangementData(
          records: GlyphBuffer(layout: textLayout),
          spans: spans,
          fonts: fonts,
          spanColors: spanColors,
        )
      )
    ),
    contentHash: contentHash,
  )

func arrangedGlyphs*(data: GlyphArrangementData): lent GlyphBuffer {.inline.} =
  data.records

func arrangedGlyphs*(arrangement: GlyphArrangement): lent ArrangedGlyphs {.inline.} =
  ## Records of a complete layout. Read glyph-range views with arrangedGlyph().
  arrangement.records

type ReadableGlyphs = ArrangedGlyphs | GlyphBuffer

func buffer(glyphs: ArrangedGlyphs): lent GlyphBuffer {.inline.} =
  if glyphs.storage.isEmpty:
    {.cast(gcsafe), cast(noSideEffect).}:
      return emptyGlyphArrangementData.records
  glyphs.storage.unsafeGet().records

func len*(glyphs: GlyphBuffer): int {.inline.} =
  if glyphs.packed.isEmpty:
    glyphs.layout.arrangedGlyphs.len
  else:
    glyphs.packed.unsafeGet().entries.len

func len*(glyphs: ArrangedGlyphs): int {.inline.} =
  glyphs.buffer.len

func capacity*(glyphs: GlyphBuffer): int {.inline.} =
  ## Slots in the record array. Use arrangedGlyphStorageBytes for allocation size.
  if glyphs.packed.isEmpty:
    glyphs.layout.arrangedGlyphs.capacity
  else:
    glyphs.packed.unsafeGet().entries.capacity

func capacity*(glyphs: ArrangedGlyphs): int {.inline.} =
  glyphs.buffer.capacity

proc arrangedGlyphStorageBytes*(arrangement: GlyphArrangement): int =
  ## Requested allocation bytes for this owner's arranged glyph storage.
  ## Includes array capacities and payload headers, excluding allocator rounding.
  ## Range views and legacy layouts have no glyph record storage of their own.
  let glyphs = addr arrangement.glyphData().records
  if glyphs.packed.isEmpty:
    glyphs.layout.arrangedGlyphs.seqStorageBytes()
  else:
    glyphs.packed.unsafeGet().storageBytes()

func low*(glyphs: ReadableGlyphs): int {.inline.} =
  0

func high*(glyphs: ReadableGlyphs): int {.inline.} =
  glyphs.len - 1

func `[]`*(glyphs: GlyphBuffer, index: int): ArrangedGlyph {.inline.} =
  if glyphs.packed.isEmpty:
    glyphs.layout.arrangedGlyphs[index]
  else:
    glyphs.packed.unsafeGet().packedGlyphAt(index)

func `[]`*(glyphs: ArrangedGlyphs, index: int): ArrangedGlyph {.inline.} =
  glyphs.buffer[index]

func `[]`*(glyphs: ArrangedGlyphs, index: BackwardsIndex): ArrangedGlyph {.inline.} =
  glyphs[glyphs.len - int(index)]

func `[]`*(glyphs: GlyphBuffer, index: BackwardsIndex): ArrangedGlyph {.inline.} =
  glyphs[glyphs.len - int(index)]

iterator pairs*(glyphs: ArrangedGlyphs): (int, ArrangedGlyph) =
  for i in 0 ..< glyphs.len:
    yield (i, glyphs[i])

iterator pairs*(glyphs: GlyphBuffer): (int, ArrangedGlyph) =
  for i in 0 ..< glyphs.len:
    yield (i, glyphs[i])

iterator items*(glyphs: ArrangedGlyphs): ArrangedGlyph =
  for _, glyph in glyphs:
    yield glyph

iterator items*(glyphs: GlyphBuffer): ArrangedGlyph =
  for _, glyph in glyphs:
    yield glyph

func `[]`*[A, B: int | BackwardsIndex](
    glyphs: ReadableGlyphs, bounds: HSlice[A, B]
): seq[ArrangedGlyph] =
  let
    first = (when A is BackwardsIndex: glyphs.len - int(bounds.a)
    else: bounds.a)
    last = (when B is BackwardsIndex: glyphs.len - int(bounds.b)
    else: bounds.b)
  result = newSeq[ArrangedGlyph](max(0, last - first + 1))
  for i in 0 ..< result.len:
    result[i] = glyphs[first + i]

func `@`*(glyphs: ReadableGlyphs): seq[ArrangedGlyph] =
  ## Materializes an editable sequence.
  result = newSeq[ArrangedGlyph](glyphs.len)
  for i, glyph in glyphs:
    result[i] = glyph

func `==`*(a, b: ArrangedGlyphs): bool =
  if not a.buffer.packed.isEmpty and a.buffer.packed.sameBox(b.buffer.packed):
    return true
  if a.len != b.len:
    return false
  for i, glyph in a:
    if glyph != b[i]:
      return false
  true

func `==`*(a: ArrangedGlyphs, b: openArray[ArrangedGlyph]): bool =
  if a.len != b.len:
    return false
  for i, glyph in a:
    if glyph != b[i]:
      return false
  true

func `==`*(a: openArray[ArrangedGlyph], b: ArrangedGlyphs): bool =
  b == a

func expandGlyphs(packed: PackedGlyphs): seq[ArrangedGlyph] =
  result = newSeq[ArrangedGlyph](packed.entries.len)
  for i in 0 ..< result.len:
    result[i] = packed.packedGlyphAt(i)

func textLayout*(data: GlyphArrangementData): FigTextLayout =
  ## Materializes the expanded interchange format for a packed snapshot.
  result = data.records.layout
  if not data.records.packed.isEmpty:
    result.arrangedGlyphs = expandGlyphs(data.records.packed.unsafeGet())

proc textLayout*(data: var GlyphArrangementData): var FigTextLayout {.inline.} =
  ## Editing the full layout expands glyphs in this copy only.
  if not data.records.packed.isEmpty:
    data.records.layout.arrangedGlyphs = expandGlyphs(data.records.packed.unsafeGet())
    reset(data.records.packed)
  data.records.layout

template arrangedGlyphs*(data: var GlyphArrangementData): untyped =
  data.textLayout().arrangedGlyphs

func textLayout*(arrangement: GlyphArrangement): FigTextLayout =
  arrangement.glyphData().textLayout()

proc `textLayout=`*(arrangement: var GlyphArrangement, value: sink FigTextLayout) =
  let data = addr arrangement.edit()
  data.records.layout = value
  reset(data.records.packed)

proc `arrangedGlyphs=`*(
    arrangement: var GlyphArrangement, value: sink seq[ArrangedGlyph]
) =
  let data = addr arrangement.edit()
  data.records.layout.arrangedGlyphs = value
  reset(data.records.packed)

proc `arrangedGlyphs=`*(arrangement: var GlyphArrangement, value: ArrangedGlyphs) =
  # Preserve the target's geometry and spans. Frozen copies share their pool.
  if arrangement.records.storage.sameBox(value.storage):
    return
  let data = addr arrangement.edit().records
  data.layout.arrangedGlyphs = value.buffer.layout.arrangedGlyphs
  data.packed = value.buffer.packed

template layoutFields(data: GlyphArrangementData): untyped =
  data.records.layout

include ./textlayoutfields

template spans*(arrangement: GlyphArrangement): untyped =
  ## The (start, stop) of the spans in the text.
  arrangement.glyphData().spans

template `spans=`*(arrangement: var GlyphArrangement, value: untyped) =
  arrangement.edit().spans = value

template fonts*(arrangement: GlyphArrangement): untyped =
  ## The font for each span.
  arrangement.glyphData().fonts

template `fonts=`*(arrangement: var GlyphArrangement, value: untyped) =
  arrangement.edit().fonts = value

template spanColors*(arrangement: GlyphArrangement): untyped =
  ## The fill for each span.
  arrangement.glyphData().spanColors

template `spanColors=`*(arrangement: var GlyphArrangement, value: untyped) =
  arrangement.edit().spanColors = value

func utf8RuneWidth(text: string, byteOffset: int): int {.inline.} =
  if byteOffset < 0 or byteOffset >= text.len:
    return 0
  min(max(runeLenAt(text, byteOffset), 1), text.len - byteOffset)

proc rebuildRuneIndex(runes: var Utf8RunesData) =
  if uint64(runes.text.len) > uint64(high(uint32)):
    raise newException(ValueError, "UTF-8 rune storage exceeds 4 GiB")
  if isAsciiText(runes.text):
    runes.runeLength = uint32(runes.text.len)
    runes.runeByteOffsets = newSeq[uint32](runes.text.len div Utf8RuneIndexStride + 1)
    for index in 0 ..< runes.runeByteOffsets.len:
      runes.runeByteOffsets[index] = uint32(index * Utf8RuneIndexStride)
    return
  runes.runeByteOffsets = @[0'u32]
  var byteOffset = 0
  while byteOffset < runes.text.len:
    byteOffset += runes.text.utf8RuneWidth(byteOffset)
    inc runes.runeLength
    if runes.runeLength mod uint32(Utf8RuneIndexStride) == 0:
      runes.runeByteOffsets.add uint32(byteOffset)

proc initUtf8Runes*(text: sink string): Utf8Runes =
  ## Stores UTF-8 text while retaining efficient rune indexing.
  var data = Utf8RunesData(text: text)
  data.rebuildRuneIndex()
  Utf8Runes(data: box(move data))

proc initUtf8Runes*(runes: openArray[Rune]): Utf8Runes =
  ## Converts decoded runes to compact UTF-8 storage.
  var data = Utf8RunesData(text: newStringOfCap(runes.len))
  for rune in runes:
    data.text.add rune
  data.rebuildRuneIndex()
  Utf8Runes(data: box(move data))

func isNil*(runes: Utf8Runes): bool {.inline.} =
  ## True for default (empty) storage, which has no UTF-8 buffer.
  runes.data.isEmpty

proc utf8RunesFromText*(text: string): Utf8Runes =
  ## Creates UTF-8-backed storage without retaining the caller's string.
  var ownedText = newString(text.len)
  if text.len > 0:
    copyMem(ownedText[0].addr, text[0].unsafeAddr, text.len)
  initUtf8Runes(ownedText)

converter toUtf8Runes*(runes: seq[Rune]): Utf8Runes =
  ## Allows existing `GlyphArrangement` literals to keep accepting rune sequences.
  initUtf8Runes(runes)

func len*(runes: Utf8Runes): int {.inline.} =
  runes.runeCount

func isEmpty*(runes: Utf8Runes): bool {.inline.} =
  runes.len == 0

func stringValue*(runes: Utf8Runes): string =
  ## Returns the UTF-8 representation.
  runes.utf8

func bytes*(runes: Utf8Runes): lent string {.inline.} =
  ## Borrows the immutable UTF-8 bytes for the lifetime of `runes`; empty for
  ## a default value.
  runes.utf8

func byteLength*(runes: Utf8Runes): int {.inline.} =
  runes.utf8.len

func runeCheckpointCount*(runes: Utf8Runes): int {.inline.} =
  runes.checkpoints.len

proc toRunes*(runes: Utf8Runes): seq[Rune] =
  ## Materializes decoded runes for APIs that specifically require a sequence.
  runes.stringValue().toRunes()

converter toRuneSequence*(runes: Utf8Runes): seq[Rune] =
  ## Preserves compatibility with APIs that require `seq[Rune]`.
  runes.toRunes()

proc copyUtf8Runes*(runes: Utf8Runes): Utf8Runes =
  ## Returns a value sharing the same immutable buffer. Sharing is safe across
  ## threads because the buffer is atomically refcounted and never mutated.
  runes

proc byteOffsetForRune*(runes: Utf8Runes, index: int): int =
  if index < 0 or index > runes.len:
    raise newException(IndexDefect, "UTF-8 rune index out of bounds")
  if runes.len == runes.byteLength:
    return index

  let checkpoint = index div Utf8RuneIndexStride
  var
    runeIndex = checkpoint * Utf8RuneIndexStride
    byteOffset = int(runes.checkpoints[checkpoint])
  while runeIndex < index:
    byteOffset += runes.utf8.utf8RuneWidth(byteOffset)
    inc runeIndex
  byteOffset

proc runeIndexAtOrBeforeByte*(runes: Utf8Runes, byteOffset: int): int =
  ## Returns the rune containing this byte, or the rune at a byte boundary.
  if byteOffset < 0 or byteOffset > runes.byteLength:
    raise newException(IndexDefect, "UTF-8 byte index out of bounds")
  if runes.len == runes.byteLength:
    return byteOffset
  var
    lo = 0
    hi = runes.checkpoints.len
  while lo + 1 < hi:
    let mid = (lo + hi) div 2
    if int(runes.checkpoints[mid]) <= byteOffset:
      lo = mid
    else:
      hi = mid
  result = lo * Utf8RuneIndexStride
  var currentByte = int(runes.checkpoints[lo])
  while currentByte < byteOffset and result < runes.len:
    let nextByte = currentByte + runes.utf8.utf8RuneWidth(currentByte)
    if nextByte > byteOffset:
      break
    currentByte = nextByte
    inc result

proc runeIndexAtOrAfterByte*(runes: Utf8Runes, byteOffset: int): int =
  ## Returns the next rune when the byte is inside a UTF-8 sequence.
  result = runes.runeIndexAtOrBeforeByte(byteOffset)
  if runes.byteOffsetForRune(result) < byteOffset:
    inc result

proc byteRangeForRune*(runes: Utf8Runes, index: int): tuple[start, stop: int] =
  ## Returns the UTF-8 byte range for one rune.
  if index < 0 or index >= runes.len:
    raise newException(IndexDefect, "UTF-8 rune index out of bounds")
  result.start = runes.byteOffsetForRune(index)
  result.stop = runes.byteOffsetForRune(index + 1)

proc `[]`*(runes: Utf8Runes, index: int): Rune =
  if index < 0 or index >= runes.len:
    raise newException(IndexDefect, "UTF-8 rune index out of bounds")
  let byteOffset = runes.byteOffsetForRune(index)
  runes.utf8.runeAt(byteOffset)

proc `[]`*(runes: Utf8Runes, slice: Slice[int]): Utf8Runes =
  let
    start = max(0, min(slice.a, runes.len))
    requestedStop =
      if slice.b == high(int):
        runes.len
      else:
        slice.b + 1
    stop = max(start, min(requestedStop, runes.len))
    startByte = runes.byteOffsetForRune(start)
    stopByte = runes.byteOffsetForRune(stop)
  if startByte == stopByte:
    return initUtf8Runes("")
  initUtf8Runes(runes.utf8[startByte ..< stopByte])

iterator items*(runes: Utf8Runes): Rune =
  ## Iterates decoded runes without materializing a `seq[Rune]`.
  # Borrow the bytes: `for rune in runes.utf8.runes` copies the whole string.
  # `owner` keeps the storage alive if the loop body replaces `runes`.
  let
    owner = runes
    text = addr owner.utf8
  var offset = 0
  while offset < text[].len:
    var rune: Rune
    fastRuneAt(text[], offset, rune, true)
    yield rune

iterator pairs*(runes: Utf8Runes): tuple[index: int, value: Rune] =
  var index = 0
  for rune in runes.items:
    yield (index, rune)
    inc index

func `==`*(a, b: Utf8Runes): bool {.inline.} =
  if a.isNil or b.isNil:
    a.len == b.len
  else:
    a.utf8 == b.utf8

func `==`*(a: Utf8Runes, b: openArray[Rune]): bool =
  if a.len != b.len:
    return false
  for index, rune in b:
    if a[index] != rune:
      return false
  true

func `==`*(a: openArray[Rune], b: Utf8Runes): bool =
  b == a

func utf8RunesEqual*(a, b: Utf8Runes): bool =
  a == b

func sameUtf8Runes*(a, b: Utf8Runes): bool {.inline.} =
  ## Checks buffer identity; `==` compares UTF-8 contents instead.
  if a.isNil or b.isNil:
    return a.isNil and b.isNil
  unsafeAddr(a.rdata()) == unsafeAddr(b.rdata())

func utf8RunesEqualRunes*(a: Utf8Runes, b: openArray[Rune]): bool =
  a == b

proc initArrangementRunes*(text: sink string): ArrangementRunes =
  ## Creates storage suitable for `GlyphArrangement` rune fields.
  initUtf8Runes(text)

proc initArrangementRunes*(runes: openArray[Rune]): ArrangementRunes =
  ## Creates storage suitable for `GlyphArrangement` rune fields.
  initUtf8Runes(runes)

proc shareGlyphArrangement*(layout: sink GlyphArrangement): Box[GlyphArrangement] =
  ## Freeze one complete layout for read-only sharing across render threads.
  ## Glyph and UTF-8 storage is atomically refcounted and copy-on-write, so
  ## the caller may keep using its own copy without affecting the frozen one.
  var owned = move layout
  if not owned.shared.isEmpty:
    raise newException(ValueError, "cannot freeze a glyph-range view")
  let data = addr owned.glyphData()
  if data.records.packed.isEmpty and data.records.layout.arrangedGlyphs.len > 0:
    let
      raw = addr data.records.layout
      packed = packGlyphs(raw.arrangedGlyphs)
    if not packed.isEmpty:
      # An alias may still own the builder. Keep just the retained fields,
      # avoiding a copy-on-write clone of all three large geometry arrays.
      owned.records.storage = box(
        GlyphArrangementData(
          records: GlyphBuffer(
            layout: FigTextLayout(
              lines: raw.lines,
              sourceRunes: raw.sourceRunes,
              runes: raw.runes,
              maxSize: raw.maxSize,
              minSize: raw.minSize,
              bounding: raw.bounding,
            ),
            packed: packed,
          ),
          spans: data.spans,
          fonts: data.fonts,
          spanColors: data.spanColors,
        )
      )
    elif raw.positions.len > 0 or raw.selectionRects.len > 0:
      let writable = addr owned.edit().records.layout
      reset(writable.positions)
      reset(writable.selectionRects)
  box(move owned)

func glyphCount*(arrangement: GlyphArrangement): int

proc glyphArrangementView*(
    owner: Box[GlyphArrangement], glyphRange: Slice[int]
): GlyphArrangement =
  ## Borrows an inclusive glyph range from a complete arrangement.
  ## Legacy layouts without arranged glyph records use owned slices.
  template layout(): untyped =
    owner.unsafeGet()

  if owner.isEmpty or not layout.shared.isEmpty or glyphRange.a < 0 or
      glyphRange.b < glyphRange.a or glyphRange.b >= layout.glyphCount() or
      glyphRange.b >= high(uint32).int:
    raise newException(ValueError, "invalid glyph arrangement view range")
  let count = glyphRange.b - glyphRange.a + 1
  result.lines = @[0 .. count - 1]
  result.maxSize = layout.maxSize
  result.minSize = layout.minSize
  result.bounding = layout.bounding
  if layout.arrangedGlyphs.len > 0:
    result.shared = owner
    result.viewGlyphStart = glyphRange.a.uint32
    result.viewGlyphEnd = (glyphRange.b + 1).uint32
  else:
    # Legacy layouts without ArrangedGlyph records retain the owned slice path.
    result.runes = layout.runes[glyphRange]
    result.positions = layout.positions[glyphRange]
    result.selectionRects = layout.selectionRects[glyphRange]
  # Index the spans: iterating a boxed field copies it.
  for spanIndex in 0 ..< layout.spans.len:
    let span = layout.spans[spanIndex]
    let first = max(span.a, glyphRange.a)
    let last = min(span.b, glyphRange.b)
    if first <= last:
      result.edit().spans.add first - glyphRange.a .. last - glyphRange.a
      result.edit().fonts.add layout.fonts[spanIndex]
      if spanIndex < layout.spanColors.len:
        result.edit().spanColors.add layout.spanColors[spanIndex]

proc selectedTextBackend*(): TextBackendKind =
  ## Backend selected for new layouts on the calling thread.
  currentTextBackend()

proc textBackend*(): string =
  ## Backend selected for new layouts on the calling thread.
  case selectedTextBackend()
  of TextBackendKind.Pixie: "pixie"
  of TextBackendKind.Harfbuzzy: "harfbuzzy"
  of TextBackendKind.Hybrid: "hybrid"
  of TextBackendKind.Uirelays: "uirelays"
  of TextBackendKind.Harfnim: "harfnim"

proc textBackendFeatures*(): seq[string] =
  ## Capabilities of the calling thread's selected text backend.
  case selectedTextBackend()
  of TextBackendKind.Pixie:
    @["pixie-typesetting", "pixie-rasterization"]
  of TextBackendKind.Harfbuzzy:
    @[
      "harfbuzz-shaping", "glyph-id-rasterization", "bidirectional-text",
      "font-fallback", "opentype-features", "font-variations",
    ]
  of TextBackendKind.Hybrid:
    @[
      "harfbuzz-shaping", "pixie-rasterization", "bidirectional-text", "font-fallback",
      "opentype-features", "font-variations",
    ]
  of TextBackendKind.Uirelays:
    @["platform-measurement", "platform-rasterization"]
  of TextBackendKind.Harfnim:
    @[
      "harfnim-shaping", "glyph-id-rasterization", "bidirectional-text",
      "font-fallback", "opentype-features", "font-variations",
    ]

func supportedFontFileExtensions*(): seq[string] =
  ## Typeface file extensions accepted by FigDraw's font loader.
  @[".ttf", ".otf", ".ttc", ".svg", ".otc"]

proc hash*(id: TypefaceId): Hash {.borrow.}
proc `==`*(a, b: TypefaceId): bool {.borrow.}

proc hash*(id: FontId): Hash {.borrow.}

proc hash*(id: GlyphId): Hash {.borrow.}
proc `==`*(a, b: GlyphId): bool {.borrow.}

proc hash*(id: FontGlyphId): Hash {.borrow.}
proc `$`*(id: FontGlyphId): string {.borrow.}

proc hash*(name: FontName): Hash {.borrow.}
proc `==`*(a, b: FontName): bool {.borrow.}
proc `$`*(name: FontName): string {.borrow.}

func fontFeature*(
    tag: string, value = 1'u32, start = 0'u32, ending = uint32.high
): FontFeature =
  ## Creates an OpenType feature setting for Harfbuzz-backed shaping.
  FontFeature(tag: tag, value: value, start: start, ending: ending)

func fontVariation*(tag: string, value: float32): FontVariation =
  ## Creates an OpenType variable-axis coordinate for Harfbuzz-backed fonts.
  FontVariation(tag: tag, value: value)

proc hash*(feature: FontFeature): Hash =
  hash((feature.tag, feature.value, feature.start, feature.ending))

proc hash*(variation: FontVariation): Hash =
  hash((variation.tag, variation.value))

func syntheticFontGlyphId*(fontId: FontId, rune: Rune): FontGlyphId {.inline.} =
  ## Returns the Pixie-compatible synthetic glyph id for a source rune.
  ## The id is interpreted together with fontId by render/cache code.
  discard fontId
  FontGlyphId(rune.uint32)

func ownerGlyphData(
    arrangement: GlyphArrangement
): lent GlyphArrangementData {.inline.} =
  # Nim 2.2 can lower an if-expression returning lent data to a borrow of
  # a temporary copy. Return each borrow directly from its owner.
  if arrangement.shared.isEmpty:
    return arrangement.glyphData()
  arrangement.shared.unsafeGet().glyphData()

func ownerGlyphIndex(arrangement: GlyphArrangement, index: int): int {.inline.} =
  if arrangement.shared.isEmpty:
    index
  else:
    int(arrangement.viewGlyphStart) + index

func arrangedGlyph*(
    arrangement: GlyphArrangement, glyphIndex: int
): ArrangedGlyph {.inline.} =
  ## Return a glyph from a complete layout or a shared range view.
  arrangement.ownerGlyphData().records[arrangement.ownerGlyphIndex(glyphIndex)]

func isGlyphView*(arrangement: GlyphArrangement): bool =
  not arrangement.shared.isEmpty

func displayRune*(arrangement: GlyphArrangement, glyphIndex: int): Rune =
  if arrangement.shared.isEmpty:
    arrangement.runes[glyphIndex]
  else:
    arrangement.shared.unsafeGet().runes[int(arrangement.viewGlyphStart) + glyphIndex]

func glyphSource(
  arrangement: GlyphArrangement, glyphIndex: int
): GlyphSourceRange {.inline.}

func sourceRune*(arrangement: GlyphArrangement, glyphIndex: int): Rune {.inline.} =
  ## Returns the cheap representative source rune for a glyph.
  if arrangement.shared.isEmpty and arrangement.arrangedGlyphs.len == 0:
    arrangement.runes[glyphIndex]
  else:
    arrangement.arrangedGlyph(glyphIndex).rune

func sourceRuneRange*(
    arrangement: GlyphArrangement, glyphIndex: int
): Slice[int] {.inline.} =
  ## Returns the inclusive source-rune range for a glyph.
  let source = arrangement.glyphSource(glyphIndex)
  result = source.runeStart .. source.runeEnd - 1

iterator sourceRunes*(arrangement: GlyphArrangement, glyphIndex: int): Rune =
  ## Iterates the source runes mapped to a glyph.
  let sourceRange = arrangement.sourceRuneRange(glyphIndex)
  if sourceRange.a <= sourceRange.b:
    if not arrangement.shared.isEmpty:
      for i in sourceRange:
        yield arrangement.shared.unsafeGet().sourceRunes[i]
    elif arrangement.sourceRunes.len > 0:
      for i in sourceRange:
        yield arrangement.sourceRunes[i]
    else:
      for i in sourceRange:
        yield arrangement.runes[i]

func sourceIntersects(
    source: GlyphSourceRange, runeStart, runeEnd: int
): bool {.inline.} =
  source.runeStart < runeEnd and runeStart < source.runeEnd

func byteSourceIntersects(
    source: GlyphSourceRange, byteStart, byteEnd: int
): bool {.inline.} =
  source.byteStart < byteEnd and byteStart < source.byteEnd

func glyphSource(
    arrangement: GlyphArrangement, glyphIndex: int
): GlyphSourceRange {.inline.} =
  let
    data = addr arrangement.ownerGlyphData()
    index = arrangement.ownerGlyphIndex(glyphIndex)
  if not data.records.packed.isEmpty:
    data.records.packed.unsafeGet().packedSourceAt(index)
  elif data.records.layout.arrangedGlyphs.len > 0:
    data.records.layout.arrangedGlyphs[index].source
  else:
    GlyphSourceRange(
      runeStart: glyphIndex,
      runeEnd: glyphIndex + 1,
      byteStart: glyphIndex,
      byteEnd: glyphIndex + 1,
    )

func glyphRangeFor*(
    arrangement: GlyphArrangement, sourceRange: Slice[int]
): Slice[int] =
  ## Returns the inclusive glyph range touching an inclusive source-rune range.
  ## Returns `0 .. -1` when no glyph intersects the source range.
  if sourceRange.a > sourceRange.b:
    return 0 .. -1

  let
    runeStart = max(sourceRange.a, 0)
    runeEnd = sourceRange.b + 1
    glyphCount = arrangement.glyphCount()

  result = 0 .. -1
  for glyphIndex in 0 ..< glyphCount:
    if arrangement.glyphSource(glyphIndex).sourceIntersects(runeStart, runeEnd):
      if result.a > result.b:
        result = glyphIndex .. glyphIndex
      else:
        result.b = glyphIndex

func glyphRangeForRawBytes*(
    arrangement: GlyphArrangement, byteRange: Slice[int]
): Slice[int] =
  ## Returns the inclusive glyph range touching an inclusive raw source-byte range.
  ## Returns `0 .. -1` when no glyph intersects the source range.
  if byteRange.a > byteRange.b:
    return 0 .. -1

  let
    byteStart = max(byteRange.a, 0)
    byteEnd = byteRange.b + 1
    glyphCount = arrangement.glyphCount()

  result = 0 .. -1
  for glyphIndex in 0 ..< glyphCount:
    if arrangement.glyphSource(glyphIndex).byteSourceIntersects(byteStart, byteEnd):
      if result.a > result.b:
        result = glyphIndex .. glyphIndex
      else:
        result.b = glyphIndex

func glyphCount*(arrangement: GlyphArrangement): int =
  ## Returns the number of visual glyphs in the arrangement.
  if not arrangement.shared.isEmpty:
    int(arrangement.viewGlyphEnd - arrangement.viewGlyphStart)
  elif arrangement.arrangedGlyphs.len > 0:
    arrangement.arrangedGlyphs.len
  else:
    arrangement.runes.len

func rectForGlyph(arrangement: GlyphArrangement, glyphIndex: int): Rect {.inline.} =
  let
    data = addr arrangement.ownerGlyphData()
    index = arrangement.ownerGlyphIndex(glyphIndex)
  if not data.records.packed.isEmpty:
    data.records.packed.unsafeGet().packedRectAt(index)
  elif data.records.layout.arrangedGlyphs.len > 0:
    data.records.layout.arrangedGlyphs[index].rect
  else:
    data.records.layout.selectionRects[index]

func glyphSourceRange*(
    arrangement: GlyphArrangement, glyphIndex: int
): GlyphSourceRange =
  ## Returns the source byte/rune range that produced a visual glyph.
  if glyphIndex < 0 or glyphIndex >= arrangement.glyphCount():
    return
  arrangement.glyphSource(glyphIndex)

func glyphRect*(arrangement: GlyphArrangement, glyphIndex: int): Rect =
  ## Returns the local visual glyph rectangle, or an empty rectangle when out of range.
  if glyphIndex < 0 or glyphIndex >= arrangement.glyphCount():
    return rect(0, 0, 0, 0)
  arrangement.rectForGlyph(glyphIndex)

func glyphFont*(arrangement: GlyphArrangement, glyphIndex: int): GlyphFont =
  ## Returns the font metrics associated with a visual glyph.
  let data = addr arrangement.glyphData()
  # Index the spans: `for` over a boxed field copies the whole seq per call.
  for fontIndex in 0 ..< min(data[].spans.len, data[].fonts.len):
    if glyphIndex in data[].spans[fontIndex]:
      return data[].fonts[fontIndex]
  if data[].fonts.len > 0:
    data[].fonts[0]
  else:
    GlyphFont()

func sourceIntersectsSelection(
    source: GlyphSourceRange,
    selectionStart, selectionEnd: int,
    sourceKind: SelectionSourceKind,
): bool {.inline.} =
  case sourceKind
  of sskRunes:
    source.sourceIntersects(selectionStart, selectionEnd)
  of sskBytes:
    source.byteSourceIntersects(selectionStart, selectionEnd)

func normalizedGlyphLine(arrangement: GlyphArrangement, line: Slice[int]): Slice[int] =
  let glyphCount = arrangement.glyphCount()
  if glyphCount == 0:
    return 0 .. -1

  result = max(line.a, 0) .. min(line.b, glyphCount - 1)
  if result.a > result.b:
    result = 0 .. -1

func selectionLineBox(arrangement: GlyphArrangement, line: Slice[int]): Rect =
  var
    foundGlyph = false
    minY = float32.high
    maxY = -float32.high

  for glyphIndex in line:
    let glyphRect = arrangement.rectForGlyph(glyphIndex)
    minY = min(minY, glyphRect.y)
    maxY = max(maxY, glyphRect.y + glyphRect.h)
    foundGlyph = true

  if foundGlyph:
    result = rect(0, minY, 0, max(maxY - minY, 0.0'f32))
  else:
    result = rect(0, 0, 0, 0)

func lineForGlyph(arrangement: GlyphArrangement, glyphIndex: int): Slice[int] =
  let data = addr arrangement.glyphData()
  for lineIndex in 0 ..< data[].lines.len:
    let line = data[].lines[lineIndex]
    if glyphIndex >= line.a and glyphIndex <= line.b:
      return line
  0 .. arrangement.glyphCount() - 1

func lineIndexForGlyph(arrangement: GlyphArrangement, glyphIndex: int): int =
  let data = addr arrangement.glyphData()
  for lineIndex in 0 ..< data[].lines.len:
    let line = data[].lines[lineIndex]
    if glyphIndex >= line.a and glyphIndex <= line.b:
      return lineIndex
  0

func glyphLineIndex*(arrangement: GlyphArrangement, glyphIndex: int): int =
  ## Returns the visual line index for a glyph, or `-1` when out of range.
  if glyphIndex < 0 or glyphIndex >= arrangement.glyphCount():
    return -1
  arrangement.lineIndexForGlyph(glyphIndex)

func glyphLineRange*(arrangement: GlyphArrangement, glyphIndex: int): Slice[int] =
  ## Returns the normalized visual glyph range for the line containing a glyph.
  if glyphIndex < 0 or glyphIndex >= arrangement.glyphCount():
    return 0 .. -1
  arrangement.normalizedGlyphLine(arrangement.lineForGlyph(glyphIndex))

func lineGlyphRanges*(arrangement: GlyphArrangement): seq[Slice[int]] =
  ## Returns normalized visual-line glyph ranges for this arrangement.
  let count = arrangement.glyphCount()
  if count == 0:
    return
  if arrangement.lines.len == 0:
    result.add 0 .. count - 1
    return

  let data = addr arrangement.glyphData()
  result = newSeqOfCap[Slice[int]](data[].lines.len)
  for lineIndex in 0 ..< data[].lines.len:
    let line = arrangement.normalizedGlyphLine(data[].lines[lineIndex])
    if line.a <= line.b:
      result.add line

func layoutContentSize*(arrangement: GlyphArrangement): Vec2 =
  ## Returns the content size implied by arranged glyph bounds and max size.
  vec2(
    max(arrangement.maxSize.x, arrangement.bounding.w),
    max(arrangement.maxSize.y, arrangement.bounding.h),
  )

func glyphAppearsRtl(arrangement: GlyphArrangement, glyphIndex: int): bool =
  let
    line = arrangement.lineForGlyph(glyphIndex)
    source = arrangement.glyphSource(glyphIndex)
  if glyphIndex > line.a:
    let prevSource = arrangement.glyphSource(glyphIndex - 1)
    if prevSource.runeStart > source.runeStart:
      return true
  if glyphIndex < line.b:
    let nextSource = arrangement.glyphSource(glyphIndex + 1)
    if nextSource.runeStart < source.runeStart:
      return true
  false

func sameSourceRange(a, b: GlyphSourceRange): bool {.inline.} =
  a.byteStart == b.byteStart and a.byteEnd == b.byteEnd and a.runeStart == b.runeStart and
    a.runeEnd == b.runeEnd

func clusterGlyphRangeForGlyph(
    arrangement: GlyphArrangement, glyphIndex: int
): Slice[int] =
  let
    line = arrangement.lineForGlyph(glyphIndex)
    source = arrangement.glyphSource(glyphIndex)

  result = glyphIndex .. glyphIndex
  while result.a > line.a and
      arrangement.glyphSource(result.a - 1).sameSourceRange(source):
    dec result.a
  while result.b < line.b and
      arrangement.glyphSource(result.b + 1).sameSourceRange(source):
    inc result.b

func clusterRectForGlyph(arrangement: GlyphArrangement, glyphIndex: int): Rect =
  let cluster = arrangement.clusterGlyphRangeForGlyph(glyphIndex)
  var
    minX = float32.high
    minY = float32.high
    maxX = -float32.high
    maxY = -float32.high
    foundGlyph = false

  for clusterGlyphIndex in cluster:
    let glyphRect = arrangement.rectForGlyph(clusterGlyphIndex)
    minX = min(minX, min(glyphRect.x, glyphRect.x + glyphRect.w))
    minY = min(minY, glyphRect.y)
    maxX = max(maxX, max(glyphRect.x, glyphRect.x + glyphRect.w))
    maxY = max(maxY, glyphRect.y + glyphRect.h)
    foundGlyph = true

  if foundGlyph:
    rect(minX, minY, maxX - minX, maxY - minY)
  else:
    arrangement.rectForGlyph(glyphIndex)

func glyphSelectionRectsForRange(
    arrangement: GlyphArrangement,
    sourceRange: Slice[int],
    sourceKind: SelectionSourceKind,
): seq[Rect] =
  if sourceRange.a > sourceRange.b:
    return

  let
    selectionStart = max(sourceRange.a, 0)
    selectionEnd = sourceRange.b + 1
  if selectionEnd <= selectionStart:
    return

  for glyphIndex in 0 ..< arrangement.glyphCount():
    let source = arrangement.glyphSource(glyphIndex)
    if source.sourceIntersectsSelection(selectionStart, selectionEnd, sourceKind):
      result.add arrangement.rectForGlyph(glyphIndex)

func glyphSelectionRectsFor*(
    arrangement: GlyphArrangement, sourceRange: Slice[int]
): seq[Rect] =
  ## Returns raw glyph rectangles for glyphs touching a source-rune range.
  glyphSelectionRectsForRange(arrangement, sourceRange, sskRunes)

func glyphSelectionRectsForRawBytes*(
    arrangement: GlyphArrangement, byteRange: Slice[int]
): seq[Rect] =
  ## Returns raw glyph rectangles for glyphs touching a raw source-byte range.
  glyphSelectionRectsForRange(arrangement, byteRange, sskBytes)

func sourceBounds(
    source: GlyphSourceRange, sourceKind: SelectionSourceKind
): tuple[start, ending: int] {.inline.} =
  case sourceKind
  of sskRunes:
    (source.runeStart, source.runeEnd)
  of sskBytes:
    (source.byteStart, source.byteEnd)

func selectedGlyphRectForRange(
    arrangement: GlyphArrangement,
    glyphIndex: int,
    selectionStart, selectionEnd: int,
    sourceKind: SelectionSourceKind,
): Rect =
  let
    source = arrangement.glyphSource(glyphIndex)
    bounds = source.sourceBounds(sourceKind)
    clippedStart = max(selectionStart, bounds.start)
    clippedEnd = min(selectionEnd, bounds.ending)
  if clippedEnd <= clippedStart or bounds.ending <= bounds.start:
    return rect(0, 0, 0, 0)

  let
    glyphRect = arrangement.clusterRectForGlyph(glyphIndex)
    minX = min(glyphRect.x, glyphRect.x + glyphRect.w)
    maxX = max(glyphRect.x, glyphRect.x + glyphRect.w)
    width = maxX - minX
    sourceLen = max(bounds.ending - bounds.start, 1).float32
    startT =
      max(0.0'f32, min((clippedStart - bounds.start).float32 / sourceLen, 1.0'f32))
    endT = max(0.0'f32, min((clippedEnd - bounds.start).float32 / sourceLen, 1.0'f32))
    rtl = arrangement.glyphAppearsRtl(glyphIndex)
    startX =
      if rtl:
        maxX - width * startT
      else:
        minX + width * startT
    endX =
      if rtl:
        maxX - width * endT
      else:
        minX + width * endT

  rect(min(startX, endX), glyphRect.y, abs(endX - startX), glyphRect.h)

func flushSelectionBand(bands: var seq[Rect], band: var Rect, bandActive: var bool) =
  if bandActive:
    bands.add band
    bandActive = false

func addGlyphToSelectionBand(
    band: var Rect, bandActive: var bool, lineBox, glyphRect: Rect
) =
  let
    glyphMinX = min(glyphRect.x, glyphRect.x + glyphRect.w)
    glyphMaxX = max(glyphRect.x, glyphRect.x + glyphRect.w)

  if bandActive:
    let
      bandMinX = min(band.x, glyphMinX)
      bandMaxX = max(band.x + band.w, glyphMaxX)
    band = rect(bandMinX, lineBox.y, bandMaxX - bandMinX, lineBox.h)
  else:
    band = rect(glyphMinX, lineBox.y, glyphMaxX - glyphMinX, lineBox.h)
    bandActive = true

func addSelectionBandsForLine(
    arrangement: GlyphArrangement,
    line: Slice[int],
    selectionStart, selectionEnd: int,
    sourceKind: SelectionSourceKind,
    bands: var seq[Rect],
) =
  let glyphLine = arrangement.normalizedGlyphLine(line)
  if glyphLine.a <= glyphLine.b:
    var
      lineBox, band: Rect
      haveLineBox, bandActive: bool

    for glyphIndex in glyphLine:
      let source = arrangement.glyphSource(glyphIndex)
      if source.sourceIntersectsSelection(selectionStart, selectionEnd, sourceKind):
        # Only decode line geometry for lines that actually intersect.
        if not haveLineBox:
          lineBox = arrangement.selectionLineBox(glyphLine)
          haveLineBox = true
        let selectionRect = arrangement.selectedGlyphRectForRange(
          glyphIndex, selectionStart, selectionEnd, sourceKind
        )
        band.addGlyphToSelectionBand(bandActive, lineBox, selectionRect)
      else:
        bands.flushSelectionBand(band, bandActive)

    bands.flushSelectionBand(band, bandActive)

func selectionBandsForRange(
    arrangement: GlyphArrangement,
    sourceRange: Slice[int],
    sourceKind: SelectionSourceKind,
): seq[Rect] =
  if sourceRange.a > sourceRange.b:
    return

  let
    selectionStart = max(sourceRange.a, 0)
    selectionEnd = sourceRange.b + 1
  if selectionEnd <= selectionStart:
    return

  if arrangement.lines.len > 0:
    for lineIndex in 0 ..< arrangement.lines.len:
      arrangement.addSelectionBandsForLine(
        arrangement.lines[lineIndex], selectionStart, selectionEnd, sourceKind, result
      )
  else:
    arrangement.addSelectionBandsForLine(
      0 .. arrangement.glyphCount() - 1,
      selectionStart,
      selectionEnd,
      sourceKind,
      result,
    )

func selectionBandsFor*(
    arrangement: GlyphArrangement, sourceRange: Slice[int]
): seq[Rect] =
  ## Returns merged visual selection bands for a source-rune range.
  selectionBandsForRange(arrangement, sourceRange, sskRunes)

func selectionBandsForRawBytes*(
    arrangement: GlyphArrangement, byteRange: Slice[int]
): seq[Rect] =
  ## Returns merged visual selection bands for a raw source-byte range.
  selectionBandsForRange(arrangement, byteRange, sskBytes)

func selectionRectsFor*(
    arrangement: GlyphArrangement, sourceRange: Slice[int]
): seq[Rect] =
  ## Returns merged visual selection bands for a source-rune range.
  ## Use `glyphSelectionRectsFor` for raw per-glyph rectangles.
  arrangement.selectionBandsFor(sourceRange)

func selectionRectsForRawBytes*(
    arrangement: GlyphArrangement, byteRange: Slice[int]
): seq[Rect] =
  ## Returns merged visual selection bands for a raw source-byte range.
  ## Use `glyphSelectionRectsForRawBytes` for raw per-glyph rectangles.
  arrangement.selectionBandsForRawBytes(byteRange)

func containsPoint(rect: Rect, point: Vec2): bool {.inline.} =
  point.x >= rect.x and point.y >= rect.y and point.x < rect.x + rect.w and
    point.y < rect.y + rect.h

func glyphIndexAt*(arrangement: GlyphArrangement, point: Vec2): int =
  ## Returns the glyph index at a local text-layout point, or `-1`.
  let
    records = addr arrangement.ownerGlyphData().records
    first = arrangement.ownerGlyphIndex(0)
    count = arrangement.glyphCount()
  if not records.packed.isEmpty:
    let packed = addr records.packed.unsafeGet()
    for i in first ..< first + count:
      let entry = packed.entries[i]
      if entry.templateId == ExceptionTemplate:
        if packed[].exceptionAt(entry).rect.containsPoint(point):
          return i - first
      else:
        # Test x before looking up the run. Most glyphs miss horizontally.
        let
          key = addr packed.templates[entry.templateId]
          x = key[].rectLeft(entry.x)
        if point.x >= x and point.x < x + cast[float32](key.rectW):
          let y = packed[].runAt(i).rectY
          if point.y >= y and point.y < y + cast[float32](key.rectH):
            return i - first
  else:
    for glyphIndex in 0 ..< count:
      if arrangement.rectForGlyph(glyphIndex).containsPoint(point):
        return glyphIndex
  -1

func sourceRuneRangeAt*(arrangement: GlyphArrangement, point: Vec2): Slice[int] =
  ## Returns the source-rune range at a local text-layout point, or `0 .. -1`.
  let glyphIndex = arrangement.glyphIndexAt(point)
  if glyphIndex < 0:
    return 0 .. -1
  arrangement.sourceRuneRange(glyphIndex)

func sourceRuneCount*(arrangement: GlyphArrangement): int =
  ## Returns the number of source runes represented by the arrangement.
  if not arrangement.shared.isEmpty:
    return arrangement.shared.unsafeGet().sourceRuneCount()
  if arrangement.sourceRunes.len > 0:
    arrangement.sourceRunes.len
  else:
    arrangement.runes.len

func caretX(glyphRect: Rect, rtl, sourceStart: bool): float32 {.inline.} =
  if sourceStart:
    if rtl:
      glyphRect.x + glyphRect.w
    else:
      glyphRect.x
  else:
    if rtl:
      glyphRect.x
    else:
      glyphRect.x + glyphRect.w

func sameCaret(a, b: TextCaretPosition): bool {.inline.} =
  a.sourceRune == b.sourceRune and a.lineIndex == b.lineIndex and
    abs(a.pos.x - b.pos.x) < 0.01'f32 and abs(a.pos.y - b.pos.y) < 0.01'f32

func addCaret(carets: var seq[TextCaretPosition], caret: TextCaretPosition) =
  for existing in carets:
    if existing.sameCaret(caret):
      return
  carets.add caret

func caretPositionsFor*(
    arrangement: GlyphArrangement, sourceRune: int
): seq[TextCaretPosition] =
  ## Returns visual caret positions for a source insertion index.
  ## Bidi boundaries can produce more than one visual position.
  let sourceCount = arrangement.sourceRuneCount()
  if sourceRune < 0 or sourceRune > sourceCount:
    return

  let glyphCount = arrangement.glyphCount()
  if glyphCount == 0:
    if sourceRune == 0:
      result.add TextCaretPosition(
        sourceRune: 0,
        glyphIndex: -1,
        lineIndex: 0,
        affinity: CaretInside,
        pos: vec2(0, 0),
        rect: rect(0, 0, 0, 0),
      )
    return

  for glyphIndex in 0 ..< glyphCount:
    let
      source = arrangement.glyphSource(glyphIndex)
      glyphRect = arrangement.clusterRectForGlyph(glyphIndex)
      rtl = arrangement.glyphAppearsRtl(glyphIndex)
      lineIndex = arrangement.lineIndexForGlyph(glyphIndex)

    if source.runeStart == sourceRune:
      let x = glyphRect.caretX(rtl, sourceStart = true)
      result.addCaret TextCaretPosition(
        sourceRune: sourceRune,
        glyphIndex: glyphIndex,
        lineIndex: lineIndex,
        affinity: CaretLeading,
        pos: vec2(x, glyphRect.y),
        rect: rect(x, glyphRect.y, 0, glyphRect.h),
      )

    if source.runeEnd == sourceRune:
      let x = glyphRect.caretX(rtl, sourceStart = false)
      result.addCaret TextCaretPosition(
        sourceRune: sourceRune,
        glyphIndex: glyphIndex,
        lineIndex: lineIndex,
        affinity: CaretTrailing,
        pos: vec2(x, glyphRect.y),
        rect: rect(x, glyphRect.y, 0, glyphRect.h),
      )

    if sourceRune > source.runeStart and sourceRune < source.runeEnd:
      let
        rangeLen = max(source.runeEnd - source.runeStart, 1)
        t = (sourceRune - source.runeStart).float32 / rangeLen.float32
        x =
          if rtl:
            glyphRect.x + glyphRect.w * (1.0'f32 - t)
          else:
            glyphRect.x + glyphRect.w * t
      result.addCaret TextCaretPosition(
        sourceRune: sourceRune,
        glyphIndex: glyphIndex,
        lineIndex: lineIndex,
        affinity: CaretInside,
        pos: vec2(x, glyphRect.y),
        rect: rect(x, glyphRect.y, 0, glyphRect.h),
      )

func nearestSourceRuneForCaretPoint*(arrangement: GlyphArrangement, point: Vec2): int =
  ## Returns the source insertion index nearest to a local text-layout point.
  let sourceCount = arrangement.sourceRuneCount()
  result = 0
  var bestDistance = float32.high
  for sourceRune in 0 .. sourceCount:
    for caret in arrangement.caretPositionsFor(sourceRune):
      let
        dx = point.x - caret.pos.x
        dy =
          if point.y < caret.rect.y:
            caret.rect.y - point.y
          elif point.y > caret.rect.y + caret.rect.h:
            point.y - (caret.rect.y + caret.rect.h)
          else:
            0.0'f32
        distance = dx * dx + dy * dy
      if distance < bestDistance:
        bestDistance = distance
        result = sourceRune

proc hash*(fnt: FigFont): Hash =
  var h = Hash(0)
  for n, f in fnt.fieldPairs():
    when n != "paints":
      h = h !& hash(f)
  result = !$h

proc hash*(style: ParagraphStyle): Hash =
  var h = Hash(0)
  for value in style.fields():
    h = h !& hash(value)
  result = !$h

proc hash*(style: FontStyle): Hash =
  var h = Hash(0)
  h = h !& hash(style.font)
  h = h !& hash(style.color)
  if not style.paragraph.isDefault:
    h = h !& hash(style.paragraph)
  result = !$h

proc fs*(font: FigFont, color: Fill = fill(rgba(0, 0, 0, 255))): FontStyle =
  ## helper for making font style objects
  FontStyle(font: font, color: color)

proc fsp*(font: FigFont, color: Fill, text: string): (FontStyle, string) =
  ## helper for making font span objects
  (FontStyle(font: font, color: color), text)

proc span*(font: FigFont, color: Fill, text: string): (FontStyle, string) =
  ## helper for making font span objects
  (FontStyle(font: font, color: color), text)

proc fs*(font: FigFont, color: Fill, paragraph: ParagraphStyle): FontStyle =
  ## Style whose spans apply `paragraph` when they start a paragraph.
  FontStyle(font: font, color: color, paragraph: paragraph)

proc getId*(font: FigFont): FontId =
  FontId font.hash()

proc fontWithSize*(fontId: TypeFaceId, size: float32): FigFont =
  FigFont(typefaceId: fontId, size: size)

proc getContentHash*(
    size: Vec2,
    uiSpans: openArray[(FontStyle, string)],
    hAlign = FontHorizontal.Left,
    vAlign = FontVertical.Top,
    minContent = false,
    wrap = false,
): Hash =
  var h = Hash(0)
  h = h !& hash(size)
  h = h !& hash(uiSpans)
  when runtimeTextBackends:
    h = h !& hash(selectedTextBackend())
  h = h !& hash(hAlign)
  h = h !& hash(vAlign)
  h = h !& hash(minContent)
  h = h !& hash(wrap)
  result = !$h

proc getContentHash*(
    size: Vec2,
    uiSpans: openArray[(FigFont, string)],
    hAlign = FontHorizontal.Left,
    vAlign = FontVertical.Top,
    minContent = false,
    wrap = false,
): Hash =
  var styled = newSeqOfCap[(FontStyle, string)](uiSpans.len)
  for (font, text) in uiSpans:
    styled.add((fs(font), text))
  result = getContentHash(size, styled, hAlign, vAlign, minContent, wrap)
