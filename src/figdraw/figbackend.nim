import std/[hashes, locks, math, sets, tables]
export tables

from pkg/pixie import Image
import pkg/chroma

import ./commons
import ./common/fonttypes
import ./common/imgutils
import ./common/sharedframes
import ./figbasics
import ./fignodes

export SharedFrame, SharedFrameKind, SharedFrameDescriptor
export SharedFrameUnavailableError, SharedFrameBusyError
export DmabufDescriptor, sharedframes.sharedDescriptor, sharedframes.close

when UseMetalBackend:
  import metalx/[cametal, metal, objc_owned]

type UnpacedFrameError* = object of ValueError
  ## A display link paces the presentation layer, so a frame must use a
  ## drawable it supplied. Falling back to another backend cannot help.

type RendererBackendKind* {.pure.} = enum
  rbOpenGL
  rbMetal
  rbVulkan
  rbSoftware

proc backendName*(kind: RendererBackendKind): string =
  case kind
  of rbMetal: "Metal"
  of rbVulkan: "Vulkan"
  of rbOpenGL: "OpenGL"
  of rbSoftware: "Software (sdfy)"

when UseMetalBackend:
  const PreferredBackendKind* = rbMetal
elif UseVulkanBackend:
  const PreferredBackendKind* = rbVulkan
else:
  const PreferredBackendKind* = rbOpenGL

const DefaultSdfAaFactor* = 1.2'f32

type SdfMode* {.pure.} = enum
  sdfModeAtlas = 0
  sdfModeClipAA = 3
  sdfModeDropShadow = 7
  sdfModeDropShadowAA = 8
  sdfModeInsetShadow = 9
  sdfModeInsetShadowAnnular = 10
  sdfModeAnnular = 11
  sdfModeAnnularAA = 12
  sdfModeMsdf = 13
  sdfModeMtsdf = 14
  sdfModeMsdfAnnular = 15
  sdfModeMtsdfAnnular = 16
  sdfModeBackdropBlur = 17
  sdfModeBezierStrokeAA = 18
  sdfModeBezierStrokeButtAA = 19
  sdfModeBezierStrokeSquareAA = 20
  sdfModeCenteredAnnularAA = 21

func sdfFactor*(mode: SdfMode, factor: float32): float32 =
  ## Pack band widths as half-widths while preserving full-width API inputs.
  if mode in {sdfModeAnnular, sdfModeAnnularAA, sdfModeCenteredAnnularAA}:
    max(factor, 0'f32) * 0.5'f32
  else:
    factor

func bezierStrokeSdfMode*(cap: StrokeCap): SdfMode =
  case cap
  of scButt: SdfMode.sdfModeBezierStrokeButtAA
  of scSquare: SdfMode.sdfModeBezierStrokeSquareAA
  of scAuto, scRound: SdfMode.sdfModeBezierStrokeAA

type
  AtlasEntryKind* = enum
    aekImage
    aekGlyph
    aekGenerated

  AtlasEntryMeta* = object
    kind*: AtlasEntryKind
    imageId*: ImageId
    fontId*: FontId
    typefaceId*: TypefaceId

  AtlasUsage* = object
    ## Snapshot of atlas occupancy.
    ##
    ## `usedArea` is the sum of live atlas entries. `packedArea` is the atlas
    ## packer's skyline/high-water estimate and can include margins and holes,
    ## so it is the better signal for deciding when to reset the atlas.
    snapshotId*: uint64
    generation*: uint64
    rebuildCount*: uint64
    atlasSize*: int
    atlasArea*: int
    usedArea*: int
    packedArea*: int
    entryCount*: int
    imageCount*: int
    glyphCount*: int
    generatedCount*: int
    unknownCount*: int

  BackendFillKind* = enum
    bfColor
    bfLinear2
    bfLinear3

  BackendFill* = object
    case kind*: BackendFillKind
    of bfColor:
      color*: ColorRGBA
    of bfLinear2:
      lin2Axis*: FillGradientAxis
      lin2Start*, lin2Stop*: ColorRGBA
    of bfLinear3:
      lin3Axis*: FillGradientAxis
      lin3Start*, lin3Mid*, lin3Stop*: ColorRGBA
      lin3MidPos*: float32

func toBackendFill*(fill: Fill): BackendFill =
  case fill.kind
  of flColor:
    BackendFill(kind: bfColor, color: fill.color)
  of flLinear2:
    BackendFill(
      kind: bfLinear2,
      lin2Axis: fill.lin2.axis,
      lin2Start: fill.lin2.start,
      lin2Stop: fill.lin2.stop,
    )
  of flLinear3:
    BackendFill(
      kind: bfLinear3,
      lin3Axis: fill.lin3.axis,
      lin3Start: fill.lin3.start,
      lin3Mid: fill.lin3.mid,
      lin3Stop: fill.lin3.stop,
      lin3MidPos: clamp(fill.lin3.midPos.float32 / 255.0'f32, 0.01'f32, 0.99'f32),
    )

func lerpColor(a, b: ColorRGBA, t: float32): ColorRGBA =
  let
    clampedT = clamp(t, 0.0'f32, 1.0'f32)
    invT = 1.0'f32 - clampedT
  result.r = (a.r.float32 * invT + b.r.float32 * clampedT).round().uint8
  result.g = (a.g.float32 * invT + b.g.float32 * clampedT).round().uint8
  result.b = (a.b.float32 * invT + b.b.float32 * clampedT).round().uint8
  result.a = (a.a.float32 * invT + b.a.float32 * clampedT).round().uint8

func sampleColor*(fill: BackendFill, t: float32): ColorRGBA =
  case fill.kind
  of bfColor:
    fill.color
  of bfLinear2:
    lerpColor(fill.lin2Start, fill.lin2Stop, t)
  of bfLinear3:
    let clampedT = clamp(t, 0.0'f32, 1.0'f32)
    if clampedT <= fill.lin3MidPos:
      lerpColor(fill.lin3Start, fill.lin3Mid, clampedT / fill.lin3MidPos)
    else:
      lerpColor(
        fill.lin3Mid,
        fill.lin3Stop,
        (clampedT - fill.lin3MidPos) / (1.0'f32 - fill.lin3MidPos),
      )

func fillGradientAxis(fill: BackendFill): FillGradientAxis =
  case fill.kind
  of bfColor: fgaX
  of bfLinear2: fill.lin2Axis
  of bfLinear3: fill.lin3Axis

func gradientColors*(fill: BackendFill): array[4, ColorRGBA] =
  ## Vertex order: 0=BL, 1=BR, 2=TR, 3=TL
  case fill.fillGradientAxis()
  of fgaX:
    result[0] = fill.sampleColor(0.0'f32)
    result[1] = fill.sampleColor(1.0'f32)
    result[2] = fill.sampleColor(1.0'f32)
    result[3] = fill.sampleColor(0.0'f32)
  of fgaY:
    result[0] = fill.sampleColor(1.0'f32)
    result[1] = fill.sampleColor(1.0'f32)
    result[2] = fill.sampleColor(0.0'f32)
    result[3] = fill.sampleColor(0.0'f32)
  of fgaDiagTLBR:
    result[0] = fill.sampleColor(0.5'f32)
    result[1] = fill.sampleColor(1.0'f32)
    result[2] = fill.sampleColor(0.5'f32)
    result[3] = fill.sampleColor(0.0'f32)
  of fgaDiagBLTR:
    result[0] = fill.sampleColor(0.0'f32)
    result[1] = fill.sampleColor(0.5'f32)
    result[2] = fill.sampleColor(1.0'f32)
    result[3] = fill.sampleColor(0.5'f32)

type BackendContext* = ref object of RootObj
  imageOwners: Table[ImageId, HashSet[OwnerToken]]
  fontOwners: Table[FontId, HashSet[OwnerToken]]
  imageMessages*: ImageMessageSubscription
  atlasGenerationValue: uint64
  atlasRebuildCountValue: uint64

var
  atlasUsageLock: Lock
  lastAtlasUsage: AtlasUsage
  nextAtlasUsageSnapshotId: uint64
  atlasGenerationLock: Lock
  nextAtlasGeneration: uint64

atlasUsageLock.initLock()
atlasGenerationLock.initLock()

proc noteAtlasRebuilt*(impl: BackendContext) =
  withLock atlasGenerationLock:
    inc nextAtlasGeneration
    impl.atlasGenerationValue = nextAtlasGeneration
  inc impl.atlasRebuildCountValue
  replayImageMessages(impl.imageMessages)

proc noteAtlasCreated*(impl: BackendContext) =
  if impl.atlasGenerationValue == 0'u64:
    withLock atlasGenerationLock:
      inc nextAtlasGeneration
      impl.atlasGenerationValue = nextAtlasGeneration

proc atlasGeneration*(impl: BackendContext): uint64 =
  if impl.atlasGenerationValue == 0'u64:
    impl.noteAtlasCreated()
  impl.atlasGenerationValue

proc atlasRebuildCount*(impl: BackendContext): uint64 =
  impl.atlasRebuildCountValue

proc ensureImageMessageSubscription*(impl: BackendContext) =
  if impl.imageMessages.isNil:
    impl.imageMessages = newImageMessageSubscription()

func plannedAtlasSize*(initialSize, minimumSize: int): int =
  result = max(initialSize, 1)
  let minimum = max(minimumSize, result)
  while result < minimum:
    result *= 2

func usedRatio*(usage: AtlasUsage): float32 =
  if usage.atlasArea <= 0:
    0.0'f32
  else:
    usage.usedArea.float32 / usage.atlasArea.float32

func packedRatio*(usage: AtlasUsage): float32 =
  if usage.atlasArea <= 0:
    0.0'f32
  else:
    usage.packedArea.float32 / usage.atlasArea.float32

method kind*(impl: BackendContext): RendererBackendKind {.base.} =
  raise newException(ValueError, "Backend kind unavailable")

method entriesPtr*(impl: BackendContext): ptr Table[Hash, Rect] {.base.} =
  raise newException(ValueError, "Backend entries unavailable")

method atlasEntryMetaPtr*(
    impl: BackendContext
): var Table[Hash, AtlasEntryMeta] {.base.} =
  raise newException(ValueError, "Backend atlas metadata unavailable")

method atlasSize*(impl: BackendContext): int {.base.} =
  raise newException(ValueError, "Backend atlas size unavailable")

method atlasPackedArea*(impl: BackendContext): int {.base.} =
  ## Approximate area consumed by the atlas packer, including holes/margins.
  0

method supportsAtlasUsage*(impl: BackendContext): bool {.base.} =
  ## Whether this backend exposes atlas tables for usage snapshots.
  ##
  ## Real render backends are expected to support atlas usage snapshots. Minimal
  ## test or recording backends that do not implement atlas table access should
  ## override this to return false.
  true

method pixelScale*(impl: BackendContext): float32 {.base.} =
  raise newException(ValueError, "Backend pixelScale unavailable")

method sdfAaFactor*(impl: BackendContext): float32 {.base.} =
  DefaultSdfAaFactor

method setSdfAaFactor*(impl: BackendContext, aaFactor: float32) {.base.} =
  discard impl
  discard aaFactor

method hasImage*(impl: BackendContext, key: Hash): bool {.base.} =
  raise newException(ValueError, "Backend hasImage unavailable")

method addImage*(impl: BackendContext, key: Hash, image: Image) {.base.} =
  raise newException(ValueError, "Backend addImage unavailable")

method putImage*(impl: BackendContext, path: Hash, image: Image) {.base.} =
  raise newException(ValueError, "Backend putImage unavailable")

method updateImage*(impl: BackendContext, path: Hash, image: Image) {.base.} =
  raise newException(ValueError, "Backend updateImage unavailable")

method putImage*(impl: BackendContext, imgObj: ImgObj) {.base.} =
  raise newException(ValueError, "Backend putImage unavailable")

func entryArea(rect: Rect, atlasSize: int): int =
  if atlasSize <= 0:
    return 0
  let
    w = max(0, round(rect.w * atlasSize.float32).int)
    h = max(0, round(rect.h * atlasSize.float32).int)
  w * h

proc atlasUsage*(impl: BackendContext): AtlasUsage =
  ## Computes exact live entry counts from the backend atlas tables.
  ##
  ## Call this from the render/backend thread. For cross-thread monitoring, use
  ## `atlasUsageSnapshot`, which returns the last value published by rendering.
  result.atlasSize = max(0, impl.atlasSize())
  result.generation = impl.atlasGeneration()
  result.rebuildCount = impl.atlasRebuildCount()
  result.atlasArea = result.atlasSize * result.atlasSize
  result.entryCount = impl.entriesPtr()[].len

  for key, rect in impl.entriesPtr()[].pairs:
    result.usedArea += entryArea(rect, result.atlasSize)
    if key in impl.atlasEntryMetaPtr():
      case impl.atlasEntryMetaPtr()[key].kind
      of aekImage:
        inc result.imageCount
      of aekGlyph:
        inc result.glyphCount
      of aekGenerated:
        inc result.generatedCount
    else:
      inc result.unknownCount

  result.packedArea = impl.atlasPackedArea()
  if result.packedArea < result.usedArea:
    result.packedArea = result.usedArea
  if result.atlasArea > 0:
    result.usedArea = min(result.usedArea, result.atlasArea)
    result.packedArea = min(result.packedArea, result.atlasArea)

proc publishAtlasUsage*(impl: BackendContext) =
  ## Render-thread helper that publishes a cheap cross-thread atlas snapshot.
  var usage =
    if impl.supportsAtlasUsage():
      impl.atlasUsage()
    else:
      AtlasUsage()
  withLock atlasUsageLock:
    inc nextAtlasUsageSnapshotId
    usage.snapshotId = nextAtlasUsageSnapshotId
    lastAtlasUsage = usage

proc atlasUsageSnapshot*(): AtlasUsage =
  ## Returns the last atlas usage snapshot published by rendering.
  ##
  ## This is cheap and cross-thread safe. It may be stale until the render
  ## thread processes cache messages and publishes another frame.
  withLock atlasUsageLock:
    result = lastAtlasUsage

proc removeAtlasEntry*(impl: BackendContext, key: Hash) =
  impl.entriesPtr()[].del(key)
  impl.atlasEntryMetaPtr().del(key)

proc markImageEntry*(impl: BackendContext, id: ImageId) =
  impl.atlasEntryMetaPtr()[id.Hash] = AtlasEntryMeta(kind: aekImage, imageId: id)

proc hasImageEntry*(impl: BackendContext, id: ImageId): bool =
  let key = id.Hash
  if key notin impl.entriesPtr()[] or key notin impl.atlasEntryMetaPtr():
    return false
  let meta = impl.atlasEntryMetaPtr()[key]
  meta.kind == aekImage and meta.imageId == id

proc replaceImageInAtlas*(impl: BackendContext, id: ImageId, image: Image) =
  ## Update a matching image slot or allocate a replacement slot.
  let key = id.Hash
  var dimensionsMatch = false
  if key in impl.entriesPtr()[] and key in impl.atlasEntryMetaPtr():
    let meta = impl.atlasEntryMetaPtr()[key]
    if meta.kind == aekImage and meta.imageId == id:
      let
        imageRect = impl.entriesPtr()[][key]
        atlasSize = impl.atlasSize()
        entryWidth = round(imageRect.w * atlasSize.float32).int
        entryHeight = round(imageRect.h * atlasSize.float32).int
      dimensionsMatch = entryWidth == image.width and entryHeight == image.height

  if dimensionsMatch:
    impl.updateImage(key, image)
  else:
    if key in impl.entriesPtr()[]:
      impl.removeAtlasEntry(key)
    impl.putImage(key, image)
  impl.markImageEntry(id)

proc markGlyphEntry*(
    impl: BackendContext, key: Hash, fontId: FontId, typefaceId: TypefaceId
) =
  impl.atlasEntryMetaPtr()[key] =
    AtlasEntryMeta(kind: aekGlyph, fontId: fontId, typefaceId: typefaceId)

proc markGeneratedEntry*(impl: BackendContext, key: Hash) =
  impl.atlasEntryMetaPtr()[key] = AtlasEntryMeta(kind: aekGenerated)

method removeImage*(impl: BackendContext, id: ImageId) {.base.} =
  let key = id.Hash
  if key in impl.atlasEntryMetaPtr():
    let meta = impl.atlasEntryMetaPtr()[key]
    if meta.kind == aekImage and meta.imageId == id:
      impl.removeAtlasEntry(key)
  else:
    impl.entriesPtr()[].del(key)

method clearImageAtlas*(impl: BackendContext) {.base.} =
  impl.entriesPtr()[].clear()
  impl.atlasEntryMetaPtr().clear()
  impl.noteAtlasRebuilt()

method resetImageAtlas*(impl: BackendContext, minimumSize: int) {.base.} =
  discard minimumSize
  impl.clearImageAtlas()

method clearFontGlyphs*(impl: BackendContext, fontId: FontId) {.base.} =
  var keys: seq[Hash]
  for key, meta in impl.atlasEntryMetaPtr().pairs:
    if meta.kind == aekGlyph and meta.fontId == fontId:
      keys.add(key)
  for key in keys:
    impl.removeAtlasEntry(key)

method clearTypefaceGlyphs*(impl: BackendContext, typefaceId: TypefaceId) {.base.} =
  var keys: seq[Hash]
  for key, meta in impl.atlasEntryMetaPtr().pairs:
    if meta.kind == aekGlyph and meta.typefaceId == typefaceId:
      keys.add(key)
  for key in keys:
    impl.removeAtlasEntry(key)

proc retainImageOwner*(impl: BackendContext, id: ImageId, ownerToken: OwnerToken) =
  var owners = impl.imageOwners.getOrDefault(id, initHashSet[OwnerToken]())
  owners.incl(ownerToken)
  impl.imageOwners[id] = owners

proc releaseImageOwner*(
    impl: BackendContext, id: ImageId, ownerToken: OwnerToken
): bool =
  if id in impl.imageOwners:
    var owners = impl.imageOwners[id]
    owners.excl(ownerToken)
    if owners.len == 0:
      impl.imageOwners.del(id)
      result = true
    else:
      impl.imageOwners[id] = owners

proc retainFontOwner*(impl: BackendContext, fontId: FontId, ownerToken: OwnerToken) =
  var owners = impl.fontOwners.getOrDefault(fontId, initHashSet[OwnerToken]())
  owners.incl(ownerToken)
  impl.fontOwners[fontId] = owners

proc releaseFontOwner*(
    impl: BackendContext, fontId: FontId, ownerToken: OwnerToken
): bool =
  if fontId in impl.fontOwners:
    var owners = impl.fontOwners[fontId]
    owners.excl(ownerToken)
    if owners.len == 0:
      impl.fontOwners.del(fontId)
      result = true
    else:
      impl.fontOwners[fontId] = owners

method drawImage*(
    impl: BackendContext,
    path: Hash,
    pos: Vec2,
    colors: array[4, ColorRGBA],
    size: Vec2,
    flipY: bool,
) {.base.} =
  raise newException(ValueError, "Backend drawImage unavailable")

proc drawImage*(
    impl: BackendContext,
    path: Hash,
    pos: Vec2,
    colors: array[4, ColorRGBA],
    flipY: bool,
) =
  impl.drawImage(path, pos, colors, vec2(0, 0), flipY)

proc drawImage*(
    impl: BackendContext, path: Hash, pos: Vec2, color: Color, flipY: bool
) =
  let solid = color.rgba()
  impl.drawImage(path, pos, [solid, solid, solid, solid], vec2(0, 0), flipY)

proc drawImage*(
    impl: BackendContext, path: Hash, pos: Vec2, color: Color, size: Vec2, flipY: bool
) =
  let solid = color.rgba()
  impl.drawImage(path, pos, [solid, solid, solid, solid], size, flipY)

method drawGlyphImage*(
    impl: BackendContext, path: Hash, pos: Vec2, colors: array[4, ColorRGBA]
) {.base.} =
  ## Draws a glyph image at its pixel size. Backends that support LCD text
  ## read the subpixel coverage of images rendered while
  ## `textLcdFilteringEnabled` is on; the default draws a plain image.
  impl.drawImage(path, pos, colors, vec2(0, 0), false)

method drawImageAdj*(
    impl: BackendContext, path: Hash, pos: Vec2, color: Color, size: Vec2
) {.base.} =
  raise newException(ValueError, "Backend drawImageAdj unavailable")

method drawRect*(impl: BackendContext, rect: Rect, color: Color) {.base.} =
  raise newException(ValueError, "Backend drawRect unavailable")

method drawFilledQuad*(
    impl: BackendContext, verts: array[4, Vec2], colors: array[4, ColorRGBA]
) {.base.} =
  raise newException(ValueError, "Backend drawFilledQuad unavailable")

method drawQuadraticBezierSdf*(
    impl: BackendContext,
    rect: Rect,
    fill: BackendFill,
    p0, p1, p2: Vec2,
    strokeWeight: float32,
    cap: StrokeCap,
) {.base.} =
  raise newException(ValueError, "Backend drawQuadraticBezierSdf unavailable")

method drawRoundedRectSdf*(
    impl: BackendContext,
    rect: Rect,
    colors: array[4, ColorRGBA],
    radii: CornerRadii2D[float32],
    mode: SdfMode,
    factor: float32,
    spread: float32,
    shapeSize: Vec2,
) {.base.} =
  raise newException(ValueError, "Backend drawRoundedRectSdf unavailable")

method drawRoundedRectSdf*(
    impl: BackendContext,
    rect: Rect,
    fill: BackendFill,
    radii: CornerRadii2D[float32],
    mode: SdfMode,
    factor: float32,
    spread: float32,
    shapeSize: Vec2,
) {.base.} =
  impl.drawRoundedRectSdf(
    rect = rect,
    colors = fill.gradientColors(),
    radii = radii,
    mode = mode,
    factor = factor,
    spread = spread,
    shapeSize = shapeSize,
  )

method drawRoundedRectSdf*(
    impl: BackendContext,
    rect: Rect,
    color: Color,
    radii: CornerRadii2D[float32],
    mode: SdfMode,
    factor: float32,
    spread: float32,
    shapeSize: Vec2,
) {.base.} =
  let solid = color.rgba()
  impl.drawRoundedRectSdf(
    rect = rect,
    colors = [solid, solid, solid, solid],
    radii = radii,
    mode = mode,
    factor = factor,
    spread = spread,
    shapeSize = shapeSize,
  )

method drawMsdfImage*(
    impl: BackendContext,
    path: Hash,
    pos: Vec2,
    color: Color,
    size: Vec2,
    pxRange: float32,
    sdThreshold: float32,
    strokeWeight: float32,
    flipY: bool = false,
) {.base.} =
  discard flipY
  raise newException(ValueError, "Backend drawMsdfImage unavailable")

method drawMtsdfImage*(
    impl: BackendContext,
    path: Hash,
    pos: Vec2,
    color: Color,
    size: Vec2,
    pxRange: float32,
    sdThreshold: float32,
    strokeWeight: float32,
    flipY: bool = false,
) {.base.} =
  discard flipY
  raise newException(ValueError, "Backend drawMtsdfImage unavailable")

method drawBackdropBlur*(
    impl: BackendContext, rect: Rect, radii: CornerRadii2D[float32], blurRadius: float32
) {.base.} =
  raise newException(ValueError, "Backend drawBackdropBlur unavailable")

method beginOpacityGroup*(impl: BackendContext, opacity: float32) {.base.} =
  ## Start an isolated, transparent layer for subsequent drawing. Opacity is
  ## clamped to 0..1 and applied once when the matching group ends.
  raise newException(ValueError, "Backend beginOpacityGroup unavailable")

method endOpacityGroup*(impl: BackendContext) {.base.} =
  ## Composite the current layer over its parent and restore its drawing state.
  raise newException(ValueError, "Backend endOpacityGroup unavailable")

method beginMask*(
    impl: BackendContext, clipRect: Rect, radii: CornerRadii2D[float32]
) {.base.} =
  raise newException(ValueError, "Backend beginMask unavailable")

method endMask*(impl: BackendContext) {.base.} =
  raise newException(ValueError, "Backend endMask unavailable")

method popMask*(impl: BackendContext) {.base.} =
  raise newException(ValueError, "Backend popMask unavailable")

method beginRectMask*(
    impl: BackendContext, maskRect: Rect, radii: CornerRadii2D[float32]
) {.base.} =
  impl.beginMask(maskRect, radii)
  impl.endMask()

method beginInverseRectMask*(
    impl: BackendContext, maskRect: Rect, radii: CornerRadii2D[float32]
) {.base.} =
  ## Keep coverage outside the rounded rectangle until the matching popRectMask.
  raise newException(ValueError, "Backend beginInverseRectMask unavailable")

method popRectMask*(impl: BackendContext) {.base.} =
  impl.popMask()

method beginFrame*(
    impl: BackendContext, frameSize: Vec2, clearMain: bool, clearMainColor: Color
) {.base.} =
  raise newException(ValueError, "Backend beginFrame unavailable")

method endFrame*(impl: BackendContext) {.base.} =
  raise newException(ValueError, "Backend endFrame unavailable")

method activateBackendContext*(impl: BackendContext) {.base.} =
  ## Makes a backend-owned graphics context current on its render thread.
  discard

method finishPendingFrames*(impl: BackendContext) {.base.} =
  ## Waits for submitted GPU work before a presentation target is released.
  ## Call on the owning render thread, after ending the last frame. Backends
  ## that submit asynchronous work must override this operation.
  discard

method usesSharedFrames*(impl: BackendContext): bool {.base.} =
  ## Identifies contexts that render into exportable buffers.
  false

method takeSharedFrame*(impl: BackendContext): SharedFrame {.base.} =
  ## Waits for the latest submitted frame and takes its lease once.
  raise newException(SharedFrameUnavailableError, "This context cannot export frames")

method closeSharedFrameContext*(impl: BackendContext) {.base.} =
  ## Releases a headless context on its render thread.
  raise newException(ValueError, "This context does not use shared frames")

method translate*(impl: BackendContext, v: Vec2) {.base.} =
  raise newException(ValueError, "Backend translate unavailable")

method rotate*(impl: BackendContext, angle: float32) {.base.} =
  raise newException(ValueError, "Backend rotate unavailable")

method scale*(impl: BackendContext, s: float32) {.base.} =
  raise newException(ValueError, "Backend scale unavailable")

method scale*(impl: BackendContext, s: Vec2) {.base.} =
  raise newException(ValueError, "Backend scale unavailable")

method applyTransform*(impl: BackendContext, m: Mat4) {.base.} =
  raise newException(ValueError, "Backend applyTransform unavailable")

method saveTransform*(impl: BackendContext) {.base.} =
  raise newException(ValueError, "Backend saveTransform unavailable")

method restoreTransform*(impl: BackendContext) {.base.} =
  raise newException(ValueError, "Backend restoreTransform unavailable")

method transformMirrorsY*(impl: BackendContext): bool {.base.} =
  false

method transformPoint*(impl: BackendContext, point: Vec2): Vec2 {.base.} =
  ## Map `point` through the current transform into device pixels.
  raise newException(ValueError, "Backend transformPoint unavailable")

method readPixels*(impl: BackendContext, frame: Rect, readFront: bool): Image {.base.} =
  raise newException(ValueError, "Backend readPixels unavailable")

method supportsLcdText*(impl: BackendContext): bool {.base.} =
  ## Whether the backend can blend LCD glyph images per color channel.
  ## Text uses LCD rendering only when this and `textLcdFilteringEnabled`
  ## are both true.
  false

method textLcdFilteringEnabled*(impl: BackendContext): bool {.base.} =
  false

method setTextLcdFilteringEnabled*(impl: BackendContext, enabled: bool) {.base.} =
  discard

method textSubpixelPositioningEnabled*(impl: BackendContext): bool {.base.} =
  false

method setTextSubpixelPositioningEnabled*(
    impl: BackendContext, enabled: bool
) {.base.} =
  discard

method textSubpixelGlyphVariantsEnabled*(impl: BackendContext): bool {.base.} =
  false

method setTextSubpixelGlyphVariantsEnabled*(
    impl: BackendContext, enabled: bool
) {.base.} =
  discard

method setTextSubpixelShift*(impl: BackendContext, shift: float32) {.base.} =
  discard

when UseMetalBackend:
  method metalDevice*(impl: BackendContext): MTLDevice {.base.} =
    nil

  method setPresentLayer*(impl: BackendContext, layer: CAMetalLayer) {.base.} =
    discard

  method deferNextPresent*(impl: BackendContext) {.base.} =
    ## Keeps the next frame's drawable for `takeDeferredDrawable` instead of
    ## presenting it. Backends without a presentation layer ignore this.
    discard

  method takeDeferredDrawable*(impl: BackendContext): ObjcOwned[MTLDrawable] {.base.} =
    ## Returns the drawable kept by `deferNextPresent`, if any. Its frame has
    ## finished rendering, so the caller only needs to present it.
    discard

  method requireSuppliedDrawables*(
      impl: BackendContext, required = true
  ): bool {.base.} =
    ## Whether this backend renders frames from drawables supplied through
    ## `withMetalDrawable`. If so, `required` decides whether every frame must.
    ## Require them once a `CAMetalDisplayLink` paces the presentation layer:
    ## Core Animation then forbids `nextDrawable`, and `beginFrame` raises
    ## UnpacedFrameError instead.
    discard required

when UseVulkanBackend:
  method setPresentXlibTarget*(
      impl: BackendContext, display: pointer, window: uint64
  ) {.base.} =
    discard

  method setPresentWin32Target*(
      impl: BackendContext, hinstance: pointer, hwnd: pointer
  ) {.base.} =
    discard
