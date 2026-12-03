# Field-style access for both the static and native-library arrangements.
#
# `glyphData()` borrows shared storage for reads. Through a `var` arrangement
# it resolves to the copy-on-write overload, which unshares the storage first.

template lines*(arrangement: GlyphArrangement): untyped =
  arrangement.glyphData().textLayout.lines

template `lines=`*(arrangement: var GlyphArrangement, value: untyped) =
  arrangement.glyphData().textLayout.lines = value

template sourceRunes*(arrangement: GlyphArrangement): untyped =
  arrangement.glyphData().textLayout.sourceRunes

template `sourceRunes=`*(arrangement: var GlyphArrangement, value: untyped) =
  arrangement.glyphData().textLayout.sourceRunes = value

template arrangedGlyphs*(arrangement: GlyphArrangement): untyped =
  arrangement.glyphData().textLayout.arrangedGlyphs

template `arrangedGlyphs=`*(arrangement: var GlyphArrangement, value: untyped) =
  arrangement.glyphData().textLayout.arrangedGlyphs = value

template runes*(arrangement: GlyphArrangement): untyped =
  arrangement.glyphData().textLayout.runes

template `runes=`*(arrangement: var GlyphArrangement, value: untyped) =
  arrangement.glyphData().textLayout.runes = value

template positions*(arrangement: GlyphArrangement): untyped =
  arrangement.glyphData().textLayout.positions

template `positions=`*(arrangement: var GlyphArrangement, value: untyped) =
  arrangement.glyphData().textLayout.positions = value

template selectionRects*(arrangement: GlyphArrangement): untyped =
  arrangement.glyphData().textLayout.selectionRects

template `selectionRects=`*(arrangement: var GlyphArrangement, value: untyped) =
  arrangement.glyphData().textLayout.selectionRects = value

template maxSize*(arrangement: GlyphArrangement): untyped =
  arrangement.glyphData().textLayout.maxSize

template `maxSize=`*(arrangement: var GlyphArrangement, value: untyped) =
  arrangement.glyphData().textLayout.maxSize = value

template minSize*(arrangement: GlyphArrangement): untyped =
  arrangement.glyphData().textLayout.minSize

template `minSize=`*(arrangement: var GlyphArrangement, value: untyped) =
  arrangement.glyphData().textLayout.minSize = value

template bounding*(arrangement: GlyphArrangement): untyped =
  arrangement.glyphData().textLayout.bounding

template `bounding=`*(arrangement: var GlyphArrangement, value: untyped) =
  arrangement.glyphData().textLayout.bounding = value
