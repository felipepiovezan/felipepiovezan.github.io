---
title: How the Animations Are Implemented
header-includes: |
  ```{=html}
  <style>pre code { white-space: pre; } pre { overflow-x: auto; } th { text-align: left; } td { vertical-align: top; }</style>
  ```
---

This document explains how the website written by `image-animation` animates
an image, and why the implementation makes the choices it makes. It follows
the data from `AnimationPlan` (Swift) through `data.js` to the player
(`index.html` and `player.js`), then covers the two animation passes, how they
are layered and timed, their cost, and how to extend and tune them.

[The companion document on image processing](image-processing.html) explains
how the data is produced: edge detection, stroke tracing, simplification and
the distance transform. This document links to its sections instead of
repeating the mathematics.

The source code is the reference. Default values are the ones in the code at
the time of writing.

| File | Contents |
|------------|----------------------------|
| [AnimationPlan.swift](../Sources/ImageProcessing/AnimationPlan.swift) | `AnimationOptions`; `AnimationPlan`, which runs the pipeline and computes the reveal levels |
| [StrokeTracing.swift](../Sources/ImageProcessing/StrokeTracing.swift) | Edge pixels to strokes |
| [Polyline.swift](../Sources/ImageProcessing/Polyline.swift) | Polyline length and simplification |
| [StrokeOrdering.swift](../Sources/ImageProcessing/StrokeOrdering.swift) | The drawing order |
| [DistanceTransform.swift](../Sources/ImageProcessing/DistanceTransform.swift) | Distance from each pixel to the nearest stroke pixel |
| [ImageAnimationCLI.swift](../Sources/ImageAnimationCLI/ImageAnimationCLI.swift) | Command-line options |
| [SiteWriter.swift](../Sources/ImageAnimationCLI/SiteWriter.swift) | Writes `data.js` and copies the web files |
| [index.html](../Sources/ImageAnimationCLI/Web/index.html) | Page layout: two stacked canvases and the controls |
| [player.js](../Sources/ImageAnimationCLI/Web/player.js) | The player |

## Contents

1. [Overview](#chapter-1)
2. [Data flow from the plan to the player](#chapter-2)
3. [Which edges are drawn first](#chapter-3)
4. [The edge pass](#chapter-4)
5. [The pixel pass](#chapter-5)
6. [Layering](#chapter-6)
7. [Timing and control](#chapter-7)
8. [Performance](#chapter-8)
9. [Extension points](#chapter-9)
10. [How to tune it](#chapter-10)
11. [Function index](#chapter-11)

---

## 1. Overview {#chapter-1}

When the page opens, it shows a white sheet and, below it, a Replay button
and two number fields, *Edge pass (s)* and *Pixel pass (s)*. First, thin
near-black lines appear one after another, as if one pen were tracing the
outlines in the photo. After a short pause, the photo itself appears: first
right along the lines, then farther and farther from them, until the large
empty areas fill in. During the last part the lines fade out, so the page
ends with the plain photo.

![Six moments of one run with the default durations, on the synthetic scene
of the companion document's stage figure. The time is counted from page load
or Replay.](images/animation-filmstrip.svg){alt="Six frames of one run on a
synthetic scene with a house, a tree, a sun and a path. At 2 s, the outline of
the tree and part of the horizon are drawn as thin dark lines on white. At
5 s, most of the house outline is also drawn. At 8.2 s, during the pause, all
outlines are drawn and no pixels are shown. At 10 s, the colors of the scene
appear in bands along the lines; the areas far from the lines are still
white. At 12.5 s, the bands are wider and only the largest open areas are
still white. At 15 s, the whole image is shown and the lines are gone."}

Two kinds of data, computed in Swift, drive this. A *stroke* is a list of
points that the pen draws as connected straight segments; the strokes follow
the edges found in the image. A *reveal level*, one number from 0 to 255 per
pixel, grows with the pixel's distance to the nearest stroke. The page shows
the pixels in order of increasing level.

The page plays two passes, one after the other:

```
play()
  |
  |-- edge pass ----- "Edge pass (s)" input, default 8 s
  |     data.strokes are drawn in array order by one pen moving at constant speed
  |
  |-- pause --------- pauseMs, 400 ms; nothing changes
  |
  |-- wait until the embedded JPEG is decoded (normally already done)
  |
  |-- pixel pass ---- "Pixel pass (s)" input, default 6 s
  |     level-0 pixels appear at once; the others appear in order of reveal level,
  |     a constant number per unit of time
  |     stroke layer: opaque for the first 60% of the pass, then fades to transparent
  v
end: the whole image is on the pixel canvas; the stroke canvas is transparent
```

![The same run as a function of time: which pass is active, how much of the
strokes and of the pixels is shown, and the opacity of the stroke
layer.](images/animation-timeline.svg){alt="Four tracks over a shared time
axis from 0 to 14.4 seconds. Track 1: the edge pass from 0 to 8 s, the pause
from 8 to 8.4 s, and the pixel pass from 8.4 to 14.4 s. Track 2: the share of
the total stroke length drawn rises in a straight line from 0 at 0 s to 100%
at 8 s, then stays at 100%. Track 3: the share of pixels revealed is 0 until
8.4 s, jumps to 6% (the level-0 pixels), then rises in a straight line to
100% at 14.4 s. Track 4: the opacity of the stroke layer is 1 until 12.0 s,
then falls in a straight line to 0 at 14.4 s."}

The work is split between computation ahead of time in Swift and scheduling
in the browser:

| Decision | Made in | Code |
|----------------|-------|-----------------|
| Which strokes exist, and their shape | Swift | `traceStrokes(minLength:)`, `simplified(tolerance:)` |
| Order and direction of the strokes | Swift | `ordered(by:)` |
| Position of the pen at each moment | Browser | `measureStrokes`, `drawStrokes`, `traceRange` |
| Order of the pixels, up to ties | Swift | `AnimationPlan.revealLevels` |
| Order of pixels that share a level | Browser | `sortByLevel`, `shuffle` |
| Pixels per frame, fade of the strokes | Browser | `play` |

The player contains no image processing. It draws `data.strokes` in the order
it receives them and reveals pixels in the order the levels dictate. Every
choice about *what* appears first is made in Swift; the player only decides
*when*.

### 1.1 Browser graphics used by the player {#section-1-1}

* **Canvas.** A `<canvas>` element is a grid of pixels on the page that a
  script can draw on. Its *backing store* is that grid, `canvas.width` by
  `canvas.height` pixels. CSS can display the canvas at another size; the
  browser then scales the whole grid.
* **2D context and paths.** A script draws through the object returned by
  `canvas.getContext("2d")`. Line drawing works like a pen plotter:
  `beginPath()` starts an empty path, `moveTo(x, y)` moves the pen to a point
  without drawing, `lineTo(x, y)` adds a straight segment from the current
  point, and `stroke()` paints every segment of the path at once, using the
  current `lineWidth`, `strokeStyle` (color), `lineCap` and `lineJoin`. The
  segments that follow one `moveTo` form a *subpath*. Painted pixels stay on
  the canvas until `clearRect` erases them.
* **Pixel buffers.** An `ImageData` holds a plain byte array with 4 bytes per
  pixel: red, green, blue and alpha, each 0 to 255. Alpha is the opacity: 0
  is fully transparent, 255 fully opaque. Pixels are stored row by row from
  the top left (*row-major* order), so pixel `(x, y)` starts at byte
  `4 * (y * width + x)`. `getImageData` copies canvas pixels into such an
  array; `putImageData` copies an array onto the canvas and replaces the
  pixels that were there.
* **Animation frames.** `requestAnimationFrame(f)` asks the browser to call
  `f` once, just before it next repaints the screen (typically 60 or 120
  times per second), and passes it the time of that frame in milliseconds.
  To keep animating, `f` calls `requestAnimationFrame(f)` again.
* **Stacking and opacity.** Elements can be placed on top of each other.
  Where the top canvas is transparent, the one below shows through. The CSS
  `opacity` property (0 to 1) makes a whole element see-through without
  changing its pixels.
* **Promises and `await`.** A *promise* stands for a result that is not
  ready yet, such as a decoded image. Inside an `async` function, `await p`
  suspends the function until `p` has its result, and returns that result.
  Meanwhile the browser keeps running other code, such as animation frames
  and click handlers. Calling `resolve(value)` gives a promise its result.

---

## 2. Data flow from the plan to the player {#chapter-2}

### 2.1 From the image to the plan {#section-2-1}

`ImageAnimationCLI.main()` decodes the image, downscales it so that no side
exceeds `--max-size` (default 800), and runs the pipeline with
`PipelineStages.init(image:options:)`, which keeps the result of every step
(`--intermediates` writes them as PNG files). It then builds the plan with
`AnimationPlan.init(stages:)`, which keeps only the size, the strokes and the
reveal levels, and passes the plan and the same `RGBAImage` to
`SiteWriter.write(_:image:to:)`. `AnimationPlan.init(image:options:)` does
both steps in one call.

The pipeline:

```
RGBAImage
  -> grayscale -> gaussianBlurred(sigma:) -> laplacian -> zeroCrossings(threshold:)
  -> traceStrokes(minLength:) ------------------------------> traced: [Stroke]
        |                                                          |
        | simplified(tolerance:) on each stroke                    | EdgeMap(width:height:strokes:)
        | ordered(by:)                                             | distanceTransform()
        v                                                          | scaled to 0...255
     strokes: [Stroke]           (edge pass)                       v
                                                  revealLevels: [UInt8]   (pixel pass)
```

The traced strokes feed both outputs. The edge pass gets them simplified and
ordered; the reveal levels are computed from their unsimplified pixels. Three
consequences follow:

* **The fill starts at the drawn lines.** Every traced pixel lies within
  `simplifyTolerance` (0.8 px) of the simplified polyline (a list of points
  joined by straight segments) that is drawn
  ([Section 9.3](image-processing.html#section-9-3)), so the pixels at
  level 0 lie within 0.8 px of a drawn line.
* **Dropped strokes do nothing.** A stroke shorter than `minStrokeLength` is
  neither drawn nor used as a starting point for the fill. The comment in
  `PipelineStages.init` gives this as the reason for measuring from traced
  pixels instead of all edge pixels: "so the fill grows out of lines that
  were drawn".
* **The stroke order does not affect the pixel pass.** The levels depend
  only on the distance to the nearest traced pixel of any stroke
  ([Section 3.5](#section-3-5)).

### 2.2 The data.js payload {#section-2-2}

`SiteWriter.write` copies every file of the `Web` resource directory
(`index.html`, `player.js`) into the output directory, replacing existing
files, and writes `data.js`, a single statement:

```js
window.ANIMATION_DATA = {"height":534,"image":"data:image/jpeg;base64,...","revealLevels":"...","strokes":[[303,57,305,72,...],...],"width":800};
```

*Base64* writes binary data as text: every 3 bytes become 4 characters from
`A`–`Z`, `a`–`z`, `0`–`9`, `+` and `/`, so it costs 4/3 characters per byte.
A *data URL*, `data:<type>;base64,<data>`, contains a whole file instead of
pointing to one.

| Field | JSON type | Encoding |
|-------|-------|----------------------------|
| `width`, `height` | number | Image size in pixels |
| `strokes` | array of arrays of integers | One array per stroke, flattened as `[x0, y0, x1, y1, ...]`; integer pixel coordinates, origin at the top left, `y` down ([Section 1.3](image-processing.html#section-1-3)); simplified and already in drawing order and direction |
| `image` | string | `data:image/jpeg;base64,` followed by the JPEG (quality 0.9) of the downscaled image |
| `revealLevels` | string | Base64 of `width * height` bytes, one level (0...255) per pixel, row-major |

| Field | Swift source | Read by |
|-------|--------------------|-----------|
| `width`, `height` | `plan.width`, `plan.height` | Canvas sizes; every loop over pixels |
| `strokes` | `plan.strokes.map { $0.flatMap { [$0.x, $0.y] } }` | `measureStrokes` |
| `image` | `image.jpegData()` | `loadPixels` |
| `revealLevels` | `Data(plan.revealLevels)` `.base64EncodedString()` | `Uint8Array.fromBase64`, then `sortByLevel` |

Each encoding keeps the file small and simple to decode:

* **Flattened strokes.** With its separating comma, `303,57,` costs 7
  characters per point; `[303,57],` costs 9 and `{"x":303,"y":57},` costs 17.
  The player reads
  `points[2 * j]` and `points[2 * j + 1]` directly, so the flat form also
  needs no conversion. Simplified points are a subset of the traced pixels,
  so the coordinates are integers; the player adds the half-pixel offset
  itself ([Section 4.5](#section-4-5)).
* **Base64 levels.** Base64 costs 4/3 characters per pixel. A JSON array of
  numbers from 0 to 255 costs between 2 and 4 characters per pixel (digits
  plus a comma). `Uint8Array.fromBase64` decodes base64 natively.
* **JPEG image.** The player needs the colors of every pixel. Raw RGBA in
  base64 would cost `16/3` characters per pixel (about 2.3 MB for 800 x 534);
  a JPEG of a photograph is about a tenth of that. The price is JPEG
  artifacts in the revealed colors
  ([Section 12.6](image-processing.html#section-12-6)). The JPEG is
  encoded from the same downscaled `RGBAImage` as the plan, so its size
  matches `width` and `height`.

The numbers in this document come from one example: a 1280 x 854 night
photograph of a bridge (not included in the repository), downscaled to
800 x 534 pixels and processed with the default options. It gives 640
strokes with 5,463 points, 25,459 level-0 pixels (6.0%), and a largest
distance to a stroke of 119 px ([Section 5.1](#section-5-1)). Other images
and options give other numbers. The sizes of its `data.js`:

| Field | Size | Share |
|-------|------|-------|
| `revealLevels` | 570 KB | 67% |
| `image` | 239 KB | 28% |
| `strokes` | 44 KB | 5% |
| `data.js` total | 853 KB | |

The reveal levels dominate, because they cost a fixed 4/3 bytes per pixel
regardless of content ([Section 9.4](#section-9-4)).

`SiteWriter` sets two `JSONEncoder` output options. `.sortedKeys` writes the
keys in alphabetical order; without it the order can differ between runs, so
two runs on the same input would give different files. The player reads fields
by name, so the order does not affect it. `.withoutEscapingSlashes` writes `/`
as is; by default `JSONEncoder` writes it as `\/`, which would add one byte
for each `/` of the base64 strings.

### 2.3 Why the image is a data URL {#section-2-3}

An *origin* is the scheme, host and port of a URL:
`https://example.com/a.png` and `https://example.com/b.js` share the origin
`https://example.com`. A page may draw an image from any origin on a canvas,
but once it draws one from another origin, the canvas is *tainted*: reading
its pixels with `getImageData` throws a `SecurityError`. This stops a page
from reading, for example, a private image from another site.

The pixel pass needs the decoded pixels of the image, which the player reads
back from a canvas with `getImageData` in `loadPixels`, so that canvas must
not be tainted.

The site is meant to work when `index.html` is opened directly from disk.
Browsers give `file://` pages an opaque origin, which matches no other
origin (Chromium), or treat each file as its own origin (Firefox), so an
`<img>` loaded from a separate file such as `photo.jpg` counts as
cross-origin and taints the canvas. An image loaded from a `data:` URL is
same-origin, so the canvas stays readable. The comment in
`SiteWriter.write` states this reason: "A data URL keeps the player's canvas
untainted, so it can read pixels back even when opened from file://."

### 2.4 Why data.js is loaded with a script tag {#section-2-4}

The natural way to load data is `fetch("data.json")`, but browsers block
`fetch()` of `file://` URLs (the comment in `SiteWriter.write` says the same).
Classic `<script src>` elements are not subject to that restriction, so the
payload is written as JavaScript that assigns a global:

```html
<script src="data.js"></script>
<script src="player.js"></script>
```

The same constraint explains why `player.js` is a classic script (a plain
`<script src>`) with `"use strict"`, rather than an ES module
(`<script type="module">`, which supports `import`). Chromium-based browsers
fetch module scripts with CORS, the protocol by which a server grants other
origins access. A `file://` URL has no server to grant it, so the load
fails.

Both scripts sit at the end of `<body>`, so they run after the canvases and
controls exist, and `data.js` runs first, so `window.ANIMATION_DATA` is set
when `player.js` reads it.

### 2.5 Player start-up {#section-2-5}

The top level of `player.js` prepares everything that does not change
between runs:

1. Sets the size of both canvases to `width` x `height`, the image size, and
   the line style of the stroke canvas ([Section 4.5](#section-4-5)).
2. `measureStrokes(data.strokes)` computes cumulative segment lengths
   ([Section 4.1](#section-4-1)); `totalLength` is their sum.
3. `sortByLevel(Uint8Array.fromBase64(data.revealLevels))` computes the pixel
   reveal order, a `Uint32Array`, and the number of level-0 pixels
   ([Section 5.2](#section-5-2)).
4. `loadPixels(data.image)` starts decoding the JPEG and immediately returns
   a promise of its RGBA bytes. Nothing waits for it here, so decoding runs
   while the edge pass plays, and the bytes are normally ready when the
   pixel pass needs them.
5. Registers `play` as the click handler of the Replay button and calls
   `play()`.

Because the reveal order is shuffled once, here, every Replay on the same page
load uses the same order. Reloading the page shuffles again.

---

## 3. Which edges are drawn first {#chapter-3}

Between two strokes the pen *jumps*: it leaves the last point of one stroke
and appears at the first point of the next. The player does not draw jumps
and gives them no time ([Section 3.5](#section-3-5)), so the order decides
only where the pen appears next, not how long the pass lasts. The strokes
can be drawn in any order and each in either direction; Sections 3.2 and 3.3
describe the two orders the code offers.

### 3.1 From edge pixels to drawable strokes {#section-3-1}

Three steps run before any ordering: tracing, filtering and simplification.

**Tracing** (`EdgeMap.traceStrokes(minLength:)`,
[Chapter 8](image-processing.html#chapter-8)) turns the
edge map into strokes, each an 8-connected chain of pixels (each pixel
touches the next at a side or a corner):

* Walks start from endpoints (pixels with one edge neighbor) before any
  other pixel, so an open curve becomes one stroke instead of two halves.
* At a junction, the walk takes the branch that turns least; the other
  branches become separate strokes.
* After a walk, a stroke end that touches an already traced pixel is
  extended onto that pixel. A closed loop therefore ends on its start pixel,
  and a branch ends on the junction pixel of the stroke it runs into. A
  stroke that starts next to an earlier stroke is extended at its start in
  the same way.

**Filtering.** `traceStrokes(minLength:)` drops strokes with fewer than
`minStrokeLength` pixels (default 12, `--min-stroke`;
[Section 8.6](image-processing.html#section-8-6)).

**Simplification.** `PipelineStages.init` replaces each stroke with its
Ramer-Douglas-Peucker simplification: a subset of its points, chosen so that
every dropped point lies within `simplifyTolerance` (0.8 px, no CLI flag) of
the straight segment that replaces it
([Chapter 9](image-processing.html#chapter-9)).
In the example output, the strokes have 5,463 points in total, 8.5 per stroke
on average.

Doing all three before ordering has these effects:

* **Fewer strokes to order.** The `nearest` order is quadratic in the number
  of strokes ([Section 3.2](#section-3-2)). Short strokes would also
  add pen jumps and specks to the drawing, and points to `data.js`.
* **Same endpoints.** Simplification keeps the first and last point of each
  stroke. Both orders look only at endpoints and lengths, so ordering the
  simplified strokes sees the same endpoints as the traced ones.
* **Closed loops stay closed.** A traced loop ends on its start pixel. Its
  simplification keeps both, so the drawn loop is closed and the pen ends
  where it started.
* **One length for ordering and timing.** `Array<Point>.length` (used by the
  ordering) and `measureStrokes` (used by the player) measure the same
  simplified polylines. A simplified stroke is never longer than the traced
  pixel chain it replaces, because each kept segment is a shortcut across
  the points it drops.

### 3.2 The nearest order {#section-3-2}

`StrokeOrder.nearest` is the default. `orderedByNearestEndpoint()` builds a
greedy nearest-neighbor tour
([Section 10.2](image-processing.html#section-10-2)):

```
first := the longest stroke (first of equal maxima), in its traced direction
pen   := last point of first
while strokes remain:
    for each remaining stroke: d(pen, first point), d(pen, last point)
    take the smallest distance
    if it is a last point: reverse that stroke
    append the stroke; pen := its last point
```

**Example.** Three strokes, in traced order: A from (0,0) to (10,0), length
10; B from (11,5) to (11,1), length 4; C from (0,3) to (4,3), length 4.

1. A is the longest, so it comes first, as traced. The pen ends at (10,0).
2. From (10,0): B's start is 5.10 away, B's end 1.41, C's start 10.44, C's
   end 6.71. B's end is nearest, so B is reversed and drawn from (11,1) to
   (11,5).
3. From (11,5): C's start is 11.18 away, C's end 7.28. C is reversed and
   drawn from (4,3) to (0,3).

The jumps total 1.41 + 7.28 = 8.69 px. `longest`
([Section 3.3](#section-3-3)) draws A, B, C as traced (B and C tie and keep
their order), with jumps of 5.10 + 11.18 = 16.28 px.

![The example drawn in both orders.](images/stroke-orders.svg){alt="Two
panels on the same grid, x from 0 to 11 to the right and y from 0 to 5
downward. Left, nearest: stroke 1 is A from (0,0) to (10,0); a jump of 1.41
leads to (11,1); stroke 2 is B reversed, from (11,1) down to (11,5); a jump
of 7.28 leads to (4,3); stroke 3 is C reversed, from (4,3) to (0,3). Jumps
total 8.69 px. Right, longest: stroke 1 is A; a jump of 5.10 leads to
(11,5); stroke 2 is B as traced, from (11,5) up to (11,1); a jump of 11.18
leads to (0,3); stroke 3 is C as traced, from (0,3) to (4,3). Jumps total
16.28 px."}

Implementation details that decide the result:

* **Ties.** Both comparisons use a strict `<`. Among equal distances, the
  candidate found first wins, and a stroke's start wins over its own end.
* **Candidate order.** A chosen stroke is removed from `remaining` by swapping
  it with the last element, which is O(1) but changes the scan order. Ties
  are therefore broken deterministically, but not in index order.
* **Closed loops are never reversed.** A loop's start and end are the same
  point, so the end is never *strictly* closer than the start. Reversing a
  loop would only change the drawing direction anyway.
* **The first stroke is never reversed.** It is drawn in its traced direction,
  starting where `traceStrokes` began its walk: for an open curve, usually
  the endpoint that comes first in scan order.

**On screen**, each stroke begins close to where the previous one ended, so
the drawing spreads from the first stroke into neighboring areas, much like
one person drawing an outline region by region. When an area is used up, the
nearest free endpoint can be far away and the pen jumps. Greedy
nearest-neighbor tours tend to skip isolated strokes and return for them
later, so long jumps are more frequent toward the end of the edge pass.

**Cost.** Step k scans the `n - k` remaining strokes, two distances each:
n(n-1)/2 stroke checks in total. For the 640-stroke example that is 204,480
checks, which is negligible. At tens of thousands of strokes (low
`--threshold`, low `--blur`, `--min-stroke 1`), the checks run into the
hundreds of millions and ordering becomes slow.

### 3.3 The longest order {#section-3-3}

`StrokeOrder.longest` sorts by simplified length, longest first:

```swift
return map { ($0, $0.length) }.sorted { $0.1 > $1.1 }.map(\.0)
```

Pairing each stroke with its length computes each length once instead of in
every comparison. Swift's sort is stable, so strokes of equal length keep
their traced order. No stroke is reversed.

**On screen**, the main outlines appear first, at positions scattered over
the image, and the details follow. Because drawing time is proportional to
length ([Section 4.1](#section-4-1)), the long strokes take most
of the edge pass, and the end of the pass is a quick burst of many short
strokes appearing all over the image. The sort costs O(n log n).

### 3.4 Why nearest is the default {#section-3-4}

The documentation of `StrokeOrder.nearest` gives the goal: "so the drawing
moves like one pen". The jumps between strokes are not drawn
([Section 3.5](#section-3-5)), so a long jump looks
like the line suddenly continuing somewhere else. A tour made of short jumps
looks like continuous drawing. `longest` shows the structure of the image
first, but the pen appears at a new, unrelated place for every stroke.

Two details of `nearest` matter for how it looks:

* **Starting with the longest stroke.** The first seconds of the animation
  draw the most prominent contour instead of an arbitrary one. A tour that
  started at index 0 of the traced list would start near the top of the
  image, with whichever stroke tracing kept first (tracing starts from
  endpoints in scan order), regardless of its size. Starting with the
  longest stroke gives `nearest` the main benefit of `longest` for its first
  stroke.
* **Reversing strokes.** Considering both ends gives every stroke two
  possible entry points, so each greedy choice is at least as short as with
  start points alone. The traced direction carries no meaning (it depends
  only on where the walk began), so reversing a stroke changes nothing
  else.

### 3.5 What the order does not account for {#section-3-5}

* **Jumps take no time and are not animated.** `measureStrokes` sets each
  stroke's `start` to the summed length of the strokes before it, so the
  pen leaves one stroke's last point and appears at the next stroke's first
  point at the same instant. The edge pass lasts exactly the chosen duration
  with either order, at the same pen speed; the order only changes where the
  pen appears next.
* **Jump length is not bounded.** The greedy tour minimizes each jump
  locally, not the total, and does not avoid long jumps
  ([Section 10.2](image-processing.html#section-10-2)).
* **Junctions.** Tracing ends a branch on a junction pixel, which usually lies
  in the middle of another stroke. The ordering only considers stroke
  endpoints, so a branch is not drawn when the pen passes its junction. It is
  drawn whenever the pen happens to end near one of its two ends.
* **Edge strength.** Neither order uses the contrast of an edge. Apart from
  the length used by `longest` and for the first stroke of `nearest`, every
  stroke is treated alike.
* **Position.** Neither order prefers top-to-bottom, left-to-right or
  center-out. Where `nearest` starts depends on the location and traced
  direction of the longest stroke.
* **The pixel pass.** The reveal levels measure the distance to the nearest
  traced pixel of any stroke. The fill grows from all strokes at once,
  including those drawn last.
* **One pen.** Strokes are drawn one at a time, never in parallel.

---

## 4. The edge pass {#chapter-4}

### 4.1 Measuring the strokes {#section-4-1}

`measureStrokes` (player.js) runs once at load:

```js
function measureStrokes(flatStrokes) {
  let start = 0;
  return flatStrokes.map(points => {
    const offsets = [0];
    for (let i = 2; i < points.length; i += 2) {
      const step = Math.hypot(points[i] - points[i - 2], points[i + 1] - points[i - 1]);
      offsets.push(offsets[offsets.length - 1] + step);
    }
    const length = offsets[offsets.length - 1];
    const stroke = { points, offsets, start, length };
    start += length;
    return stroke;
  });
}
```

| Field | Meaning |
|--------|--------------------------------|
| `points` | The flat coordinate array from `data.strokes` (not copied) |
| `offsets[j]` | Distance along the stroke from point 0 to point `j` |
| `length` | `offsets` at the last point |
| `start` | Pen distance at which the stroke begins: the summed `length` of all earlier strokes |

`totalLength` is the sum of all `length` values. It is computed with `reduce`
in the same order as the running `start`, so the last stroke ends at exactly
`totalLength` in floating point.

Measuring progress in distance along the strokes (arc length) makes the pen
move at constant speed; the mathematics is in
[Section 12.5](image-processing.html#section-12-5). The alternatives
would look uneven. After simplification, straight parts of a stroke are a few
long segments and curves are many short ones. Advancing by a fixed number of
points per frame would race along straight lines and crawl through curves,
and advancing by strokes would draw a speck as slowly as a long outline.

### 4.2 From progress to pen distance {#section-4-2}

The edge pass in `play` maps animation progress `t` in [0, 1] linearly to a
pen distance `t * totalLength`:

```js
let cursor = 0;
const drewEdges = await animate(run, edgeMs, (from, to) => {
  cursor = drawStrokes(cursor, from * totalLength, to * totalLength);
});
```

`animate(run, duration, step)` ([Section 7.1](#section-7-1)) calls
`step(from, to)` once per animation frame until `duration` milliseconds have
passed. `from` and `to` are the progress, between 0 and 1, at the previous
frame and at the current one, so each call covers exactly the time since the
last call. `run` is the number of the current run of `play`. A Replay starts
a new run, and `animate` then stops and returns `false`
([Section 7.4](#section-7-4)).

The pen speed is `totalLength / edgeMs`. It depends on the image: a drawing
with twice the total stroke length moves twice as fast in the same duration.

### 4.3 Drawing only the new part {#section-4-3}

A canvas keeps what was drawn on it, so each frame only adds the piece of
the drawing between the previous pen distance `from` and the current one
`to`. `drawStrokes` (player.js) does this:

```js
function drawStrokes(cursor, from, to) {
  strokeContext.beginPath();
  while (cursor < strokes.length && strokes[cursor].start <= to) {
    const stroke = strokes[cursor];
    traceRange(stroke, from - stroke.start, to - stroke.start);
    if (stroke.start + stroke.length > to) break;
    cursor++;
  }
  strokeContext.stroke();
  return cursor;
}
```

`cursor` is the index of the first stroke not yet fully drawn. Strokes before
it are never visited again. A frame visits the stroke at the cursor and every
following stroke whose `start` is at or before `to`. It stops at the first
stroke that ends after `to`; that stroke stays partly drawn and becomes the
new cursor:

```
pen distance  0                                                          totalLength
              |== stroke 0 ==|==== stroke 1 ====|= 2 =|====== stroke 3 ======|...
                                      ^ from              ^ to
              cursor = 1 on entry
              draws: stroke 1 from `from` to its end, all of stroke 2,
                     stroke 3 from its start to `to`
              returns cursor = 3
```

All pieces of a frame go into one path with one `stroke()` call. Each call to
`traceRange` starts its piece with `moveTo`, so the pieces of different
strokes are separate subpaths and no line is drawn across a jump.

Redrawing everything each frame would cost time proportional to all points
drawn so far. The incremental approach costs time proportional to the new
piece, plus the scan described in [Section 8.2](#section-8-2).

### 4.4 Partial segments {#section-4-4}

`traceRange` (player.js) adds the part of one stroke between local distances
`a` and `b` to the current path:

```js
function traceRange({ points, offsets }, a, b) {
  let penDown = false;
  for (let j = 1; j < offsets.length; j++) {
    const l0 = offsets[j - 1];
    const l1 = offsets[j];
    if (l1 < a) continue;
    if (l0 > b) break;
    const span = l1 - l0 || 1;
    const t0 = Math.max(0, (a - l0) / span);
    const t1 = Math.min(1, (b - l0) / span);
    const x0 = points[2 * j - 2], y0 = points[2 * j - 1];
    const x1 = points[2 * j], y1 = points[2 * j + 1];
    // +0.5 puts the line through pixel centers.
    if (!penDown) {
      strokeContext.moveTo(x0 + (x1 - x0) * t0 + 0.5, y0 + (y1 - y0) * t0 + 0.5);
      penDown = true;
    }
    strokeContext.lineTo(x0 + (x1 - x0) * t1 + 0.5, y0 + (y1 - y0) * t1 + 0.5);
  }
}
```

* Segment `j` runs from point `j - 1` to point `j`, between distances `l0`
  and `l1`. Segments that end before `a` are skipped; the loop stops at the
  first segment that starts after `b`.
* `t0` and `t1` are the fractions of the segment where the piece starts and
  ends. The points are found by linear interpolation, `x0 + (x1 - x0) * t`,
  so the pen can stop anywhere inside a segment.
* `a` is negative for a stroke that begins during this frame, and `b` exceeds
  `length` for a stroke that ends during it. The clamps to [0, 1] cover both
  cases.
* `|| 1` avoids dividing by zero, which would give `NaN`, if two consecutive
  points are equal. Both points are then the same, so any `t` gives the same
  result.
* A frame starts with the exact interpolated point where the previous frame
  stopped, so consecutive pieces meet exactly.
* `penDown` makes only the first segment of the piece start with `moveTo`;
  the following segments continue the subpath with `lineTo`.

**Example.** Take the stroke (0,0), (3,4), (3,10) of
[Example 12.2](image-processing.html#section-12-5), with `offsets`
(0, 5, 11) and `start` 100. A frame with `from = 102` and `to = 108` calls
`traceRange(stroke, 2, 8)`:

| Segment | `l0`, `l1` | `t0` | `t1` | Calls |
|---|---|---|---|---|
| (0,0) to (3,4) | 0, 5 | 2/5 = 0.4 | min(1, 8/5) = 1 | `moveTo(1.2, 1.6)`, `lineTo(3, 4)` |
| (3,4) to (3,10) | 5, 11 | max(0, −3/6) = 0 | 3/6 = 0.5 | `lineTo(3, 7)` |

The next frame, with `to = 114`, calls `traceRange(stroke, 8, 14)`. The
first segment ends at 5 < 8 and is skipped. In the second, `t0 = 0.5` and
`t1 = min(1, 9/6) = 1`, giving `moveTo(3, 7)` and `lineTo(3, 10)`, so the new
piece starts exactly where the last one stopped. The stroke ends at
111 ≤ 114, so `drawStrokes` moves the cursor on. (The real calls add 0.5 to
every coordinate; see [Section 4.5](#section-4-5).)

### 4.5 Line style {#section-4-5}

The top level of `player.js` sets the stroke style once, after sizing the
canvas and creating the context:

```js
strokeContext.lineWidth = Math.max(1, Math.min(width, height) / 400);
strokeContext.lineCap = "round";
strokeContext.lineJoin = "round";
strokeContext.strokeStyle = "#1d1d1f";
```

Setting `canvas.width` or `canvas.height` would reset the style to the
defaults, but that happens only once, before this code. `clearRect`, which
each run uses to erase the canvas, leaves the style alone.

* **Half-pixel offset.** `traceRange` adds 0.5 to every coordinate. Pixel
  `(x, y)` covers the square from `(x, y)` to `(x + 1, y + 1)` in canvas
  coordinates, so `(x + 0.5, y + 0.5)` is its center. A 1-pixel line along
  integer coordinates would straddle two rows of pixels and render as two
  half-intensity rows; through the centers, it covers one row.
* **Line width.** The width is 1/400 of the shorter image side, and at least
  1 canvas pixel. For 800 x 534 it is 1.335 px. Since the canvas is scaled to
  the window as a whole ([Section 6.3](#section-6-3)), the
  line keeps the same thickness relative to the image at any image size,
  except for images whose shorter side is under 400 px, where the 1-pixel
  minimum applies.
* **Round caps and joins.** The *cap* is the shape drawn at the two ends of
  a subpath: `butt`, the default, ends the line flat at the end point;
  `round` adds a half disc. The *join* is the shape drawn where two segments
  of one subpath meet. Each frame draws a separate piece, and frame
  boundaries fall at arbitrary places, including at corners. With butt caps,
  a boundary at a corner would leave a notch on the outside of the corner.
  With round caps, the end of one piece and the start of the next form a
  full disc there, which is the same shape a round join produces inside a
  single path. The drawing therefore looks the same wherever the frame
  boundaries fall. The semi-transparent edge pixels of two overlapping caps
  are painted over each other twice, which darkens them very slightly; at
  this line width that is hard to see.
* **Color.** `#1d1d1f`, a near-black, hard-coded.

![The half-pixel offset: the same 1-pixel line drawn along pixel edges and
along pixel centers.](images/half-pixel.svg){alt="Two grids of 5 by 3 pixel
squares with canvas coordinates 0 to 5 across and 0 to 3 down. Left: a 1
pixel wide line along y = 1 covers the band from y = 0.5 to 1.5, half of
row 0 and half of row 1, so both rows are painted mid-gray. Right: the line
along y = 1.5 covers the band from y = 1 to 2, exactly row 1, which is
painted black; rows 0 and 2 stay white."}

![A frame boundary on a corner, with each cap style.](images/line-caps.svg){alt="Three
panels, each with a thick dark line that runs right and then turns 90
degrees down. Left: one path with a round join; the outer corner is rounded.
Middle: two pieces that end at the corner, with butt caps; a square on the
outside of the corner is missing, outlined in red. Right: the same two
pieces with round caps; their half discs fill the corner and the result
looks the same as the left panel."}

### Check your understanding

1. A drawing has 12,000 px of strokes and an 8 s edge pass. How far does the
   pen move per frame on a 60 Hz display?
2. A frame puts the pieces of several strokes into one path. Why does no
   line appear across the jump between them?

<details>
<summary>Answers</summary>

1. 12,000 / 8 = 1,500 px per second, so 1,500 / 60 = 25 px per frame.
2. Each `traceRange` starts its piece with `moveTo`, which begins a new
   subpath without drawing.

</details>

---

## 5. The pixel pass {#chapter-5}

### 5.1 Reveal levels {#section-5-1}

`PipelineStages.init` computes, for every pixel, the Euclidean distance `D`
to the nearest traced stroke pixel
([Chapter 11](image-processing.html#chapter-11)) and scales it so that the
farthest pixel gets 255: `level = round(255 * D / D_max)`, where `D_max` is
the largest distance in the image
([Section 12.1](image-processing.html#section-12-1)). One level therefore
spans `D_max / 255` pixels of distance. Level 0 holds the traced pixels, and
also any pixel closer than `D_max / 510` to one; that adds pixels only when
the farthest pixel lies more than 510 px from every stroke. In the example,
`D_max` is 119 px, so one level spans 0.47 px.

Without any traced stroke, every level is 0. The edge pass then shows a blank
canvas for its whole duration. Because `play` copies all level-0 pixels
before the first frame of the pixel pass ([Section 5.4](#section-5-4)), the
whole image appears at once when the pixel pass starts.

The *front* is the boundary between the revealed pixels and the blank ones.
The exact Euclidean distance makes the front round and parallel to the
strokes instead of diamond- or square-shaped
([Section 11.2](image-processing.html#section-11-2)).

How the pixels spread over the levels decides how the pass looks. In the
example output (level 0 appears at once, [Section 5.4](#section-5-4)), the
time column is when the last pixel of those levels appears:
(share − 6.0%) / 94.0% × 6 s, because level 0 costs no time and the other
94.0% of the pixels are spread evenly over the 6 s. For levels 0 to 10:
(43.8 − 6.0) / 94.0 × 6 = 2.41 s.

| Levels | Share of pixels | Time in a 6 s pass |
|--------|-----------------|--------------------|
| 0 | 6.0% | 0 s |
| 0 to 2 | 17.7% | 0.75 s |
| 0 to 10 | 43.8% | 2.41 s |
| 0 to 25 | 64.5% | 3.73 s |
| 0 to 50 | 80.4% | 4.75 s |
| 0 to 100 | 92.2% | 5.50 s |
| 0 to 200 | 98.6% | 5.91 s |

Level 1 holds no pixel in this example. Distances between pixels take only
discrete values (0, 1, 1.41, 2, 2.24, ...), with nothing between 0 and 1. A
pixel at distance 1 gets level `round(255 / D_max)` = `round(2.14)` = 2, so no
pixel lands on level 1. The same happens whenever `D_max` is below 170 px,
where `round(255 / D_max)` is at least 2. Other levels can stay empty in the
same way, wherever a level falls between two possible distances.

### 5.2 Sorting pixels by level {#section-5-2}

`sortByLevel` (player.js) is a counting sort
([Section 12.2](image-processing.html#section-12-2)):

```js
function sortByLevel(levels) {
  const bucketStart = new Uint32Array(257);
  for (const level of levels) bucketStart[level + 1]++;
  for (let level = 1; level <= 256; level++) bucketStart[level] += bucketStart[level - 1];
  const next = bucketStart.slice(0, 256);
  const order = new Uint32Array(levels.length);
  for (let i = 0; i < levels.length; i++) order[next[levels[i]]++] = i;
  for (let level = 0; level < 256; level++) {
    shuffle(order, bucketStart[level], bucketStart[level + 1]);
  }
  return { order, level0Count: bucketStart[1] };
}
```

* Counting into `bucketStart[level + 1]` and taking prefix sums leaves the
  start of each level's bucket in `bucketStart[level]`, and `N` in
  `bucketStart[256]`, which is also the end of the last bucket.
* `order` holds pixel indices (`y * width + x`). It is a `Uint32Array`, a
  fixed block of 32-bit unsigned integers: 4 bytes per index (1.7 MB for the
  example's 427,200 pixels), enough for any index below 2^32.
* With 256 keys, the sort is linear in the number of pixels, which matters
  because it runs on every pixel at page load.
* `bucketStart[1]`, the end of the level-0 bucket, is the number of level-0
  pixels, which `play` copies in one step ([Section 5.4](#section-5-4)).

Counting level `l` into slot `l + 1` shifts the counts by one, so that after
the prefix sums, slot `l` holds the number of pixels below level `l`: where
level `l` starts. An example with the levels of
[Example 12.1](image-processing.html#section-12-2), (2, 0, 1, 0, 2, 1, 0, 2)
for pixels 0 to 7:

* Counting gives `bucketStart` = (0, 3, 2, 3, 0, ...).
* The prefix sums give (0, 3, 5, 8, 8, ..., 8), so level 0 fills positions
  0–2, level 1 positions 3–4, level 2 positions 5–7, and
  `bucketStart[256]` = 8 = N.
* Placing the pixels gives `order` = (1, 3, 6 | 2, 5 | 0, 4, 7), and
  `level0Count` = `bucketStart[1]` = 3.
* The shuffle then reorders each group, for example to
  (6, 1, 3 | 5, 2 | 4, 7, 0).

### 5.3 Shuffling within a level {#section-5-3}

After sorting, each bucket is shuffled independently with a Fisher-Yates
shuffle ([Section 12.3](image-processing.html#section-12-3)):

```js
function shuffle(array, begin, end) {
  for (let i = end - 1; i > begin; i--) {
    const j = begin + Math.floor(Math.random() * (i - begin + 1));
    [array[i], array[j]] = [array[j], array[i]];
  }
}
```

The counting sort leaves each bucket in scan order: top row first, left to
right. Each level is a thin band around every stroke. Revealed in scan
order, each band would fill from the top of the image to the bottom, and the
pass would show a new top-to-bottom wipe for every level. After the shuffle,
each band fills in as random dots, which reads as the image dissolving
outward from the lines.

![One level halfway through its reveal, in scan order and
shuffled.](images/scan-vs-shuffle.svg){alt="Two 16 by 10 pixel grids, each
with one diagonal stroke and the pixels of one level around it, the pixels
1.5 to 3 px from the stroke. In both, half of these pixels are revealed.
Left, scan order: the revealed pixels are the upper half of the band, so the
band fills from top to bottom. Right, shuffled: the revealed pixels are
scattered over the whole band."}

The shuffle stays within a level, so the order between levels is untouched:
a level starts only after the previous one is complete. The front is as
sharp as one level is wide, `D_max / 255` pixels. Near the end of the pass,
where levels hold few pixels, one frame can complete several levels. `Math.random` is not seeded, so the pattern differs between page
loads, but not between replays ([Section 2.5](#section-2-5)).

### 5.4 A constant number of pixels per frame {#section-5-4}

The pixel pass copies the level-0 pixels in one step, then reveals a slice
of the remaining pixels proportional to the elapsed time:

```js
copyPixels(frame.data, source, revealOrder.subarray(0, level0Count));
const animated = revealOrder.subarray(level0Count);
await animate(run, pixelMs, (from, to) => {
  const begin = Math.round(from * animated.length);
  const end = Math.round(to * animated.length);
  copyPixels(frame.data, source, animated.subarray(begin, end));
  pixelContext.putImageData(frame, 0, 0);
  strokeCanvas.style.opacity = Math.min(1, (1 - to) / fadeFraction);
});
```

Each frame's `from` is the previous frame's `to` ([Section 7.1](#section-7-1)),
so `begin` equals the previous frame's `end`: the slices are contiguous, no
pixel is skipped or written twice, and the last frame, with `to` exactly 1,
ends at `animated.length`.

After level 0, pixels appear at a constant rate of
`animated.length / pixelMs`, but the front does not move at a constant
speed. The time spent on a level is proportional to the
number of pixels it holds
([Section 12.4](image-processing.html#section-12-4) explains why that number
shrinks with distance). In the example
([Section 5.1](#section-5-1)):

* The first half of the pass reveals levels 1 to 15, a narrow band around
  the strokes. The front crawls at first.
* The levels above 100, 60% of the distance range, hold 7.8% of the pixels
  and appear in the last 0.50 s of a 6 s pass. The large empty areas fill
  in a rush at the end.
* Level 0, 6.0% of the pixels, appears at once. Its pixels lie mostly under
  the opaque strokes ([Section 6.1](#section-6-1)); revealed at the same
  rate as the others, they would take the first 0.36 s of a 6 s pass with
  little visible change.
* Empty levels cost no time, because progress counts pixels, not levels.

![The highest complete level during a 6 s pixel pass on the example
photo, computed from its level histogram.](images/front-speed.svg){alt="A
step line over a 6 s pixel pass. The x axis is the time since the pass
started, the y axis the highest level whose pixels are all shown, from 0 to
255. The line rises slowly: level 10 is complete at 2.41 s, level 50 at
4.75 s and level 100 at 5.50 s. Then it shoots up to level 255 in the last
0.5 s. A dashed straight line from level 0 at 0 s to level 255 at 6 s shows
a front moving at constant speed. A shaded band from 3.6 to 6 s marks the
time when the strokes fade."}

Each pixel appears at full opacity in a single frame; there is no
per-pixel fade. The soft look comes from the random order within a level.

### 5.5 Writing the pixels {#section-5-5}

* **The destination** is `frame`, an `ImageData` created with
  `createImageData(width, height)` at the start of each run. A new
  `ImageData` is transparent black, so unrevealed pixels let the white CSS
  background show through; the comment above it in `play` says so.
* **The source** is the RGBA bytes of the decoded JPEG, read once by
  `loadPixels`, which draws the image on a temporary canvas and calls
  `getImageData`. The JPEG has the same size as the plan, so the indices in
  `revealOrder` address both arrays. `loadPixels` draws with explicit
  `width` and `height`, so the source would match even if it did not.
* **The copy**, `copyPixels`, takes red, green and blue from the source and
  writes 255 as alpha. The destination starts transparent, so alpha must be
  written. The source alpha is also 255, because a JPEG has no transparency
  (the Swift decoder composites transparent input over white,
  [Section 1.5](image-processing.html#section-1-5)); writing the constant
  makes the result opaque without depending on the source.
* **`putImageData(frame, 0, 0)`** uploads the whole buffer every frame. It
  replaces the canvas pixels directly: unlike drawing calls, it does not
  blend with what is already there and ignores the context's transparency
  setting `globalAlpha`. That is correct here because `frame` accumulates
  every pixel revealed so far. The variant of `putImageData` that takes a dirty rectangle
  would not help: the shuffled pixels of a level are spread over the whole
  image, so the rectangle that bounds one frame's pixels covers nearly all
  of it.

### Check your understanding

1. An image has 10,000 pixels, 600 of them at level 0. How many pixels does
   each frame of a 6 s pixel pass reveal on a 60 Hz display?
2. What would the pixel pass look like without the shuffle?

<details>
<summary>Answers</summary>

1. The 9,400 pixels above level 0 are spread over 6 × 60 = 360 frames:
   about 26 per frame. The 600 level-0 pixels are copied before the first
   frame.
2. Each level would fill in scan order, so every level would sweep down
   the image from top to bottom, as a new wipe for each level.

</details>

---

## 6. Layering {#chapter-6}

### 6.1 Two canvases in one grid cell {#section-6-1}

```
<div class="stage">  display: grid; box-shadow
  +-----------------------------------------------+
  | canvas#strokes   (later in the DOM: on top)   |  pen strokes on a transparent bitmap;
  |                                               |  CSS opacity 1 -> 0 at the end
  | canvas#pixels    (earlier in the DOM)         |  ImageData, transparent until revealed
  |   background: white  (CSS)                    |  visible where both are transparent
  +-----------------------------------------------+
<body>  background: #f2efe8
```

Both canvases have `grid-area: 1 / 1` (row 1, column 1 of a CSS grid), so
they occupy the same cell and
overlap exactly. With no `z-index`, the later element in the DOM,
`#strokes`, paints on top.

Separate canvases for strokes and pixels are needed for two reasons:

* `putImageData` replaces pixels instead of compositing over them. On a
  shared canvas, every frame of the pixel pass would erase the strokes, and
  the player would have to redraw them after each `putImageData`.
* The fade of the strokes is a CSS `opacity` on their own element. Changing
  it does not redraw the stroke bitmap or touch the revealed pixels.

The white background is the CSS `background` of `#pixels`. Both canvases
start transparent, so the edge pass draws on white, and revealed pixels,
which have alpha 255, cover the white. The body is an off-white
(`#f2efe8`) and the stage has a shadow, so the white canvas looks like a
sheet of paper.

During the pixel pass, the strokes stay on top of the revealed pixels until
they fade. Level 0, the traced pixels, appears at once when the pass starts;
those pixels lie under the drawn lines.

### 6.2 Fading the strokes {#section-6-2}

The last line of the pixel step sets the stroke canvas's opacity from the
progress `to`, with `fadeFraction` 0.4:

```js
strokeCanvas.style.opacity = Math.min(1, (1 - to) / fadeFraction);
```

| Progress | 0 to 0.6 | 0.7 | 0.8 | 0.9 | 1 |
|----------|----------|-----|-----|-----|---|
| Opacity | 1 | 0.75 | 0.5 | 0.25 | 0 |

The strokes stay fully visible while the area around them fills in, and fade
out over the last 40% of the pass, while the far regions fill in. The fade
follows time, not the level being revealed: in the example, it starts 3.6 s
into the pass, while levels 10 to 25 are being revealed.
At progress 1 the opacity is exactly 0, and the final image shows no trace
of the strokes. `play` resets the opacity to 1 at the start of every run.

### 6.3 Display size and resolution {#section-6-3}

Both canvases have a backing store of exactly `width` x `height`, the image
size. The CSS `max-width: calc(100vw - 32px)` and
`max-height: calc(100vh - 100px)` scale them down, preserving the aspect
ratio, so the image and the controls fit in the window. Both canvases have
the same intrinsic size, so they scale identically and stay aligned. Images
smaller than the window are shown at their natural size.

CSS sizes are measured in CSS pixels. On a high-density display, such as
most phones and Mac laptops, one CSS pixel is 2 or 3 physical pixels wide;
`window.devicePixelRatio` gives that factor. An 800 x 534 canvas shown at its
natural size with `devicePixelRatio` 2 covers 1600 x 1068 physical pixels, so
each canvas pixel is stretched over 2 x 2 of them.

The player does not use `devicePixelRatio`. One canvas pixel is one image
pixel, which keeps the pixel pass a one-to-one copy of the image, but it also
means that on a high-density display the strokes are rasterized at image
resolution and then magnified, so they look softer than lines drawn at
device resolution ([Section 9.5](#section-9-5)).

### Check your understanding

1. What is the opacity of the stroke canvas at progress 0.75 of the pixel
   pass?
2. Why are the strokes not drawn on the pixel canvas?

<details>
<summary>Answers</summary>

1. $\min(1, (1 - 0.75) / 0.4) = 0.625$.
2. `putImageData` replaces the pixels of the canvas, so every frame of the
   pixel pass would erase the strokes.

</details>

---

## 7. Timing and control {#chapter-7}

### 7.1 animate {#section-7-1}

Both passes and the pause between them are driven by `animate` (player.js):

```js
function animate(run, duration, step) {
  return new Promise(resolve => {
    const start = performance.now();
    let previous = 0;
    requestAnimationFrame(function tick(now) {
      if (run !== currentRun) return resolve(false);
      // The first frame timestamp can precede `start`.
      const progress = Math.min(1, Math.max(0, (now - start) / duration));
      step(previous, progress);
      previous = progress;
      if (progress < 1) requestAnimationFrame(tick);
      else resolve(true);
    });
  });
}
```

* `requestAnimationFrame(tick)` schedules a single call of `tick`, just
  before the browser next paints the screen, and passes it that frame's
  timestamp `now`. `tick` requests the next frame itself, as long as progress
  is below 1; that is what makes it run once per displayed frame.
* Progress is elapsed time divided by the duration, not a frame count, so
  each pass lasts its duration at any frame rate.
* `step(previous, progress)` receives the interval covered since the last
  frame, not just the current progress. Both passes do incremental work for
  that interval, and the contiguous intervals guarantee that nothing is
  skipped or repeated.
* The promise resolves to `true` after the frame where progress reaches 1,
  and to `false` if a newer run has started
  ([Section 7.4](#section-7-4)). Returning a promise lets
  `play` describe the sequence with `await`.

### 7.2 Progress clamping {#section-7-2}

The progress is clamped to [0, 1]:

* **Lower bound.** `start` is taken with `performance.now()` when `animate` is
  called, but the timestamp passed to a `requestAnimationFrame` callback
  marks the start of the frame, which can be slightly earlier than that call,
  so the first progress can be negative. In the pixel pass that would be a
  real bug, because `subarray` counts a negative index from the end of the
  array. In the example, a first progress of −0.001 would give
  `end = Math.round(-0.001 * 401741) = -402`, and
  `animated.subarray(0, -402)` holds all but the last 402 pixels: the first
  frame would reveal almost the whole image. The clamp prevents this. The
  code comment documents this case.
* **Upper bound.** The last frame usually arrives after the duration has
  elapsed. Clamping to exactly 1 guarantees a final call with `to == 1`: the
  pen reaches `totalLength`, the pixel slice ends at `animated.length`, so
  every pixel is shown, and the opacity is 0.

### 7.3 The sequence in play {#section-7-3}

```js
async function play() {
  const run = ++currentRun;
  const edgeMs = seconds("edgeSeconds");
  const pixelMs = seconds("pixelSeconds");
  // reset opacity, clear both canvases

  let cursor = 0;
  const drewEdges = await animate(run, edgeMs, /* edge pass */);
  if (!drewEdges || !await animate(run, pauseMs, () => {})) return;

  const source = await sourcePixels;
  if (run !== currentRun) return;
  const frame = pixelContext.createImageData(width, height);
  copyPixels(frame.data, source, revealOrder.subarray(0, level0Count));
  await animate(run, pixelMs, /* pixel pass */);
}
```

* **The pause** keeps the finished line drawing on screen for a moment
  before the pixels start to appear, so the two passes read as separate
  steps. It is an `animate` call with an empty step. Implemented this way,
  it is cancelled by Replay through the same run check as the passes; a
  `setTimeout` would need its own cancellation.
* **Waiting for the image.** `await sourcePixels` normally returns at once,
  because decoding started at load ([Section 2.5](#section-2-5)). If
  decoding is slower than the edge pass and the pause, the pause effectively
  grows. The run check after it handles a Replay during the wait. If the
  image cannot be decoded, the promise rejects, `play` stops with an error in
  the console, and the pixel pass does not run.
* After the pixel pass the run simply ends. Nothing loops; the Replay button
  starts a new run.

### 7.4 Replay and the run counter {#section-7-4}

Because `await` suspends `play` instead of blocking the page, a click on
Replay can start a second call of `play` while the first is still suspended
inside `animate`. Both calls then exist at the same time; `currentRun` tells
the old one to stop.

`currentRun` counts calls to `play`. Each run keeps its own number in `run`,
and every `tick` and the check after `await sourcePixels` compare it with
`currentRun`:

```
click Replay
  play(): run = ++currentRun   (say 2)
          resets opacity, clears both canvases, starts the edge pass of run 2
next frame:
  tick of run 1: run !== currentRun -> resolve(false), draws nothing
                 -> play() of run 1 returns
  tick of run 2: draws
```

* The new run clears the canvases synchronously in the click handler. The
  old run's next callback sees the new counter before drawing anything, so
  it cannot draw over the cleared canvases.
* The old callback is never cancelled with `cancelAnimationFrame`; it runs
  once more and returns. The counter replaces the bookkeeping that
  cancellation would need: the id of the pending frame callback, which
  changes every frame, and a way to abandon the image wait.
* `cursor` and `frame` are local to each run, so runs share no drawing state.
  Clicking Replay many times in a row is safe; only the newest run survives.
* `play` receives the click event as an argument and ignores it.

### 7.5 Duration inputs {#section-7-5}

`seconds` (player.js) reads a duration in seconds from an input and returns
milliseconds:

```js
function seconds(inputId) {
  const input = document.getElementById(inputId);
  const value = Number.isNaN(input.valueAsNumber) ? Number(input.defaultValue) : input.valueAsNumber;
  return Math.max(Number(input.min), value) * 1000;
}
```

The inputs are read once, at the start of each run. Changing a field during
a run has no effect until the next Replay.

| Input | Duration |
|-------|----------|
| `8` | 8 s |
| `0.2`, `0`, or negative | 0.5 s, the input's `min` |
| empty or not a number | the input's default: 8 s for the edge pass, 6 s for the pixel pass |

The minimum and the defaults are the `min` and `value` attributes in
`index.html` (`min="0.5"`, `value="8"` and `value="6"`), so the HTML is the
only place that sets them. Browsers do not enforce `min` on typed values,
so `seconds` applies it. `defaultValue` is the `value` attribute, not the
current contents of the field.

### 7.6 Frame rate, dropped frames and hidden tabs {#section-7-6}

* **Frame rate.** On a 120 Hz display `tick` runs twice as often as at
  60 Hz, and each frame does half the work. The durations are the same.
* **Dropped frames.** A late frame covers a longer interval and draws or
  reveals more. The pass still ends on time.
* **Hidden tabs.** Browsers stop running animation frame callbacks in
  hidden tabs. When the tab becomes visible again, `tick` computes the
  progress from the elapsed time, usually 1, and the current pass completes
  in a single frame. The next stage starts from that moment; for example,
  hiding the tab during the edge pass and returning later shows the finished
  drawing, then the pause and the full pixel pass.

### Check your understanding

1. Replay is clicked during the pause. What happens to the old run?
2. The display drops to 30 Hz. Does the edge pass take longer?

<details>
<summary>Answers</summary>

1. At the next frame, the `tick` of its pause sees `run !== currentRun`, and
   `animate` returns `false`, so the old `play` returns before the pixel
   pass.
2. No. Progress comes from the elapsed time, so each frame draws twice as
   much, and the pass ends on time.

</details>

---

## 8. Performance {#chapter-8}

Notation: `N = width * height` pixels; `m` points in all strokes; `T` the
pass duration; `f` the display frame rate.

### 8.1 Work at load {#section-8-1}

| Step | Cost |
|----------|------------------------------|
| `Uint8Array.fromBase64` | O(N), native |
| `sortByLevel` | O(N + 256) for the counting sort, O(N) for the shuffles |
| `measureStrokes` | O(m) |
| `loadPixels` | JPEG decode, one `drawImage`, one `getImageData` of `4N` bytes; asynchronous |

### 8.2 Work per frame {#section-8-2}

| Pass | Work per frame |
|-----|-----------------------------------|
| Edge | One `beginPath` and one `stroke`. `drawStrokes` visits the strokes touched by the frame, and `traceRange` scans each of them from its first segment. For the stroke at the cursor, which may already be partly drawn, that scan costs time proportional to its point count, not only to the new piece. Rasterization (turning the path into pixels) covers only the new piece. |
| Pause | Nothing. |
| Pixel | About `(N - n0) / (T * f)` pixel copies of 4 bytes, where `n0` level-0 pixels are copied once before the first frame; one `putImageData` of `4N` bytes, one style write. |

For the example, `N` is 427,200 and `n0` is 25,459. A 6 s pixel pass at 60
frames per second has 360 frames, about 1,116 pixel copies each, and uploads
1.7 MB per frame; the upload dominates. In the edge pass, simplified strokes
are short (8.5 points on average in the example), so the scan in
`traceRange` is negligible.

### 8.3 Memory {#section-8-3}

| Allocation | Size | Lifetime |
|----------------|----------|--------------|
| `revealOrder` (`Uint32Array`) | `4N` | Page |
| Source pixels (`Uint8ClampedArray`) | `4N` | Page |
| `frame` (`ImageData`) | `4N` | One run |
| Two canvas backing stores | `2 * 4N` | Page |
| `data.revealLevels` string | about `4N / 3` | Page (still referenced by `window.ANIMATION_DATA`) |
| `data.image` string | 4/3 of the JPEG size | Page |
| Levels (`Uint8Array`), the temporary canvas | `N`, `4N` | Load only |
| Strokes with `offsets` | a few numbers per point | Page |

About `21N` bytes stay allocated: 9 MB for 800 x 534, but more than 250 MB
for a 4000 x 3000 image.

### 8.4 What limits the image size {#section-8-4}

The CLI's `--max-size` (default 800) caps the longer side. `0` keeps the
original size. Each pixel adds cost at every stage:

* **CLI.** The filters, tracing and the distance transform are linear in
  `N`; the blur also grows with `--blur`. The `nearest` order grows with the
  square of the stroke count, which grows with the image.
* **Page size.** `data.js` grows by `4/3` bytes per pixel for the levels,
  plus the JPEG.
* **Frame time.** `putImageData` uploads `4N` bytes per frame; for large
  images this becomes the limiting cost of the pixel pass.
* **Memory.** About `21N` bytes in the browser ([Section 8.3](#section-8-3)).
  Browsers also limit the area of a canvas, with lower limits on mobile
  devices.
* **Benefit.** The canvases are scaled down to fit the window
  ([Section 6.3](#section-6-3)), so pixels beyond the
  window size only become visible on high-density displays.

---

## 9. Extension points {#chapter-9}

The code is structured so that most changes stay inside one function. The
code below consists of sketches, not compiled or tested.

### 9.1 Other stroke orders {#section-9-1}

New orders go into `StrokeOrdering.swift`: add a case to `StrokeOrder` and a
branch to `Array<Stroke>.ordered(by:)`. `--order` parses its value with
`StrokeOrder(rawValue:)`, so the CLI accepts new cases without changes; only
the usage text in `Arguments.usage` (ImageAnimationCLI.swift) lists the names
by hand. The player needs no change, because it draws strokes in array order.

**Top to bottom.** Orient each stroke to start at its upper end, then sort by
that end. The drawing descends the image like handwriting.

```swift
case .topDown:
    let oriented: [Stroke] = map { $0.first!.y <= $0.last!.y ? $0 : $0.reversed() }
    return oriented.sorted { $0.first!.y < $1.first!.y }
```

**Center out.** Sort by the distance from the image center to the nearer
endpoint, and orient each stroke to start at that endpoint. The drawing
grows from the middle. `ordered(by:)` does not know the image size; either
use the center of the bounding box of all stroke points, or add size
parameters and pass `image.width` and `image.height` from
`PipelineStages.init`.

**Edge strength.** Draw high-contrast edges first. This changes
`PipelineStages.init`, because the strengths are lost after
`zeroCrossings(threshold:)`. `crossingStrengths()` is internal to the
`ImageProcessing` module, so `PipelineStages.init` can call it:

```swift
let strengths = laplacian.crossingStrengths()
let meanStrength = tracedStrokes.map { stroke in
    stroke.reduce(Float(0)) { $0 + strengths[$1.y * image.width + $1.x] } / Float(stroke.count)
}
strokes = zip(tracedStrokes, meanStrength)
    .sorted { $0.1 > $1.1 }
    .map { $0.0.simplified(tolerance: options.simplifyTolerance) }
```

`zeroCrossings(threshold:)` computes the strengths too; to avoid computing
them twice, it can be split so that `PipelineStages.init` passes them in.

### 9.2 Other pen timings {#section-9-2}

**Timed jumps.** Give each jump a duration proportional to its length, so
that the drawing pauses while the pen travels, unseen, to the next stroke.
Nothing is drawn during a jump; the pause is the only visible effect. Only
`measureStrokes` and
`totalLength` change:

```js
function measureStrokes(flatStrokes, jumpCost = 0.5) {
  let start = 0;
  let previous = null;
  return flatStrokes.map(points => {
    if (previous) {
      const n = previous.length;
      start += jumpCost * Math.hypot(points[0] - previous[n - 2], points[1] - previous[n - 1]);
    }
    previous = points;
    // ... unchanged ...
  });
}
const last = strokes[strokes.length - 1];
const totalLength = last ? last.start + last.length : 0;
```

`drawStrokes` already handles gaps between strokes. A frame whose `to` falls
in a gap finishes the previous stroke and stops at the next one, whose
`start` is greater than `to`. With timed jumps, the difference between
`nearest` and `longest` also shows in the timing.

**Easing.** Apply an increasing function to the progress in the edge pass of
`play`, for example smoothstep, so the pen starts and ends slowly:

```js
const ease = t => t * t * (3 - 2 * t);
cursor = drawStrokes(cursor, ease(from) * totalLength, ease(to) * totalLength);
```

`drawStrokes` requires `from <= to`, which any increasing function preserves.

**A fixed pen speed.** In `play`, compute the edge-pass duration from
`totalLength` (for example `totalLength / pixelsPerMs`) instead of reading
it from the input, so that every image is drawn at the same speed.

### 9.3 Other reveal modes {#section-9-3}

**By brightness** (Swift only). Replace the distance-based levels in
`PipelineStages.init` with luma. The player is unchanged, because it only
sorts by level:

```swift
revealLevels = grayscale.pixels.map { UInt8(($0 * 255).rounded()) }   // dark first
```

`255 - level` reveals light pixels first. A weighted sum of the distance
level and the luma level combines both.

The player shows all level-0 pixels at once when the pass starts
([Section 5.4](#section-5-4)). With brightness levels, those are the pixels
with luma below 1/510, wherever they are. To animate them too, map luma to
1...255: `UInt8(1 + ($0 * 254).rounded())`.

**A softer front** (`player.js` top level). Add random jitter to the levels
before sorting. Pixels from neighboring levels then mix, and the dissolving
band gets wider:

```js
const spread = 8;
const levels = Uint8Array.fromBase64(data.revealLevels).map(level =>
  Math.min(255, Math.max(0, level + Math.round((Math.random() * 2 - 1) * spread))));
const { order: revealOrder, level0Count } = sortByLevel(levels);
```

The clamps are required: a `Uint8Array` wraps values outside 0...255.

The jitter also moves pixels into and out of level 0: pixels up to level 8
can drop to 0 and appear at once, and traced pixels can rise above 0. To keep
level 0 unchanged, jitter only the levels above 0 and clamp the result to
1...255.

**A constant front speed** (`sortByLevel` and `play`). Give each level the
same time instead of each pixel. `sortByLevel` returns `bucketStart` as well,
and the pixel step maps progress to a position inside the buckets:

```js
const levelEnd = t => {
  const x = t * 256, level = Math.floor(x);
  if (level >= 256) return revealOrder.length;
  const size = bucketStart[level + 1] - bucketStart[level];
  return bucketStart[level] + Math.round((x - level) * size);
};
copyPixels(frame.data, source, revealOrder.subarray(levelEnd(from), levelEnd(to)));
```

The front then moves at a constant distance per second. In a 6 s pass, each
level takes 23 ms, so empty levels, and level 0, whose pixels are already
shown, cause pauses of that length.

**By stroke order.** Make the fill follow the pen, revealing first the pixels
whose nearest stroke was drawn first. This is a larger change in three
files: `squaredDistance1D` in DistanceTransform.swift has to return the
winning parabola as well, so that the transform yields the nearest traced
pixel of every pixel (a feature transform); `ordered(by:)` has to return the
permutation and reversals it applies, because it reorders simplified strokes
and loses their link to the traced ones; and `PipelineStages.init` combines
the two, for example by adding the nearest stroke's start time to the
distance.

### 9.4 A smaller payload {#section-9-4}

The reveal levels are two thirds of `data.js`
([Section 2.2](#section-2-2)). They form a smooth field and
compress well. `SiteWriter.write` can compress them before base64 encoding,
for example with `(Data(plan.revealLevels) as NSData).compressed(using: .zlib)`,
which produces raw DEFLATE data. The player then decodes them with
`DecompressionStream("deflate-raw")`, which is asynchronous, so the
computation of `revealOrder` moves into a promise, like `sourcePixels`.

### 9.5 Sharper strokes on high-density displays {#section-9-5}

The stroke canvas can get a backing store of `width * devicePixelRatio` by
`height * devicePixelRatio`, with `strokeContext.scale(devicePixelRatio,
devicePixelRatio)` after sizing it, so that the existing coordinates still
apply. The CSS then has to display it at the size of the pixel canvas;
the current `max-width` and `max-height` rules size each canvas from its own
backing store and would not keep the two aligned. The line width keeps its
meaning in image pixels.

---

## 10. How to tune it {#chapter-10}

The processing parameters are explained in
[Chapter 13](image-processing.html#chapter-13). This table lists
their effect on the animation.

| Setting | Where | Edge pass | Pixel pass |
|--------|-------|---------------|----------|
| Edge pass (s) | Page input, default 8 | Pen speed is total stroke length divided by this duration | None |
| Pixel pass (s) | Page input, default 6 | None | Pixel rate is the number of pixels above level 0 divided by this duration; the strokes fade during the last 40% |
| `--order` | CLI, default `nearest` | `nearest`: continuous pen, long jumps mostly at the end. `longest`: main outlines first, pen jumps every stroke, quick burst of short strokes at the end | None; the levels ignore the order |
| `--min-stroke` | CLI, default 12 | Higher: fewer strokes and jumps, cleaner drawing; less total length, so a slower pen at the same duration; small closed shapes disappear | Fewer strokes to grow from, so larger distances in regions that lose strokes |
| `--threshold` | CLI, default 0.08 | Higher: only strong edges remain; outlines break where their contrast dips, and each fragment is a separate stroke with its own jump | Fewer strokes to grow from |
| `--blur` | CLI, default 2 | Higher: fewer, smoother strokes and less detail; less total length | The fill grows from the main contours only |
| `--max-size` | CLI, default 800 | Pixel-based settings (`--blur`, `--min-stroke`) are measured in pixels of the downscaled image, so a larger size shows more detail and more strokes; the line width stays 1/400 of the shorter side | Cost grows with `N`: page size, memory, and the per-frame upload ([Section 8.4](#section-8-4)) |

Settings without a CLI flag or page input:

| Constant | Value | Where |
|-----------|-------------|----------------|
| `simplifyTolerance` | 0.8 px | `AnimationOptions` (AnimationPlan.swift). Higher: fewer, longer segments that cut corners. The fill is unaffected |
| Line width | `max(1, min(width, height) / 400)` | Top level of player.js |
| Stroke color | `#1d1d1f` | Top level of player.js |
| Pause between passes | 400 ms | `pauseMs` (player.js) |
| Fade of the strokes | Last 40% of the pixel pass | `fadeFraction` (player.js) |
| Duration minimum and defaults | 0.5 s; 8 s and 6 s | `min` and `value` attributes in `index.html`, read by `seconds` |
| JPEG quality | 0.9 | Default argument of `RGBAImage.jpegData(quality:)`, used by `SiteWriter.write` |
| Backgrounds | White canvas, `#f2efe8` page | `index.html` |

---

## 11. Function index {#chapter-11}

| Function | File | Sections |
|------------------|-----------|-----------|
| `AnimationPlan.init(image:options:)`, `AnimationPlan.init(stages:)`, `PipelineStages.init(image:options:)` | AnimationPlan.swift | [2.1](#section-2-1), [3.1](#section-3-1), [5.1](#section-5-1) |
| `EdgeMap.traceStrokes(minLength:)` | StrokeTracing.swift | [3.1](#section-3-1) |
| `Array<Point>.simplified(tolerance:)`, `length` | Polyline.swift | [3.1](#section-3-1), [3.3](#section-3-3) |
| `Array<Stroke>.ordered(by:)`, `orderedByNearestEndpoint()` | StrokeOrdering.swift | [3.2](#section-3-2), [3.3](#section-3-3) |
| `EdgeMap.distanceTransform()` | DistanceTransform.swift | [5.1](#section-5-1) |
| `SiteWriter.write(_:image:to:)` | SiteWriter.swift | [2.2](#section-2-2), [2.3](#section-2-3), [2.4](#section-2-4) |
| `play` | player.js | [4.2](#section-4-2), [5.4](#section-5-4), [6.2](#section-6-2), [7.3](#section-7-3) |
| `animate` | player.js | [7.1](#section-7-1), [7.2](#section-7-2) |
| `measureStrokes` | player.js | [4.1](#section-4-1) |
| `drawStrokes` | player.js | [4.3](#section-4-3) |
| `traceRange` | player.js | [4.4](#section-4-4) |
| `sortByLevel` | player.js | [5.2](#section-5-2) |
| `shuffle` | player.js | [5.3](#section-5-3) |
| `copyPixels` | player.js | [5.4](#section-5-4), [5.5](#section-5-5) |
| `loadPixels` | player.js | [2.5](#section-2-5), [5.5](#section-5-5) |
| `seconds` | player.js | [7.5](#section-7-5) |
