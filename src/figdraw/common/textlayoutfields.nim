# Field-style access for both the static and native-library arrangements.
#
# Getters borrow the shared storage through `glyphData()` and never copy, even
# through a `var` arrangement. Setters and `edit()` are copy-on-write: they
# unshare the storage first when other arrangements share it.

when not declared(layoutFields):
  template layoutFields(data: GlyphArrangementData): untyped =
    data.textLayout

template lines*(arrangement: GlyphArrangement): untyped =
  arrangement.glyphData().layoutFields.lines

template `lines=`*(arrangement: var GlyphArrangement, value: untyped) =
  arrangement.edit().layoutFields.lines = value

template sourceRunes*(arrangement: GlyphArrangement): untyped =
  arrangement.glyphData().layoutFields.sourceRunes

template `sourceRunes=`*(arrangement: var GlyphArrangement, value: untyped) =
  arrangement.edit().layoutFields.sourceRunes = value

template runes*(arrangement: GlyphArrangement): untyped =
  arrangement.glyphData().layoutFields.runes

template `runes=`*(arrangement: var GlyphArrangement, value: untyped) =
  arrangement.edit().layoutFields.runes = value

template positions*(arrangement: GlyphArrangement): untyped =
  arrangement.glyphData().layoutFields.positions

template `positions=`*(arrangement: var GlyphArrangement, value: untyped) =
  arrangement.edit().layoutFields.positions = value

template selectionRects*(arrangement: GlyphArrangement): untyped =
  arrangement.glyphData().layoutFields.selectionRects

template `selectionRects=`*(arrangement: var GlyphArrangement, value: untyped) =
  arrangement.edit().layoutFields.selectionRects = value

template maxSize*(arrangement: GlyphArrangement): untyped =
  arrangement.glyphData().layoutFields.maxSize

template `maxSize=`*(arrangement: var GlyphArrangement, value: untyped) =
  arrangement.edit().layoutFields.maxSize = value

template minSize*(arrangement: GlyphArrangement): untyped =
  arrangement.glyphData().layoutFields.minSize

template `minSize=`*(arrangement: var GlyphArrangement, value: untyped) =
  arrangement.edit().layoutFields.minSize = value

template bounding*(arrangement: GlyphArrangement): untyped =
  arrangement.glyphData().layoutFields.bounding

template `bounding=`*(arrangement: var GlyphArrangement, value: untyped) =
  arrangement.edit().layoutFields.bounding = value

# Layout fields of the storage that `edit()` returns, so in-place changes read
# `arrangement.edit().positions.add pos`.

template lines*(data: GlyphArrangementData): untyped =
  data.layoutFields.lines

template sourceRunes*(data: GlyphArrangementData): untyped =
  data.layoutFields.sourceRunes

template runes*(data: GlyphArrangementData): untyped =
  data.layoutFields.runes

template positions*(data: GlyphArrangementData): untyped =
  data.layoutFields.positions

template selectionRects*(data: GlyphArrangementData): untyped =
  data.layoutFields.selectionRects

template maxSize*(data: GlyphArrangementData): untyped =
  data.layoutFields.maxSize

template minSize*(data: GlyphArrangementData): untyped =
  data.layoutFields.minSize

template bounding*(data: GlyphArrangementData): untyped =
  data.layoutFields.bounding

when not declared(ArrangedGlyphs):
  template arrangedGlyphs*(arrangement: GlyphArrangement): untyped =
    arrangement.glyphData().layoutFields.arrangedGlyphs

  template `arrangedGlyphs=`*(arrangement: var GlyphArrangement, value: untyped) =
    arrangement.edit().layoutFields.arrangedGlyphs = value

  template arrangedGlyphs*(data: GlyphArrangementData): untyped =
    data.layoutFields.arrangedGlyphs
