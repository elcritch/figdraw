# Retained glyph layouts

A 139,107-byte formatted Markdown document produced 117,023 glyphs. In a
standalone Merenda view the median retained heap went from **17.63 MiB to
5.68 MiB**. The glyph arrays accounted for most of the difference. Their
actual allocations went from 12.64 MiB to 1.16 MiB. The tradeoff is an
extra pass when freezing, plus slower random reads for some smaller layouts.

## Reading and editing

Shaping, wrapping and alignment still operate on expanded `ArrangedGlyph`
records. `shareGlyphArrangement` freezes a completed layout. A successful
freeze keeps no expanded glyph array, positions or selection rectangles.
The original builder remains usable if the caller kept an alias.

- `layout.arrangedGlyphs` is a read-only indexed snapshot of an owner's
  records. It supports `len`, `high`, indexing, backwards indices, slicing,
  `items` and `pairs`. Selective imports need the corresponding operations.
  Use `@(layout.arrangedGlyphs)` for a separate sequence or an `openArray`
  argument. Slicing and reading the complete `layout.textLayout` interchange
  value also materialize records.
- Range views continue to hold the owner and an offset. Use `glyphCount`,
  `arrangedGlyph(i)`, `glyphRect(i)` and `glyphSourceRange(i)` for local reads
  on either kind of layout. The view's own record array stays empty.
- `glyphValues()` yields positioned glyphs by value for the renderer and
  image cache. `glyphs()` still yields separately retainable references.
- `layout.edit().arrangedGlyphs` expands a private mutable sequence once.
  A style-only edit can retain the packed buffers. Replacing the complete
  sequence or text layout invalidates the old packed storage.
- `arrangedGlyphStorageBytes()` counts requested bytes owned by the glyph
  buffers including capacity, headers and the packed box. A view contributes
  zero. Count a shared owner once. `capacity * sizeof(ArrangedGlyph)` only
  measures expanded payloads.

## Storage

Thetos `Box` provides the same atomic ownership and copy-on-write boundary
used by FigDraw's UTF-8 data. One nested box owns the flat packed arrays.
Views and style copies share that box. The freeze builds a new owner from
the retained fields, avoiding a copy of the input glyphs and geometry when
the caller keeps the builder. The builder's temporary index contains only
16-bit slots. A hash match requires full template equality. No mutable
dictionary or thread-local decode cache survives freezing.

| Record | Bytes on arm64 | Contents |
| --- | ---: | --- |
| Glyph | 8 | 16-bit template index, signed 8-bit byte and rune deltas, original float32 x |
| Template | 64 | Font and glyph IDs, rune, source lengths, hinting and raster flags, whitespace, advance, offsets and rectangle metrics |
| Run | 20 | Base byte, rune and cluster indices, baseline y and rectangle y |
| Block of 32 glyphs | 8 | Number of preceding runs and a bit mask of run starts |
| Exception | 112 | Original record addressed by the two delta bytes when the template index is 65535 |

Each glyph's source deltas are relative to its run start. Negative deltas
support RTL runs. Equal starts support shared clusters. Start a new run when
a delta overflows, the cluster stops tracking the byte delta, or either y
coordinate changes. A prefix population count locates the run in constant
time, including at a view boundary. Explicit x preserves kerning and shaping
offsets without replaying advances. Template equality uses float bits and
stores a distinct rectangle x when needed. Hit testing checks x before
loading the run. Selection computes line geometry only for intersecting lines.

Exceptional source ranges and new templates beyond the ID limit use the
escape array. Small layouts (under 64 glyphs), exhausted escape IDs, and
layouts that cannot save at least 25% of expanded payload stay expanded.
The builder checks its budget at block boundaries and trims arrays with
more than 25% excess capacity. This is a conservative heuristic. In
particular, the high-cardinality font test paid for a packing attempt and
retained its original buffer.

## Memory and downstream measurements

The following captures came from Merenda's Markdown layout. Replaying all
459,827 records through the Nim packer reproduced every field, including the
bits of the twelve floats. The two allocation columns include size-class
rounding measured with macOS `malloc_size` on an ARC build with `useMalloc`.
Requested bytes include sequence headers, reserved slots and the packed box.
The enclosing layout gains one box pointer. Text, spans and fonts belong
to the enclosing layout and are included in the separate view measurement.

| Capture | Glyphs | Requested bytes before → after | Allocated bytes before → after | Allocated B/glyph after |
| --- | ---: | ---: | ---: | ---: |
| Formatted Markdown | 117,023 | 13,240,984 → 1,173,132 | 13,254,656 → 1,215,584 | 10.39 |
| Same content, plain | 117,023 | 13,240,984 → 1,018,508 | 13,254,656 → 1,050,720 | 8.98 |
| Merenda CHANGES.md | 112,975 | 12,721,752 → 1,003,212 | 13,254,656 → 1,036,384 | 9.17 |
| Merenda README.md | 19,290 | 2,160,488 → 199,040 | 2,162,688 → 209,504 | 10.86 |
| FigDraw README.md | 72,973 | 8,172,984 → 683,260 | 8,192,000 → 739,424 | 10.13 |
| Mixed scripts | 2,507 | 299,608 → 31,036 | 327,680 → 31,968 | 12.75 |
| Short formatted paragraphs | 18,036 | 2,020,040 → 203,148 | 2,031,616 → 240,736 | 13.35 |

The formatted layout used 93 templates, 10,081 runs, 3,657 blocks and no
exceptions. The allocator charged 950,272 bytes for entries, 6,144 for
templates, 229,376 for runs, 29,696 for blocks and 96 for the box. Its
temporary 256-slot index requested 520 bytes including the sequence header.
During freeze the expanded input, index and packed output can coexist.

Pooling identical blocks would save 825,820 payload bytes on the repeated
formatted input, allowing four bytes per block for an offset. The one-copy
Merenda README had 600 unique blocks out of 603, a net cost of 1,644 bytes.
All 2,281 FigDraw README blocks and all 3,531 CHANGES blocks were unique,
costing another 9,124 and 14,124 bytes respectively. These are modeled
deltas from actual packed records. The implementation uses direct indexing.

### Merenda view

The same Merenda checkout (`6fde26b1`) used its Atlas dependency at
`03afa8f` for the baseline and `atlas link --only` for the candidate.
The allocation probe was adapted locally to import the new accessors and
read the record storage size. No Merenda source changes are required for
the application. Each measurement is the median of five fresh processes
in randomized order. The warmed view delta is `viewOnly - empty` after
drawing and releasing the scene replica. It can fluctuate with allocator
and worker activity. Peak RSS covers the whole process including warmup.
Elapsed time covers parsing and layout after assigning the Markdown.

| Document | View heap MiB | Peak RSS MiB | Elapsed ms |
| --- | ---: | ---: | ---: |
| Formatted, 240 sections | 17.63 → 5.68 | 173.53 → 169.28 | 362 → 382 |
| Merenda CHANGES.md | 16.00 → 2.58 | 142.16 → 138.27 | 89 → 99 |
| Merenda README.md | 3.34 → 2.88 | 154.81 → 157.50 | 46 → 49 |
| FigDraw README.md | 10.79 → 2.24 | 268.41 → 248.73 | 137 → 147 |

## Standalone benchmarks

Apple M3 Pro, macOS arm64, Nim 2.4.4, C backend, ARC, threads, release,
system allocator, Harfbuzzy and software rendering. The harness ran
against `03afa8f` and the compact layout with the same compiler options. Both
used the original renderer settings before the independent removal of
fractional positioning. The optional positioning flags were off. Each
pair below shows baseline → candidate. The large case used ten fresh
processes per variant, the others eight, in randomized order. Pixel and
query checksums agreed. Peak RSS is measured through freeze. After combining
the renderer cleanup with the compact layout, all seven workloads still
matched the recorded glyph counts, allocations, pixel and query checksums.
Use the README from `03afa8f` to reproduce the original prose input.

| Input | Glyphs | Allocated glyph bytes | Peak RSS MiB | Shape + layout ms | Freeze ms |
| --- | ---: | ---: | ---: | ---: | ---: |
| Small | 44 | 5,120 → 5,120 | 15.66 → 15.66 | 0.023 → 0.024 | <0.001 → 0.001 |
| Station notes | 237,166 | 26,755,072 → 2,069,088 | 50.34 → 51.20 | 38.06 → 42.17 | 0.07 → 9.42 |
| Seven styled spans per paragraph | 113,281 | 12,795,904 → 1,145,952 | 42.69 → 43.06 | 31.91 → 33.48 | 0.06 → 4.65 |
| Nim source | 35,890 | 4,161,536 → 332,384 | 24.40 → 24.69 | 5.97 → 6.56 | <0.001 → 1.30 |
| FigDraw README × 8 | 599,049 | 68,665,344 → 5,358,688 | 313.63 → 318.27 | 191.14 → 203.90 | 0.05 → 23.34 |
| Mixed scripts with fallback | 3,451 | 458,752 → 37,328 | 830.23 → 830.56 | 2.74 → 2.88 | <0.001 → 0.13 |
| 96 font sizes, 94 characters | 11,521 | 1,310,720 → 1,310,720 | 53.20 → 53.97 | 8.30 → 8.68 | <0.001 → 0.80 |

The mixed-script run loads large system fallback fonts. Its RSS includes
those caches. Station notes used 31.57 → 31.58 MiB of additional live heap
before freeze, then 29.47 → 3.24 MiB. Keeping an alias to the entire builder
changed the post-freeze comparison to 60.56 → 33.69 MiB and peak RSS to
80.80 → 52.06 MiB (five runs). Live heap is a process-wide delta against
warmed font caches and can even be negative when unrelated buffers are freed.

| Input | Random ns/glyph | Scan ns/glyph | Hit µs | Selection µs | Frame µs |
| --- | ---: | ---: | ---: | ---: | ---: |
| Small | 2.7 → 4.9 | 17.6 → 6.3 | 0.13 → 0.16 | 0.66 → 0.72 | 116 → 115 |
| Station notes | 15.4 → 12.9 | 17.8 → 10.4 | 0.69 → 0.32 | 1,811 → 1,314 | 802 → 797 |
| Styled | 7.2 → 11.5 | 18.2 → 10.7 | 0.71 → 0.40 | 869 → 647 | 905 → 899 |
| Nim source | 3.9 → 9.7 | 17.9 → 10.3 | 0.34 → 0.16 | 279 → 206 | 382 → 378 |
| FigDraw README × 8 | 19.4 → 16.8 | 17.8 → 10.7 | 0.60 → 0.28 | 4,558 → 3,374 | 719 → 717 |
| Mixed scripts | 3.7 → 9.5 | 18.1 → 10.6 | 0.66 → 0.30 | 26.9 → 20.2 | 1,075 → 1,063 |
| 96 sizes | 3.6 → 6.0 | 19.8 → 6.6 | 0.68 → 0.86 | 87.9 → 69.1 | 1,012 → 1,002 |

Scans traverse every positioned glyph. Frames draw the first eight lines
at 800 × 180 after cache warmup. Hit tests use the same visible range.
Selection asks for a 13-rune range in the middle of the whole document.
With `-d:nimAllocStats` the styled scan went from 2,265,620 allocations to
zero. The table above measures the packed layout and value iterator before
the additional software renderer changes below.

### Warm software frames

Drawing a cached image used to allocate a sampler closure for each draw.
The software backend now passes the sampling parameters by value and skips
color interpolation for a uniform tint. Frame traversal uses ordered layer
keys to avoid copying the node and root sequences for each layer.

In the styled test, the original 19,740 allocations across 30 frames fell to
9,150 with the value iterator, then to zero with the cached-image and layer
changes. These counts apply to the measured frames after warmup. Image
creation, clipping and other drawing operations can still allocate.

In 20 paired release runs on the same machine and settings, the styled
workload went from 898 to 655 µs per frame after the drawing changes. Station
notes went from 808 to 591 µs. All seven workloads matched their previous
pixel and query checksums.

### Four or eight bytes

An earlier 4-byte prototype reconstructed x from advances and restart
positions. On station notes it requested 1.34 MiB versus 2.18 MiB for the
matched 8-byte prototype. Random reads took 28.2 versus 15.2 ns and hits
took 3.01 versus 1.02 µs. Scans took 23.1 versus 21.7 ns per glyph and
frames took 808 versus 803 µs. Both prototypes still used the original
reference iterator. The final explicit-x version requests 1.95 MiB,
including metadata, and occupies 1.97 MiB after rounding (8.72 B/glyph).
It avoids replaying advances on random reads and restarts at range edges.

### Reproducing the standalone runs

Use an Atlas-configured worktree with the software backend dependencies.
Run each workload in a new process. To measure a baseline, use this same
harness with the earlier source tree and identical flags.

```sh
nim c -d:release -d:useMalloc --mm:arc -d:figdrawTextBackend=harfbuzzy \
  --out:/tmp/bench-glyphlayouts tests/bench_glyphlayouts.nim
for input in small large rich code prose scripts distinct
do
  /tmp/bench-glyphlayouts "$input"
done
FIGDRAW_GLYPH_BENCH_ALIAS=1 /tmp/bench-glyphlayouts large
```

Set `FIGDRAW_GLYPH_BENCH_TEXT` to replace the prose input with a file.
The allocator probe reports zero for unsupported platforms or memory
managers. Use a separate build with `-d:nimAllocStats` for allocation counts.
