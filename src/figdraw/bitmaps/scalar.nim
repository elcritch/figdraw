## Scalar subset of Pixie 6.1.0 and Chroma 1.0.0 adapted for Nimony.
## The accompanying LICENSE.txt contains both upstream notices.

import std/math

type
  ColorRGBA* = object ## Straight-alpha RGBA, one byte per channel.
    r*, g*, b*, a*: uint8

  ColorRGBX* = object ## Premultiplied RGBA, one byte per channel.
    r*, g*, b*, a*: uint8

  Rect* = object
    x*, y*, w*, h*: float32

  Image* = ref object
    width*, height*: int
    data*: seq[ColorRGBX]

const BitmapError* = ValueError

func rgba*(r, g, b, a: uint8): ColorRGBA =
  ColorRGBA(r: r, g: g, b: b, a: a)

func rgbx*(r, g, b, a: uint8): ColorRGBX =
  ColorRGBX(r: r, g: g, b: b, a: a)

func rgbx*(c: ColorRGBA): ColorRGBX =
  template premultiply(channel: uint8): uint8 =
    uint8((channel.uint32 * c.a.uint32 + 127) div 255)

  rgbx(premultiply(c.r), premultiply(c.g), premultiply(c.b), c.a)

func rgba*(c: ColorRGBX): ColorRGBA =
  if c.a == 0 or c.a == 255:
    return rgba(c.r, c.g, c.b, c.a)
  let multiplier = round((255 / c.a.float32) * 255).uint32
  template unpremultiply(channel: uint8): uint8 =
    uint8((channel.uint32 * multiplier + 127) div 255)

  rgba(unpremultiply(c.r), unpremultiply(c.g), unpremultiply(c.b), c.a)

func blendAlpha*(backdrop, source: uint8): uint8 =
  source + uint8((backdrop.uint32 * (255 - source)) div 255)

func blendNormal*(backdrop, source: ColorRGBX): ColorRGBX =
  if backdrop.a == 0 or source.a == 255:
    return source
  if source.a == 0:
    return backdrop
  let k = 255 - source.a.uint32
  template over(back, front: uint8): uint8 =
    front + uint8((back.uint32 * k) div 255)

  rgbx(
    over(backdrop.r, source.r),
    over(backdrop.g, source.g),
    over(backdrop.b, source.b),
    blendAlpha(backdrop.a, source.a),
  )

func rect*(x, y, w, h: float32): Rect =
  Rect(x: x, y: y, w: w, h: h)

proc newImage*(width, height: int): Image {.raises.} =
  if width <= 0 or height <= 0 or width > high(int) div sizeof(ColorRGBX) div height:
    raise BitmapError
  let count = width * height
  let pixels = newSeq[ColorRGBX](count)
  if pixels.len != count:
    raise OutOfMemError
  Image(width: width, height: height, data: pixels)

proc copy*(image: Image): Image =
  Image(width: image.width, height: image.height, data: image.data)

func dataIndex*(image: Image, x, y: int): int =
  image.width * y + x

func inside*(image: Image, x, y: int): bool =
  x >= 0 and x < image.width and y >= 0 and y < image.height

func `[]`*(image: Image, x, y: int): ColorRGBX =
  if image.inside(x, y):
    image.data[image.dataIndex(x, y)]
  else:
    default(ColorRGBX)

proc `[]=`*(image: Image, x, y: int, color: ColorRGBX) =
  if image.inside(x, y):
    image.data[image.dataIndex(x, y)] = color

proc `[]=`*(image: Image, x, y: int, color: ColorRGBA) =
  image[x, y] = color.rgbx()

proc fill*(image: Image, color: ColorRGBX) =
  for i in 0 ..< image.data.len:
    image.data[i] = color

proc fill*(image: Image, color: ColorRGBA) =
  image.fill(color.rgbx())

func opaqueBounds*(image: Image): Rect =
  ## Bounds of pixels with nonzero alpha. A transparent image returns a zero rect.
  var
    xMin = image.width
    xMax = 0
    yMin = image.height
    yMax = 0
  for y in 0 ..< image.height:
    for x in 0 ..< image.width:
      if image.data[image.dataIndex(x, y)].a != 0:
        xMin = min(xMin, x)
        xMax = max(xMax, x + 1)
        yMin = min(yMin, y)
        yMax = max(yMax, y + 1)
  if xMax <= xMin:
    return rect(0, 0, 0, 0)
  rect(xMin.float32, yMin.float32, (xMax - xMin).float32, (yMax - yMin).float32)

proc resizeMix(a, b: ColorRGBX, weight: uint32): ColorRGBX {.inline.} =
  let other = 255'u32 - weight
  rgbx(
    ((a.r.uint32 * other + b.r.uint32 * weight + 127) div 255).uint8,
    ((a.g.uint32 * other + b.g.uint32 * weight + 127) div 255).uint8,
    ((a.b.uint32 * other + b.b.uint32 * weight + 127) div 255).uint8,
    ((a.a.uint32 * other + b.a.uint32 * weight + 127) div 255).uint8,
  )

proc resizeMinifyBy2(src: Image): Image {.raises.} =
  let
    evenWidth = src.width div 2
    evenHeight = src.height div 2
    oddWidth = src.width mod 2
    oddHeight = src.height mod 2
    transparent = rgbx(0, 0, 0, 0)
  result = newImage(evenWidth + oddWidth, evenHeight + oddHeight)
  for y in 0 ..< evenHeight:
    let
      top = src.dataIndex(0, y * 2)
      bottom = top + src.width
      dest = result.dataIndex(0, y)
    for x in 0 ..< evenWidth:
      let
        a = src.data[top + x * 2]
        b = src.data[top + x * 2 + 1]
        c = src.data[bottom + x * 2]
        d = src.data[bottom + x * 2 + 1]
      result.data[dest + x] = rgbx(
        ((a.r.uint32 + b.r.uint32 + c.r.uint32 + d.r.uint32 + 2) div 4).uint8,
        ((a.g.uint32 + b.g.uint32 + c.g.uint32 + d.g.uint32 + 2) div 4).uint8,
        ((a.b.uint32 + b.b.uint32 + c.b.uint32 + d.b.uint32 + 2) div 4).uint8,
        ((a.a.uint32 + b.a.uint32 + c.a.uint32 + d.a.uint32 + 2) div 4).uint8,
      )
    if oddWidth != 0:
      let edge =
        resizeMix(src.data[top + src.width - 1], src.data[bottom + src.width - 1], 128)
      # Pixie rounds the edge interpolation before scaling its opacity.
      result.data[dest + evenWidth] = resizeMix(transparent, edge, 128)

  if oddHeight != 0:
    let
      bottom = src.dataIndex(0, src.height - 1)
      dest = result.dataIndex(0, evenHeight)
    for x in 0 ..< evenWidth:
      let edge = resizeMix(src.data[bottom + x * 2], src.data[bottom + x * 2 + 1], 128)
      result.data[dest + x] = resizeMix(transparent, edge, 128)
    if oddWidth != 0:
      result.data[dest + evenWidth] =
        resizeMix(transparent, src.data[bottom + src.width - 1], 64)

proc resizeMagnifyBy2(src: Image): Image {.raises.} =
  result = newImage(src.width * 2, src.height * 2)
  for y in 0 ..< src.height:
    let
      source = src.dataIndex(0, y)
      top = result.dataIndex(0, y * 2)
      bottom = top + result.width
    for x in 0 ..< src.width:
      let pixel = src.data[source + x]
      result.data[top + x * 2] = pixel
      result.data[top + x * 2 + 1] = pixel
      result.data[bottom + x * 2] = pixel
      result.data[bottom + x * 2 + 1] = pixel

proc resizeSample(src: Image, x, y: float32): ColorRGBX {.inline.} =
  let
    xFloor = floor(x)
    yFloor = floor(y)
    x0 = xFloor.int
    y0 = yFloor.int
    xWeight = round((x - xFloor) * 255'f32).uint32
    yWeight = round((y - yFloor) * 255'f32).uint32
  var top = src[x0, y0]
  if xWeight != 0:
    top = resizeMix(top, src[x0 + 1, y0], xWeight)
  if yWeight == 0:
    return top

  var bottom = src[x0, y0 + 1]
  if xWeight != 0:
    bottom = resizeMix(bottom, src[x0 + 1, y0 + 1], xWeight)
  resizeMix(top, bottom, yWeight)

proc resize*(srcImage: Image, width, height: int): Image {.raises.} =
  ## Resize a premultiplied image using Pixie's scalar sampling and mip filters.
  if width == srcImage.width and height == srcImage.height:
    return srcImage.copy()
  if srcImage.width mod 2 == 0 and srcImage.height mod 2 == 0 and
      width == srcImage.width div 2 and height == srcImage.height div 2:
    return resizeMinifyBy2(srcImage)
  result = newImage(width, height)
  var
    src = srcImage
    scaleX = width.float32 / srcImage.width.float32
    scaleY = height.float32 / srcImage.height.float32

  # Preserve the diagonal matrix inverse and center-to-center step arithmetic.
  # Rounding either to a direct ratio changes the sampled weights in long rows.
  let invDet = 1'f32 / (scaleX * scaleY)
  var
    invX = scaleY * invDet
    invY = scaleX * invDet
    dx = invX * 1.5'f32 - invX * 0.5'f32
    dy = invY * 1.5'f32 - invY * 0.5'f32
    filterBy2 = max(sqrt(dx * dx), sqrt(dy * dy))
  while filterBy2 >= 2'f32:
    src = resizeMinifyBy2(src)
    dx /= 2'f32
    dy /= 2'f32
    filterBy2 /= 2'f32
    scaleX *= 2'f32
    scaleY *= 2'f32
  while filterBy2 <= 0.5'f32:
    src = resizeMagnifyBy2(src)
    dx *= 2'f32
    dy *= 2'f32
    filterBy2 *= 2'f32
    scaleX *= 0.5'f32
    scaleY *= 0.5'f32

  if dx == 1'f32 and dy == 1'f32:
    for y in 0 ..< min(height, src.height):
      let
        source = src.dataIndex(0, y)
        dest = result.dataIndex(0, y)
      for x in 0 ..< min(width, src.width):
        result.data[dest + x] = src.data[source + x]
    return

  let
    invMipDet = 1'f32 / (scaleX * scaleY)
    right = scaleX * src.width.float32
    bottom = scaleY * src.height.float32
    yEnd = clamp(ceil(bottom).int, 0, height)
    xEnd = clamp(ceil(right).int, 0, width)
    rightStart = clamp(floor(right).int, 0, width)
  invX = scaleY * invMipDet
  invY = scaleX * invMipDet
  dx = invX * 1.5'f32 - invX * 0.5'f32
  dy = invY * 1.5'f32 - invY * 0.5'f32

  # Pixie's 2000-pixel scanlines omit the terminal endpoints of the
  # descending right and ascending left sides. Keep the multiplied distances
  # to preserve their float32 rounding on the first and last covered rows.
  const scanlineLength = 2000'f32
  let verticalSpan = scanlineLength * bottom
  for y in 0 ..< yEnd:
    let row = y.float32
    if scanlineLength * row >= verticalSpan:
      continue
    let
      nextRow = row + 1'f32
      leftRow = if nextRow <= bottom: nextRow else: row
      xStart = if scanlineLength * (bottom - leftRow) < verticalSpan: 0 else: rightStart
      dest = result.dataIndex(0, y)
      srcY = invY * 0.5'f32 + dy * row - 0.5'f32
    var srcX = invX * 0.5'f32 + dx * xStart.float32 - 0.5'f32
    for x in xStart ..< xEnd:
      result.data[dest + x] = resizeSample(src, srcX, srcY)
      srcX += dx
