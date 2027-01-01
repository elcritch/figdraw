import ../commons

when (UseMetalBackend or UseVulkanBackend) and defined(macosx):
  import darwin/core_graphics/cggeometry
  import darwin/objc/runtime
  import metalx/[cametal, metal]
  when UseMetalBackend:
    from ../metal/metal_context import enableMetalDrawableReadback
  when not defined(ios):
    import darwin/app_kit/[nswindow, nsview]
    import darwin/foundation/nsgeometry
    import metalx/view
else:
  {.error: "siwinmetal: Apple Metal only".}

export cametal, metal

type SiwinMetalLayerHandle* = object
  when not defined(ios):
    hostView*: NSView
  layer*: CAMetalLayer

type CATransaction = ptr object of NSObject

proc begin(t: typedesc[CATransaction]) {.objc: "begin".}
proc commit(t: typedesc[CATransaction]) {.objc: "commit".}
proc setDisableActions(
  t: typedesc[CATransaction], disabled: bool
) {.objc: "setDisableActions:".}

proc setOpaque(layer: CAMetalLayer, opaque: bool) {.objc: "setOpaque:".}
proc presentsWithTransaction(
  layer: CAMetalLayer
): bool {.objc: "presentsWithTransaction".}

proc setPresentsWithTransaction(
  layer: CAMetalLayer, enabled: bool
) {.objc: "setPresentsWithTransaction:".}

proc present(drawable: MTLDrawable) {.objc: "present".}

proc setBackgroundColor(
  layer: CAMetalLayer, color: pointer
) {.objc: "setBackgroundColor:".}

when not defined(ios):
  proc setContentsGravity(
    layer: CAMetalLayer, gravity: NSString
  ) {.objc: "setContentsGravity:".}

  proc setContentsScale(
    layer: CAMetalLayer, scale: CGFloat
  ) {.objc: "setContentsScale:".}

  proc setLayerContentsPlacement(
    view: NSView, placement: NSInteger
  ) {.objc: "setLayerContentsPlacement:".}

when defined(ios):
  proc createRgbColor(
    red, green, blue, alpha: CGFloat
  ): pointer {.importc: "CGColorCreateSRGB".}

else:
  proc createRgbColor(
    red, green, blue, alpha: CGFloat
  ): pointer {.importc: "CGColorCreateGenericRGB".}

proc releaseCgColor(color: pointer) {.importc: "CGColorRelease".}

when not defined(ios):
  const LayerContentsPlacementTopLeft = 11.NSInteger
  var kCAGravityTopLeft {.importc.}: NSString

template withoutLayerActions(body: untyped) =
  CATransaction.begin()
  CATransaction.setDisableActions(true)
  try:
    body
  finally:
    CATransaction.commit()

proc safeDrawableDimension(v: int32): CGFloat =
  # CAMetalLayer rejects zero-sized drawables; clamp transient 0x0 resize states.
  max(1'i32, v).CGFloat

proc updateDrawableSize(layer: CAMetalLayer, backingWidth, backingHeight: int32) =
  let
    width = safeDrawableDimension(backingWidth)
    height = safeDrawableDimension(backingHeight)
    current = layer.drawableSize()
  if current.width != width or current.height != height:
    layer.setDrawableSize(CGSize(width: width, height: height))

when not defined(ios):
  proc backingScale(bounds: NSRect, backingWidth, backingHeight: int32): CGFloat =
    if bounds.size.width > 0:
      return safeDrawableDimension(backingWidth) / bounds.size.width
    if bounds.size.height > 0:
      return safeDrawableDimension(backingHeight) / bounds.size.height
    1.0

proc setResizeBackgroundColor*(
    handle: SiwinMetalLayerHandle, red, green, blue, alpha: float32
) =
  let color = createRgbColor(red.CGFloat, green.CGFloat, blue.CGFloat, alpha.CGFloat)
  if color.isNil:
    return
  try:
    withoutLayerActions:
      handle.layer.setBackgroundColor(color)
  finally:
    releaseCgColor(color)

proc attachMetalLayerToWindowPtr*(
    windowPtr: pointer,
    backingWidth, backingHeight: int32,
    device: MTLDevice,
    pixelFormat: MTLPixelFormat = MTLPixelFormatBGRA8Unorm,
    presentsWithTransaction = false,
): SiwinMetalLayerHandle =
  when defined(ios):
    # UIKit owns the view's backing layer and controls its frame and scale.
    result.layer = cast[CAMetalLayer](windowPtr)
    if result.layer.isNil:
      raise newException(ValueError, "UIKit scene has no Metal layer")
  else:
    let window = cast[NSWindow](windowPtr)
    result.hostView = attachMetalHostView(window)
    # The window's view hierarchy owns the host view after attachment.
    result.hostView.release()
    result.layer = CAMetalLayer.alloc().init()
  result.layer.setDevice(device)
  result.layer.setPixelFormat(pixelFormat)
  when UseMetalBackend:
    result.layer.enableMetalDrawableReadback()
  result.layer.setOpaque(true)
  result.layer.setPresentsWithTransaction(presentsWithTransaction)
  when defined(ios):
    result.layer.updateDrawableSize(backingWidth, backingHeight)
  else:
    # The host view retains the layer.
    result.hostView.setLayer(result.layer)
    result.layer.release()
    result.hostView.setLayerContentsPlacement(LayerContentsPlacementTopLeft)
    withoutLayerActions:
      let bounds = result.hostView.bounds()
      # Keep the last complete frame pixel-sized while the view grows. Core
      # Animation otherwise stretches it to the new bounds until the next present.
      result.layer.setContentsGravity(kCAGravityTopLeft)
      result.layer.setFrame(bounds)
      result.layer.setContentsScale(backingScale(bounds, backingWidth, backingHeight))
      result.layer.updateDrawableSize(backingWidth, backingHeight)
  result.setResizeBackgroundColor(1.0, 1.0, 1.0, 1.0)

proc updateMetalLayer*(
    handle: SiwinMetalLayerHandle, backingWidth, backingHeight: int32
) =
  withoutLayerActions:
    when not defined(ios):
      let bounds = handle.hostView.bounds()
      handle.layer.setFrame(bounds)
      handle.layer.setContentsScale(backingScale(bounds, backingWidth, backingHeight))
    handle.layer.updateDrawableSize(backingWidth, backingHeight)

proc setOpaque*(handle: SiwinMetalLayerHandle, opaque: bool) =
  handle.layer.setOpaque(opaque)

proc presentWithTransaction*(handle: SiwinMetalLayerHandle, drawable: MTLDrawable) =
  ## Presents a rendered drawable in the calling thread's current Core
  ## Animation transaction. Called on the main thread while AppKit resizes the
  ## window, the frame reaches the screen together with the new window size.
  if handle.layer.isNil or drawable.isNil:
    return
  let presentsWithTransaction = handle.layer.presentsWithTransaction()
  handle.layer.setPresentsWithTransaction(true)
  drawable.present()
  handle.layer.setPresentsWithTransaction(presentsWithTransaction)
