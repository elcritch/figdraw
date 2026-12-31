## Managed font handles shared by the client and the typeface cache.

from ./fonttypes import FigFont, FontId
from ./imgutils import retainFontRefId, releaseFontRefId

type
  FontRefHandle = object
    value: FigFont
    id: FontId

  ## Thread-affine managed font handle.
  ##
  ## Pass raw FontId or FigFont values across threads and create a new FontRef on
  ## the receiving thread when that thread needs ownership.
  FontRef* = ref FontRefHandle

proc `=destroy`(fontRef: var FontRefHandle) =
  releaseFontRefId(fontRef.id)
  `=destroy`(fontRef.value)

func font*(fontRef: FontRef): lent FigFont {.inline.} =
  ## The font owned by this handle.
  fontRef.value

func fontId*(fontRef: FontRef): FontId {.inline.} =
  ## The registered font ID owned by this handle.
  fontRef.id

proc isNil*(fontRef: FontRef): bool =
  ## Whether the font handle is empty.
  system.isNil(fontRef)

proc sameFontRef*(a, b: FontRef): bool =
  ## Whether two font handles retain the same ownership object.
  a == b

proc retainFontRef*(font: sink FigFont, fontId: FontId): FontRef =
  ## Retain an ID already registered for this font on the current thread.
  retainFontRefId(fontId)
  new result
  result.value = ensureMove font
  result.id = fontId
