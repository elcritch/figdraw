## Run from the repository root with Atlas dependencies installed.
## nim c -d:release -d:useMalloc --mm:arc -d:figdrawTextBackend=harfbuzzy \
##   --out:/tmp/bench-glyphlayouts tests/bench_glyphlayouts.nim
## /tmp/bench-glyphlayouts large
## Run each workload in a fresh process. See docs/glyph_layouts.md.

import std/[json, monotimes, os, strutils, times, unicode]
import thetos/box
import figdraw/[figbackend, fignodes, figrender]
import figdraw/common/[fontglyphs, fontutils, typefaces]
import figdraw/software/context

when defined(macosx):
  {.
    emit: """
#include <malloc/malloc.h>
#include <mach/mach.h>
#include <sys/resource.h>

static size_t glyph_bench_live(void) {
  vm_address_t *zones = NULL;
  unsigned count = 0;
  if (malloc_get_all_zones(mach_task_self(), NULL, &zones, &count) != KERN_SUCCESS)
    return 0;
  size_t total = 0;
  for (unsigned i = 0; i < count; ++i) {
    malloc_statistics_t stats;
    malloc_zone_statistics((malloc_zone_t *)zones[i], &stats);
    total += stats.size_in_use;
  }
  return total;
}

static size_t glyph_bench_peak(void) {
  struct rusage usage;
  return getrusage(RUSAGE_SELF, &usage) == 0 ? usage.ru_maxrss : 0;
}
"""
  .}
  proc liveBytes(): int {.importc: "glyph_bench_live", nodecl.}
  proc peakBytes(): int {.importc: "glyph_bench_peak", nodecl.}
else:
  proc liveBytes(): int =
    getOccupiedMem()

  proc peakBytes(): int =
    0

when defined(macosx) and defined(useMalloc) and defined(gcArc):
  proc mallocSize(
    p: pointer
  ): csize_t {.importc: "malloc_size", header: "<malloc/malloc.h>".}

  proc allocation[T](values: seq[T]): int =
    # Nim ARC's seq payload starts with one capacity word. All measured
    # elements have at most pointer alignment.
    static:
      doAssert alignof(T) <= sizeof(int)
    if values.len > 0:
      let header = cast[pointer](cast[uint](addr values[0]) - sizeof(int).uint)
      result = int(mallocSize(header))
      doAssert result >= values.capacity * sizeof(T) + sizeof(int)

  proc allocatedGlyphBytes(layout: GlyphArrangement): int =
    when declared(arrangedGlyphStorageBytes):
      # Keep the allocator and Thetos implementation details in the probe.
      for name, value in fieldPairs(layout.glyphData().arrangedGlyphs):
        when name == "packed":
          if not value.isEmpty:
            let node =
              cast[pointer](cast[uint](addr value.unsafeGet()) - sizeof(int).uint)
            result += int(mallocSize(node))
            for _, buffer in fieldPairs(value.unsafeGet()):
              result += allocation(buffer)
        elif name == "layout":
          result += allocation(value.arrangedGlyphs)
      doAssert result >= layout.arrangedGlyphStorageBytes()
    else:
      result = allocation(layout.arrangedGlyphs)

else:
  proc allocatedGlyphBytes(layout: GlyphArrangement): int =
    0

proc stationNotes(): string =
  const paragraphs = [
    "Readings taken during the same hour can differ across the valley. The " &
      "river station sits in the shade for most of the morning, while the hill " &
      "station receives direct light soon after dawn. Keep the two records in " &
      "separate columns and write the name of the station at the top of each " & "page.",
    "When the wind is calm, compare the handheld instrument with the reference " &
      "sensor inside the shelter. Wait for the display to settle before " &
      "recording a value. If the readings differ, repeat the measurement and add " &
      "a note about the time, the weather, and the condition of both " & "instruments.",
    "Afternoon observations usually include a second visit to the rain gauge. " &
      "Remove any leaves from the opening and confirm that the collecting vessel " &
      "has not shifted. If the route is muddy, leave enough time to walk back " &
      "safely and enter the readings while the details are still fresh.",
    "The weekly summary brings the morning and afternoon notes together. It " &
      "lists the range of temperatures, the total rainfall, and the days with " &
      "unusually strong winds. Keep the original readings alongside the summary " &
      "so another observer can verify a value without repeating the " & "calculations.",
    "The station log begins with a walk around the instrument shelter. The " &
      "observer records the air temperature, atmospheric pressure, and wind " &
      "direction before checking the rain gauge. Clouds often gather over the " &
      "northern ridge before sunrise, so the first entry includes a short " &
      "description of visibility and cloud cover.",
  ]
  result = "Field notes from the valley weather stations\n\n"
  for i in 0 ..< 160:
    result.add "Observation " & strutils.align($(i + 1), 3, '0') & "\n\n"
    for j in 0 ..< paragraphs.len:
      result.add paragraphs[(i + j) mod paragraphs.len]
      result.add "\n\n"
  doAssert result.len == 238_766

proc inputs(workload: string): seq[(FontStyle, string)] =
  let
    face = loadTypeface("data/Ubuntu.ttf")
    mono = loadTypeface("data/HackNerdFont-Regular.ttf")
    plain = fs(FigFont(typefaceId: face, size: 15))
    code = fs(FigFont(typefaceId: mono, size: 14))
    emphasis = fs(FigFont(typefaceId: face, size: 16), fill(rgba(40, 60, 120, 255)))
  case workload
  of "small":
    result = @[(plain, "The quick brown fox jumps over the lazy dog.")]
  of "large":
    result = @[(plain, stationNotes())]
  of "prose":
    let path = getEnv("FIGDRAW_GLYPH_BENCH_TEXT")
    result = @[
      (plain, (if path.len > 0: readFile(path)
        else: readFile("README.md").repeat(8)))
    ]
  of "code":
    result = @[(code, readFile("src/figdraw/common/textbackends/harfbuzzy.nim"))]
  of "rich":
    for i in 1 .. 960:
      result.add (plain, "Record ")
      result.add (emphasis, "temperature")
      result.add (plain, ", pressure and ")
      result.add (code, "wind")
      result.add (plain, " at each weather station. Check the ")
      result.add (emphasis, "instrument guide")
      result.add (plain, " before taking new readings.\n\n")
  of "scripts":
    var mixed = plain
    when defined(macosx):
      for name in [
        "/System/Library/Fonts/Supplemental/Arial Unicode.ttf",
        "/System/Library/Fonts/Apple Color Emoji.ttc",
      ]:
        if fileExists(name):
          mixed.font.fallbackTypefaceIds.add loadTypeface(name)
    result = @[
      (
        mixed,
        "office A\u0301 Αλφάβητο Привет שלום العربية हिन्दी 中文 👩🏽‍💻\n".repeat(
          75
        ),
      )
    ]
  of "distinct":
    for i in 0 ..< 96:
      var style = plain
      style.font.size += (i.float32 / 32)
      var line: string
      for j in 0 ..< 120:
        line.add Rune(33 + (j + i) mod 94)
      result.add (style, line & "\n")
  else:
    quit "unknown workload"

proc nsSince(start: MonoTime): int64 =
  (getMonoTime() - start).inNanoseconds

proc measure(workload: string): JsonNode =
  let
    styled = inputs(workload)
    bounds = rect(0, 0, 800, 600)
    # Warm font caches before sampling the retained heap and timers.
    warm = typesetStyledForMeasurement(
      bounds, [(styled[0][0], "AV office")], minContent = false, wrap = false
    )
  doAssert warm.glyphCount() > 0
  let before = liveBytes()
  var
    start = getMonoTime()
    layout =
      typesetStyledForMeasurement(bounds, styled, wrap = true, minContent = false)
  let
    layoutNs = nsSince(start)
    expandedLive = liveBytes() - before
    peakAfterLayout = peakBytes()
    count = layout.glyphCount()
  var alias: GlyphArrangement
  if getEnv("FIGDRAW_GLYPH_BENCH_ALIAS") == "1":
    alias = layout
  start = getMonoTime()
  let owner = shareGlyphArrangement(move layout)
  let
    freezeNs = nsSince(start)
    retained = liveBytes() - before
    peakAfterFreeze = peakBytes()
    frozen = owner.unsafeGet()
    ranges = frozen.lineGlyphRanges()
    view = glyphArrangementView(owner, 0 .. ranges[min(7, ranges.high)].b)
    viewCount = view.glyphCount()
  var checksum = 0'u64
  const Reads = 250_000
  start = getMonoTime()
  for i in 0 ..< Reads:
    let index = int((i.uint64 * 2_654_435_761'u64) mod count.uint64)
    let glyph = frozen.arrangedGlyph(index)
    checksum += glyph.glyphId.uint32 + uint64(cast[uint32](glyph.pos.x))
  let randomNs = nsSince(start)
  let scans = max(20, 1_000_000 div count)
  start = getMonoTime()
  when defined(nimAllocStats):
    let scanBefore = getAllocStats()
  for _ in 0 ..< scans:
    when declared(glyphValues):
      for glyph in frozen.glyphValues():
        checksum += glyph.glyphId.uint32 + uint64(cast[uint32](glyph.pos.x))
    else:
      for glyph in frozen.glyphs():
        checksum += glyph.glyphId.uint32 + uint64(cast[uint32](glyph.pos.x))
  let scanNs = nsSince(start)
  when defined(nimAllocStats):
    let scanStats = getAllocStats() - scanBefore
    let recordsBefore = getAllocStats()
    var recordCount = 0
    for glyph in frozen.arrangedGlyphs:
      inc recordCount
    let recordStats = getAllocStats() - recordsBefore
    doAssert recordCount == count
    when declared(glyphValues):
      doAssert recordStats == default(AllocStats)
      doAssert scanStats == default(AllocStats)
    echo count, " arranged glyphs ", recordStats
  const HitReads = 1_000
  start = getMonoTime()
  for i in 0 ..< HitReads:
    checksum +=
      uint64(view.glyphIndexAt(vec2(float32(i mod 800), float32(i mod 96))) + 1)
  let hitNs = nsSince(start)
  const Selections = 30
  start = getMonoTime()
  for i in 0 ..< Selections:
    let first = frozen.sourceRuneCount() div 2 + i
    checksum += frozen.selectionBandsFor(first .. first + 12).len.uint64
  let selectionNs = nsSince(start)
  let ctx = newSoftwareContext()
  let renderer = newFigRenderer(ctx)
  var nodes = newRenders()
  discard
    nodes.addRoot(0.ZLevel, Fig(kind: nkText, screenBox: bounds, textLayout: view))
  renderer.renderFrame(nodes, vec2(800, 180), clearColor = color(1, 1, 1, 1))
  const Frames = 30
  start = getMonoTime()
  when defined(nimAllocStats):
    let renderBefore = getAllocStats()
  for _ in 0 ..< Frames:
    renderer.renderFrame(nodes, vec2(800, 180), clearColor = color(1, 1, 1, 1))
  let renderNs = nsSince(start)
  when defined(nimAllocStats):
    let renderStats = getAllocStats() - renderBefore
    echo scans * count, " glyph visits ", scanStats
    echo Frames, " frames of ", viewCount, " glyphs ", renderStats
  var rendered = 0'u64
  for pixel in ctx.readPixels(rect(0, 0, 0, 0), false).data:
    rendered += pixel.r.uint64
  let glyphBytes =
    when declared(arrangedGlyphStorageBytes):
      frozen.arrangedGlyphStorageBytes()
    else:
      frozen.arrangedGlyphs.capacity * sizeof(ArrangedGlyph) + sizeof(int)
  result = %*{
    "workload": workload,
    "sourceBytes": block:
      var length = 0
      for (_, text) in styled:
        length += text.len
      length,
    "glyphs": count,
    "glyphStorageBytes": glyphBytes,
    "glyphAllocatedBytes": allocatedGlyphBytes(frozen),
    "builderRetained": alias.glyphCount() > 0,
    "expandedHeapBytes": expandedLive,
    "retainedHeapBytes": retained,
    "layoutPeakRss": peakAfterLayout,
    "freezePeakRss": peakAfterFreeze,
    "layoutNs": layoutNs,
    "freezeNs": freezeNs,
    "randomNsPerGlyph": randomNs / Reads,
    "scanNsPerGlyph": scanNs / (scans * count),
    "hitNs": hitNs / HitReads,
    "selectionNs": selectionNs / Selections,
    "renderNsPerFrame": renderNs / Frames,
    "renderedGlyphsPerFrame": viewCount,
    "queryChecksum": checksum,
    "pixelChecksum": rendered,
  }

echo measure(
  if paramCount() == 0:
    "rich"
  else:
    paramStr(1)
)
