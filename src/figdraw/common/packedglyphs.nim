# Included by fonttypes. The arrays belong to one immutable layout.
import std/bitops

const
  GlyphBlockSize = 32
  ExceptionTemplate = uint16.high

type
  GlyphTemplate = object
    fontId: Hash
    glyphId: uint32
    rune: int32
    byteLen, runeLen: uint16
    rasterBackend: GlyphRasterBackend
    hinting: TextHinting
    isWhitespace, lightHinted, separateRectX: bool
    # Compare float bits so -0 and NaN payloads round-trip too.
    advance, offset, imageOffset: array[2, uint32]
    rectX, rectW, rectH: uint32

  PackedGlyph = object
    templateId: uint16
    byteDelta, runeDelta: int8
    x: float32

  GlyphRun = object
    byteStart, runeStart, cluster: uint32
    y, rectY: float32

  GlyphBlock = object
    precedingRuns: uint32
    runStarts: uint32 ## One bit per glyph that starts a run.

  PackedGlyphs = object
    entries: seq[PackedGlyph]
    templates: seq[GlyphTemplate]
    runs: seq[GlyphRun]
    blocks: seq[GlyphBlock]
    exceptions: seq[ArrangedGlyph]

static:
  doAssert sizeof(PackedGlyph) == 8
  doAssert sizeof(GlyphBlock) == 8

func seqStorageBytes[T](values: seq[T]): int =
  if values.capacity > 0:
    max(sizeof(int), alignof(T)) + values.capacity * sizeof(T)
  else:
    0

func storageBytes(packed: PackedGlyphs): int =
  # The Box contains the value and an atomic count. Seq headers in the value
  # and all payload headers/capacities are included.
  sizeof(PackedGlyphs) + sizeof(int) + packed.entries.seqStorageBytes() +
    packed.templates.seqStorageBytes() + packed.runs.seqStorageBytes() +
    packed.blocks.seqStorageBytes() + packed.exceptions.seqStorageBytes()

proc trimSlack[T](values: var seq[T]) =
  # Like a DocTree chunk, the frozen arrays retain their capacity indefinitely.
  if values.capacity - values.len > values.len div 4:
    values = @values

func templateFor(glyph: ArrangedGlyph): GlyphTemplate =
  let separateRectX = cast[uint32](glyph.rect.x) != cast[uint32](glyph.pos.x)
  GlyphTemplate(
    fontId: Hash(glyph.fontId),
    glyphId: uint32(glyph.glyphId),
    rune: int32(glyph.rune),
    byteLen: uint16(glyph.source.byteEnd - glyph.source.byteStart),
    runeLen: uint16(glyph.source.runeEnd - glyph.source.runeStart),
    rasterBackend: glyph.rasterBackend,
    hinting: glyph.hinting,
    isWhitespace: glyph.isWhitespace,
    lightHinted: glyph.lightHinted,
    separateRectX: separateRectX,
    advance: [cast[uint32](glyph.advance.x), cast[uint32](glyph.advance.y)],
    offset: [cast[uint32](glyph.offset.x), cast[uint32](glyph.offset.y)],
    imageOffset: [cast[uint32](glyph.imageOffset.x), cast[uint32](glyph.imageOffset.y)],
    rectX: (if separateRectX: cast[uint32](glyph.rect.x) else: 0'u32),
    rectW: cast[uint32](glyph.rect.w),
    rectH: cast[uint32](glyph.rect.h),
  )

func shortSource(start, ending: int): bool {.inline.} =
  start >= 0 and uint64(start) <= uint64(uint32.high) and ending >= start and
    ending - start <= int(uint16.high)

proc intern(
    templates: var seq[GlyphTemplate], slots: var seq[uint16], key: GlyphTemplate
): uint16 =
  # Builder-only linear probing. Store the index plus one so zero means
  # empty. A Table[GlyphTemplate, uint16] would duplicate the template pool.
  if templates.len * 3 >= slots.len * 2:
    slots = newSeq[uint16](max(128, slots.len * 2))
    for i, existing in templates:
      var slot = hash(existing) and slots.high
      while slots[slot] != 0:
        slot = (slot + 1) and slots.high
      slots[slot] = uint16(i + 1)

  var slot = hash(key) and slots.high
  while slots[slot] != 0:
    let index = slots[slot] - 1
    if templates[index] == key:
      return index
    slot = (slot + 1) and slots.high
  if templates.len == int(ExceptionTemplate):
    return ExceptionTemplate
  result = uint16(templates.len)
  templates.add key
  slots[slot] = result + 1

proc packGlyphs(glyphs: openArray[ArrangedGlyph]): Box[PackedGlyphs] =
  if glyphs.len < 64 or uint64(glyphs.len) > uint64(uint32.high):
    return
  # High-cardinality layouts can be quicker to read expanded. Require enough
  # savings to justify decoding and bound the intermediate arrays on failure.
  let byteBudget = glyphs.len * (sizeof(ArrangedGlyph) * 3 div 4)
  var
    packed = PackedGlyphs(
      entries: newSeq[PackedGlyph](glyphs.len),
      blocks: newSeq[GlyphBlock]((glyphs.len - 1) div GlyphBlockSize + 1),
    )
    templateIds: seq[uint16]
    run: GlyphRun
    hasRun = false

  for index, glyph in glyphs:
    let
      blockIndex = index div GlyphBlockSize
      slot = index mod GlyphBlockSize
    if slot == 0:
      if packed.storageBytes() > byteBudget:
        return
      # A run can continue through the start of the next block.
      packed.blocks[blockIndex].precedingRuns = uint32(packed.runs.len)

    var templateId = ExceptionTemplate
    if shortSource(glyph.source.byteStart, glyph.source.byteEnd) and
        shortSource(glyph.source.runeStart, glyph.source.runeEnd):
      templateId = packed.templates.intern(templateIds, templateFor(glyph))

    if templateId == ExceptionTemplate:
      if packed.exceptions.len > int(uint16.high):
        return
      let exceptionIndex = uint16(packed.exceptions.len)
      packed.entries[index] = PackedGlyph(
        templateId: ExceptionTemplate,
        byteDelta: cast[int8](uint8(exceptionIndex and 255)),
        runeDelta: cast[int8](uint8(exceptionIndex shr 8)),
      )
      packed.exceptions.add glyph
      continue

    var
      byteDelta = glyph.source.byteStart - int(run.byteStart)
      runeDelta = glyph.source.runeStart - int(run.runeStart)
      startRun =
        not hasRun or byteDelta notin int(int8.low) .. int(int8.high) or
        runeDelta notin int(int8.low) .. int(int8.high) or
        int64(glyph.cluster) - int64(run.cluster) != int64(byteDelta) or
        cast[uint32](glyph.pos.y) != cast[uint32](run.y) or
        cast[uint32](glyph.rect.y) != cast[uint32](run.rectY)

    if startRun:
      run = GlyphRun(
        byteStart: uint32(glyph.source.byteStart),
        runeStart: uint32(glyph.source.runeStart),
        cluster: glyph.cluster,
        y: glyph.pos.y,
        rectY: glyph.rect.y,
      )
      packed.runs.add run
      packed.blocks[blockIndex].runStarts =
        packed.blocks[blockIndex].runStarts or (1'u32 shl slot)
      byteDelta = 0
      runeDelta = 0
      hasRun = true

    packed.entries[index] = PackedGlyph(
      templateId: templateId,
      byteDelta: int8(byteDelta),
      runeDelta: int8(runeDelta),
      x: glyph.pos.x,
    )

  packed.templates.trimSlack()
  packed.runs.trimSlack()
  packed.exceptions.trimSlack()
  if packed.storageBytes() <= byteBudget:
    result = box(move packed)

func exceptionAt(packed: PackedGlyphs, entry: PackedGlyph): ArrangedGlyph {.inline.} =
  let index =
    int(cast[uint8](entry.byteDelta)) or (int(cast[uint8](entry.runeDelta)) shl 8)
  packed.exceptions[index]

func runMaskAt(blockInfo: GlyphBlock, index: int): uint32 {.inline.} =
  # Count starts through this slot. Zero means the previous run continues.
  let slot = index mod GlyphBlockSize
  blockInfo.runStarts and (uint32.high shr (GlyphBlockSize - 1 - slot))

func sourceFor(
    key: GlyphTemplate, run: GlyphRun, entry: PackedGlyph
): GlyphSourceRange {.inline.} =
  let
    byteStart = int(run.byteStart) + int(entry.byteDelta)
    runeStart = int(run.runeStart) + int(entry.runeDelta)
  GlyphSourceRange(
    byteStart: byteStart,
    byteEnd: byteStart + int(key.byteLen),
    runeStart: runeStart,
    runeEnd: runeStart + int(key.runeLen),
  )

func rectLeft(key: GlyphTemplate, x: float32): float32 {.inline.} =
  if key.separateRectX:
    cast[float32](key.rectX)
  else:
    x

func rectFor(key: GlyphTemplate, run: GlyphRun, x: float32): Rect {.inline.} =
  rect(key.rectLeft(x), run.rectY, cast[float32](key.rectW), cast[float32](key.rectH))

func unpackGlyph(
    packed: PackedGlyphs, entry: PackedGlyph, run: GlyphRun
): ArrangedGlyph {.inline.} =
  let key = addr packed.templates[entry.templateId]
  ArrangedGlyph(
    rasterBackend: key.rasterBackend,
    fontId: FontId(key.fontId),
    glyphId: FontGlyphId(key.glyphId),
    cluster: uint32(int64(run.cluster) + int64(entry.byteDelta)),
    source: key[].sourceFor(run, entry),
    rune: Rune(key.rune),
    isWhitespace: key.isWhitespace,
    hinting: key.hinting,
    lightHinted: key.lightHinted,
    pos: vec2(entry.x, run.y),
    advance: vec2(cast[float32](key.advance[0]), cast[float32](key.advance[1])),
    offset: vec2(cast[float32](key.offset[0]), cast[float32](key.offset[1])),
    imageOffset:
      vec2(cast[float32](key.imageOffset[0]), cast[float32](key.imageOffset[1])),
    rect: key[].rectFor(run, entry.x),
  )

func runAt(packed: PackedGlyphs, index: int): GlyphRun {.inline.} =
  let blockInfo = packed.blocks[index div GlyphBlockSize]
  packed.runs[
    int(blockInfo.precedingRuns) + countSetBits(blockInfo.runMaskAt(index)) - 1
  ]

func packedGlyphAt(packed: PackedGlyphs, index: int): ArrangedGlyph {.inline.} =
  let entry = packed.entries[index]
  if entry.templateId == ExceptionTemplate:
    return packed.exceptionAt(entry)
  let run = packed.runAt(index)
  packed.unpackGlyph(entry, run)

func packedSourceAt(packed: PackedGlyphs, index: int): GlyphSourceRange {.inline.} =
  let entry = packed.entries[index]
  if entry.templateId == ExceptionTemplate:
    return packed.exceptionAt(entry).source
  packed.templates[entry.templateId].sourceFor(packed.runAt(index), entry)

func packedRectAt(packed: PackedGlyphs, index: int): Rect {.inline.} =
  let entry = packed.entries[index]
  if entry.templateId == ExceptionTemplate:
    return packed.exceptionAt(entry).rect
  let run = packed.runAt(index)
  packed.templates[entry.templateId].rectFor(run, entry.x)
