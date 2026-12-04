# Field-style access for both the static and native-library arrangements.
#
# Getters borrow the shared storage through `glyphData()` and never copy, even
# through a `var` arrangement. Setters and `edit()` are copy-on-write: they
# unshare the storage first when other arrangements share it.

template lines*(arrangement: GlyphArrangement): untyped =
  arrangement.glyphData().textLayout.lines

template `lines=`*(arrangement: var GlyphArrangement, value: untyped) =
  arrangement.edit().textLayout.lines = value

template sourceRunes*(arrangement: GlyphArrangement): untyped =
  arrangement.glyphData().textLayout.sourceRunes

template `sourceRunes=`*(arrangement: var GlyphArrangement, value: untyped) =
  arrangement.edit().textLayout.sourceRunes = value

template arrangedGlyphs*(arrangement: GlyphArrangement): untyped =
  arrangement.glyphData().textLayout.arrangedGlyphs

template `arrangedGlyphs=`*(arrangement: var GlyphArrangement, value: untyped) =
  arrangement.edit().textLayout.arrangedGlyphs = value

template runes*(arrangement: GlyphArrangement): untyped =
  arrangement.glyphData().textLayout.runes

template `runes=`*(arrangement: var GlyphArrangement, value: untyped) =
  arrangement.edit().textLayout.runes = value

template positions*(arrangement: GlyphArrangement): untyped =
  arrangement.glyphData().textLayout.positions

template `positions=`*(arrangement: var GlyphArrangement, value: untyped) =
  arrangement.edit().textLayout.positions = value

template selectionRects*(arrangement: GlyphArrangement): untyped =
  arrangement.glyphData().textLayout.selectionRects

template `selectionRects=`*(arrangement: var GlyphArrangement, value: untyped) =
  arrangement.edit().textLayout.selectionRects = value

template maxSize*(arrangement: GlyphArrangement): untyped =
  arrangement.glyphData().textLayout.maxSize

template `maxSize=`*(arrangement: var GlyphArrangement, value: untyped) =
  arrangement.edit().textLayout.maxSize = value

template minSize*(arrangement: GlyphArrangement): untyped =
  arrangement.glyphData().textLayout.minSize

template `minSize=`*(arrangement: var GlyphArrangement, value: untyped) =
  arrangement.edit().textLayout.minSize = value

template bounding*(arrangement: GlyphArrangement): untyped =
  arrangement.glyphData().textLayout.bounding

template `bounding=`*(arrangement: var GlyphArrangement, value: untyped) =
  arrangement.edit().textLayout.bounding = value

# Layout fields of the storage that `edit()` returns, so in-place changes read
# `arrangement.edit().positions.add pos`.

template lines*(data: GlyphArrangementData): untyped =
  data.textLayout.lines

template sourceRunes*(data: GlyphArrangementData): untyped =
  data.textLayout.sourceRunes

template arrangedGlyphs*(data: GlyphArrangementData): untyped =
  data.textLayout.arrangedGlyphs

template runes*(data: GlyphArrangementData): untyped =
  data.textLayout.runes

template positions*(data: GlyphArrangementData): untyped =
  data.textLayout.positions

template selectionRects*(data: GlyphArrangementData): untyped =
  data.textLayout.selectionRects

template maxSize*(data: GlyphArrangementData): untyped =
  data.textLayout.maxSize

template minSize*(data: GlyphArrangementData): untyped =
  data.textLayout.minSize

template bounding*(data: GlyphArrangementData): untyped =
  data.textLayout.bounding
