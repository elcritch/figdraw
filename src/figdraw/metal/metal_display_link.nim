## Pace Metal presentation with `CAMetalDisplayLink` (macOS 14, iOS 17).
##
## A display link offers a drawable when its layer can show a new frame. Pass
## that drawable to `withMetalDrawable` to render it. A thread that serves
## several layers then never blocks in `CAMetalLayer.nextDrawable` while one
## layer is covered or off screen; its link simply stops offering drawables.
##
## A link belongs to the thread that creates it. Its callback runs on that
## thread, and only while that thread's run loop runs.

import std/locks

import darwin/objc/runtime
import darwin/foundation/nsrunloop
import metalx/[cametal, objc_owned]

export cametal

type
  CAMetalDisplayLink = ptr object of NSObject
  CAMetalDisplayLinkUpdate = ptr object of NSObject

  MetalDisplayLinkUpdate* = object
    ## One frame offered by a display link. The drawable is valid during the
    ## callback; retain it to keep it longer.
    drawable*: CAMetalDrawable
    targetTimestamp*: float64
      ## Host time, in seconds, by which the frame should be submitted.
    targetPresentationTimestamp*: float64
      ## Host time, in seconds, at which the frame is expected on screen.

  MetalDisplayLinkCallback* = proc(update: MetalDisplayLinkUpdate) {.closure.}
    ## Receives each update on the link's thread. An exception that escapes
    ## the callback is reported to stderr and pauses the link, because it
    ## cannot unwind through the run loop.

  MetalDisplayLinkObj = object
    link: ObjcOwned[CAMetalDisplayLink]
    delegate: ObjcOwned[NSObject]
    callback: MetalDisplayLinkCallback

  MetalDisplayLink* = ref MetalDisplayLinkObj

const DelegateClassName = "FigDrawMetalDisplayLinkDelegate"

var
  NSRunLoopCommonModes {.importc.}: NSRunLoopMode
  delegateClassLock: Lock
  delegateClass: ObjcClass

initLock(delegateClassLock)

proc objectIndexedIvars(obj: ID): pointer {.cdecl, importc: "object_getIndexedIvars".}

proc initWithMetalLayer(
  link: CAMetalDisplayLink, layer: CAMetalLayer
): CAMetalDisplayLink {.objc: "initWithMetalLayer:".}

proc setDelegate(link: CAMetalDisplayLink, delegate: NSObject) {.objc: "setDelegate:".}
proc addToRunLoop(
  link: CAMetalDisplayLink, loop: NSRunLoop, mode: NSRunLoopMode
) {.objc: "addToRunLoop:forMode:".}

proc invalidate(link: CAMetalDisplayLink) {.objc: "invalidate".}
proc setPaused(link: CAMetalDisplayLink, paused: bool) {.objc: "setPaused:".}
proc isPaused(link: CAMetalDisplayLink): bool {.objc: "isPaused".}
proc setPreferredFrameLatency(
  link: CAMetalDisplayLink, frames: float32
) {.objc: "setPreferredFrameLatency:".}

proc preferredFrameLatency(
  link: CAMetalDisplayLink
): float32 {.objc: "preferredFrameLatency".}

proc drawable(update: CAMetalDisplayLinkUpdate): CAMetalDrawable {.objc: "drawable".}
proc targetTimestamp(
  update: CAMetalDisplayLinkUpdate
): float64 {.objc: "targetTimestamp".}

proc targetPresentationTimestamp(
  update: CAMetalDisplayLinkUpdate
): float64 {.objc: "targetPresentationTimestamp".}

proc ownerSlot(delegate: ID): ptr pointer =
  cast[ptr pointer](objectIndexedIvars(delegate))

proc linkNeedsUpdate(
    self: ID, cmd: SEL, link: CAMetalDisplayLink, update: CAMetalDisplayLinkUpdate
) {.cdecl.} =
  discard cmd
  let owner = cast[ptr MetalDisplayLinkObj](self.ownerSlot()[])
  if owner.isNil or owner.callback.isNil or update.isNil:
    return
  try:
    owner.callback(
      MetalDisplayLinkUpdate(
        drawable: update.drawable(),
        targetTimestamp: update.targetTimestamp(),
        targetPresentationTimestamp: update.targetPresentationTimestamp(),
      )
    )
  except Exception as error:
    try:
      stderr.writeLine("FigDraw display link callback failed: ", error.msg)
    except IOError:
      discard
    link.setPaused(true)

proc displayLinkDelegateClass(): ObjcClass =
  withLock delegateClassLock:
    if delegateClass.isNil:
      var cls = getClass(DelegateClassName)
      if cls.isNil:
        cls = allocateClassPair(getClass("NSObject"), DelegateClassName, 0)
        discard cls.addMethod(
          sel_registerName("metalDisplayLink:needsUpdate:"), linkNeedsUpdate
        )
        cls.registerClassPair()
      delegateClass = cls
    result = delegateClass

proc metalDisplayLinkSupported*(): bool =
  ## Whether this OS provides `CAMetalDisplayLink`.
  not getClass("CAMetalDisplayLink").isNil

proc close*(link: MetalDisplayLink) =
  ## Stop the link and drop its callback. Closing twice is harmless.
  if link.isNil:
    return
  if not link.delegate.isNil:
    cast[ID](link.delegate.borrow).ownerSlot()[] = nil
  if not link.link.isNil:
    link.link.borrow.invalidate()
  link.link.clear()
  link.delegate.clear()
  link.callback = nil

proc `=destroy`(link: var MetalDisplayLinkObj) =
  if not link.delegate.isNil:
    cast[ID](link.delegate.borrow).ownerSlot()[] = nil
  if not link.link.isNil:
    link.link.borrow.invalidate()
  `=destroy`(link.link)
  `=destroy`(link.delegate)
  `=destroy`(link.callback)

proc newMetalDisplayLink*(
    layer: CAMetalLayer, callback: MetalDisplayLinkCallback, paused = false
): MetalDisplayLink =
  ## Create a link for `layer` on the calling thread's run loop, in its common
  ## modes. Returns nil when the OS lacks `CAMetalDisplayLink`.
  if layer.isNil:
    raise newException(ValueError, "A display link needs a Metal layer")
  if callback.isNil:
    raise newException(ValueError, "A display link needs a callback")
  let linkClass = getClass("CAMetalDisplayLink")
  if linkClass.isNil:
    return nil
  result = MetalDisplayLink(callback: callback)
  let delegate = createInstance(displayLinkDelegateClass(), sizeof(pointer).csize_t)
  delegate.ownerSlot()[] = cast[pointer](result)
  result.delegate.resetRetained(cast[NSObject](delegate))
  let link = cast[CAMetalDisplayLink](linkClass.alloc()).initWithMetalLayer(layer)
  if link.isNil:
    result.close()
    raise newException(ValueError, "Could not create a Metal display link")
  result.link.resetRetained(link)
  link.setDelegate(result.delegate.borrow)
  link.setPaused(paused)
  link.addToRunLoop(NSRunLoop.current(), NSRunLoopCommonModes)

proc paused*(link: MetalDisplayLink): bool =
  ## A paused link offers no drawables.
  link.isNil or link.link.isNil or link.link.borrow.isPaused()

proc `paused=`*(link: MetalDisplayLink, paused: bool) =
  if not link.isNil and not link.link.isNil:
    link.link.borrow.setPaused(paused)

proc preferredFrameLatency*(link: MetalDisplayLink): float32 =
  ## Frames between an update and its presentation; Core Animation's default is 2.
  if not link.isNil and not link.link.isNil:
    result = link.link.borrow.preferredFrameLatency()

proc `preferredFrameLatency=`*(link: MetalDisplayLink, frames: float32) =
  if not link.isNil and not link.link.isNil:
    link.link.borrow.setPreferredFrameLatency(frames)
