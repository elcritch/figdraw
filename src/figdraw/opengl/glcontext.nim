import
  buffers, chroma, pixie, hashes, opengl, os, shaders, strformat, strutils, tables,
  textures, times

## Copied from Fidget backend, copyright from @treeform applies

import pixie/simd

import pkg/chronicles

import ../commons
import ../figbackend as figbackend
import ../common/filltypes
import ../common/formatflippy
import ../fignodes
import ../utils/drawextras
import ../utils/drawboxes
import ../utils/drawshadows

when HasDmabufApi:
  import ../common/dmabuf
  import ./egl_dmabuf
  export DmabufFrame, DmabufDescriptor, DmabufBusyError, DmabufUnavailableError
  export dmabuf.descriptor, dmabuf.close

export drawextras

logScope:
  scope = "opengl"

proc round*(v: Vec2): Vec2 =
  vec2(round(v.x), round(v.y))

const quadLimit = 10_921

when defined(emscripten):
  type SdfModeData = float32
else:
  type SdfModeData = uint16

type RectMaskKind = enum
  rmkFast
  rmkFastIsolated
  rmkMask
  rmkEmpty

type RectMask = object
  kind: RectMaskKind
  params: Vec4
  radii: Vec4
  matX: Vec4
  matY: Vec4

type OpacityGroup = object
  texture: Texture
  framebuffer: GLuint
  opacity: float32
  outerMasks, innerMasks: seq[Texture]
  outerMaskWrite: int
  outerRectMasks: seq[RectMask]

type OpenGlContext* = ref object of figbackend.BackendContext
  mainShader, rectMaskShader, maskShader, blurShader, compositeShader, activeShader:
    Shader
  atlasTexture: Texture
  backdropTexture: Texture
  backdropBlurTempTexture: Texture
  maskTextureWrite: int ## Index into max textures for writing.
  maskTextures: seq[Texture] ## Masks array for pushing and popping.
  atlasSize: int ## Size x size dimensions of the atlas
  initialAtlasSize: int
  atlasMargin: int ## Default margin between images
  quadCount: int ## Number of quads drawn so far
  maxQuads: int ## Max quads to draw before issuing an OpenGL call
  mat*: Mat4 ## Current matrix
  mats: seq[Mat4] ## Matrix stack
  entries*: Table[Hash, Rect] ## Mapping of image name to atlas UV position
  atlasEntryMeta: Table[Hash, AtlasEntryMeta]
  heights: seq[uint16] ## Height map of the free space in the atlas
  proj*: Mat4
  frameSize: Vec2 ## Dimensions of the window frame
  vertexArrayId, rectMaskVertexArrayId, maskVertexArrayId, blurVertexArrayId: GLuint
  maskFramebufferId, blurFramebufferId, compositeVertexArrayId: GLuint
  renderFramebuffer: GLuint
  when HasDmabufApi:
    dmabuf: EglDmabuf
  opacityGroups: seq[OpacityGroup]
  opacityDepth: int
  frameBegun, maskBegun: bool
  frameHasOpaqueBackdrop: bool
  batchHasRectMask: bool
  batchHasLcdText: bool
  lcdBlendSupported: bool ## Desktop GLSL shaders with dual-source outputs are loaded.
  pixelate*: bool ## Makes texture look pixelated, like a pixel game.
  pixelScale*: float32 ## Multiple scaling factor.
  textLcdFilteringEnabled: bool
  textSubpixelPositioningEnabled: bool
  textSubpixelGlyphVariantsEnabled: bool
  textSubpixelShift: float32

  # Buffer data for OpenGL
  indices: tuple[buffer: Buffer, data: seq[uint16]]
  positions: tuple[buffer: Buffer, data: seq[float32]]
  colors: tuple[buffer: Buffer, data: seq[uint8]]
  fillMidColors: tuple[buffer: Buffer, data: seq[uint8]]
  fillStopColors: tuple[buffer: Buffer, data: seq[uint8]]
  uvs: tuple[buffer: Buffer, data: seq[float32]]
  sdfParams: tuple[buffer: Buffer, data: seq[float32]]
    ## Vec4: (halfExtents.xy, strokeWidth, unused)
  sdfRadii: tuple[buffer: Buffer, data: seq[float32]]
    ## Vec4: (topRight, bottomRight, topLeft, bottomLeft)
  sdfModeAttr: tuple[buffer: Buffer, data: seq[SdfModeData]] ## SDFMode value
  sdfFactors: tuple[buffer: Buffer, data: seq[float32]] ## Vec2: (factor, spread)
  subpixelShifts: tuple[buffer: Buffer, data: seq[float32]] ## Scalar shift in px
  rectMaskParams: tuple[buffer: Buffer, data: seq[float32]]
  rectMaskRadii: tuple[buffer: Buffer, data: seq[float32]]
  rectMaskMatX: tuple[buffer: Buffer, data: seq[float32]]
  rectMaskMatY: tuple[buffer: Buffer, data: seq[float32]]
  rectMaskStack: seq[RectMask]

  # SDF shader uniforms (global)
  aaFactor: float32

  # Fullscreen blur pass buffers.
  blurPositions: Buffer
  blurUvs: Buffer

proc flush(ctx: OpenGlContext, maskTextureRead: int = -1)

proc activeFramebuffer(ctx: OpenGlContext): GLuint =
  if ctx.opacityDepth > 0:
    ctx.opacityGroups[ctx.opacityDepth - 1].framebuffer
  else:
    ctx.renderFramebuffer

proc toKey*(h: Hash): Hash =
  h

method hasImage*(ctx: OpenGlContext, key: Hash): bool =
  key in ctx.entries

proc tryGetImageRect(ctx: OpenGlContext, imageId: Hash, rect: var Rect): bool

proc upload(ctx: OpenGlContext) =
  ## When buffers change, uploads them to GPU.
  ctx.positions.buffer.count = ctx.quadCount * 4
  ctx.colors.buffer.count = ctx.quadCount * 4
  ctx.fillMidColors.buffer.count = ctx.quadCount * 4
  ctx.fillStopColors.buffer.count = ctx.quadCount * 4
  ctx.uvs.buffer.count = ctx.quadCount * 4
  ctx.indices.buffer.count = ctx.quadCount * 6
  bindBufferData(ctx.positions.buffer.addr, ctx.positions.data[0].addr)
  bindBufferData(ctx.colors.buffer.addr, ctx.colors.data[0].addr)
  bindBufferData(ctx.fillMidColors.buffer.addr, ctx.fillMidColors.data[0].addr)
  bindBufferData(ctx.fillStopColors.buffer.addr, ctx.fillStopColors.data[0].addr)
  bindBufferData(ctx.uvs.buffer.addr, ctx.uvs.data[0].addr)
  ctx.sdfParams.buffer.count = ctx.quadCount * 4
  ctx.sdfRadii.buffer.count = ctx.quadCount * 4
  ctx.sdfModeAttr.buffer.count = ctx.quadCount * 4
  ctx.sdfFactors.buffer.count = ctx.quadCount * 4
  ctx.subpixelShifts.buffer.count = ctx.quadCount * 4
  bindBufferData(ctx.sdfParams.buffer.addr, ctx.sdfParams.data[0].addr)
  bindBufferData(ctx.sdfRadii.buffer.addr, ctx.sdfRadii.data[0].addr)
  bindBufferData(ctx.sdfModeAttr.buffer.addr, ctx.sdfModeAttr.data[0].addr)
  bindBufferData(ctx.sdfFactors.buffer.addr, ctx.sdfFactors.data[0].addr)
  bindBufferData(ctx.subpixelShifts.buffer.addr, ctx.subpixelShifts.data[0].addr)

proc uploadRectMasks(ctx: OpenGlContext) =
  ctx.rectMaskParams.buffer.count = ctx.quadCount * 4
  ctx.rectMaskRadii.buffer.count = ctx.quadCount * 4
  ctx.rectMaskMatX.buffer.count = ctx.quadCount * 4
  ctx.rectMaskMatY.buffer.count = ctx.quadCount * 4
  bindBufferData(ctx.rectMaskParams.buffer.addr, ctx.rectMaskParams.data[0].addr)
  bindBufferData(ctx.rectMaskRadii.buffer.addr, ctx.rectMaskRadii.data[0].addr)
  bindBufferData(ctx.rectMaskMatX.buffer.addr, ctx.rectMaskMatX.data[0].addr)
  bindBufferData(ctx.rectMaskMatY.buffer.addr, ctx.rectMaskMatY.data[0].addr)

proc setUpMaskFramebuffer(ctx: OpenGlContext) =
  glBindFramebuffer(GL_FRAMEBUFFER, ctx.maskFramebufferId)
  glFramebufferTexture2D(
    GL_FRAMEBUFFER,
    GL_COLOR_ATTACHMENT0,
    GL_TEXTURE_2D,
    ctx.maskTextures[ctx.maskTextureWrite].textureId,
    0,
  )

proc atlasSizeLimit(): int =
  var deviceLimit: GLint
  glGetIntegerv(GL_MAX_TEXTURE_SIZE, deviceLimit.addr)
  min(16_384, deviceLimit.int)

proc checkedAtlasSize(ctx: OpenGlContext, minimumSize: int): int =
  let limit = atlasSizeLimit()
  if minimumSize < 0 or minimumSize > limit:
    raise newException(ValueError, "OpenGL atlas exceeds maximum dimension " & $limit)
  result = ctx.initialAtlasSize
  while result < minimumSize:
    if result > limit div 2:
      raise newException(ValueError, "OpenGL atlas cannot grow beyond " & $limit)
    result *= 2

proc createAtlasTexture(ctx: OpenGlContext, size: int): Texture =
  result.width = size.GLint
  result.height = size.GLint
  result.componentType = GL_UNSIGNED_BYTE
  result.format = GL_RGBA
  result.internalFormat = GL_RGBA8
  # A shared mip chain eventually overlaps unrelated atlas entries. Like the
  # other backends, sample the base level and keep padding transparent.
  result.minFilter = if ctx.pixelate: minNearest else: minLinear
  result.magFilter = if ctx.pixelate: magNearest else: magLinear
  result.wrapS = wClampToEdge
  result.wrapT = wClampToEdge
  var empty = newSeq[ColorRGBA](size * size)
  bindTextureData(result.addr, empty[0].addr)

proc addMaskTexture(ctx: OpenGlContext, frameSize = vec2(1, 1)) =
  # Must be >0 for framebuffer creation below
  # Set to real value in beginFrame
  var maskTexture = Texture()
  maskTexture.width = frameSize.x.int32
  maskTexture.height = frameSize.y.int32
  maskTexture.componentType = GL_UNSIGNED_BYTE
  when defined(emscripten):
    maskTexture.format = GL_RGBA
    maskTexture.internalFormat = GL_RGBA8
  else:
    # Single-channel masks are enough for clip sampling in shaders (`.r`).
    # Some Wayland/EGL drivers reject RGBA data format with GL_R8 internal format.
    maskTexture.format = GL_RED
    maskTexture.internalFormat = GL_R8
  maskTexture.minFilter = minLinear
  if ctx.pixelate:
    maskTexture.magFilter = magNearest
  else:
    maskTexture.magFilter = magLinear
  when defined(emscripten):
    bindTextureData(maskTexture.addr, nil)
  else:
    try:
      bindTextureData(maskTexture.addr, nil)
    except GLerror:
      # Compatibility fallback for contexts that do not accept GL_R8/GL_RED.
      maskTexture.format = GL_RGBA
      maskTexture.internalFormat = GL_RGBA8
      bindTextureData(maskTexture.addr, nil)
  ctx.maskTextures.add(maskTexture)

proc createBackdropTexture(ctx: OpenGlContext, width, height: int): Texture =
  result.width = width.int32
  result.height = height.int32
  result.componentType = GL_UNSIGNED_BYTE
  result.format = GL_RGBA
  result.internalFormat = GL_RGBA8
  result.minFilter = minLinear
  if ctx.pixelate:
    result.magFilter = magNearest
  else:
    result.magFilter = magLinear
  result.wrapS = wClampToEdge
  result.wrapT = wClampToEdge
  bindTextureData(result.addr, nil)

proc ensureBackdropTexture(ctx: OpenGlContext, frameSize: Vec2) =
  let
    w = max(1, frameSize.x.int)
    h = max(1, frameSize.y.int)
  if ctx.backdropTexture.textureId != 0 and ctx.backdropTexture.width.int == w and
      ctx.backdropTexture.height.int == h:
    return
  let replacement = ctx.createBackdropTexture(w, h)
  glDeleteTextures(1, ctx.backdropTexture.textureId.addr)
  ctx.backdropTexture = replacement

proc ensureBackdropBlurTempTexture(ctx: OpenGlContext, frameSize: Vec2) =
  let
    w = max(1, frameSize.x.int)
    h = max(1, frameSize.y.int)
  if ctx.backdropBlurTempTexture.textureId != 0 and
      ctx.backdropBlurTempTexture.width.int == w and
      ctx.backdropBlurTempTexture.height.int == h:
    return
  let replacement = ctx.createBackdropTexture(w, h)
  glDeleteTextures(1, ctx.backdropBlurTempTexture.textureId.addr)
  ctx.backdropBlurTempTexture = replacement

proc loadGlslEsShaders(ctx: OpenGlContext) =
  ctx.lcdBlendSupported = false
  ctx.maskShader =
    newShaderStatic("glsl/emscripten/atlas.vert", "glsl/emscripten/mask.frag")
  ctx.mainShader =
    newShaderStatic("glsl/emscripten/atlas.vert", "glsl/emscripten/atlas.frag")
  ctx.rectMaskShader = newShaderStatic(
    "glsl/emscripten/atlas_rect_mask.vert", "glsl/emscripten/atlas_rect_mask.frag"
  )
  ctx.blurShader =
    newShaderStatic("glsl/emscripten/blur.vert", "glsl/emscripten/blur.frag")
  ctx.compositeShader =
    newShaderStatic("glsl/emscripten/blur.vert", "glsl/emscripten/composite.frag")

proc loadDesktopGlslShaders(ctx: OpenGlContext) =
  ctx.maskShader = newShaderStatic("glsl/atlas.vert", "glsl/mask.frag")
  ctx.mainShader = newShaderStatic("glsl/atlas.vert", "glsl/atlas.frag")
  ctx.rectMaskShader =
    newShaderStatic("glsl/atlas_rect_mask.vert", "glsl/atlas_rect_mask.frag")
  ctx.blurShader = newShaderStatic("glsl/blur.vert", "glsl/blur.frag")
  ctx.compositeShader = newShaderStatic("glsl/blur.vert", "glsl/composite.frag")
  ctx.lcdBlendSupported = true

proc newContext*(
    atlasSize = 1024,
    atlasMargin = 4,
    maxQuads = 1024,
    pixelate = false,
    pixelScale = 1.0,
): OpenGlContext =
  ## Creates a new context.
  info "Starting OpenGL Context",
    atlasSize = atlasSize,
    atlasMargin = atlasMargin,
    maxQuads = maxQuads,
    quadLimit = quadLimit,
    pixelate = pixelate,
    pixelScale = pixelScale
  if atlasSize <= 0 or atlasSize > atlasSizeLimit() or atlasMargin < 0 or
      atlasMargin > atlasSize div 2:
    raise newException(ValueError, "Invalid OpenGL atlas size or margin")
  if maxQuads <= 0 or maxQuads > quadLimit:
    raise newException(ValueError, &"Quads cannot exceed {quadLimit}")

  result = OpenGlContext()
  result.atlasSize = atlasSize
  result.initialAtlasSize = atlasSize
  result.atlasMargin = atlasMargin
  result.maxQuads = maxQuads
  result.mat = mat4()
  result.mats = newSeq[Mat4]()
  result.entries = initTable[Hash, Rect]()
  result.atlasEntryMeta = initTable[Hash, AtlasEntryMeta]()
  result.pixelate = pixelate
  result.pixelScale = pixelScale
  result.aaFactor = figbackend.DefaultSdfAaFactor
  result.textLcdFilteringEnabled = false
  result.textSubpixelPositioningEnabled = false
  result.textSubpixelGlyphVariantsEnabled = false
  result.textSubpixelShift = 0.0'f32

  result.heights = newSeq[uint16](atlasSize)
  result.atlasTexture = result.createAtlasTexture(atlasSize)
  result.ensureImageMessageSubscription()
  result.noteAtlasCreated()

  result.addMaskTexture()

  let useGlslEsShaders = currentContextUsesGlslEsShaderProfile()
  info "Selecting OpenGL shader profile",
    profile = if useGlslEsShaders: "GLSL ES" else: "desktop GLSL"
  if useGlslEsShaders:
    result.loadGlslEsShaders()
  else:
    try:
      result.loadDesktopGlslShaders()
    except ShaderCompilationError:
      info "OpenGL 3.30 failed, trying GLSL ES fallback"
      result.loadGlslEsShaders()

  result.positions.buffer.componentType = cGL_FLOAT
  result.positions.buffer.kind = bkVEC2
  result.positions.buffer.target = GL_ARRAY_BUFFER
  result.positions.buffer.usage = GL_STREAM_DRAW
  result.positions.data =
    newSeq[float32](result.positions.buffer.kind.componentCount() * maxQuads * 4)

  result.colors.buffer.componentType = GL_UNSIGNED_BYTE
  result.colors.buffer.kind = bkVEC4
  result.colors.buffer.target = GL_ARRAY_BUFFER
  result.colors.buffer.normalized = true
  result.colors.buffer.usage = GL_STREAM_DRAW
  result.colors.data =
    newSeq[uint8](result.colors.buffer.kind.componentCount() * maxQuads * 4)

  result.fillMidColors.buffer.componentType = GL_UNSIGNED_BYTE
  result.fillMidColors.buffer.kind = bkVEC4
  result.fillMidColors.buffer.target = GL_ARRAY_BUFFER
  result.fillMidColors.buffer.normalized = true
  result.fillMidColors.buffer.usage = GL_STREAM_DRAW
  result.fillMidColors.data =
    newSeq[uint8](result.fillMidColors.buffer.kind.componentCount() * maxQuads * 4)

  result.fillStopColors.buffer.componentType = GL_UNSIGNED_BYTE
  result.fillStopColors.buffer.kind = bkVEC4
  result.fillStopColors.buffer.target = GL_ARRAY_BUFFER
  result.fillStopColors.buffer.normalized = true
  result.fillStopColors.buffer.usage = GL_STREAM_DRAW
  result.fillStopColors.data =
    newSeq[uint8](result.fillStopColors.buffer.kind.componentCount() * maxQuads * 4)

  result.uvs.buffer.componentType = cGL_FLOAT
  result.uvs.buffer.kind = bkVEC2
  result.uvs.buffer.target = GL_ARRAY_BUFFER
  result.uvs.buffer.usage = GL_STREAM_DRAW
  result.uvs.data =
    newSeq[float32](result.uvs.buffer.kind.componentCount() * maxQuads * 4)

  result.sdfParams.buffer.componentType = cGL_FLOAT
  result.sdfParams.buffer.kind = bkVEC4
  result.sdfParams.buffer.target = GL_ARRAY_BUFFER
  result.sdfParams.buffer.usage = GL_STREAM_DRAW
  result.sdfParams.data =
    newSeq[float32](result.sdfParams.buffer.kind.componentCount() * maxQuads * 4)

  result.sdfRadii.buffer.componentType = cGL_FLOAT
  result.sdfRadii.buffer.kind = bkVEC4
  result.sdfRadii.buffer.target = GL_ARRAY_BUFFER
  result.sdfRadii.buffer.usage = GL_STREAM_DRAW
  result.sdfRadii.data =
    newSeq[float32](result.sdfRadii.buffer.kind.componentCount() * maxQuads * 4)

  when defined(emscripten):
    result.sdfModeAttr.buffer.componentType = cGL_FLOAT
  else:
    result.sdfModeAttr.buffer.componentType = GL_UNSIGNED_SHORT
  result.sdfModeAttr.buffer.kind = bkSCALAR
  result.sdfModeAttr.buffer.target = GL_ARRAY_BUFFER
  result.sdfModeAttr.buffer.usage = GL_STREAM_DRAW
  result.sdfModeAttr.data =
    newSeq[SdfModeData](result.sdfModeAttr.buffer.kind.componentCount() * maxQuads * 4)

  result.sdfFactors.buffer.componentType = cGL_FLOAT
  result.sdfFactors.buffer.kind = bkVEC2
  result.sdfFactors.buffer.target = GL_ARRAY_BUFFER
  result.sdfFactors.buffer.usage = GL_STREAM_DRAW
  result.sdfFactors.data =
    newSeq[float32](result.sdfFactors.buffer.kind.componentCount() * maxQuads * 4)

  result.subpixelShifts.buffer.componentType = cGL_FLOAT
  result.subpixelShifts.buffer.kind = bkSCALAR
  result.subpixelShifts.buffer.target = GL_ARRAY_BUFFER
  result.subpixelShifts.buffer.usage = GL_STREAM_DRAW
  result.subpixelShifts.data = newSeq[float32](maxQuads * 4)

  result.rectMaskParams.buffer.componentType = cGL_FLOAT
  result.rectMaskParams.buffer.kind = bkVEC4
  result.rectMaskParams.buffer.target = GL_ARRAY_BUFFER
  result.rectMaskParams.buffer.usage = GL_STREAM_DRAW
  result.rectMaskParams.data =
    newSeq[float32](result.rectMaskParams.buffer.kind.componentCount() * maxQuads * 4)

  result.rectMaskRadii.buffer.componentType = cGL_FLOAT
  result.rectMaskRadii.buffer.kind = bkVEC4
  result.rectMaskRadii.buffer.target = GL_ARRAY_BUFFER
  result.rectMaskRadii.buffer.usage = GL_STREAM_DRAW
  result.rectMaskRadii.data =
    newSeq[float32](result.rectMaskRadii.buffer.kind.componentCount() * maxQuads * 4)

  result.rectMaskMatX.buffer.componentType = cGL_FLOAT
  result.rectMaskMatX.buffer.kind = bkVEC4
  result.rectMaskMatX.buffer.target = GL_ARRAY_BUFFER
  result.rectMaskMatX.buffer.usage = GL_STREAM_DRAW
  result.rectMaskMatX.data =
    newSeq[float32](result.rectMaskMatX.buffer.kind.componentCount() * maxQuads * 4)

  result.rectMaskMatY.buffer.componentType = cGL_FLOAT
  result.rectMaskMatY.buffer.kind = bkVEC4
  result.rectMaskMatY.buffer.target = GL_ARRAY_BUFFER
  result.rectMaskMatY.buffer.usage = GL_STREAM_DRAW
  result.rectMaskMatY.data =
    newSeq[float32](result.rectMaskMatY.buffer.kind.componentCount() * maxQuads * 4)

  result.indices.buffer.componentType = GL_UNSIGNED_SHORT
  result.indices.buffer.kind = bkSCALAR
  result.indices.buffer.target = GL_ELEMENT_ARRAY_BUFFER
  result.indices.buffer.usage = GL_STATIC_DRAW
  result.indices.buffer.count = maxQuads * 6

  for i in 0 ..< maxQuads:
    let offset = i * 4
    result.indices.data.add(
      [
        (offset + 3).uint16,
        (offset + 0).uint16,
        (offset + 1).uint16,
        (offset + 2).uint16,
        (offset + 3).uint16,
        (offset + 1).uint16,
      ]
    )

  # Indices are only uploaded once
  bindBufferData(result.indices.buffer.addr, result.indices.data[0].addr)

  result.upload()
  result.uploadRectMasks()

  result.activeShader = result.mainShader

  # Main shader (atlas + SDF).
  glGenVertexArrays(1, result.vertexArrayId.addr)
  glBindVertexArray(result.vertexArrayId)
  result.mainShader.bindAttrib("vertexPos", result.positions.buffer)
  result.mainShader.bindAttrib("vertexColor", result.colors.buffer)
  result.mainShader.bindAttrib("vertexFillMidColor", result.fillMidColors.buffer)
  result.mainShader.bindAttrib("vertexFillStopColor", result.fillStopColors.buffer)
  result.mainShader.bindAttrib("vertexUv", result.uvs.buffer)
  result.mainShader.bindAttrib("vertexSdfParams", result.sdfParams.buffer)
  result.mainShader.bindAttrib("vertexSdfRadii", result.sdfRadii.buffer)
  result.mainShader.bindAttrib("vertexSdfMode", result.sdfModeAttr.buffer)
  result.mainShader.bindAttrib("vertexSdfFactors", result.sdfFactors.buffer)
  result.mainShader.bindAttrib("vertexSubpixelShift", result.subpixelShifts.buffer)

  # Main shader with per-vertex fast rect masks.
  glGenVertexArrays(1, result.rectMaskVertexArrayId.addr)
  glBindVertexArray(result.rectMaskVertexArrayId)
  result.rectMaskShader.bindAttrib("vertexPos", result.positions.buffer)
  result.rectMaskShader.bindAttrib("vertexColor", result.colors.buffer)
  result.rectMaskShader.bindAttrib("vertexFillMidColor", result.fillMidColors.buffer)
  result.rectMaskShader.bindAttrib("vertexFillStopColor", result.fillStopColors.buffer)
  result.rectMaskShader.bindAttrib("vertexUv", result.uvs.buffer)
  result.rectMaskShader.bindAttrib("vertexSdfParams", result.sdfParams.buffer)
  result.rectMaskShader.bindAttrib("vertexSdfRadii", result.sdfRadii.buffer)
  result.rectMaskShader.bindAttrib("vertexSdfMode", result.sdfModeAttr.buffer)
  result.rectMaskShader.bindAttrib("vertexSdfFactors", result.sdfFactors.buffer)
  result.rectMaskShader.bindAttrib("vertexSubpixelShift", result.subpixelShifts.buffer)
  result.rectMaskShader.bindAttrib("vertexRectMaskParams", result.rectMaskParams.buffer)
  result.rectMaskShader.bindAttrib("vertexRectMaskRadii", result.rectMaskRadii.buffer)
  result.rectMaskShader.bindAttrib("vertexRectMaskMatX", result.rectMaskMatX.buffer)
  result.rectMaskShader.bindAttrib("vertexRectMaskMatY", result.rectMaskMatY.buffer)

  # Mask shader.
  glGenVertexArrays(1, result.maskVertexArrayId.addr)
  glBindVertexArray(result.maskVertexArrayId)
  result.maskShader.bindAttrib("vertexPos", result.positions.buffer)
  result.maskShader.bindAttrib("vertexColor", result.colors.buffer)
  result.maskShader.bindAttrib("vertexUv", result.uvs.buffer)
  result.maskShader.bindAttrib("vertexSdfParams", result.sdfParams.buffer)
  result.maskShader.bindAttrib("vertexSdfRadii", result.sdfRadii.buffer)
  result.maskShader.bindAttrib("vertexSdfMode", result.sdfModeAttr.buffer)
  result.maskShader.bindAttrib("vertexSdfFactors", result.sdfFactors.buffer)
  result.maskShader.bindAttrib("vertexSubpixelShift", result.subpixelShifts.buffer)

  # Fullscreen triangle buffers for blur passes.
  result.blurPositions.componentType = cGL_FLOAT
  result.blurPositions.kind = bkVEC2
  result.blurPositions.target = GL_ARRAY_BUFFER
  result.blurPositions.usage = GL_STATIC_DRAW
  result.blurPositions.count = 3

  result.blurUvs.componentType = cGL_FLOAT
  result.blurUvs.kind = bkVEC2
  result.blurUvs.target = GL_ARRAY_BUFFER
  result.blurUvs.usage = GL_STATIC_DRAW
  result.blurUvs.count = 3

  let blurPosData: array[6, float32] =
    [-1.0'f32, -1.0'f32, 3.0'f32, -1.0'f32, -1.0'f32, 3.0'f32]
  let blurUvData: array[6, float32] =
    [0.0'f32, 0.0'f32, 2.0'f32, 0.0'f32, 0.0'f32, 2.0'f32]
  bindBufferData(result.blurPositions.addr, unsafeAddr blurPosData[0])
  bindBufferData(result.blurUvs.addr, unsafeAddr blurUvData[0])

  glGenVertexArrays(1, result.blurVertexArrayId.addr)
  glBindVertexArray(result.blurVertexArrayId)
  result.blurShader.bindAttrib("vertexPos", result.blurPositions)
  result.blurShader.bindAttrib("vertexUv", result.blurUvs)
  glGenVertexArrays(1, result.compositeVertexArrayId.addr)
  glBindVertexArray(result.compositeVertexArrayId)
  result.compositeShader.bindAttrib("vertexPos", result.blurPositions)
  result.compositeShader.bindAttrib("vertexUv", result.blurUvs)
  glBindVertexArray(result.vertexArrayId)

  # Create mask framebuffer
  glGenFramebuffers(1, result.maskFramebufferId.addr)
  result.setUpMaskFramebuffer()

  let status = glCheckFramebufferStatus(GL_FRAMEBUFFER)
  if status != GL_FRAMEBUFFER_COMPLETE:
    quit(&"Something wrong with mask framebuffer: {toHex(status.int32, 4)}")

  glGenFramebuffers(1, result.blurFramebufferId.addr)

  glBindFramebuffer(GL_FRAMEBUFFER, 0)

when HasDmabufApi:
  proc newOpenGlDmabufContext*(atlasSize = 1024, pixelScale = 1.0): OpenGlContext =
    ## Creates a surfaceless EGL OpenGL renderer with exportable DMA-BUF frames.
    ## If both buffers are leased, beginFrame raises DmabufBusyError.
    let state = newEglDmabuf()
    var initialized = false
    defer:
      if not initialized:
        state.close()
    try:
      result = newContext(atlasSize = atlasSize, pixelScale = pixelScale)
      result.dmabuf = state
      initialized = true
    except GLerror as error:
      raise newException(
        DmabufUnavailableError, "Could not initialize the OpenGL renderer", error
      )

  proc releaseBackendResources*(ctx: OpenGlContext) =
    ## Releases the EGL context and its graphics resources on the render thread.
    if ctx.dmabuf != nil:
      ctx.dmabuf.close()
      ctx.renderFramebuffer = 0
      ctx.frameBegun = false

  proc takeDmabufFrame*(ctx: OpenGlContext): DmabufFrame =
    ## Waits for the latest submitted DMA-BUF frame and takes its lease.
    ## Take it once after endFrame and before beginning another frame.
    if ctx.dmabuf == nil or ctx.frameBegun:
      raise newException(ValueError, "No submitted OpenGL DMA-BUF frame is available")
    ctx.dmabuf.takeDmabufFrame()

  method activateBackendContext*(ctx: OpenGlContext) =
    if ctx.dmabuf != nil:
      ctx.dmabuf.activate()

  method usesSharedFrames*(ctx: OpenGlContext): bool =
    ctx.dmabuf != nil

  method takeSharedFrame*(ctx: OpenGlContext): SharedFrame =
    if not ctx.usesSharedFrames():
      raise
        newException(SharedFrameUnavailableError, "This context cannot export frames")
    ctx.takeDmabufFrame()

  method closeSharedFrameContext*(ctx: OpenGlContext) =
    if not ctx.usesSharedFrames():
      raise newException(ValueError, "This context does not use shared frames")
    ctx.releaseBackendResources()

func `[]=`(t: var Table[Hash, Rect], key: string, rect: Rect) =
  t[hash(key)] = rect

func `[]`(t: var Table[Hash, Rect], key: string): Rect =
  t[hash(key)]

proc hash(v: Vec2): Hash =
  hash((v.x, v.y))

proc hash(radii: CornerRadii2D[float32]): Hash =
  for r in radii.x:
    result = result !& hash(r)
  for r in radii.y:
    result = result !& hash(r)

proc grow(ctx: OpenGlContext) =
  let nextSize = ctx.checkedAtlasSize(ctx.atlasSize + 1)
  ctx.flush()
  var nextTexture = ctx.createAtlasTexture(nextSize)
  let modern = hasModernTransferState()
  let framebufferTarget = if modern: GL_READ_FRAMEBUFFER else: GL_FRAMEBUFFER
  let framebufferBinding =
    if modern: GL_READ_FRAMEBUFFER_BINDING else: GL_FRAMEBUFFER_BINDING
  var oldFramebuffer: GLint
  var copyFramebuffer: GLuint
  glGetIntegerv(framebufferBinding, oldFramebuffer.addr)
  glGenFramebuffers(1, copyFramebuffer.addr)
  defer:
    glBindFramebuffer(framebufferTarget, oldFramebuffer.GLuint)
    glDeleteFramebuffers(1, copyFramebuffer.addr)
  glBindFramebuffer(framebufferTarget, copyFramebuffer)
  glFramebufferTexture2D(
    framebufferTarget, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, ctx.atlasTexture.textureId,
    0,
  )
  if modern:
    glReadBuffer(GL_COLOR_ATTACHMENT0)
  if glCheckFramebufferStatus(framebufferTarget) != GL_FRAMEBUFFER_COMPLETE:
    glDeleteTextures(1, nextTexture.textureId.addr)
    raise newException(ValueError, "Cannot copy the OpenGL atlas during growth")
  glBindTexture(GL_TEXTURE_2D, nextTexture.textureId)
  glCopyTexSubImage2D(
    GL_TEXTURE_2D, 0, 0, 0, 0, 0, ctx.atlasSize.GLsizei, ctx.atlasSize.GLsizei
  )
  glDeleteTextures(1, ctx.atlasTexture.textureId.addr)
  let ratio = ctx.atlasSize.float32 / nextSize.float32
  ctx.atlasTexture = nextTexture
  ctx.atlasSize = nextSize
  ctx.heights.setLen(nextSize)
  for bounds in ctx.entries.mvalues:
    bounds = bounds * ratio
  ctx.noteAtlasRebuilt()
  info "grow atlasSize", atlasSize = ctx.atlasSize

proc findEmptyRect(ctx: OpenGlContext, width, height: int): Rect =
  let limit = atlasSizeLimit() - ctx.atlasMargin * 2
  if width <= 0 or height <= 0 or width > limit or height > limit:
    raise newException(ValueError, "Image does not fit within the OpenGL atlas limit")
  let imgWidth = width + ctx.atlasMargin * 2
  let imgHeight = height + ctx.atlasMargin * 2

  var lowest = ctx.atlasSize
  var at = 0
  for i in 0 .. ctx.atlasSize - 1:
    var v = int(ctx.heights[i])
    if v < lowest:
      # found low point, is it consecutive?
      var fit = true
      for j in 0 ..< imgWidth:
        if i + j >= ctx.atlasSize:
          fit = false
          break
        if int(ctx.heights[i + j]) > v:
          fit = false
          break
      if fit:
        # found!
        lowest = v
        at = i

  if lowest + imgHeight > ctx.atlasSize:
    #raise newException(Exception, "OpenGlContext Atlas is full")
    ctx.grow()
    return ctx.findEmptyRect(width, height)

  for j in at .. at + imgWidth - 1:
    ctx.heights[j] = uint16(lowest + imgHeight)

  var rect = rect(
    float32(at + ctx.atlasMargin),
    float32(lowest + ctx.atlasMargin),
    float32(width),
    float32(height),
  )

  return rect

proc uploadAtlasImage(ctx: OpenGlContext, x, y: int, image: Image) =
  if ctx.atlasMargin == 0:
    updateSubImage(ctx.atlasTexture, x, y, image)
  else:
    # Emulate clamp-to-edge for each atlas entry under bilinear filtering.
    let padded = newImage(image.width + 2, image.height + 2)
    for row in 0 ..< padded.height:
      for col in 0 ..< padded.width:
        padded[col, row] =
          image[clamp(col - 1, 0, image.width - 1), clamp(row - 1, 0, image.height - 1)]
    updateSubImage(ctx.atlasTexture, x - 1, y - 1, padded)

method putImage*(ctx: OpenGlContext, path: Hash, image: Image) =
  if image.isNil:
    raise newException(ValueError, "Cannot upload a nil image")
  let rect = ctx.findEmptyRect(image.width, image.height)
  ctx.entries[path] = rect / float(ctx.atlasSize)
  ctx.markGeneratedEntry(path)
  ctx.uploadAtlasImage(int(rect.x), int(rect.y), image)

method addImage*(ctx: OpenGlContext, key: Hash, image: Image) =
  ctx.putImage(key, image)

method updateImage*(ctx: OpenGlContext, path: Hash, image: Image) =
  ## Updates an image that was put there with putImage.
  ## Useful for things like video.
  ## * Must be the same size.
  ## * This does not set mipmaps.
  let rect = ctx.entries[path]
  if image.isNil or round(rect.w * ctx.atlasSize.float32).int != image.width or
      round(rect.h * ctx.atlasSize.float32).int != image.height:
    raise newException(ValueError, "Atlas updates must keep the original image size")
  ctx.flush()
  ctx.uploadAtlasImage(
    round(rect.x * ctx.atlasSize.float32).int,
    round(rect.y * ctx.atlasSize.float32).int,
    image,
  )

proc logFlippy(flippy: Flippy, file: string) =
  debug "putFlippy file",
    fwidth = $flippy.width, fheight = $flippy.height, flippyPath = file

proc putFlippy*(ctx: OpenGlContext, path: Hash, flippy: Flippy) =
  if flippy.mipmaps.len == 0:
    raise newException(ValueError, "Cannot upload an empty Flippy image")
  logFlippy(flippy, $path)
  ctx.putImage(path, flippy.mipmaps[0])

method putImage*(ctx: OpenGlContext, imgObj: ImgObj) =
  ## puts an ImgObj wrapper with either a flippy or image format
  case imgObj.kind
  of FlippyImg:
    ctx.putFlippy(imgObj.id.Hash, imgObj.flippy)
  of PixieImg:
    ctx.putImage(imgObj.id.Hash, imgObj.pimg)
  ctx.markImageEntry(imgObj.id)

method clearImageAtlas*(ctx: OpenGlContext) =
  ctx.resetImageAtlas(ctx.initialAtlasSize)

method resetImageAtlas*(ctx: OpenGlContext, minimumSize: int) =
  let nextSize = ctx.checkedAtlasSize(minimumSize)
  ctx.flush()
  let nextTexture = ctx.createAtlasTexture(nextSize)
  glDeleteTextures(1, ctx.atlasTexture.textureId.addr)
  ctx.atlasSize = nextSize
  ctx.entries.clear()
  ctx.atlasEntryMeta.clear()
  ctx.heights = newSeq[uint16](ctx.atlasSize)
  ctx.atlasTexture = nextTexture
  ctx.noteAtlasRebuilt()

proc flush(ctx: OpenGlContext, maskTextureRead: int = -1) =
  ## Flips - draws current buffer and starts a new one.
  if ctx.quadCount == 0:
    return

  let maskTextureRead =
    if maskTextureRead >= 0:
      maskTextureRead
    elif ctx.maskBegun:
      ctx.maskTextureWrite - 1
    else:
      ctx.maskTextureWrite
  let useRectMaskShader = not ctx.maskBegun and ctx.batchHasRectMask
  ctx.activeShader =
    if ctx.maskBegun:
      ctx.maskShader
    elif useRectMaskShader:
      ctx.rectMaskShader
    else:
      ctx.mainShader

  ctx.upload()
  if useRectMaskShader:
    ctx.uploadRectMasks()

  glUseProgram(ctx.activeShader.programId)
  glBindVertexArray(
    if ctx.maskBegun:
      ctx.maskVertexArrayId
    elif useRectMaskShader:
      ctx.rectMaskVertexArrayId
    else:
      ctx.vertexArrayId
  )

  if ctx.activeShader.hasUniform("windowFrame"):
    ctx.activeShader.setUniform("windowFrame", ctx.frameSize.x, ctx.frameSize.y)
  ctx.activeShader.setUniform("proj", ctx.proj)

  if ctx.activeShader.hasUniform("aaFactor"):
    ctx.activeShader.setUniform("aaFactor", ctx.aaFactor)

  if ctx.activeShader.hasUniform("maskTexEnabled"):
    ctx.activeShader.setUniform("maskTexEnabled", maskTextureRead != 0)

  if ctx.activeShader.hasUniform("atlasTexelSize"):
    let texel = 1.0'f32 / max(ctx.atlasSize.float32, 1.0'f32)
    ctx.activeShader.setUniform("atlasTexelSize", texel, texel)

  if ctx.activeShader.hasUniform("subpixelPositioningEnabled"):
    ctx.activeShader.setUniform(
      "subpixelPositioningEnabled", ctx.textSubpixelPositioningEnabled
    )

  # Transparent targets use mean coverage so the result can be composited.
  let lcdBlend =
    ctx.frameHasOpaqueBackdrop and ctx.batchHasLcdText and not ctx.maskBegun
  if ctx.activeShader.hasUniform("lcdBlendEnabled"):
    ctx.activeShader.setUniform("lcdBlendEnabled", lcdBlend)

  if ctx.activeShader.hasUniform("atlasTex"):
    glActiveTexture(GL_TEXTURE0)
    glBindTexture(GL_TEXTURE_2D, ctx.atlasTexture.textureId)
    ctx.activeShader.setUniform("atlasTex", 0)

  if ctx.activeShader.hasUniform("maskTex"):
    if maskTextureRead != 0:
      glActiveTexture(GL_TEXTURE1)
      glBindTexture(GL_TEXTURE_2D, ctx.maskTextures[maskTextureRead].textureId)
      ctx.activeShader.setUniform("maskTex", 1)

  if ctx.activeShader.hasUniform("backdropTex"):
    glActiveTexture(GL_TEXTURE2)
    glBindTexture(GL_TEXTURE_2D, ctx.backdropTexture.textureId)
    ctx.activeShader.setUniform("backdropTex", 2)

  ctx.activeShader.bindUniforms()

  if lcdBlend:
    # Dual-source blending: the shader's second output holds a coverage for
    # each color channel, so LCD glyphs blend red, green and blue separately.
    glBlendFuncSeparate(
      GL_ONE, GL_ONE_MINUS_SRC1_COLOR, GL_ONE, GL_ONE_MINUS_SRC1_ALPHA
    )

  glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, ctx.indices.buffer.bufferId)
  glDrawElements(
    GL_TRIANGLES, ctx.indices.buffer.count.GLint, ctx.indices.buffer.componentType, nil
  )

  if lcdBlend:
    glBlendFuncSeparate(
      GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA, GL_ONE, GL_ONE_MINUS_SRC_ALPHA
    )

  ctx.quadCount = 0
  ctx.batchHasRectMask = false
  ctx.batchHasLcdText = false

proc checkBatch(ctx: OpenGlContext) =
  if ctx.quadCount == ctx.maxQuads:
    # ctx is full dump the images in the ctx now and start a new batch
    if ctx.maskBegun:
      ctx.flush(ctx.maskTextureWrite - 1)
    else:
      ctx.flush()

proc setVert2(buf: var seq[float32], i: int, v: Vec2) =
  buf[i * 2 + 0] = v.x
  buf[i * 2 + 1] = v.y

proc setVert1(buf: var seq[float32], i: int, v: float32) =
  buf[i] = v

proc setVert4(buf: var seq[float32], i: int, v: Vec4) =
  buf[i * 4 + 0] = v.x
  buf[i * 4 + 1] = v.y
  buf[i * 4 + 2] = v.z
  buf[i * 4 + 3] = v.w

proc setVertColor(buf: var seq[uint8], i: int, color: ColorRGBA) =
  buf[i * 4 + 0] = color.r
  buf[i * 4 + 1] = color.g
  buf[i * 4 + 2] = color.b
  buf[i * 4 + 3] = color.a

type PackedCornerRadii = tuple[values: Vec4, elliptical: bool]

func clampRadius(radius, maxRadius: float32): float32 =
  if radius <= 0.0'f32:
    0.0'f32
  else:
    max(1.0'f32, min(radius, maxRadius)).round()

func roundedRadiiVec(
    radii: CornerRadii2D[float32], halfExtents: Vec2
): PackedCornerRadii =
  ## Retain the old scalar encoding for circular corners. Elliptical corners
  ## use two normalized 12-bit components packed into each float.
  if radii.isCircular:
    let maxRadius = min(halfExtents.x, halfExtents.y)
    let radiiClamped = [
      dcTopLeft: clampRadius(radii.x[dcTopLeft], maxRadius),
      dcTopRight: clampRadius(radii.x[dcTopRight], maxRadius),
      dcBottomLeft: clampRadius(radii.x[dcBottomLeft], maxRadius),
      dcBottomRight: clampRadius(radii.x[dcBottomRight], maxRadius),
    ]
    return (
      values: vec4(
        radiiClamped[dcTopRight],
        radiiClamped[dcBottomRight],
        radiiClamped[dcTopLeft],
        radiiClamped[dcBottomLeft],
      ),
      elliptical: false,
    )

  let radiiX = [
    dcTopLeft: (clampRadius(radii.x[dcTopLeft], halfExtents.x)),
    dcTopRight: (clampRadius(radii.x[dcTopRight], halfExtents.x)),
    dcBottomLeft: (clampRadius(radii.x[dcBottomLeft], halfExtents.x)),
    dcBottomRight: (clampRadius(radii.x[dcBottomRight], halfExtents.x)),
  ]
  let radiiY = [
    dcTopLeft: clampRadius(radii.y[dcTopLeft], halfExtents.y),
    dcTopRight: clampRadius(radii.y[dcTopRight], halfExtents.y),
    dcBottomLeft: clampRadius(radii.y[dcBottomLeft], halfExtents.y),
    dcBottomRight: clampRadius(radii.y[dcBottomRight], halfExtents.y),
  ]
  let circleMaxRadius = min(halfExtents.x, halfExtents.y)
  func pack(radiusX, radiusY: float32): float32 =
    let
      quantizedX = round(
        clamp(radiusX / max(halfExtents.x, 0.000001'f32), 0.0'f32, 1.0'f32) * 4095.0'f32
      )
      quantizedY = round(
        clamp(radiusY / max(halfExtents.y, 0.000001'f32), 0.0'f32, 1.0'f32) * 4095.0'f32
      )
    quantizedX + quantizedY * 4096.0'f32

  func encodeCorner(corner: DirectionCorners): float32 =
    let
      sameInputAxes = radii.x[corner] == radii.y[corner]
      circleRadius = clampRadius(radii.x[corner], circleMaxRadius)
    if sameInputAxes:
      # A mixed primitive may still contain a circular corner. Preserve the
      # legacy radius clamp and mark it for the shader's circle SDF.
      return -(circleRadius + 1.0'f32)
    if radiiX[corner] == radiiY[corner]:
      return -(radiiX[corner] + 1.0'f32)
    pack(radiiX[corner], radiiY[corner])

  (
    values: vec4(
      encodeCorner(dcTopRight),
      encodeCorner(dcBottomRight),
      encodeCorner(dcTopLeft),
      encodeCorner(dcBottomLeft),
    ),
    elliptical: true,
  )

proc activeSubpixelShift(ctx: OpenGlContext): float32 =
  if not ctx.textSubpixelPositioningEnabled:
    return 0.0'f32
  max(0.0'f32, min(ctx.textSubpixelShift, 0.999'f32))

proc setQuadSubpixelShift(ctx: OpenGlContext, offset: int) =
  let shift = ctx.activeSubpixelShift()
  ctx.subpixelShifts.data.setVert1(offset + 0, shift)
  ctx.subpixelShifts.data.setVert1(offset + 1, shift)
  ctx.subpixelShifts.data.setVert1(offset + 2, shift)
  ctx.subpixelShifts.data.setVert1(offset + 3, shift)

proc makeRectMask(
    ctx: OpenGlContext, maskRect: Rect, radii: CornerRadii2D[float32]
): RectMask =
  let
    halfExtents = maskRect.wh * 0.5'f32
    center = maskRect.xy + halfExtents
    invMat = ctx.mat.inverse()
    packedRadii = roundedRadiiVec(radii, halfExtents)
  RectMask(
    kind: rmkFast,
    params: vec4(center.x, center.y, halfExtents.x, halfExtents.y),
    radii: packedRadii.values,
    matX: vec4(invMat[0, 0], invMat[1, 0], invMat[3, 0], 1.0'f32),
    matY: vec4(
      invMat[0, 1],
      invMat[1, 1],
      invMat[3, 1],
      if packedRadii.elliptical: 1.0'f32 else: 0.0'f32,
    ),
  )

proc setRectMaskVert4(
    ctx: OpenGlContext, offset: int, params, radii, matX, matY: Vec4
) =
  for i in 0 ..< 4:
    ctx.rectMaskParams.data.setVert4(offset + i, params)
    ctx.rectMaskRadii.data.setVert4(offset + i, radii)
    ctx.rectMaskMatX.data.setVert4(offset + i, matX)
    ctx.rectMaskMatY.data.setVert4(offset + i, matY)

proc setDisabledRectMaskVerts(ctx: OpenGlContext, firstVertex, vertexCount: int) =
  let
    params = vec4(0.0'f32, 0.0'f32, -1.0'f32, -1.0'f32)
    zero4 = vec4(0.0'f32)
  for i in firstVertex ..< firstVertex + vertexCount:
    ctx.rectMaskParams.data.setVert4(i, params)
    ctx.rectMaskRadii.data.setVert4(i, zero4)
    ctx.rectMaskMatX.data.setVert4(i, zero4)
    ctx.rectMaskMatY.data.setVert4(i, zero4)

proc setRectMaskVert4(ctx: OpenGlContext, offset: int) =
  if ctx.maskBegun:
    return

  var
    hasRectMask = false
    params = vec4(0.0'f32)
    radii = vec4(0.0'f32)
    matX = vec4(0.0'f32)
    matY = vec4(0.0'f32)

  if ctx.rectMaskStack.len > 0:
    for i in countdown(ctx.rectMaskStack.len - 1, 0):
      let rectMask = ctx.rectMaskStack[i]
      if rectMask.kind in {rmkFast, rmkFastIsolated}:
        hasRectMask = true
        params = rectMask.params
        radii = rectMask.radii
        matX = rectMask.matX
        matY = rectMask.matY
        break

  if hasRectMask:
    if not ctx.batchHasRectMask:
      ctx.setDisabledRectMaskVerts(0, offset)
      ctx.batchHasRectMask = true
    ctx.setRectMaskVert4(offset, params, radii, matX, matY)
  elif ctx.batchHasRectMask:
    ctx.setDisabledRectMaskVerts(offset, 4)

template setRectMaskVert4IfNeeded(ctx: OpenGlContext, offset: int) =
  if not ctx.maskBegun and (ctx.batchHasRectMask or ctx.rectMaskStack.len > 0):
    ctx.setRectMaskVert4(offset)

func `*`*(m: Mat4, v: Vec2): Vec2 =
  (m * vec3(v.x, v.y, 0.0)).xy

proc drawQuad*(
    ctx: OpenGlContext,
    verts: array[4, Vec2],
    uvs: array[4, Vec2],
    colors: array[4, ColorRGBA],
) =
  ctx.checkBatch()

  let zero4 = vec4(0.0'f32)
  let offset = ctx.quadCount * 4
  ctx.positions.data.setVert2(offset + 0, verts[0])
  ctx.positions.data.setVert2(offset + 1, verts[1])
  ctx.positions.data.setVert2(offset + 2, verts[2])
  ctx.positions.data.setVert2(offset + 3, verts[3])

  ctx.uvs.data.setVert2(offset + 0, uvs[0])
  ctx.uvs.data.setVert2(offset + 1, uvs[1])
  ctx.uvs.data.setVert2(offset + 2, uvs[2])
  ctx.uvs.data.setVert2(offset + 3, uvs[3])

  ctx.colors.data.setVertColor(offset + 0, colors[0])
  ctx.colors.data.setVertColor(offset + 1, colors[1])
  ctx.colors.data.setVertColor(offset + 2, colors[2])
  ctx.colors.data.setVertColor(offset + 3, colors[3])

  ctx.sdfParams.data.setVert4(offset + 0, zero4)
  ctx.sdfParams.data.setVert4(offset + 1, zero4)
  ctx.sdfParams.data.setVert4(offset + 2, zero4)
  ctx.sdfParams.data.setVert4(offset + 3, zero4)

  ctx.sdfRadii.data.setVert4(offset + 0, zero4)
  ctx.sdfRadii.data.setVert4(offset + 1, zero4)
  ctx.sdfRadii.data.setVert4(offset + 2, zero4)
  ctx.sdfRadii.data.setVert4(offset + 3, zero4)

  let defaultFactors = vec2(0.0'f32, 0.0'f32)
  ctx.sdfFactors.data.setVert2(offset + 0, defaultFactors)
  ctx.sdfFactors.data.setVert2(offset + 1, defaultFactors)
  ctx.sdfFactors.data.setVert2(offset + 2, defaultFactors)
  ctx.sdfFactors.data.setVert2(offset + 3, defaultFactors)

  # atlas fragment mode
  when defined(emscripten):
    let modeVal = 0.0'f32
  else:
    let modeVal = 0'u16
  ctx.sdfModeAttr.data[offset + 0] = modeVal
  ctx.sdfModeAttr.data[offset + 1] = modeVal
  ctx.sdfModeAttr.data[offset + 2] = modeVal
  ctx.sdfModeAttr.data[offset + 3] = modeVal
  ctx.setQuadSubpixelShift(offset)
  ctx.setRectMaskVert4IfNeeded(offset)

  inc ctx.quadCount

method drawFilledQuad*(
    ctx: OpenGlContext, verts: array[4, Vec2], colors: array[4, ColorRGBA]
) =
  const imgKey = hash("rect")
  if imgKey notin ctx.entries:
    var image = newImage(4, 4)
    image.fill(rgba(255, 255, 255, 255))
    ctx.putImage(imgKey, image)

  let
    uv = ctx.entries[imgKey].xy + ctx.entries[imgKey].wh / 2.0'f32
    uvQuad = [uv, uv, uv, uv]

  # Filled geometry can be thinner than a pixel; snapping collapses its edges.
  let posQuad =
    [ctx.mat * verts[0], ctx.mat * verts[1], ctx.mat * verts[2], ctx.mat * verts[3]]
  ctx.drawQuad(posQuad, uvQuad, colors)

type SdfMode* = figbackend.SdfMode

const
  SdfFillSolidOrVertex = 0
  SdfFillLinear3X = 1
  SdfFillLinear3Y = 2
  SdfFillLinear3DiagTLBR = 3
  SdfFillLinear3DiagBLTR = 4
  SdfEllipticalRadiiFlag = 128
  SdfFillModeShift = 256

func linear3FillMode(axis: FillGradientAxis): int =
  case axis
  of fgaX: SdfFillLinear3X
  of fgaY: SdfFillLinear3Y
  of fgaDiagTLBR: SdfFillLinear3DiagTLBR
  of fgaDiagBLTR: SdfFillLinear3DiagBLTR

func encodeSdfMode(
    mode: SdfMode, fillMode: int, ellipticalRadii: bool = false
): SdfModeData =
  let packed =
    mode.int + (if ellipticalRadii: SdfEllipticalRadiiFlag else: 0) +
    fillMode * SdfFillModeShift
  when SdfModeData is float32: packed.float32 else: packed.uint16

proc setFillExtraColors(
    ctx: OpenGlContext, offset: int, midColor, stopColor: ColorRGBA
) =
  ctx.fillMidColors.data.setVertColor(offset + 0, midColor)
  ctx.fillMidColors.data.setVertColor(offset + 1, midColor)
  ctx.fillMidColors.data.setVertColor(offset + 2, midColor)
  ctx.fillMidColors.data.setVertColor(offset + 3, midColor)
  ctx.fillStopColors.data.setVertColor(offset + 0, stopColor)
  ctx.fillStopColors.data.setVertColor(offset + 1, stopColor)
  ctx.fillStopColors.data.setVertColor(offset + 2, stopColor)
  ctx.fillStopColors.data.setVertColor(offset + 3, stopColor)

proc drawUvRectAtlasSdf(
    ctx: OpenGlContext,
    at, to: Vec2,
    uvAt, uvTo: Vec2,
    color: Color,
    mode: SdfMode,
    factors: Vec2,
    params: Vec4 = vec4(0.0'f32),
) =
  ctx.checkBatch()

  assert ctx.quadCount < ctx.maxQuads

  let
    posQuad = [
      ctx.mat * vec2(at.x, to.y),
      ctx.mat * vec2(to.x, to.y),
      ctx.mat * vec2(to.x, at.y),
      ctx.mat * vec2(at.x, at.y),
    ]
    uvQuad = [
      vec2(uvAt.x, uvTo.y),
      vec2(uvTo.x, uvTo.y),
      vec2(uvTo.x, uvAt.y),
      vec2(uvAt.x, uvAt.y),
    ]

  let offset = ctx.quadCount * 4
  ctx.positions.data.setVert2(offset + 0, posQuad[0])
  ctx.positions.data.setVert2(offset + 1, posQuad[1])
  ctx.positions.data.setVert2(offset + 2, posQuad[2])
  ctx.positions.data.setVert2(offset + 3, posQuad[3])

  ctx.uvs.data.setVert2(offset + 0, uvQuad[0])
  ctx.uvs.data.setVert2(offset + 1, uvQuad[1])
  ctx.uvs.data.setVert2(offset + 2, uvQuad[2])
  ctx.uvs.data.setVert2(offset + 3, uvQuad[3])

  let rgba = color.rgba()
  ctx.colors.data.setVertColor(offset + 0, rgba)
  ctx.colors.data.setVertColor(offset + 1, rgba)
  ctx.colors.data.setVertColor(offset + 2, rgba)
  ctx.colors.data.setVertColor(offset + 3, rgba)

  ctx.sdfParams.data.setVert4(offset + 0, params)
  ctx.sdfParams.data.setVert4(offset + 1, params)
  ctx.sdfParams.data.setVert4(offset + 2, params)
  ctx.sdfParams.data.setVert4(offset + 3, params)

  let zero4 = vec4(0.0'f32)
  ctx.sdfRadii.data.setVert4(offset + 0, zero4)
  ctx.sdfRadii.data.setVert4(offset + 1, zero4)
  ctx.sdfRadii.data.setVert4(offset + 2, zero4)
  ctx.sdfRadii.data.setVert4(offset + 3, zero4)

  ctx.sdfFactors.data.setVert2(offset + 0, factors)
  ctx.sdfFactors.data.setVert2(offset + 1, factors)
  ctx.sdfFactors.data.setVert2(offset + 2, factors)
  ctx.sdfFactors.data.setVert2(offset + 3, factors)

  when defined(emscripten):
    let modeVal = mode.int.float32
  else:
    let modeVal = mode.int.uint16
  ctx.sdfModeAttr.data[offset + 0] = modeVal
  ctx.sdfModeAttr.data[offset + 1] = modeVal
  ctx.sdfModeAttr.data[offset + 2] = modeVal
  ctx.sdfModeAttr.data[offset + 3] = modeVal
  ctx.setQuadSubpixelShift(offset)
  ctx.setRectMaskVert4IfNeeded(offset)

  inc ctx.quadCount

proc imageUvBounds(rect: Rect, flipY: bool): tuple[uvAt: Vec2, uvTo: Vec2]

method drawMsdfImage*(
    ctx: OpenGlContext,
    imageId: Hash,
    pos: Vec2 = vec2(0, 0),
    color = color(1, 1, 1, 1),
    size: Vec2,
    pxRange: float32,
    sdThreshold: float32 = 0.5,
    strokeWeight: float32 = 0.0'f32,
    flipY: bool = false,
) =
  var rect: Rect
  if not ctx.tryGetImageRect(imageId, rect):
    return
  let (uvAt, uvTo) = imageUvBounds(rect, flipY)
  let strokeW = max(0.0'f32, strokeWeight)
  let params = vec4(ctx.atlasSize.float32, strokeW, 0.0'f32, 0.0'f32)
  let modeSel: SdfMode =
    if strokeW > 0.0'f32: SdfMode.sdfModeMsdfAnnular else: SdfMode.sdfModeMsdf
  ctx.drawUvRectAtlasSdf(
    at = pos,
    to = pos + size,
    uvAt = uvAt,
    uvTo = uvTo,
    color = color,
    mode = modeSel,
    factors = vec2(pxRange, sdThreshold),
    params = params,
  )

method drawMtsdfImage*(
    ctx: OpenGlContext,
    imageId: Hash,
    pos: Vec2 = vec2(0, 0),
    color = color(1, 1, 1, 1),
    size: Vec2,
    pxRange: float32,
    sdThreshold: float32 = 0.5,
    strokeWeight: float32 = 0.0'f32,
    flipY: bool = false,
) =
  var rect: Rect
  if not ctx.tryGetImageRect(imageId, rect):
    return
  let (uvAt, uvTo) = imageUvBounds(rect, flipY)
  let strokeW = max(0.0'f32, strokeWeight)
  let params = vec4(ctx.atlasSize.float32, strokeW, 0.0'f32, 0.0'f32)
  let modeSel: SdfMode =
    if strokeW > 0.0'f32: SdfMode.sdfModeMtsdfAnnular else: SdfMode.sdfModeMtsdf
  ctx.drawUvRectAtlasSdf(
    at = pos,
    to = pos + size,
    uvAt = uvAt,
    uvTo = uvTo,
    color = color,
    mode = modeSel,
    factors = vec2(pxRange, sdThreshold),
    params = params,
  )

method sdfAaFactor*(ctx: OpenGlContext): float32 =
  ctx.aaFactor

method setSdfAaFactor*(ctx: OpenGlContext, aaFactor: float32) =
  if ctx.aaFactor == aaFactor:
    return
  ctx.flush()
  ctx.aaFactor = aaFactor

proc setSdfGlobals*(ctx: OpenGlContext, aaFactor: float32) =
  ctx.setSdfAaFactor(aaFactor)

proc drawUvRect(ctx: OpenGlContext, at, to: Vec2, uvAt, uvTo: Vec2, color: Color) =
  ## Adds an image rect with a path to an ctx
  ctx.checkBatch()

  assert ctx.quadCount < ctx.maxQuads

  let
    posQuad = [
      ctx.mat * vec2(at.x, to.y),
      ctx.mat * vec2(to.x, to.y),
      ctx.mat * vec2(to.x, at.y),
      ctx.mat * vec2(at.x, at.y),
    ]
    uvQuad = [
      vec2(uvAt.x, uvTo.y),
      vec2(uvTo.x, uvTo.y),
      vec2(uvTo.x, uvAt.y),
      vec2(uvAt.x, uvAt.y),
    ]

  let offset = ctx.quadCount * 4
  ctx.positions.data.setVert2(offset + 0, posQuad[0])
  ctx.positions.data.setVert2(offset + 1, posQuad[1])
  ctx.positions.data.setVert2(offset + 2, posQuad[2])
  ctx.positions.data.setVert2(offset + 3, posQuad[3])

  ctx.uvs.data.setVert2(offset + 0, uvQuad[0])
  ctx.uvs.data.setVert2(offset + 1, uvQuad[1])
  ctx.uvs.data.setVert2(offset + 2, uvQuad[2])
  ctx.uvs.data.setVert2(offset + 3, uvQuad[3])

  let rgba = color.rgba()
  ctx.colors.data.setVertColor(offset + 0, rgba)
  ctx.colors.data.setVertColor(offset + 1, rgba)
  ctx.colors.data.setVertColor(offset + 2, rgba)
  ctx.colors.data.setVertColor(offset + 3, rgba)

  let zero4 = vec4(0.0'f32)
  ctx.sdfParams.data.setVert4(offset + 0, zero4)
  ctx.sdfParams.data.setVert4(offset + 1, zero4)
  ctx.sdfParams.data.setVert4(offset + 2, zero4)
  ctx.sdfParams.data.setVert4(offset + 3, zero4)

  ctx.sdfRadii.data.setVert4(offset + 0, zero4)
  ctx.sdfRadii.data.setVert4(offset + 1, zero4)
  ctx.sdfRadii.data.setVert4(offset + 2, zero4)
  ctx.sdfRadii.data.setVert4(offset + 3, zero4)

  let defaultFactors = vec2(0.0'f32, 0.0'f32)
  ctx.sdfFactors.data.setVert2(offset + 0, defaultFactors)
  ctx.sdfFactors.data.setVert2(offset + 1, defaultFactors)
  ctx.sdfFactors.data.setVert2(offset + 2, defaultFactors)
  ctx.sdfFactors.data.setVert2(offset + 3, defaultFactors)

  when defined(emscripten):
    let modeVal = 0.0'f32
  else:
    let modeVal = 0'u16
  ctx.sdfModeAttr.data[offset + 0] = modeVal
  ctx.sdfModeAttr.data[offset + 1] = modeVal
  ctx.sdfModeAttr.data[offset + 2] = modeVal
  ctx.sdfModeAttr.data[offset + 3] = modeVal
  ctx.setQuadSubpixelShift(offset)
  ctx.setRectMaskVert4IfNeeded(offset)

  inc ctx.quadCount

proc drawUvRect(
    ctx: OpenGlContext,
    at, to: Vec2,
    uvAt, uvTo: Vec2,
    colors: array[4, ColorRGBA],
    mode = 0,
) =
  ## Adds an image rect with explicit per-vertex colors, drawn with the
  ## shader's sdf `mode` (plain atlas sampling by default).
  ctx.checkBatch()

  assert ctx.quadCount < ctx.maxQuads

  let
    posQuad = [
      ctx.mat * vec2(at.x, to.y),
      ctx.mat * vec2(to.x, to.y),
      ctx.mat * vec2(to.x, at.y),
      ctx.mat * vec2(at.x, at.y),
    ]
    uvQuad = [
      vec2(uvAt.x, uvTo.y),
      vec2(uvTo.x, uvTo.y),
      vec2(uvTo.x, uvAt.y),
      vec2(uvAt.x, uvAt.y),
    ]

  let offset = ctx.quadCount * 4
  ctx.positions.data.setVert2(offset + 0, posQuad[0])
  ctx.positions.data.setVert2(offset + 1, posQuad[1])
  ctx.positions.data.setVert2(offset + 2, posQuad[2])
  ctx.positions.data.setVert2(offset + 3, posQuad[3])

  ctx.uvs.data.setVert2(offset + 0, uvQuad[0])
  ctx.uvs.data.setVert2(offset + 1, uvQuad[1])
  ctx.uvs.data.setVert2(offset + 2, uvQuad[2])
  ctx.uvs.data.setVert2(offset + 3, uvQuad[3])

  ctx.colors.data.setVertColor(offset + 0, colors[0])
  ctx.colors.data.setVertColor(offset + 1, colors[1])
  ctx.colors.data.setVertColor(offset + 2, colors[2])
  ctx.colors.data.setVertColor(offset + 3, colors[3])

  let zero4 = vec4(0.0'f32)
  ctx.sdfParams.data.setVert4(offset + 0, zero4)
  ctx.sdfParams.data.setVert4(offset + 1, zero4)
  ctx.sdfParams.data.setVert4(offset + 2, zero4)
  ctx.sdfParams.data.setVert4(offset + 3, zero4)

  ctx.sdfRadii.data.setVert4(offset + 0, zero4)
  ctx.sdfRadii.data.setVert4(offset + 1, zero4)
  ctx.sdfRadii.data.setVert4(offset + 2, zero4)
  ctx.sdfRadii.data.setVert4(offset + 3, zero4)

  let defaultFactors = vec2(0.0'f32, 0.0'f32)
  ctx.sdfFactors.data.setVert2(offset + 0, defaultFactors)
  ctx.sdfFactors.data.setVert2(offset + 1, defaultFactors)
  ctx.sdfFactors.data.setVert2(offset + 2, defaultFactors)
  ctx.sdfFactors.data.setVert2(offset + 3, defaultFactors)

  when defined(emscripten):
    let modeVal = mode.float32
  else:
    let modeVal = mode.uint16
  ctx.sdfModeAttr.data[offset + 0] = modeVal
  ctx.sdfModeAttr.data[offset + 1] = modeVal
  ctx.sdfModeAttr.data[offset + 2] = modeVal
  ctx.sdfModeAttr.data[offset + 3] = modeVal
  ctx.setQuadSubpixelShift(offset)
  ctx.setRectMaskVert4IfNeeded(offset)

  inc ctx.quadCount

proc drawUvRect(ctx: OpenGlContext, rect, uvRect: Rect, color: Color) =
  ctx.drawUvRect(rect.xy, rect.xy + rect.wh, uvRect.xy, uvRect.xy + uvRect.wh, color)

proc drawUvRect(ctx: OpenGlContext, rect, uvRect: Rect, colors: array[4, ColorRGBA]) =
  ctx.drawUvRect(rect.xy, rect.xy + rect.wh, uvRect.xy, uvRect.xy + uvRect.wh, colors)

proc tryGetImageRect(ctx: OpenGlContext, imageId: Hash, rect: var Rect): bool =
  if imageId notin ctx.entries:
    warn "missing image in context", imageId = imageId
    return false
  rect = ctx.entries[imageId]
  true

proc imageUvBounds(rect: Rect, flipY: bool): tuple[uvAt: Vec2, uvTo: Vec2] =
  if flipY:
    return (vec2(rect.x, rect.y + rect.h), vec2(rect.x + rect.w, rect.y))
  (rect.xy, rect.xy + rect.wh)

proc drawImage*(
    ctx: OpenGlContext,
    imageId: Hash,
    pos: Vec2 = vec2(0, 0),
    color = color(1, 1, 1, 1),
    scale: float32,
) =
  ## Draws image the UI way - pos at top-left.
  var rect: Rect
  if not ctx.tryGetImageRect(imageId, rect):
    return
  let wh = rect.wh * ctx.atlasSize.float32 * scale
  ctx.drawUvRect(pos, pos + wh, rect.xy, rect.xy + rect.wh, color)

proc drawImage*(
    ctx: OpenGlContext,
    imageId: Hash,
    pos: Vec2 = vec2(0, 0),
    colors: array[4, ColorRGBA],
    scale: float32,
) =
  ## Draws image the UI way - pos at top-left with per-vertex colors.
  var rect: Rect
  if not ctx.tryGetImageRect(imageId, rect):
    return
  let wh = rect.wh * ctx.atlasSize.float32 * scale
  ctx.drawUvRect(pos, pos + wh, rect.xy, rect.xy + rect.wh, colors)

method drawImage*(
    ctx: OpenGlContext,
    imageId: Hash,
    pos: Vec2,
    colors: array[4, ColorRGBA],
    size: Vec2,
    flipY: bool,
) =
  var rect: Rect
  if not ctx.tryGetImageRect(imageId, rect):
    return
  let drawSize =
    if size.x > 0.0'f32 and size.y > 0.0'f32:
      size
    else:
      rect.wh * ctx.atlasSize.float32
  let (uvAt, uvTo) = imageUvBounds(rect, flipY)
  ctx.drawUvRect(pos, pos + drawSize, uvAt, uvTo, colors)

const sdfModeAtlasLcd = 22
  ## Shader mode for glyph images that hold subpixel coverage in red, green
  ## and blue; see `atlas.frag`.

proc lcdTextActive(ctx: OpenGlContext): bool =
  ctx.textLcdFilteringEnabled and ctx.lcdBlendSupported

method drawGlyphImage*(
    ctx: OpenGlContext, imageId: Hash, pos: Vec2, colors: array[4, ColorRGBA]
) =
  var rect: Rect
  if not ctx.tryGetImageRect(imageId, rect):
    return
  let
    to = pos + rect.wh * ctx.atlasSize.float32
    (uvAt, uvTo) = imageUvBounds(rect, false)
  if not ctx.lcdTextActive() or ctx.maskBegun:
    # Mask passes keep only alpha: the largest of the subpixel coverages.
    ctx.drawUvRect(pos, to, uvAt, uvTo, colors)
    return
  ctx.drawUvRect(pos, to, uvAt, uvTo, colors, sdfModeAtlasLcd)
  if ctx.opacityDepth == 0:
    # Opacity groups start transparent and require scalar coverage.
    ctx.batchHasLcdText = true

method drawImageAdj*(
    ctx: OpenGlContext,
    imageId: Hash,
    pos: Vec2 = vec2(0, 0),
    color = color(1, 1, 1, 1),
    size: Vec2,
) =
  ## Draws image the UI way - pos at top-left.
  var rect: Rect
  if not ctx.tryGetImageRect(imageId, rect):
    return
  let adj = vec2(2 / ctx.atlasSize.float32)
  ctx.drawUvRect(pos, pos + size, rect.xy + adj, rect.xy + rect.wh - adj, color)

proc drawSprite*(
    ctx: OpenGlContext,
    imageId: Hash,
    pos: Vec2 = vec2(0, 0),
    color = color(1, 1, 1, 1),
    scale = 1.0,
) =
  ## Draws image the game way - pos at center.
  var rect: Rect
  if not ctx.tryGetImageRect(imageId, rect):
    return
  let wh = rect.wh * ctx.atlasSize.float32 * scale
  ctx.drawUvRect(pos - wh / 2, pos + wh / 2, rect.xy, rect.xy + rect.wh, color)

proc drawSprite*(
    ctx: OpenGlContext,
    imageId: Hash,
    pos: Vec2 = vec2(0, 0),
    color = color(1, 1, 1, 1),
    size: Vec2,
) =
  ## Draws image the game way - pos at center.
  var rect: Rect
  if not ctx.tryGetImageRect(imageId, rect):
    return
  ctx.drawUvRect(pos - size / 2, pos + size / 2, rect.xy, rect.xy + rect.wh, color)

method drawRect*(ctx: OpenGlContext, rect: Rect, color: Color) =
  const imgKey = hash("rect")
  if imgKey notin ctx.entries:
    var image = newImage(4, 4)
    image.fill(rgba(255, 255, 255, 255))
    ctx.putImage(imgKey, image)

  let
    uvRect = ctx.entries[imgKey]
    wh = rect.wh * float32(ctx.atlasSize)
  ctx.drawUvRect(
    rect.xy,
    rect.xy + rect.wh,
    uvRect.xy + uvRect.wh / 2,
    uvRect.xy + uvRect.wh / 2,
    color,
  )

method drawRoundedRectSdf*(
    ctx: OpenGlContext,
    rect: Rect,
    color: Color,
    radii: CornerRadii2D[float32],
    mode: SdfMode = sdfModeClipAA,
    factor: float32 = 4.0,
    spread: float32 = 0.0,
    shapeSize: Vec2 = vec2(0.0'f32, 0.0'f32),
) =
  let rgba = color.rgba()
  ctx.drawRoundedRectSdf(
    rect = rect,
    colors = [rgba, rgba, rgba, rgba],
    radii = radii,
    mode = mode,
    factor = factor,
    spread = spread,
    shapeSize = shapeSize,
  )

proc drawRoundedRectSdfOpenGl(
    ctx: OpenGlContext,
    rect: Rect,
    colors: array[4, ColorRGBA],
    radii: CornerRadii2D[float32],
    mode: SdfMode = sdfModeClipAA,
    factor: float32 = 4.0,
    spread: float32 = 0.0,
    shapeSize: Vec2 = vec2(0.0'f32, 0.0'f32),
    fillMode: int = SdfFillSolidOrVertex,
    fillMidColor: ColorRGBA = rgba(0, 0, 0, 0),
    fillStopColor: ColorRGBA = rgba(0, 0, 0, 0),
    fillMidPos: float32 = 0.5'f32,
) =
  if rect.w <= 0 or rect.h <= 0:
    return

  ctx.activeShader = (if ctx.maskBegun: ctx.maskShader else: ctx.mainShader)
  ctx.checkBatch()

  let
    quadHalfExtents = rect.wh * 0.5'f32
    insetMode = mode == sdfModeInsetShadow
    resolvedShapeSize =
      (if shapeSize.x > 0.0'f32 and shapeSize.y > 0.0'f32: shapeSize else: rect.wh)
    shapeHalfExtents =
      if insetMode:
        quadHalfExtents
      else:
        resolvedShapeSize * 0.5'f32
    params =
      if insetMode:
        # In inset mode, params.zw carry shadow offset (x, y) in screen space.
        vec4(quadHalfExtents.x, quadHalfExtents.y, shapeSize.x, shapeSize.y)
      else:
        vec4(
          quadHalfExtents.x, quadHalfExtents.y, shapeHalfExtents.x, shapeHalfExtents.y
        )
    packedRadii = roundedRadiiVec(radii, shapeHalfExtents)
    r4 = packedRadii.values

  assert ctx.quadCount < ctx.maxQuads

  let
    at = rect.xy
    to = rect.xy + rect.wh
    uvAt = vec2(0.0'f32, 0.0'f32)
    uvTo = vec2(1.0'f32, 1.0'f32)

    posQuad = [
      ceil(ctx.mat * vec2(at.x, to.y)),
      ceil(ctx.mat * vec2(to.x, to.y)),
      ceil(ctx.mat * vec2(to.x, at.y)),
      ceil(ctx.mat * vec2(at.x, at.y)),
    ]
    uvQuad = [
      vec2(uvAt.x, uvTo.y),
      vec2(uvTo.x, uvTo.y),
      vec2(uvTo.x, uvAt.y),
      vec2(uvAt.x, uvAt.y),
    ]

  let offset = ctx.quadCount * 4
  ctx.positions.data.setVert2(offset + 0, posQuad[0])
  ctx.positions.data.setVert2(offset + 1, posQuad[1])
  ctx.positions.data.setVert2(offset + 2, posQuad[2])
  ctx.positions.data.setVert2(offset + 3, posQuad[3])

  ctx.uvs.data.setVert2(offset + 0, uvQuad[0])
  ctx.uvs.data.setVert2(offset + 1, uvQuad[1])
  ctx.uvs.data.setVert2(offset + 2, uvQuad[2])
  ctx.uvs.data.setVert2(offset + 3, uvQuad[3])

  ctx.colors.data.setVertColor(offset + 0, colors[0])
  ctx.colors.data.setVertColor(offset + 1, colors[1])
  ctx.colors.data.setVertColor(offset + 2, colors[2])
  ctx.colors.data.setVertColor(offset + 3, colors[3])
  ctx.setFillExtraColors(offset, fillMidColor, fillStopColor)

  ctx.sdfParams.data.setVert4(offset + 0, params)
  ctx.sdfParams.data.setVert4(offset + 1, params)
  ctx.sdfParams.data.setVert4(offset + 2, params)
  ctx.sdfParams.data.setVert4(offset + 3, params)

  ctx.sdfRadii.data.setVert4(offset + 0, r4)
  ctx.sdfRadii.data.setVert4(offset + 1, r4)
  ctx.sdfRadii.data.setVert4(offset + 2, r4)
  ctx.sdfRadii.data.setVert4(offset + 3, r4)

  let factors =
    if fillMode == SdfFillSolidOrVertex:
      vec2(sdfFactor(mode, factor), spread)
    else:
      vec2(sdfFactor(mode, factor), clamp(fillMidPos, 0.01'f32, 0.99'f32))
  ctx.sdfFactors.data.setVert2(offset + 0, factors)
  ctx.sdfFactors.data.setVert2(offset + 1, factors)
  ctx.sdfFactors.data.setVert2(offset + 2, factors)
  ctx.sdfFactors.data.setVert2(offset + 3, factors)

  when defined(emscripten):
    let modeVal = encodeSdfMode(mode, fillMode, packedRadii.elliptical)
  else:
    let modeVal = encodeSdfMode(mode, fillMode, packedRadii.elliptical)
  ctx.sdfModeAttr.data[offset + 0] = modeVal
  ctx.sdfModeAttr.data[offset + 1] = modeVal
  ctx.sdfModeAttr.data[offset + 2] = modeVal
  ctx.sdfModeAttr.data[offset + 3] = modeVal
  ctx.setQuadSubpixelShift(offset)
  ctx.setRectMaskVert4IfNeeded(offset)

  inc ctx.quadCount

method drawRoundedRectSdf*(
    ctx: OpenGlContext,
    rect: Rect,
    colors: array[4, ColorRGBA],
    radii: CornerRadii2D[float32],
    mode: SdfMode = sdfModeClipAA,
    factor: float32 = 4.0,
    spread: float32 = 0.0,
    shapeSize: Vec2 = vec2(0.0'f32, 0.0'f32),
) =
  ctx.drawRoundedRectSdfOpenGl(
    rect = rect,
    colors = colors,
    radii = radii,
    mode = mode,
    factor = factor,
    spread = spread,
    shapeSize = shapeSize,
  )

method drawRoundedRectSdf*(
    ctx: OpenGlContext,
    rect: Rect,
    fill: figbackend.BackendFill,
    radii: CornerRadii2D[float32],
    mode: SdfMode = sdfModeClipAA,
    factor: float32 = 4.0,
    spread: float32 = 0.0,
    shapeSize: Vec2 = vec2(0.0'f32, 0.0'f32),
) =
  if fill.kind == figbackend.bfLinear3 and
      mode in {
        sdfModeClipAA, sdfModeAnnular, sdfModeAnnularAA, sdfModeCenteredAnnularAA
      }:
    ctx.drawRoundedRectSdfOpenGl(
      rect = rect,
      colors = [fill.lin3Start, fill.lin3Start, fill.lin3Start, fill.lin3Start],
      radii = radii,
      mode = mode,
      factor = factor,
      spread = spread,
      shapeSize = shapeSize,
      fillMode = linear3FillMode(fill.lin3Axis),
      fillMidColor = fill.lin3Mid,
      fillStopColor = fill.lin3Stop,
      fillMidPos = fill.lin3MidPos,
    )
  else:
    ctx.drawRoundedRectSdfOpenGl(
      rect = rect,
      colors = figbackend.gradientColors(fill),
      radii = radii,
      mode = mode,
      factor = factor,
      spread = spread,
      shapeSize = shapeSize,
    )

proc drawQuadraticBezierSdfOpenGl(
    ctx: OpenGlContext,
    rect: Rect,
    colors: array[4, ColorRGBA],
    p0, p1, p2: Vec2,
    strokeWeight: float32,
    cap: StrokeCap,
    fillMode: int = SdfFillSolidOrVertex,
    fillMidColor: ColorRGBA = rgba(0, 0, 0, 0),
    fillStopColor: ColorRGBA = rgba(0, 0, 0, 0),
    fillMidPos: float32 = 0.5'f32,
) =
  if rect.w <= 0.0'f32 or rect.h <= 0.0'f32 or strokeWeight <= 0.0'f32:
    return

  ctx.activeShader = (if ctx.maskBegun: ctx.maskShader else: ctx.mainShader)
  ctx.checkBatch()

  let
    quadHalfExtents = rect.wh * 0.5'f32
    params = vec4(quadHalfExtents.x, quadHalfExtents.y, p0.x, p0.y)
    curve = vec4(p1.x, p1.y, p2.x, p2.y)

  assert ctx.quadCount < ctx.maxQuads

  let
    at = rect.xy
    to = rect.xy + rect.wh
    uvAt = vec2(0.0'f32, 0.0'f32)
    uvTo = vec2(1.0'f32, 1.0'f32)

    posQuad = [
      ceil(ctx.mat * vec2(at.x, to.y)),
      ceil(ctx.mat * vec2(to.x, to.y)),
      ceil(ctx.mat * vec2(to.x, at.y)),
      ceil(ctx.mat * vec2(at.x, at.y)),
    ]
    uvQuad = [
      vec2(uvAt.x, uvTo.y),
      vec2(uvTo.x, uvTo.y),
      vec2(uvTo.x, uvAt.y),
      vec2(uvAt.x, uvAt.y),
    ]

  let offset = ctx.quadCount * 4
  ctx.positions.data.setVert2(offset + 0, posQuad[0])
  ctx.positions.data.setVert2(offset + 1, posQuad[1])
  ctx.positions.data.setVert2(offset + 2, posQuad[2])
  ctx.positions.data.setVert2(offset + 3, posQuad[3])

  ctx.uvs.data.setVert2(offset + 0, uvQuad[0])
  ctx.uvs.data.setVert2(offset + 1, uvQuad[1])
  ctx.uvs.data.setVert2(offset + 2, uvQuad[2])
  ctx.uvs.data.setVert2(offset + 3, uvQuad[3])

  ctx.colors.data.setVertColor(offset + 0, colors[0])
  ctx.colors.data.setVertColor(offset + 1, colors[1])
  ctx.colors.data.setVertColor(offset + 2, colors[2])
  ctx.colors.data.setVertColor(offset + 3, colors[3])
  ctx.setFillExtraColors(offset, fillMidColor, fillStopColor)

  ctx.sdfParams.data.setVert4(offset + 0, params)
  ctx.sdfParams.data.setVert4(offset + 1, params)
  ctx.sdfParams.data.setVert4(offset + 2, params)
  ctx.sdfParams.data.setVert4(offset + 3, params)

  ctx.sdfRadii.data.setVert4(offset + 0, curve)
  ctx.sdfRadii.data.setVert4(offset + 1, curve)
  ctx.sdfRadii.data.setVert4(offset + 2, curve)
  ctx.sdfRadii.data.setVert4(offset + 3, curve)

  let factors =
    if fillMode == SdfFillSolidOrVertex:
      vec2(strokeWeight, 0.0'f32)
    else:
      vec2(strokeWeight, clamp(fillMidPos, 0.01'f32, 0.99'f32))
  ctx.sdfFactors.data.setVert2(offset + 0, factors)
  ctx.sdfFactors.data.setVert2(offset + 1, factors)
  ctx.sdfFactors.data.setVert2(offset + 2, factors)
  ctx.sdfFactors.data.setVert2(offset + 3, factors)

  let modeVal = encodeSdfMode(figbackend.bezierStrokeSdfMode(cap), fillMode)
  ctx.sdfModeAttr.data[offset + 0] = modeVal
  ctx.sdfModeAttr.data[offset + 1] = modeVal
  ctx.sdfModeAttr.data[offset + 2] = modeVal
  ctx.sdfModeAttr.data[offset + 3] = modeVal
  ctx.setQuadSubpixelShift(offset)
  ctx.setRectMaskVert4IfNeeded(offset)

  inc ctx.quadCount

method drawQuadraticBezierSdf*(
    ctx: OpenGlContext,
    rect: Rect,
    fill: figbackend.BackendFill,
    p0, p1, p2: Vec2,
    strokeWeight: float32,
    cap: StrokeCap,
) =
  if fill.kind == figbackend.bfLinear3:
    ctx.drawQuadraticBezierSdfOpenGl(
      rect = rect,
      colors = [fill.lin3Start, fill.lin3Start, fill.lin3Start, fill.lin3Start],
      p0 = p0,
      p1 = p1,
      p2 = p2,
      strokeWeight = strokeWeight,
      cap = cap,
      fillMode = linear3FillMode(fill.lin3Axis),
      fillMidColor = fill.lin3Mid,
      fillStopColor = fill.lin3Stop,
      fillMidPos = fill.lin3MidPos,
    )
  else:
    ctx.drawQuadraticBezierSdfOpenGl(
      rect = rect,
      colors = figbackend.gradientColors(fill),
      p0 = p0,
      p1 = p1,
      p2 = p2,
      strokeWeight = strokeWeight,
      cap = cap,
    )

proc runBackdropSeparableBlur(ctx: OpenGlContext, blurRadius: float32) =
  if blurRadius <= 0.5'f32:
    return

  ctx.ensureBackdropBlurTempTexture(ctx.frameSize)

  let w = max(1.0'f32, ctx.frameSize.x)
  let h = max(1.0'f32, ctx.frameSize.y)
  let wasBlendEnabled = glIsEnabled(GL_BLEND) == GL_TRUE
  if wasBlendEnabled:
    glDisable(GL_BLEND)

  glUseProgram(ctx.blurShader.programId)
  glBindVertexArray(ctx.blurVertexArrayId)
  ctx.blurShader.setUniform("srcTex", 0)
  ctx.blurShader.setUniform("blurRadius", blurRadius)

  glBindFramebuffer(GL_FRAMEBUFFER, ctx.blurFramebufferId)
  glViewport(0, 0, ctx.frameSize.x.GLint, ctx.frameSize.y.GLint)

  glActiveTexture(GL_TEXTURE0)
  glBindTexture(GL_TEXTURE_2D, ctx.backdropTexture.textureId)
  glFramebufferTexture2D(
    GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D,
    ctx.backdropBlurTempTexture.textureId, 0,
  )
  ctx.blurShader.setUniform("texelStep", 1.0'f32 / w, 0.0'f32)
  ctx.blurShader.bindUniforms()
  glDrawArrays(GL_TRIANGLES, 0, 3)

  glBindTexture(GL_TEXTURE_2D, ctx.backdropBlurTempTexture.textureId)
  glFramebufferTexture2D(
    GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, ctx.backdropTexture.textureId,
    0,
  )
  ctx.blurShader.setUniform("texelStep", 0.0'f32, 1.0'f32 / h)
  ctx.blurShader.bindUniforms()
  glDrawArrays(GL_TRIANGLES, 0, 3)

  glBindFramebuffer(GL_FRAMEBUFFER, ctx.activeFramebuffer())
  glBindVertexArray(ctx.vertexArrayId)

  if wasBlendEnabled:
    glEnable(GL_BLEND)

method drawBackdropBlur*(
    ctx: OpenGlContext, rect: Rect, radii: CornerRadii2D[float32], blurRadius: float32
) =
  if blurRadius <= 0.0'f32 or rect.w <= 0.0'f32 or rect.h <= 0.0'f32:
    return

  if ctx.maskBegun:
    ctx.flush(ctx.maskTextureWrite - 1)
  else:
    ctx.flush()

  ctx.ensureBackdropTexture(ctx.frameSize)

  glActiveTexture(GL_TEXTURE2)
  glBindTexture(GL_TEXTURE_2D, ctx.backdropTexture.textureId)

  var canSelectReadBuffer = true
  try:
    glReadBuffer(if ctx.opacityDepth > 0: GL_COLOR_ATTACHMENT0 else: GL_BACK)
    if glGetError() != GL_NO_ERROR and ctx.opacityDepth == 0:
      # Wayland/EGL may expose a single-buffer drawable where GL_BACK is invalid.
      glReadBuffer(GL_FRONT)
  except GLerror:
    # GLES/EGL paths can reject glReadBuffer; default framebuffer read buffer is used.
    canSelectReadBuffer = false

  glCopyTexSubImage2D(
    GL_TEXTURE_2D,
    0,
    0,
    0,
    0,
    0,
    max(1, ctx.frameSize.x.int).GLsizei,
    max(1, ctx.frameSize.y.int).GLsizei,
  )

  if canSelectReadBuffer:
    try:
      glReadBuffer(if ctx.opacityDepth > 0: GL_COLOR_ATTACHMENT0 else: GL_BACK)
    except GLerror:
      discard

  ctx.runBackdropSeparableBlur(blurRadius)

  ctx.drawRoundedRectSdf(
    rect = rect,
    color = whiteColor,
    radii = radii,
    mode = figbackend.SdfMode.sdfModeBackdropBlur,
    factor = blurRadius,
    spread = 0.0'f32,
    shapeSize = vec2(0.0'f32, 0.0'f32),
  )

proc line*(ctx: OpenGlContext, a: Vec2, b: Vec2, weight: float32, color: Color) =
  let hash = hash((2345, a, b, (weight * 100).int, hash(color)))

  let
    w = ceil(abs(b.x - a.x)).int
    h = ceil(abs(a.y - b.y)).int
    pos = vec2(min(a.x, b.x), min(a.y, b.y))

  if w == 0 or h == 0:
    return

  if hash notin ctx.entries:
    let
      image = newImage(w, h)
      c = newContext(image)
    c.fillStyle = rgba(255, 255, 255, 255)
    c.lineWidth = weight
    c.strokeSegment(segment(a - pos, b - pos))
    ctx.putImage(hash, image)
  let
    uvRect = ctx.entries[hash]
    wh = vec2(w.float32, h.float32) * ctx.atlasSize.float32
  ctx.drawUvRect(
    pos, pos + vec2(w.float32, h.float32), uvRect.xy, uvRect.xy + uvRect.wh, color
  )

proc linePolygon*(ctx: OpenGlContext, poly: seq[Vec2], weight: float32, color: Color) =
  for i in 0 ..< poly.len:
    ctx.line(poly[i], poly[(i + 1) mod poly.len], weight, color)

proc clearMask*(ctx: OpenGlContext) =
  ## Sets mask off (actually fills the mask with white).
  assert ctx.frameBegun == true, "ctx.beginFrame has not been called."

  ctx.flush()

  ctx.setUpMaskFramebuffer()

  glClearColor(1, 1, 1, 1)
  glClear(GL_COLOR_BUFFER_BIT)

  glBindFramebuffer(GL_FRAMEBUFFER, ctx.activeFramebuffer())

method beginOpacityGroup*(ctx: OpenGlContext, opacity: float32) =
  assert ctx.frameBegun and not ctx.maskBegun
  ctx.flush()
  if ctx.opacityDepth == ctx.opacityGroups.len:
    var group: OpacityGroup
    group.texture = ctx.createBackdropTexture(
      max(1, ctx.frameSize.x.int), max(1, ctx.frameSize.y.int)
    )
    glGenFramebuffers(1, group.framebuffer.addr)
    glBindFramebuffer(GL_FRAMEBUFFER, group.framebuffer)
    glFramebufferTexture2D(
      GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, group.texture.textureId, 0
    )
    if glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE:
      glBindFramebuffer(GL_FRAMEBUFFER, ctx.activeFramebuffer())
      glDeleteFramebuffers(1, group.framebuffer.addr)
      glDeleteTextures(1, group.texture.textureId.addr)
      raise newException(ValueError, "Cannot create OpenGL opacity group framebuffer")
    ctx.opacityGroups.add(group)
  ctx.opacityGroups[ctx.opacityDepth].opacity = clamp(opacity, 0.0'f32, 1.0'f32)
  ctx.opacityGroups[ctx.opacityDepth].outerMasks = move(ctx.maskTextures)
  ctx.opacityGroups[ctx.opacityDepth].outerMaskWrite = ctx.maskTextureWrite
  ctx.opacityGroups[ctx.opacityDepth].outerRectMasks = move(ctx.rectMaskStack)
  ctx.maskTextures = move(ctx.opacityGroups[ctx.opacityDepth].innerMasks)
  ctx.maskTextureWrite = 0
  if ctx.maskTextures.len == 0:
    ctx.addMaskTexture(vec2(1, 1))
  inc ctx.opacityDepth
  glBindFramebuffer(GL_FRAMEBUFFER, ctx.activeFramebuffer())
  glClearColor(0, 0, 0, 0)
  glClear(GL_COLOR_BUFFER_BIT)

method endOpacityGroup*(ctx: OpenGlContext) =
  assert ctx.opacityDepth > 0 and not ctx.maskBegun
  ctx.flush()
  assert ctx.maskTextureWrite == 0 and ctx.rectMaskStack.len == 0,
    "Masks inside an opacity group must be popped before ending it."
  dec ctx.opacityDepth
  ctx.opacityGroups[ctx.opacityDepth].innerMasks = move(ctx.maskTextures)
  ctx.maskTextures = move(ctx.opacityGroups[ctx.opacityDepth].outerMasks)
  ctx.maskTextureWrite = ctx.opacityGroups[ctx.opacityDepth].outerMaskWrite
  ctx.rectMaskStack = move(ctx.opacityGroups[ctx.opacityDepth].outerRectMasks)
  let group = ctx.opacityGroups[ctx.opacityDepth]
  glBindFramebuffer(GL_FRAMEBUFFER, ctx.activeFramebuffer())
  glUseProgram(ctx.compositeShader.programId)
  glBindVertexArray(ctx.compositeVertexArrayId)
  glActiveTexture(GL_TEXTURE0)
  glBindTexture(GL_TEXTURE_2D, group.texture.textureId)
  ctx.compositeShader.setUniform("srcTex", 0)
  ctx.compositeShader.setUniform("opacity", group.opacity)
  ctx.compositeShader.setUniform("windowFrame", ctx.frameSize.x, ctx.frameSize.y)
  ctx.compositeShader.setUniform("aaFactor", ctx.aaFactor)
  ctx.compositeShader.setUniform("maskTexEnabled", ctx.maskTextureWrite > 0)
  if ctx.maskTextureWrite > 0:
    glActiveTexture(GL_TEXTURE1)
    glBindTexture(GL_TEXTURE_2D, ctx.maskTextures[ctx.maskTextureWrite].textureId)
    ctx.compositeShader.setUniform("maskTex", 1)
  var rectMask = RectMask(params: vec4(0, 0, -1, -1))
  for mask in ctx.rectMaskStack:
    if mask.kind in {rmkFast, rmkFastIsolated}:
      rectMask = mask
  ctx.compositeShader.setUniform("rectMaskParams", rectMask.params)
  ctx.compositeShader.setUniform("rectMaskRadii", rectMask.radii)
  ctx.compositeShader.setUniform("rectMaskMatX", rectMask.matX)
  ctx.compositeShader.setUniform("rectMaskMatY", rectMask.matY)
  ctx.compositeShader.bindUniforms()
  glBlendFuncSeparate(GL_ONE, GL_ONE_MINUS_SRC_ALPHA, GL_ONE, GL_ONE_MINUS_SRC_ALPHA)
  glDrawArrays(GL_TRIANGLES, 0, 3)
  glBlendFuncSeparate(
    GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA, GL_ONE, GL_ONE_MINUS_SRC_ALPHA
  )
  glBindVertexArray(ctx.vertexArrayId)

method beginMask*(ctx: OpenGlContext, clipRect: Rect, radii: CornerRadii2D[float32]) =
  ## Starts drawing into a mask.
  assert ctx.frameBegun == true, "ctx.beginFrame has not been called."
  assert ctx.maskBegun == false, "ctx.beginMask has already been called."

  ctx.flush(ctx.maskTextureWrite)
  ctx.maskBegun = true

  inc ctx.maskTextureWrite
  if ctx.maskTextureWrite >= ctx.maskTextures.len:
    ctx.addMaskTexture(ctx.frameSize)

  ctx.setUpMaskFramebuffer()
  glViewport(0, 0, ctx.frameSize.x.GLint, ctx.frameSize.y.GLint)

  glClearColor(0, 0, 0, 0)
  glClear(GL_COLOR_BUFFER_BIT)

  ctx.activeShader = ctx.maskShader

  ctx.drawRoundedRectSdf(
    rect = clipRect,
    color = rgba(255, 0, 0, 255).color,
    radii = radii,
    mode = figbackend.SdfMode.sdfModeClipAA,
    factor = 4.0'f32,
    spread = 0.0'f32,
    shapeSize = vec2(0.0'f32, 0.0'f32),
  )

method endMask*(ctx: OpenGlContext) =
  ## Stops drawing into the mask.
  assert ctx.maskBegun == true, "ctx.maskBegun has not been called."

  ctx.flush(ctx.maskTextureWrite - 1)
  ctx.maskBegun = false

  glBindFramebuffer(GL_FRAMEBUFFER, ctx.activeFramebuffer())

  ctx.activeShader = ctx.mainShader

method popMask*(ctx: OpenGlContext) =
  ctx.flush()

  dec ctx.maskTextureWrite

proc hasFastRectMask(ctx: OpenGlContext): bool =
  for mask in ctx.rectMaskStack:
    if mask.kind in {rmkFast, rmkFastIsolated}:
      return true

method beginRectMask*(
    ctx: OpenGlContext, maskRect: Rect, radii: CornerRadii2D[float32]
) =
  assert ctx.frameBegun == true, "ctx.beginFrame has not been called."
  assert ctx.maskBegun == false, "ctx.beginRectMask cannot start inside a mask."

  if not ctx.hasFastRectMask() and maskRect.w > 0.0'f32 and maskRect.h > 0.0'f32:
    ctx.rectMaskStack.add(ctx.makeRectMask(maskRect, radii))
  else:
    ctx.beginMask(maskRect, radii)
    ctx.endMask()
    ctx.rectMaskStack.add(RectMask(kind: rmkMask))

method beginInverseRectMask*(
    ctx: OpenGlContext, maskRect: Rect, radii: CornerRadii2D[float32]
) =
  assert ctx.frameBegun, "ctx.beginFrame has not been called."
  assert not ctx.maskBegun, "ctx.beginInverseRectMask cannot start inside a mask."

  if maskRect.w <= 0 or maskRect.h <= 0:
    ctx.rectMaskStack.add(RectMask(kind: rmkEmpty))
  else:
    var mask = ctx.makeRectMask(maskRect, radii)
    # matX.w carries the mask polarity without adding a vertex attribute.
    mask.matX.w = -1.0'f32
    # The shader has one fast mask slot. Composite an isolated layer through
    # the outer mask when both masks need that slot.
    if ctx.hasFastRectMask():
      ctx.beginOpacityGroup(1.0'f32)
      mask.kind = rmkFastIsolated
    ctx.rectMaskStack.add(mask)

method popRectMask*(ctx: OpenGlContext) =
  assert ctx.rectMaskStack.len > 0, "No rect mask has been pushed."
  case ctx.rectMaskStack.pop().kind
  of rmkMask:
    ctx.popMask()
  of rmkFastIsolated:
    ctx.endOpacityGroup()
  of rmkFast, rmkEmpty:
    discard

proc beginFrameProj(ctx: OpenGlContext, frameSize: Vec2, proj: Mat4) =
  ## Starts a new frame.
  assert ctx.frameBegun == false, "ctx.beginFrame has already been called."
  ctx.frameBegun = true
  ctx.rectMaskStack.setLen(0)
  ctx.batchHasRectMask = false

  if ctx.frameSize != frameSize:
    for group in ctx.opacityGroups.mitems:
      for mask in group.innerMasks.mitems:
        glDeleteTextures(1, mask.textureId.addr)
      glDeleteFramebuffers(1, group.framebuffer.addr)
      glDeleteTextures(1, group.texture.textureId.addr)
    ctx.opacityGroups.setLen(0)

  ctx.proj = proj
  ctx.frameSize = frameSize

  if ctx.maskTextures[0].width != frameSize.x.int32 or
      ctx.maskTextures[0].height != frameSize.y.int32:
    # Resize all of the masks.
    for i in 0 ..< ctx.maskTextures.len:
      ctx.maskTextures[i].width = frameSize.x.int32
      ctx.maskTextures[i].height = frameSize.y.int32
      if i > 0:
        # Never resize the 0th mask because its just white.
        bindTextureData(ctx.maskTextures[i].addr, nil)

  ctx.ensureBackdropTexture(frameSize)

  glViewport(0, 0, ctx.frameSize.x.GLint, ctx.frameSize.y.GLint)

  ctx.clearMask()

proc beginFrameDefaultProj(ctx: OpenGlContext, frameSize: Vec2) =
  beginFrameProj(
    ctx, frameSize, ortho[float32](0.0, frameSize.x, frameSize.y, 0, -1000.0, 1000.0)
  )

method finishPendingFrames*(ctx: OpenGlContext) =
  ctx.activateBackendContext()
  glFinish()

method endFrame*(ctx: OpenGlContext) =
  ## Ends a frame.
  assert ctx.frameBegun == true, "ctx.beginFrame was not called first."
  assert ctx.opacityDepth == 0, "Not all opacity groups have been ended."
  assert ctx.maskTextureWrite == 0, "Not all masks have been popped."
  assert ctx.rectMaskStack.len == 0, "Not all rect masks have been popped."
  when HasDmabufApi:
    if ctx.dmabuf != nil:
      ctx.dmabuf.activate()
  ctx.frameBegun = false

  ctx.flush()
  when HasDmabufApi:
    if ctx.dmabuf != nil:
      ctx.dmabuf.endDmabufFrame()

method translate*(ctx: OpenGlContext, v: Vec2) =
  ## Translate the internal transform.
  ctx.mat = ctx.mat * translate(vec3(v))

method rotate*(ctx: OpenGlContext, angle: float32) =
  ## Rotates the internal transform.
  ctx.mat = ctx.mat * rotateZ(angle)

method scale*(ctx: OpenGlContext, s: float32) =
  ## Scales the internal transform.
  ctx.mat = ctx.mat * scale(vec3(s))

method scale*(ctx: OpenGlContext, s: Vec2) =
  ## Scales the internal transform.
  ctx.mat = ctx.mat * scale(vec3(s.x, s.y, 1))

method applyTransform*(ctx: OpenGlContext, m: Mat4) =
  ## Applies an arbitrary transform matrix.
  ctx.mat = ctx.mat * m

method saveTransform*(ctx: OpenGlContext) =
  ## Pushes a transform onto the stack.
  ctx.mats.add ctx.mat

method restoreTransform*(ctx: OpenGlContext) =
  ## Pops a transform off the stack.
  ctx.mat = ctx.mats.pop()

method transformPoint*(ctx: OpenGlContext, point: Vec2): Vec2 =
  (ctx.mat * vec3(point.x, point.y, 0.0'f32)).xy

method transformMirrorsY*(ctx: OpenGlContext): bool =
  let origin = (ctx.mat * vec3(0.0'f32, 0.0'f32, 1.0'f32)).xy
  let xAxis = (ctx.mat * vec3(1.0'f32, 0.0'f32, 1.0'f32)).xy - origin
  let yAxis = (ctx.mat * vec3(0.0'f32, 1.0'f32, 1.0'f32)).xy - origin
  let determinant = xAxis.x * yAxis.y - xAxis.y * yAxis.x
  determinant < 0.0'f32

proc clearTransform*(ctx: OpenGlContext) =
  ## Clears transform and transform stack.
  ctx.mat = mat4()
  ctx.mats.setLen(0)

proc fromScreen*(ctx: OpenGlContext, windowFrame: Vec2, v: Vec2): Vec2 =
  ## Takes a point from screen and translates it to point inside the current transform.
  (ctx.mat.inverse() * vec3(v.x, windowFrame.y - v.y, 0)).xy

proc toScreen*(ctx: OpenGlContext, windowFrame: Vec2, v: Vec2): Vec2 =
  ## Takes a point from current transform and translates it to screen.
  result = (ctx.mat * vec3(v.x, v.y, 1)).xy
  result.y = -result.y + windowFrame.y

method kind*(ctx: OpenGlContext): figbackend.RendererBackendKind =
  figbackend.RendererBackendKind.rbOpenGL

method entriesPtr*(ctx: OpenGlContext): ptr Table[Hash, Rect] =
  ctx.entries.addr

method atlasEntryMetaPtr*(ctx: OpenGlContext): var Table[Hash, AtlasEntryMeta] =
  result = ctx.atlasEntryMeta

method atlasSize*(ctx: OpenGlContext): int =
  ctx.atlasSize

method atlasPackedArea*(ctx: OpenGlContext): int =
  for height in ctx.heights:
    result += int(height)

method pixelScale*(ctx: OpenGlContext): float32 =
  ctx.pixelScale

method textLcdFilteringEnabled*(ctx: OpenGlContext): bool =
  ctx.textLcdFilteringEnabled

method supportsLcdText*(ctx: OpenGlContext): bool =
  ## LCD text needs dual-source blending, which the GLSL ES profile lacks.
  ctx.lcdBlendSupported

method setTextLcdFilteringEnabled*(ctx: OpenGlContext, enabled: bool) =
  ctx.textLcdFilteringEnabled = enabled

method textSubpixelPositioningEnabled*(ctx: OpenGlContext): bool =
  ctx.textSubpixelPositioningEnabled

method setTextSubpixelPositioningEnabled*(ctx: OpenGlContext, enabled: bool) =
  ctx.textSubpixelPositioningEnabled = enabled

method textSubpixelGlyphVariantsEnabled*(ctx: OpenGlContext): bool =
  ctx.textSubpixelGlyphVariantsEnabled

method setTextSubpixelGlyphVariantsEnabled*(ctx: OpenGlContext, enabled: bool) =
  ctx.textSubpixelGlyphVariantsEnabled = enabled

method setTextSubpixelShift*(ctx: OpenGlContext, shift: float32) =
  ctx.textSubpixelShift = shift

method beginFrame*(
    ctx: OpenGlContext,
    frameSize: Vec2,
    clearMain = false,
    clearMainColor: Color = whiteColor,
) =
  assert not ctx.frameBegun, "ctx.beginFrame has already been called."
  var clearTarget = clearMain
  var clearColor = clearMainColor
  when HasDmabufApi:
    if ctx.dmabuf != nil:
      let (framebuffer, resized) = ctx.dmabuf.beginDmabufFrame(frameSize.x, frameSize.y)
      ctx.renderFramebuffer = framebuffer
      clearTarget = clearMain or resized
      clearColor =
        if clearMain:
          color(
            clearColor.r * clearColor.a,
            clearColor.g * clearColor.a,
            clearColor.b * clearColor.a,
            clearColor.a,
          )
        else:
          color(0, 0, 0, 0)
  # An uncleared OpenGL backbuffer may contain transparent pixels.
  ctx.frameHasOpaqueBackdrop = clearTarget and clearColor.a >= 1.0'f32
  glBindFramebuffer(GL_FRAMEBUFFER, ctx.renderFramebuffer)
  glDisable(GL_SCISSOR_TEST)
  glDisable(GL_DEPTH_TEST)
  glDisable(GL_CULL_FACE)
  glDisable(GL_STENCIL_TEST)
  glColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE)
  glEnable(GL_BLEND)
  glBlendEquation(GL_FUNC_ADD)
  glBlendFuncSeparate(
    GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA, GL_ONE, GL_ONE_MINUS_SRC_ALPHA
  )
  if clearTarget:
    glClearColor(clearColor.r, clearColor.g, clearColor.b, clearColor.a)
    glClear(GL_COLOR_BUFFER_BIT)
  beginFrameDefaultProj(ctx, frameSize)

method readPixels*(ctx: OpenGlContext, frame: Rect, readFront: bool): Image =
  ctx.activateBackendContext()
  var viewport: array[4, GLint]
  glGetIntegerv(GL_VIEWPORT, viewport[0].addr)

  let
    viewportWidth = viewport[2].int
    viewportHeight = viewport[3].int

  var x = frame.x.int
  var y = frame.y.int
  var w = frame.w.int
  var h = frame.h.int

  if w <= 0 or h <= 0:
    x = 0
    y = 0
    w = viewportWidth
    h = viewportHeight

  if w <= 0 or h <= 0:
    return newImage(0, 0)

  let wantBack = not readFront
  var canSelectReadBuffer = true
  if ctx.renderFramebuffer != 0:
    glBindFramebuffer(GL_READ_FRAMEBUFFER, ctx.renderFramebuffer)
    glReadBuffer(GL_COLOR_ATTACHMENT0)
  else:
    try:
      glReadBuffer(if wantBack: GL_BACK else: GL_FRONT)
      if wantBack and glGetError() != GL_NO_ERROR:
        # Wayland/EGL may expose a single-buffer drawable where GL_BACK is invalid.
        glReadBuffer(GL_FRONT)
    except GLerror:
      # GLES/EGL paths can reject glReadBuffer; read from default color buffer.
      canSelectReadBuffer = false
  result = newImage(w, h)
  withClientPixels(false):
    glReadPixels(
      x.GLint, y.GLint, w.GLint, h.GLint, GL_RGBA, GL_UNSIGNED_BYTE, result.data[0].addr
    )
  result.flipVertical()
  if canSelectReadBuffer and ctx.renderFramebuffer == 0:
    try:
      glReadBuffer(GL_BACK)
    except GLerror:
      discard
