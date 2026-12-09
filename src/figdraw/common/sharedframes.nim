## Frame leases for sharing rendered images with a consumer.

from ../commons import HasDmabufApi

when HasDmabufApi:
  import std/posix

type
  DmabufDescriptor* = object
    ## A top-down, single-plane, premultiplied RGBA image described for DMA-BUF.
    fd*: cint
    width*, height*: uint32
    fourcc*: uint32
    modifier*: uint64
    stride*, offset*: uint32

  SharedFrameKind* {.pure.} = enum
    sfDmabuf

  SharedFrameDescriptor* = object
    ## The transport and native handle needed to import an image.
    case kind*: SharedFrameKind
    of sfDmabuf:
      dmabuf*: DmabufDescriptor

  FrameLease = ref object
    held: bool

  SharedFrameObj = object
    info: SharedFrameDescriptor
    lease: FrameLease

  SharedFrame* = ref SharedFrameObj
    ## Owns an exported handle and reserves its render buffer. Keep it alive
    ## until the consumer finishes reading. Release it on the render thread.

  SharedFrameUnavailableError* = object of CatchableError
  SharedFrameBusyError* = object of CatchableError

  SharedFrameBuffer* = object
    ## A render target's lease token. External handles keep storage alive across
    ## resize even after the renderer retires the target.
    lease: FrameLease

proc release(frame: var SharedFrameObj) {.raises: [].} =
  if frame.lease != nil:
    case frame.info.kind
    of sfDmabuf:
      when HasDmabufApi:
        discard posix.close(frame.info.dmabuf.fd)
    frame.lease.held = false
    frame.lease = nil

proc `=destroy`(frame: var SharedFrameObj) =
  frame.release()

proc close*(frame: SharedFrame) {.raises: [].} =
  ## Release the handle and allow the producer to reuse the buffer. Call after
  ## the consumer finishes reading, including through any imported handles.
  if frame != nil:
    frame[].release()

proc sharedDescriptor*(frame: SharedFrame): SharedFrameDescriptor =
  ## The native handle is borrowed until this frame is closed or destroyed.
  if frame == nil or frame.lease == nil:
    raise newException(ValueError, "Shared frame has been released")
  frame.info

func held*(buffer: SharedFrameBuffer): bool {.inline.} =
  buffer.lease != nil and buffer.lease.held

proc leaseFrame*(
    buffer: var SharedFrameBuffer, info: SharedFrameDescriptor
): SharedFrame =
  ## Takes ownership of the native handle and holds the buffer until close.
  assert not buffer.held
  if buffer.lease == nil:
    buffer.lease = FrameLease()
  result = SharedFrame(info: info, lease: buffer.lease)
  buffer.lease.held = true
