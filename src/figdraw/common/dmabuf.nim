## DMA-BUF descriptors and compatibility names for shared frame leases.

import ./sharedframes

export DmabufDescriptor, sharedframes.close, sharedframes.held

type
  DmabufFrame* = SharedFrame
  DmabufUnavailableError* = SharedFrameUnavailableError
  DmabufBusyError* = SharedFrameBusyError
  DmabufBuffer* = SharedFrameBuffer

proc descriptor*(frame: DmabufFrame): DmabufDescriptor =
  ## The file descriptor is borrowed until this frame is closed or destroyed.
  let info = frame.sharedDescriptor()
  case info.kind
  of sfDmabuf:
    result = info.dmabuf

proc leaseFrame*(buffer: var DmabufBuffer, info: DmabufDescriptor): DmabufFrame =
  ## Takes ownership of info.fd and holds the buffer until the frame closes.
  buffer.leaseFrame(SharedFrameDescriptor(kind: sfDmabuf, dmabuf: info))
