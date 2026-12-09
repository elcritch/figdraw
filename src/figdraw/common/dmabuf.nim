## File descriptors and frame leases shared by DMA-BUF producers.

import std/posix

type
  DmabufDescriptor* = object
    ## A single-plane, premultiplied RGBA image described for a DMA-BUF consumer.
    fd*: cint
    width*, height*: uint32
    fourcc*: uint32
    modifier*: uint64
    stride*, offset*: uint32

  DmabufLease = ref object
    held: bool

  DmabufFrameObj = object
    info: DmabufDescriptor
    lease: DmabufLease

  DmabufFrame* = ref DmabufFrameObj
    ## Owns an exported file descriptor and reserves its render buffer.
    ## Keep it alive until the consumer finishes reading the frame. Use and
    ## release it on the Vulkan context's thread.

  DmabufUnavailableError* = object of CatchableError
  DmabufBusyError* = object of CatchableError

  DmabufBuffer* = object
    ## A render target's lease token. External handles keep storage alive
    ## across resize even after the renderer retires the target.
    lease: DmabufLease

proc release(frame: var DmabufFrameObj) {.raises: [].} =
  if frame.lease != nil:
    discard posix.close(frame.info.fd)
    frame.lease.held = false
    frame.lease = nil

proc `=destroy`(frame: var DmabufFrameObj) =
  frame.release()

proc close*(frame: DmabufFrame) {.raises: [].} =
  ## Releases the buffer for reuse. Call after the consumer has finished with
  ## the image and any descriptors it obtained from this frame.
  if frame != nil:
    frame[].release()

proc descriptor*(frame: DmabufFrame): DmabufDescriptor =
  ## The file descriptor is borrowed until this frame is closed or destroyed.
  if frame == nil or frame.lease == nil:
    raise newException(ValueError, "DMA-BUF frame has been released")
  frame.info

func held*(buffer: DmabufBuffer): bool {.inline.} =
  buffer.lease != nil and buffer.lease.held

proc leaseFrame*(buffer: var DmabufBuffer, info: DmabufDescriptor): DmabufFrame =
  ## Takes ownership of info.fd and holds the buffer until the frame closes.
  if buffer.lease == nil:
    buffer.lease = DmabufLease()
  result = DmabufFrame(info: info, lease: buffer.lease)
  buffer.lease.held = true
