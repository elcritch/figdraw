## In-memory bitmap operations shared by FigDraw's renderers and Nimony clients.
## Pixels in Image.data use premultiplied RGBA. Use rgba(pixel) for straight alpha.

when defined(nimony):
  import ./bitmaps/scalar
  export scalar
else:
  from bumpy import Rect, rect
  from chroma import ColorRGBA, ColorRGBX, rgba, rgbx
  from pixie/common import PixieError
  from pixie/images import
    Image, newImage, copy, dataIndex, inside, `[]`, `[]=`, fill, opaqueBounds, resize
  from pixie/blends import blendAlpha, blendNormal

  type BitmapError* = PixieError

  export Rect, rect, ColorRGBA, ColorRGBX, rgba, rgbx
  export
    Image, newImage, copy, dataIndex, inside, `[]`, `[]=`, fill, opaqueBounds, resize
  export blendAlpha, blendNormal
