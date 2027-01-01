---
title: Image Processing in `image_animation`
header-includes: |
  ```{=html}
  <style>pre code { white-space: pre; } pre { overflow-x: auto; } td code { white-space: nowrap; } th { text-align: left; } td { vertical-align: top; }</style>
  ```
---

This document explains every image-processing step used by this package, from
first principles. It assumes programming experience and high-school
mathematics: functions, sums, vectors, basic trigonometry, and derivatives of
functions of one variable. It assumes no prior knowledge of image processing.
Sections and remarks marked *(optional)* use more (Taylor series, integrals,
the heat equation) and can be skipped; later chapters use only their results.

Each chapter follows the same pattern: why the step is needed, definitions and
intuition, the mathematics, then an **In the code** paragraph that points to
the function that implements the idea.

The source code is the reference. The parameters are still being tuned, so
they are referred to by name (for example `AnimationOptions.blurSigma`), and
any default value is marked as "currently".

## Contents

0. [Overview of the pipeline](#chapter-0)
1. [Digital images](#chapter-1)
2. [Grayscale conversion](#chapter-2)
3. [Convolution](#chapter-3)
4. [Gaussian blur](#chapter-4)
5. [Derivatives on images](#chapter-5)
6. [What the blur and the Laplacian respond to together](#chapter-6)
7. [Zero crossings: Marr-Hildreth edge detection](#chapter-7)
8. [From edge pixels to strokes](#chapter-8)
9. [Polyline simplification: Ramer-Douglas-Peucker](#chapter-9)
10. [Stroke ordering](#chapter-10)
11. [The distance transform](#chapter-11)
12. [Reveal levels and the browser animation](#chapter-12)
13. [Tuning the parameters](#chapter-13)
14. [Glossary](#chapter-14)
15. [References](#chapter-15)

---

## 0. Overview of the pipeline {#chapter-0}

The program reads an image, finds its edges, turns them into pen strokes, and
writes a web page. The page first draws the strokes, then fills in the image
pixels starting next to the strokes and moving outward.

```
image file
  |  RGBAImage(contentsOf:maxDimension:)          ImageCodec.swift      Ch. 1
  v
RGBAImage   8-bit sRGB, opaque, downscaled
  |  grayscale()                                  Images.swift          Ch. 2
  v
GrayImage   luma in [0, 1]
  |  gaussianBlurred(sigma:)                      Filters.swift         Ch. 3, 4
  v
GrayImage   smoothed
  |  laplacian()                                  Filters.swift         Ch. 5, 6
  v
GrayImage   Laplacian-of-Gaussian response (signed)
  |  zeroCrossings(threshold:)                    EdgeDetection.swift   Ch. 7
  v
EdgeMap     one Bool per pixel
  |  traceStrokes(minLength:)                     StrokeTracing.swift   Ch. 8
  v
[Stroke]    chains of pixels ------------------------------+
  |  simplified(tolerance:)       Polyline.swift   Ch. 9   |  EdgeMap(strokes:)
  |  ordered(by:)                 StrokeOrdering   Ch. 10  |  distanceTransform()  Ch. 11
  v                                                        v
[Stroke]    polylines (drawn)                  [UInt8] reveal level per pixel
  |                                                        |
  +------------------------+-------------------------------+
                           v
        SiteWriter -> data.js -> player.js in the browser       Ch. 12
```

`PipelineStages.init(image:options:)` in
[AnimationPlan.swift](../Sources/ImageProcessing/AnimationPlan.swift) runs
every stage from `grayscale()` to the reveal levels and keeps each result;
`AnimationPlan` keeps only the strokes and the reveal levels.
`image-animation --intermediates <dir>` writes each stage as a PNG file. `AnimationOptions` holds
the tunable parameters (Chapter 13).

![What each stage produces for a synthetic scene, with the chapter that
explains it.](images/pipeline-stages.svg){alt="Eight images of a synthetic
scene with a house, a tree, a sun and a path: the color input; its grayscale
luma; the blurred grayscale; the Laplacian response, mid-gray with light and
dark bands along every outline; the edge map, black outlines with scattered
noise pixels on the grass; the traced strokes in different colors, without
the noise; the simplified strokes colored from blue to red in drawing order;
and the reveal levels, black on the strokes and brighter farther away."}

---

## 1. Digital images {#chapter-1}

### 1.1 Pixels and channels {#section-1-1}

**Definition 1.1 (digital image).** A digital image of width $W$ and height
$H$ is a grid of $W \times H$ samples called **pixels**. Each pixel stores one
or more numbers called <a id="term-channel"></a>**[channels](#glossary-channel)**.

A color pixel usually has three channels, red, green and blue (RGB). A fourth
channel, <a id="term-alpha"></a>**[alpha](#glossary-alpha)** (A), stores opacity. With 8 bits per channel each value is
an integer from 0 to 255: 0 means none of that primary, 255 means full
intensity. For alpha, 0 is fully transparent and 255 is fully opaque.

A grayscale image has one channel. In this package the grayscale image stores
32-bit floating-point numbers in $[0, 1]$ instead of bytes. Filtering produces
fractional and negative values, and bytes cannot hold them.

### 1.2 Memory layout: row-major order {#section-1-2}

A 2D grid is stored as a 1D array. In <a id="term-row-major-order"></a>**[row-major order](#glossary-row-major-order)** the whole top row
comes first, then the second row, and so on. The pixel in column $x$ and row
$y$ is at index

$$
i(x, y) = y \cdot W + x .
$$

For an RGBA image with four bytes per pixel, channel $c$ (0 = R, 1 = G,
2 = B, 3 = A) of that pixel is at byte offset $4\,(y W + x) + c$.

```
A 3 x 2 RGBA image:

        x=0           x=1           x=2
y=0   [R G B A]     [R G B A]     [R G B A]      bytes  0..11
y=1   [R G B A]     [R G B A]     [R G B A]      bytes 12..23

Pixel (x=1, y=1) starts at byte 4 * (1*3 + 1) = 16.
```

### 1.3 Coordinate system {#section-1-3}

The origin is the **top-left** corner. $x$ grows to the right and $y$ grows
**downward**, which is the opposite of the usual mathematical convention. So
"up" means decreasing $y$, and a positive vertical rate of change
($\partial f / \partial y$, Section 5.5) means the image gets brighter going
down.

A pixel can be seen in two ways:

* as a **sample** at integer coordinates $(x, y)$, which is how the filters
  treat it;
* as a **unit square** covering $[x, x+1) \times [y, y+1)$, with its center at
  $(x + \tfrac12, y + \tfrac12)$, which is how the HTML canvas treats it.

The browser canvas also has $y$ pointing down, so coordinates go from Swift to
JavaScript unchanged. The player adds $0.5$ to every coordinate so that lines
pass through pixel centers (Section 12.5).

### 1.4 Color spaces and sRGB {#section-1-4}

**Definition 1.2 (color space).** A color space gives numbers a meaning as
colors. It specifies three **primaries** (the exact red, green and blue), a
**white point**, and a **transfer function** that relates stored values to
light intensity.

The same bytes mean different colors in different color spaces. A photo from
a recent phone is often tagged Display P3, while older files are usually sRGB
or Adobe RGB. Converting every input to one known space makes the numbers
comparable across images.

<a id="term-srgb"></a>**[sRGB](#glossary-srgb)** (IEC 61966-2-1) is the default color space of the web. It uses the
Rec. 709 primaries, the D65 white point, and a transfer function from the
stored value $C \in [0, 1]$ (the byte divided by 255) to <a id="term-linear-light"></a>**[linear light](#glossary-linear-light)**.
A linear-light value is proportional to the physical intensity of the
light, so doubling it doubles the light. A stored value is not: it is gamma
encoded (see below), and the transfer function recovers the linear-light
value $C_{\text{linear}}$ from it:

$$
C_{\text{linear}} =
\begin{cases}
C / 12.92 & \text{if } C \le 0.04045 \\
\left( \dfrac{C + 0.055}{1.055} \right)^{2.4} & \text{otherwise}
\end{cases}
$$

This curve is close to $C^{2.2}$. Because it is flat near 0, many stored
values map to a small range of dark light levels: stored values 0 to 0.5
(about half of all byte codes) cover only linear light 0 to about 0.21, and
the other half covers 0.21 to 1. This is <a id="term-gamma-encoding"></a>**[gamma encoding](#glossary-gamma-encoding)**. The eye
notices small differences in dark tones much more than in bright ones, so
equal steps in stored values look roughly equally large in shadows and in
highlights.

![The sRGB transfer function, compared with $C^{2.2}$ and the identity line.
Right: zoom near black, where the straight segment ends at
$C = 0.04045$.](images/srgb-transfer-function.svg){alt="Two line charts of
linear light against the stored value C. Left, for C from 0 to 1: the sRGB
curve and the curve C to the power 2.2 nearly coincide, both below the dashed
identity line, and C = 0.5 maps to 0.214. Right, for C from 0 to 0.1: the sRGB
curve starts as a straight line up to C = 0.04045, and the power curve stays
lower."}

The sRGB curve lies below the identity line, so mid-gray stored values carry
much less light than their value suggests: $C = 0.5$ encodes only about 21%
of full intensity. $C^{2.2}$ stays within 0.009 of the sRGB curve, but near 0
the two differ in shape: sRGB switches to the straight segment $C / 12.92$
(right panel), which gives the darkest values several times more light than
$C^{2.2}$ (0.0031 versus 0.0009 at $C = 0.04045$).

The code never converts to linear light. Grayscale conversion, blurring and
edge detection all work on gamma-encoded values. For edge detection this is
convenient: a given numerical step looks about equally strong anywhere in the
tonal range, so one threshold works for both dark and bright areas.

### 1.5 Alpha and compositing over white {#section-1-5}

**Definition 1.3 (over operator).** Placing a source color $C_s$ with opacity
$\alpha \in [0, 1]$ over a background color $C_b$ gives (Porter and Duff,
1984)

$$
C = \alpha\, C_s + (1 - \alpha)\, C_b .
$$

Over white ($C_b = 1$), this becomes $C = \alpha C_s + (1 - \alpha)$. For
example, a 50% transparent black pixel ($C_s = 0$, $\alpha = 0.5$) becomes
middle gray (about 128).

The <a id="term-decoder"></a>[decoder](#glossary-decoder) composites every image
over white, for three reasons:

1. **Transparent pixels have arbitrary colors.** A fully transparent pixel is
   invisible, but its RGB values can be anything, often black. Grayscale
   conversion ignores alpha, so without compositing those hidden colors
   would be analyzed, producing edges around transparent regions that no
   viewer can see.
2. **It matches what the viewer sees.** The pixel canvas on the web page has
   a white background, and pixels not yet revealed are transparent, so the
   page starts out white. Analyzing the image composited over white means the
   edges are computed on the same picture that is displayed.
3. **The displayed copy is a JPEG**, and JPEG has no alpha channel.

<a id="term-premultiplied-alpha"></a>**Remark ([premultiplied alpha](#glossary-premultiplied-alpha)).** A premultiplied pixel stores
$(\alpha R, \alpha G, \alpha B, \alpha)$ instead of $(R, G, B, \alpha)$. For
opaque pixels ($\alpha = 1$) the two forms are identical. The drawing context
stores premultiplied values. That loses precision for semi-transparent
pixels, because recovering $R$ from $\alpha R$ divides by a small $\alpha$.
Here nothing is lost: the context is filled with opaque white first, so every
pixel in it ends up opaque.

**Remark.** Core Graphics blends in the context's color space, so the
compositing above happens on gamma-encoded sRGB values, not in linear light.
Physically accurate blending would linearize first. The difference only
affects semi-transparent pixels.

### 1.6 Orientation and downscaling {#section-1-6}

**Orientation.** Cameras often store pixels in sensor order and add an EXIF
orientation tag ("rotate 90 degrees", "mirror", and so on) instead of rotating
the pixels. A decoder that ignored the tag would analyze a sideways image.

**Downscaling.** The decoder can shrink the image so that no side is longer
than a maximum, which keeps the web page that embeds it small. Shrinking must first average
neighboring pixels (a <a id="term-low-pass-filter"></a>**[low-pass filter](#glossary-low-pass-filter)**, which removes detail finer than the
new pixel size) before dropping samples. Otherwise fine detail <a id="term-aliasing"></a>**[aliases](#glossary-aliasing)** into
false patterns (moiré). The ImageIO thumbnail API takes care of this
resampling; the code does not choose the filter.

Downscaling changes what the parameters mean. `blurSigma`, `minStrokeLength`
and `simplifyTolerance` are measured in pixels of the **downscaled** image. A
blur of $\sigma = 2$ on a 4000-pixel-wide photo shrunk to 800 pixels acts like
$\sigma = 10$ on the original.

### In the code

* [Images.swift](../Sources/ImageProcessing/Images.swift): `Point` is a pixel
  coordinate with `y` growing downward. `RGBAImage` holds 8-bit RGBA bytes in
  row-major order, top row first. `GrayImage` holds `Float` values in the same
  order, and `subscript(x:y:)` reads `pixels[y * width + x]`.
* [ImageCodec.swift](../Sources/ImageCodec/ImageCodec.swift):
  `RGBAImage.init(contentsOf:maxDimension:)` decodes with
  `CGImageSourceCreateThumbnailAtIndex`:
  * `kCGImageSourceCreateThumbnailFromImageAlways` decodes the full image
    instead of a small thumbnail that may be embedded in the file;
  * `kCGImageSourceCreateThumbnailWithTransform` applies the EXIF
    orientation;
  * `kCGImageSourceThumbnailMaxPixelSize` (set only when `maxDimension` is
    non-nil) limits the longest side.

  The decoded image is then drawn into a bitmap context in the sRGB color
  space, which color-converts it. The context is filled with opaque white
  before drawing, which composites the image over white. `makeContext`
  creates the 8-bit `premultipliedLast` context.
* The command-line flag `--max-size` sets `maxDimension` (currently 800; `0`
  keeps the original size).
* `RGBAImage.jpegData(quality:)` encodes the copy that `SiteWriter` embeds in
  the page as a JPEG data URL.

---

## 2. Grayscale conversion {#chapter-2}

### 2.1 Why edges are found on one channel {#section-2-1}

Edge detection differentiates a function, so it needs one number per pixel.
One option is to process R, G and B separately and combine the results. The
code instead reduces the image to a single brightness channel first. The
reasons:

* **Most visible structure is in brightness.** Human vision resolves fine
  detail in brightness much better than in color. JPEG and video exploit this
  by storing color at lower resolution than brightness ("chroma
  subsampling").
* **Color edges usually coincide with brightness edges** in natural images.

The price: an <a id="term-isoluminant"></a>**[isoluminant](#glossary-isoluminant)** edge, where two regions differ in hue but have
the same brightness, produces no response. Example: pure red
$(255, 0, 0)$ has luma $0.299$, and dark gray $(76, 76, 76)$ has luma
$76/255 \approx 0.298$. A red shape on that gray background yields almost no
edges, even though it is obvious to the eye.

### 2.2 Luminance and luma {#section-2-2}

<a id="term-luminance"></a>**Definition 2.1 ([luminance](#glossary-luminance)).** Luminance $Y$ is a weighted sum of
**linear-light** R, G and B, with weights chosen to match the eye's
sensitivity to each primary. The eye is most sensitive to green (its
daytime sensitivity peaks near 555 nm), less to red, and least to blue.

<a id="term-luma"></a>**Definition 2.2 ([luma](#glossary-luma)).** Luma $Y'$ (with a prime) is the same kind of
weighted sum applied to **gamma-encoded** values $R', G', B'$.

The code computes **luma**, because it works on the stored sRGB values
(Section 1.4).

### 2.3 Where the Rec. 601 weights come from {#section-2-3}

The code uses

$$
Y' = 0.299\, R' + 0.587\, G' + 0.114\, B' .
$$

These weights come from the 1953 NTSC color television standard. They were
computed from the exact red, green and blue primaries and the white point of
that standard, so that the weighted sum gives the luminance of a color. ITU-R
Recommendation BT.601 kept them for digital standard-definition video, JPEG
uses them to separate brightness from color, and many libraries (OpenCV,
Pillow) use them for grayscale conversion.

Properties:

* The weights add up to 1, so white $(1, 1, 1)$ maps to 1 and every gray
  $(v, v, v)$ maps to $v$.
* Green has the largest weight and blue the smallest, following the eye's
  sensitivity.

The table compares luma with luminance. The luminance column applies the
same weights to the linear-light values $R_{\text{linear}}, G_{\text{linear}},
B_{\text{linear}}$, decoded with the sRGB transfer function of Section 1.4.

| Color (bytes)   | Luma  | Luminance |
|-----------------|-------|-----------|
| (255, 0, 0)     | 0.299 | 0.299     |
| (0, 255, 0)     | 0.587 | 0.587     |
| (0, 0, 255)     | 0.114 | 0.114     |
| (255, 255, 255) | 1.000 | 1.000     |
| (128, 128, 128) | 0.502 | 0.216     |
| (64, 64, 64)    | 0.251 | 0.051     |
| (255, 128, 0)   | 0.594 | 0.426     |

The two agree when every channel is 0 or 255, because the transfer function
maps 0 to 0 and 1 to 1. For every other color, luma is larger, because a
stored value between 0 and 1 is larger than the linear-light value it
encodes. Example: mid-gray (128, 128, 128) has luma 0.502 but luminance
0.216.

**Remark.** sRGB uses the Rec. 709 primaries, whose luminance weights are
0.2126, 0.7152 and 0.0722 (ITU-R BT.709). Applying the Rec. 601 weights to
sRGB data is therefore a convention rather than an exact luma for this color
space. The difference mostly shifts the relative strength of red-versus-green
edges and rarely matters for edge detection.

### In the code

`RGBAImage.grayscale()` in
[Images.swift](../Sources/ImageProcessing/Images.swift) computes
`(0.299 * r + 0.587 * g + 0.114 * b) / 255` for each pixel, which maps the
result into $[0, 1]$. It ignores alpha, which is safe because decoding always
produces opaque pixels (Section 1.5). The test `grayscaleUsesLumaWeights`
checks the weights.

---

## 3. Convolution {#chapter-3}

The next steps of the pipeline compute a new value for every pixel from the
pixel and its neighbors. Each new value is a weighted sum: every pixel in a
small square around the position is multiplied by a fixed weight, and the
products are added. The weights decide what the step does. Equal weights
average the square and smooth the image (Example 3.3). Weights of opposite
signs compare a pixel with its neighbors, so the result is 0 where the
brightness is uniform and can differ from 0 only where it changes
(Chapter 5). This chapter
defines the operation, convolution, once for all of these steps.

### 3.1 Kernels and the sliding window {#section-3-1}

<a id="term-kernel"></a>**Definition 3.1 ([kernel](#glossary-kernel)).** A kernel (also called a filter or mask) is a
small array of weights $k(i, j)$, indexed by offsets $i, j \in [-r, r]$. $r$ is
the **radius**, and the kernel has $(2r+1) \times (2r+1)$ entries.

<a id="term-convolution"></a>**Definition 3.2 (correlation and [convolution](#glossary-convolution)).** Sliding a kernel over an
image $f$ and taking the weighted sum of each neighborhood gives the
**correlation**

$$
g(x, y) = \sum_{i=-r}^{r} \sum_{j=-r}^{r} k(i, j)\, f(x + i,\, y + j).
$$

The **convolution** $f \ast k$ is the same with the kernel flipped:

$$
(f \ast k)(x, y) = \sum_{i=-r}^{r} \sum_{j=-r}^{r} k(i, j)\, f(x - i,\, y - j).
$$

For a **symmetric** kernel, $k(i, j) = k(-i, -j)$, the two are identical.
Every kernel in this package is symmetric. The code computes the correlation
form, and the text calls it convolution.

**Example 3.3 (3x3 box blur).** Each output pixel is the average of its 3x3
neighborhood:

```
neighborhood of f     kernel k               output at the center
10  10  90            1/9  1/9  1/9
10  10  90            1/9  1/9  1/9          (3*10 + 3*10 + 3*90) / 9 = 36.7
10  10  90            1/9  1/9  1/9
```

Sliding the kernel along an image whose rows are all `10 10 10 90 90 90`
gives, in each row:

```
input   10  10  10    90    90  90
output  10  10  36.7  63.3  90  90
```

The single jump of 80 becomes three steps of about 27, a gentler ramp: a
blur.

![Example 3.3 drawn as a graph: the brightness of each pixel is the height
of a bar over the pixel grid.](images/box-blur-bars.svg){alt="Two 3D bar
charts over a grid of 6 columns and 4 rows, with bar height equal to
brightness. Left, the input: in every row, the first three bars have height
10 and the last three height 90, a single step. A 3 by 3 block of bars around
column 2, holding 10, 10 and 90 in each row, is orange. Right, the output of
the 3x3 box blur: every row reads 10, 10, 36.7, 63.3, 90, 90, a ramp of three
smaller steps. The output bar at column 2, height 36.7, is orange: the
average of the orange block on the left."}

**Properties.** Convolution is linear (scaling the image scales the output)
and shift invariant (the same kernel is applied everywhere). It is also

* commutative: $f \ast k = k \ast f$;
* associative: $(f \ast k_1) \ast k_2 = f \ast (k_1 \ast k_2)$;
* distributive: $f \ast (k_1 + k_2) = f \ast k_1 + f \ast k_2$.

Associativity is the key to Chapter 6.

### 3.2 Border handling {#section-3-2}

Near the border, part of the kernel falls outside the image. The code must
invent values for those positions. The common choices, for a 1D signal
`a b c d` extended by two samples on each side:

```
zero padding     0 0 | a b c d | 0 0
clamp            a a | a b c d | d d      <- used by this code
mirror           b a | a b c d | d c
wrap             c d | a b c d | a b
```

* **Zero padding** surrounds the image with a black frame. Blurring darkens
  the border, and an edge detector sees a strong edge all around the image,
  which would then be traced as a stroke.
* <a id="term-clamping"></a>**[Clamp](#glossary-clamping)** (also called replicate) repeats the nearest border pixel. A
  region that is uniform up to the border stays uniform, so no false edge
  appears there.
* **Mirror** reflects the image across the border. Its quality is similar to
  clamping.
* **Wrap** treats the image as periodic, joining the left edge to the right
  edge. This creates false edges wherever the opposite sides differ.

### In the code

`GrayImage.subscript(clamped:_:)` in
[Images.swift](../Sources/ImageProcessing/Images.swift) clamps both
coordinates to the image, so an out-of-range read returns the nearest border
pixel. The blur (`convolved1D`) and the Laplacian (`laplacian()`) read through
it.

`GrayImage.zeroCrossings(threshold:)` also reads through the clamped
subscript. An out-of-range neighbor equals the pixel itself, so it is never
negative and adds a drop of 0 (Section 7.4). `EdgeMap.subscript(x:y:)` is
different: it returns `false` outside the image, so stroke tracing sees no
edge pixels there.

### Check your understanding

1. Blur the row (0, 0, 4, 4) with the kernel `[1/4 1/2 1/4]` and clamped
   borders.
2. Why does zero padding make an edge detector find an edge all around the
   image?

<details>
<summary>Answers</summary>

1. (0, 1, 3, 4). For example, the third value is
   $\tfrac14 \cdot 0 + \tfrac12 \cdot 4 + \tfrac14 \cdot 4 = 3$.
2. Zero padding puts black pixels outside the image. Wherever the image is
   not black at its border, the brightness jumps to 0 there.

</details>

---

## 4. Gaussian blur {#chapter-4}

Edge detection will rely on measuring how fast brightness changes
(Chapter 5). As such, it is necessary to get rid of pixel noise first. Pixel
noise is the small random differences between neighboring pixels that the
camera sensor adds: even where the scene is uniform, the stored brightness
goes up and down by a few units from one pixel to the next. A detector that
measures change would respond to these ups and downs everywhere, not only at
edges.

Blurring removes most of the noise. It replaces each pixel with a weighted
average of the pixels around it, as the box blur of Example 3.3 does. The
random differences are positive at some pixels and negative at others, so
they mostly cancel in the average. A real edge, where a whole region is
brighter than the region next to it, does not cancel: it survives as a ramp
a few pixels wide. This chapter builds the weights from the Gaussian
function. Its parameter $\sigma$ (Section 4.1) sets how far from each pixel
the averaged pixels reach, and therefore how strongly the image is smoothed.
Section 5.4 explains the effect with frequencies, and Sections 7.6 and 7.7
show it with numbers.

### 4.1 The Gaussian function {#section-4-1}

<a id="term-gaussian"></a>**Definition 4.1.** The 1D [Gaussian](#glossary-gaussian) with standard deviation $\sigma > 0$ is

$$
g_\sigma(x) = \frac{1}{\sqrt{2\pi}\,\sigma}\, e^{-x^2 / (2\sigma^2)} ,
$$

and the 2D Gaussian is

$$
G_\sigma(x, y) = \frac{1}{2\pi\sigma^2}\, e^{-(x^2 + y^2) / (2\sigma^2)} = g_\sigma(x)\, g_\sigma(y).
$$

<a id="term-sigma"></a>**[Sigma](#glossary-sigma)** ($\sigma$) sets the width and is measured in pixels. The factor
$1/(\sqrt{2\pi}\,\sigma)$ makes the area under the curve equal to 1 for every
$\sigma$, so a wider Gaussian is also lower (figure below, left). In 1D, 68% of
the weight lies within $\pm\sigma$, 95% within $\pm 2\sigma$, and 99.73%
within $\pm 3\sigma$ (figure below, right).

Another common measure of how wide the curve is: the width at half of its
peak height. The peak is at $x = 0$, where the exponential is 1. Setting
$e^{-x^2 / (2\sigma^2)} = \tfrac12$ gives $x^2 = 2 \ln 2\, \sigma^2$, so the
curve is at half its peak height at $x = \pm\sqrt{2 \ln 2}\, \sigma \approx
\pm 1.18\,\sigma$. The distance between these two points, $2.35\,\sigma$, is
called the *full width at half maximum*.

![The 1D Gaussian $g_\sigma$ for $\sigma = 1$ and $\sigma = 2$. Right: the
share of the weight within $\pm\sigma$, $\pm 2\sigma$ and
$\pm 3\sigma$.](images/gaussian-function.svg){alt="Two line charts of the 1D
Gaussian. Left, for x from -6 to 6 pixels: the curve for sigma = 1 peaks at
0.399, and the curve for sigma = 2 is twice as wide and peaks at 0.199. Right:
the sigma = 1 curve with the areas within one, two and three sigma shaded,
which hold 68%, 95% and 99.73% of the weight."}

### 4.2 How the Gaussian kernel is built {#section-4-2}

The Gaussian function is now used to choose the weights of a blur. The blur
is a convolution (Chapter 3): each new pixel is a weighted average of the
pixels around it. The weight of the neighbor at offset $(i, j)$ is taken from
the Gaussian at that offset, so the center pixel contributes the most, and
the contribution falls off with the distance from the center, at a rate set
by $\sigma$.

<a id="term-gaussian-kernel"></a>**Definition 4.2 ([Gaussian kernel](#glossary-gaussian-kernel)).** The 1D Gaussian kernel with standard deviation $\sigma$
has the weights $w_k$, for $k = -r, \dots, r$, produced by the three steps
below. The 2D Gaussian kernel has the weight $w_i\, w_j$ at offset
$(i, j)$.

The code builds the 1D kernel in three steps:

1. **Sample** the Gaussian at integer offsets, leaving out the constant
   factor $1/(\sqrt{2\pi}\,\sigma)$: $w_k = e^{-k^2 / (2\sigma^2)}$. Step 3
   explains why the factor is not needed.
2. **Truncate** at radius $r = \lceil 3\sigma \rceil$, keeping
   $k = -r, \dots, r$. Each kept weight is a <a id="term-tap"></a>**[tap](#glossary-tap)**, so the kernel
   has $2r + 1$ taps. The continuous Gaussian has only 0.27% of its weight
   beyond $\pm 3\sigma$, so cutting there loses little and keeps the kernel
   short.
3. **Normalize**: divide by $\sum_k w_k$ so that the weights add up to 1.
   This means a constant image comes out unchanged, and blurring preserves
   average brightness. The factor $c = 1/(\sqrt{2\pi}\,\sigma)$ left out in
   step 1 is the same for every $k$, so it would cancel in this division:
   $c\,w_k / \sum_j c\,w_j = w_k / \sum_j w_j$. The division is needed
   anyway, because sampled and truncated values of $g_\sigma$ do not add up
   to exactly 1.

$\sigma = 1$, $r = 3$ (values truncated to three decimals):

| $k$        | $\pm 3$ | $\pm 2$ | $\pm 1$ | 0     |
|------------|---------|---------|---------|-------|
| raw $w_k$  | 0.011   | 0.135   | 0.606   | 1     |
| normalized | 0.004   | 0.054   | 0.242   | 0.399 |

(The raw weights add up to 2.505, close to $\sqrt{2\pi}\,\sigma \approx 2.506$:
dividing by the sum does the job of the factor left out in step 1.)

$\sigma = 2$ (the current value of `AnimationOptions.blurSigma`), $r = 6$, 13
taps:

| $k$        | $\pm 6$ | $\pm 5$ | $\pm 4$ | $\pm 3$ | $\pm 2$ | $\pm 1$ | 0      |
|----------------|------------|------------|------------|------------|------------|------------|------------|
| normalized | 0.0022  | 0.0088  | 0.0270  | 0.0648  | 0.1211  | 0.1762  | 0.1997 |

**Remark.** For $\sigma$ below about 1, a sampled Gaussian is a poor
approximation: almost all the weight sits on the center tap, and the blur
does much less than its $\sigma$ suggests.

**The 2D kernel.** Because $G_\sigma(i, j) = g_\sigma(i)\, g_\sigma(j)$,
sampling, truncating and normalizing the 2D Gaussian gives the same numbers
as multiplying two normalized 1D weights, $w_i\, w_j$. Its weights add up to
1, because $\sum_i \sum_j w_i\, w_j = \left(\sum_i w_i\right)
\left(\sum_j w_j\right) = 1 \cdot 1$. For $\sigma = 1$ it is the $7 \times 7$
kernel below (values truncated to three decimals; rows are $j$, columns are
$i$):

| $j \backslash i$ | −3    | −2    | −1    | 0     | 1     | 2     | 3     |
|-----------------|-------|-------|-------|-------|-------|-------|-------|
| −3              | 0.000 | 0.000 | 0.001 | 0.001 | 0.001 | 0.000 | 0.000 |
| −2              | 0.000 | 0.002 | 0.013 | 0.021 | 0.013 | 0.002 | 0.000 |
| −1              | 0.001 | 0.013 | 0.058 | 0.096 | 0.058 | 0.013 | 0.001 |
| 0               | 0.001 | 0.021 | 0.096 | 0.159 | 0.096 | 0.021 | 0.001 |
| 1               | 0.001 | 0.013 | 0.058 | 0.096 | 0.058 | 0.013 | 0.001 |
| 2               | 0.000 | 0.002 | 0.013 | 0.021 | 0.013 | 0.002 | 0.000 |
| 3               | 0.000 | 0.000 | 0.001 | 0.001 | 0.001 | 0.000 | 0.000 |

The center pixel gets 0.159 of the new value ($0.399^2$), each of its four
direct neighbors 0.096 ($0.399 \cdot 0.242$), and the four corners of the
kernel only 0.00002 each ($0.004^2$). The code never builds this matrix:
Section 4.4 shows that applying the 1D kernel along the rows and then along
the columns gives the same result.

### 4.3 What the blur does to an image {#section-4-3}

The stage figure of Chapter 0 shows the blur as two pictures. Its effect is
easier to see when the image is drawn as a function. Take the brightness
$f(x, y)$ as a height over the pixel grid: each pixel becomes a point at
height $f$, and neighboring points are joined into a surface. The figure
does this for a $30 \times 30$ patch of the synthetic scene around the
window of the house, before the blur (stage 2) and after a blur with
$\sigma = 2$ (stage 3).

![The brightness of one patch of the synthetic scene, before and after the
Gaussian blur, drawn as a picture and as a
surface.](images/blur-surface.svg){alt="Top left: the grayscale synthetic
scene, with a box around a 30 by 30 pixel patch that contains the light
window of the house and the darker wall around it. Next to it, the patch
enlarged, before and after a sigma = 2 Gaussian blur. Below, each patch drawn
as a surface whose height and shade are the brightness. Before the blur, the
window is a plateau at about 220 with vertical cliffs down to the wall at
about 115, and both levels are covered with small random bumps. After the
blur, the bumps are gone, the plateau and the floor are smooth, and each
cliff has become a slope about 6 pixels wide."}

* **Before the blur**, the window is a plateau at a height of about 220, and
  the wall around it is a floor at about 115. Both are covered with small
  random bumps, up to about 7 units high: the pixel noise. At the border of
  the window, the surface drops from one pixel to the next: a cliff.
* **After the blur**, the bumps are gone. Each point is now a weighted
  average of the $13 \times 13$ pixels around it (Section 4.2), and the
  random ups and downs cancel in that average: on the plateau, the typical deviation from the mean falls
  from about 3 units to below 1.
* **The plateau and the floor keep their heights.** The weights add up to 1,
  so averaging pixels that all have the same brightness gives that
  brightness back.
* **The cliffs become slopes** about 6 pixels wide. A point near the border
  averages pixels from both sides, so its height lies between the two
  levels, closer to the level of the side that holds more of the weight.

The edge has not disappeared: it is now a slope whose steepest point lies
where the cliff was. Chapter 5 finds edges by locating that point.

### 4.4 Separability {#section-4-4}

Because $G_\sigma(i, j) = g_\sigma(i)\, g_\sigma(j)$, the 2D sum factors:

$$
\sum_{j} \sum_{i} g(i)\, g(j)\, f(x + i, y + j)
= \sum_{j} g(j) \underbrace{\left[ \sum_{i} g(i)\, f(x + i, y + j) \right]}_{\text{horizontal pass } h(x,\, y + j)} .
$$

So a 2D Gaussian blur is a horizontal 1D blur followed by a vertical 1D blur
of the result.

The clamped border does not break this. Clamping acts on each coordinate
independently, so the two clamped 1D passes give exactly the same result as
the clamped 2D convolution.

### 4.5 Properties of the Gaussian kernel {#section-4-5}

Other kernels also smooth an image, for example the box blur of Example 3.3.
These properties make the Gaussian kernel the standard choice:

1. **Rotational symmetry.** $G_\sigma$ depends only on the distance
   $\sqrt{x^2 + y^2}$ from the center, so the kernel favors no direction.
   This holds exactly for the continuous function and closely for the
   sampled kernel. The weights of a square box blur do not depend on the
   distance alone: its corners are farther from the center than its sides,
   yet get the same weight.
2. <a id="term-separable-kernel"></a>**[Separability](#glossary-separable-kernel).** $G_\sigma(x, y) = g_\sigma(x) g_\sigma(y)$ (Section
   4.4). The Gaussian is the only kernel that is both rotationally symmetric
   and separable.
3. **It never inverts a pattern.** The box blur `[1/3 1/3 1/3]` turns the
   alternating row 1, −1, 1 into −1/3, 1/3, −1/3: inverted, not removed. A
   Gaussian kernel weakens every repeating pattern without inverting it.
   Example 5.5 shows why.
4. **Cascading.** The convolution of two Gaussians is a Gaussian, and their
   squared widths add ($\sigma^2$ is called the **variance**):
   $G_{\sigma_1} \ast G_{\sigma_2} = G_{\sigma_3}$,
   where $\sigma_3 = \sqrt{\sigma_1^2 + \sigma_2^2}$. By associativity (Section
   3.1), convolving an image with $G_{\sigma_1}$ and then with $G_{\sigma_2}$
   equals one convolution with $G_{\sigma_3}$. This is exact for the
   continuous functions and approximate for the sampled kernels of Section
   4.2. Nothing later depends on this property, but it shows that blurs do
   not simply add: blurring twice with $\sigma = 2$ equals one blur with
   $\sigma = 2\sqrt2 \approx 2.83$, not $\sigma = 4$.

### In the code

`GrayImage.gaussianBlurred(sigma:)` in
[Filters.swift](../Sources/ImageProcessing/Filters.swift) computes the radius
as `Int((3 * sigma).rounded(.up))`, samples and normalizes the weights, then
calls the private `convolved1D(_:dx:dy:)` twice: with `dx: 1, dy: 0` (along
rows) and then with `dx: 0, dy: 1` (along columns). `convolved1D` reads the
image through the clamped subscript. If `sigma <= 0`, the image is returned
unchanged. The test `filtersPreserveConstantImages` checks that a constant
image survives the blur.

---

## 5. Derivatives on images {#chapter-5}

### 5.1 What an edge is {#section-5-1}

<a id="term-edge"></a>**Definition 5.1 ([edge](#glossary-edge)).** An edge is a curve across which image brightness
changes abruptly, such as the outline of an object or the border of a shadow.

To study an edge, take the brightness along a straight line that crosses it,
as a function $f(x)$ of the position $x$ on that line. An ideal edge is a
*step*: $f = 0$ (dark) on one side of the edge and $f = 1$ (bright) on the
other, with a jump at the edge, $x = 0$. In a real image the jump is spread
over a few pixels: the lens, the sensor and the blur of Chapter 4 all average
neighboring values, so $f$ rises gradually from 0 to 1. Below is the step
after a Gaussian blur with standard deviation $\sigma$ (Section 4.1):

| $x$          | far left      | $-\sigma$     | $0$       | $+\sigma$     | far right    |
|----------|----------------|---------------------|----------------|---------------------|----------------|
| $f$          | 0             | 0.16          | 0.5       | 0.84          | 1            |
| $f'$         | about 0       | rising        | maximum   | falling       | about 0      |
| $f''$        | about 0       | max positive  | **0**     | max negative  | about 0      |

Blurring a step replaces each point with the share of the Gaussian's weight
that falls on the bright side. At $x = -\sigma$ the bright side starts
$\sigma$ to the right, and only 16% of the weight lies more than $\sigma$ to
one side (half of $100\% - 68\%$, Section 4.1).

![A step blurred by a Gaussian (top), its slope (middle) and its curvature
(bottom). The edge is where the slope peaks and the curvature changes
sign.](images/edge-derivatives.svg){alt="Three stacked plots for sigma = 1,
sharing an x axis from -4 sigma to 4 sigma. Top: the blurred step rises from 0
to 1 in an S-curve, through 0.16 at -sigma and 0.84 at +sigma. Middle: the
slope is a bell with its maximum at 0. Bottom: the curvature is positive on
the dark side, left of 0, with its peak at -sigma, and negative on the bright
side, with its trough at +sigma. A dashed vertical line at 0 marks the edge."}

At the edge, the first derivative has a maximum and the second derivative
<a id="term-zero-crossing"></a>**[crosses zero](#glossary-zero-crossing)**, from positive to negative. Edge detectors look for either
of these.

### 5.2 Finite differences {#section-5-2}

A sampled image has no true derivatives, so they are approximated by
differences of neighboring samples:

* the **forward difference** $f(x+1) - f(x)$ is the slope just right of $x$;
* the **central difference** $\tfrac12 [f(x+1) - f(x-1)]$ is the average of
  the slopes on both sides of $x$, and is more accurate;
* the **second difference** is the change of the slope: the slope just right
  of $x$ minus the slope just left of $x$,

$$
[f(x+1) - f(x)] - [f(x) - f(x-1)] = f(x+1) - 2 f(x) + f(x-1) \approx f''(x) .
$$

The second difference is the kernel `[1 -2 1]`. For the samples
(0, 0, 1, 2, 3, 3), the slopes between neighbors are (0, 1, 1, 1, 0), and the
second differences at $x = 1, \dots, 4$ are (1, 0, 0, −1). They are zero on
the straight ramp and nonzero only where the slope changes.

With a spacing $h$ between samples instead of 1, each slope is a difference
divided by $h$, and the change of slope is divided by $h$ again. So
$f(x+h) - 2f(x) + f(x-h) \approx h^2 f''(x)$: the second difference grows
with the square of the spacing.

**Remark *(optional)*: accuracy.** With spacing $h = 1$, Taylor's theorem
gives

$$
f(x \pm 1) = f(x) \pm f'(x) + \tfrac12 f''(x) \pm \tfrac16 f'''(x) + \tfrac1{24} f''''(x) \pm \dots
$$

From this:

* forward difference: $f(x+1) - f(x) = f'(x) + \tfrac12 f''(x) + \dots$;
* central difference: $\tfrac12 [f(x+1) - f(x-1)] = f'(x) + \tfrac16
  f'''(x) + \dots$, with a smaller error term;
* second difference (add the two expansions; the odd terms cancel):

$$
f(x+1) - 2 f(x) + f(x-1) = f''(x) + \tfrac{1}{12} f''''(x) + \dots
$$

### 5.3 The frequency view {#section-5-3}

Section 5.4 asks which patterns a second difference amplifies and which ones
a blur removes. Both questions have a simple answer when a row of pixels is
written as a sum of waves. This section introduces that view.

<a id="term-frequency"></a>**Definition 5.2 ([frequency](#glossary-frequency)).** A cosine wave along a row of pixels is
$\cos(\omega x)$, where $x$ is the pixel position. Its frequency $\omega$ is
measured in radians per pixel: from one pixel to the next, the argument of
the cosine grows by $\omega$, so the wave repeats every $2\pi / \omega$
pixels. $\omega = 0$ is a constant row. $\omega = \pi$ is the fastest pattern
a pixel grid can represent, one that alternates bright and dark at every
pixel (the <a id="term-nyquist-frequency"></a>**[Nyquist frequency](#glossary-nyquist-frequency)**).

Any row of pixels can be written as a sum of cosine waves of different
frequencies, each with its own amplitude and shift. (This is Fourier's
theorem, used here without proof.) Slow waves (small $\omega$) describe broad
changes of brightness; fast waves (large $\omega$) describe changes from one
pixel to the next, such as noise.

<a id="term-frequency-response"></a>**Definition 5.3 ([frequency response](#glossary-frequency-response)).** Let a symmetric 1D kernel have
weights $w_k$, with $w_{-k} = w_k$. Its frequency response is the function

$$
H(\omega) = \sum_k w_k \cos(\omega k).
$$

$H(\omega)$ is the number by which the kernel multiplies a cosine wave of
frequency $\omega$, as shown next.

Convolving $\cos(\omega x)$ with the kernel gives, with the identity
$\cos(a + b) = \cos(a) \cos(b) - \sin(a) \sin(b)$,

$$
\sum_k w_k \cos(\omega (x + k)) = \cos(\omega x) \sum_k w_k \cos(\omega k)
- \sin(\omega x) \sum_k w_k \sin(\omega k) = H(\omega) \cos(\omega x),
$$

because the sine sum is zero: the terms for $k$ and $-k$ have equal weights,
and $\sin(-\omega k) = -\sin(\omega k)$, so they cancel in pairs. The output is
the same wave, multiplied by $H(\omega)$. Because convolution is linear
(Section 3.1), a kernel applied to a sum of waves multiplies each wave by its
own $H(\omega)$. A value near 1 keeps a wave, a value near 0 removes it, and a
negative value inverts it.

**Example 5.4.** The kernel `[1/4 1/2 1/4]` has
$H(\omega) = \tfrac12 + \tfrac12 \cos\omega$.

* A constant row ($\omega = 0$): $H = 1$, so it is unchanged. Check:
  $\tfrac14 + \tfrac12 + \tfrac14 = 1$.
* The pattern 1, 0, −1, 0 ($\omega = \pi/2$, period 4): $H = \tfrac12$, so it
  is halved. Check at a 1: $\tfrac14 \cdot 0 + \tfrac12 \cdot 1 + \tfrac14 \cdot 0
  = \tfrac12$.
* The pattern 1, −1, 1, −1 ($\omega = \pi$, period 2): $H = 0$, so it is
  erased. Check at a 1: $\tfrac14 (-1) + \tfrac12 (1) + \tfrac14 (-1) = 0$.

![The three waves of Example 5.4, sampled at pixels 0 to 11, and what the
kernel `[1/4 1/2 1/4]` does to each.](images/sampled-cosines.svg){alt="Three
rows of stem plots over pixels 0 to 11, with the continuous cosine drawn
faintly behind the samples. Omega = 0: every sample is 1, and the kernel keeps
it unchanged. Omega = pi/2: the samples repeat 1, 0, -1, 0 every 4 pixels, and
the kernel halves them. Omega = pi: the samples alternate 1, -1, and the
kernel erases them."}

**Example 5.5 (Gaussian and box blur).** The frequency response of the
continuous Gaussian $g_\sigma$ (Section 4.1) is another Gaussian,
$H(\omega) = e^{-\sigma^2 \omega^2 / 2}$. (This is the sum
$\sum_k w_k \cos(\omega k)$ with an integral in place of the sum, which is
called the Fourier transform.) It starts at 1, falls smoothly and is never
negative, so the Gaussian only ever weakens a wave. The 3-tap box blur
`[1/3 1/3 1/3]` has $H(\omega) = (1 + 2\cos\omega)/3$, which is negative above
$\omega = 2\pi/3$. At $\omega = \pi$ it is $-1/3$: the pattern 1, −1, 1 comes
out as −1/3, 1/3, −1/3, inverted instead of removed.

Section 5.4 uses $H(\omega)$ to explain why blurring must come before
differentiation, and Section 5.9 uses it to compare Laplacian kernels.

### 5.4 Why blur before a second derivative {#section-5-4}

Applying Section 5.3 to the second difference `[1 -2 1]` gives its
frequency response:

$$
H_{\text{d2}}(\omega) = \cos(-\omega) - 2 + \cos\omega = 2\cos\omega - 2 = -4 \sin^2(\omega / 2),
$$

where the last step uses $1 - \cos\omega = 2\sin^2(\omega/2)$.

Its magnitude rises from 0 at $\omega = 0$ to 4 at the Nyquist frequency.
Pixel noise is broadband: it has roughly as much energy at high frequencies
as at low ones. The energy of real edges is concentrated at lower frequencies. So the
second derivative **amplifies noise the most** (up to four times) and real
structure the least.

A Gaussian with frequency response $e^{-\sigma^2 \omega^2/2}$ removes the high
frequencies before they get amplified. Gains of the actual discrete kernels:

| $\omega$ (rad/pixel)           | 0.5   | 1     | $\pi/2$ | $\pi$  |
|--------------------------------|-------|-------|---------|--------|
| second difference, magnitude   | 0.245 | 0.919 | 2.000   | 4.000  |
| Gaussian, $\sigma = 1$         | 0.883 | 0.607 | 0.291   | 0.014  |
| Gaussian, $\sigma = 2$         | 0.608 | 0.135 | 0.007   | 0.0008 |

Applying two filters one after the other multiplies their responses: the
first scales a wave by $H_1(\omega)$, and the second scales the result by
$H_2(\omega)$. So blur followed by a second difference scales each wave by
$4\sin^2(\omega/2)\, e^{-\sigma^2\omega^2/2}$ (ignoring the sign). The first
factor is small at low frequencies and the second is small at high ones, so
only a middle band passes: a <a id="term-band-pass-filter"></a>**[band-pass](#glossary-band-pass-filter)** filter. For small $\omega$,
$4\sin^2(\omega/2) \approx \omega^2$, because $\sin u \approx u$. So the
combined magnitude is about $\omega^2 e^{-\sigma^2\omega^2/2}$. Setting its
derivative to zero puts the peak at $\omega^\ast = \sqrt{2} / \sigma$: about
0.71 rad/pixel for $\sigma = 2$, a wave about 9 pixels long.

![Top: the gains of the second difference and of a $\sigma = 2$ Gaussian
blur. Bottom: their product, the gain of the two applied one after the
other.](images/band-pass.svg){alt="Two plots over omega from 0 to pi. Top: the
gain of the second difference rises from 0 to 4; the gain of the Gaussian blur
falls from 1 to almost 0 by omega = 1.5. Bottom: their product is a hump that
is 0 at omega = 0, peaks at about 0.18 near omega = 0.7, and is almost 0 above
omega = 2. A dashed line marks omega star = square root of 2 over sigma, about
0.71."}

### 5.5 The gradient (context) {#section-5-5}

**Partial derivatives.** An image $f(x, y)$ depends on two variables. Its
partial derivative in $x$, written $\partial f / \partial x$ or $f_x$, is the
ordinary derivative along a row: hold $y$ fixed and differentiate in $x$.
$f_y = \partial f / \partial y$ is the same along a column. Doing this twice
gives $f_{xx} = \partial^2 f / \partial x^2$, $f_{yy}$, and the mixed
$f_{xy}$ (once along $x$, then once along $y$). The second derivative along
a direction $n$ is written $f_{nn}$.

The <a id="term-gradient"></a>**[gradient](#glossary-gradient)** $\nabla f = (f_x, f_y)$ points in the direction of steepest
brightness increase, which is perpendicular to the edge. Its length
$\sqrt{f_x^2 + f_y^2}$ measures edge strength. The **Sobel** operator
estimates the gradient with

```
      -1  0  1            -1 -2 -1
Gx =  -2  0  2      Gy =   0  0  0
      -1  0  1             1  2  1
```

Each Sobel kernel is a central difference in one direction combined with a
`[1 2 1]` smoothing in the other. Gradient-based detectors look for maxima
of the gradient length.

**This code does not compute the gradient.** It uses the second derivative:
the Laplacian is a single number with no direction to estimate (Section
5.6), and its zero crossings are already thin curves, so no thinning step is
needed (Section 7.3).

### 5.6 The Laplacian {#section-5-6}

<a id="term-laplacian"></a>**Definition 5.6.** The [Laplacian](#glossary-laplacian) of $f$ is

$$
\nabla^2 f = \frac{\partial^2 f}{\partial x^2} + \frac{\partial^2 f}{\partial y^2}.
$$

**Definition 5.7.** An operator is <a id="term-isotropic"></a>**[isotropic](#glossary-isotropic)** (or rotation invariant) if it
responds the same way to a pattern regardless of the pattern's orientation.

Properties:

* **Isotropic.** The sum of second derivatives along any two perpendicular
  directions is the same, so rotating the image rotates the Laplacian with
  it. A single number, with no direction to estimate, carries
  the edge information.
* **Zero on constants and linear ramps.** Only curvature in the brightness
  profile produces a response.
* **Sign.** It is positive where the brightness surface curves upward (a
  valley, or the dark foot of an edge) and negative where it curves downward
  (a ridge, or the bright shoulder of an edge).

### 5.7 The 4-neighbor kernel {#section-5-7}

Applying the second difference along $x$ and along $y$ and adding:

$$
\nabla^2 f \approx [f(x{+}1, y) - 2f + f(x{-}1, y)] + [f(x, y{+}1) - 2f + f(x, y{-}1)] .
$$

As a kernel:

```
 0  1  0
 1 -4  1
 0  1  0
```

### 5.8 The 8-neighbor kernel {#section-5-8}

The diagonal neighbors also contain information. Rotate the grid by 45
degrees. The four diagonal neighbors now sit on the rotated axes, at
distance $\sqrt2$ from the center, so the diagonal kernel

```
 1  0  1
 0 -4  0
 1  0  1
```

is the 4-neighbor kernel with spacing $\sqrt2$. By Section 5.2, a second
difference with spacing $h$ approximates $h^2$ times the second derivative,
so this kernel approximates $(\sqrt2)^2 = 2$ times the Laplacian along the
rotated axes. The Laplacian is the same along any two perpendicular
directions (Section 5.6), so the diagonal kernel approximates
$2\nabla^2 f$. Adding the axis kernel ($\approx \nabla^2 f$) and the diagonal
kernel ($\approx 2\nabla^2 f$) gives the kernel used by the code:

```
 0  1  0      1  0  1      1  1  1
 1 -4  1  +   0 -4  0  =   1 -8  1     approximates 3 x Laplacian
 0  1  0      1  0  1      1  1  1
```

The weights add up to zero, so a constant image gives zero. The overall
factor of 3 does not matter: the zero crossings are unchanged, and the
threshold is relative (Section 7.4).

**Remark *(optional)*: the same result from Taylor series.** Along the
diagonal direction $(1, 1)$, a Taylor expansion in two variables gives

$$
f(x{+}1, y{+}1) + f(x{-}1, y{-}1) - 2f \approx f_{xx} + 2 f_{xy} + f_{yy},
$$

and along the anti-diagonal $(1, -1)$,

$$
f(x{+}1, y{-}1) + f(x{-}1, y{+}1) - 2f \approx f_{xx} - 2 f_{xy} + f_{yy}.
$$

Adding these two cancels the mixed term $f_{xy}$, so the diagonal kernel
approximates $2\nabla^2 f$.

### 5.9 Isotropy *(optional)* {#section-5-9}

The continuous Laplacian is isotropic (Section 5.6). Its discrete versions are only
approximately so. The usual argument for the 8-neighbor kernel (Gonzalez and
Woods): it treats all eight neighbors alike, so it is invariant under
45-degree rotations of the neighborhood, while the 4-neighbor kernel is only
invariant under 90-degree rotations.

The frequency response gives a quantitative comparison. A 2D wave
$\cos(ux + vy)$ is a pattern of parallel stripes with frequency
$\omega = \sqrt{u^2 + v^2}$. Stripes that vary along $x$ have
$(u, v) = (\omega, 0)$; stripes that vary along the diagonal have
$(u, v) = (\omega/\sqrt2, \omega/\sqrt2)$. As in Section 5.3, each kernel
entry $k(i, j)$ contributes $k(i, j) \cos(ui + vj)$, and the sine terms cancel
in pairs. This gives

$$
H_4(u, v) = 2\cos u + 2\cos v - 4,
\qquad
\tfrac13 H_8(u, v) = \tfrac13 \left( 2\cos u + 2\cos v + 4 \cos u \cos v - 8 \right).
$$

For $H_8$, the four diagonal entries add up to
$2\cos(u + v) + 2\cos(u - v) = 4 \cos u \cos v$. The ideal is
$-(u^2 + v^2) = -\omega^2$ in every direction. The table divides the response
to diagonal stripes by the response to axis stripes of the same $\omega$; a
ratio of 1 means perfectly isotropic. The last column is the 9-point kernel

```
        1   4   1
1/6 x   4 -20   4
        1   4   1
```

| $\omega$ | 4-neighbor, diagonal/axis | 8-neighbor, diagonal/axis | 9-point kernel, diagonal/axis |
|----------|---------------------------|---------------------------|------------------------------------|
| 0.5      | 1.011                     | 0.990                     | 1.000                               |
| 1        | 1.043                     | 0.960                     | 1.001                               |
| $\pi/2$  | 1.112                     | 0.906                     | 1.009                               |
| $\pi$    | 1.606                     | 0.746                     | 1.176                               |

Two conclusions:

* At low frequencies, the 4- and 8-neighbor kernels are equally anisotropic,
  in opposite directions. The leading error term has the same size, with
  opposite sign.
* At high frequencies, the 8-neighbor kernel is clearly more isotropic: 25%
  deviation versus 61% at $\omega = \pi$.

The 9-point kernel cancels the leading error term. After a Gaussian blur with $\sigma$ around 2, almost nothing above
$\omega \approx 1$ survives (Section 5.4), so in practice all three kernels
behave nearly the same.

### In the code

`GrayImage.laplacian()` in
[Filters.swift](../Sources/ImageProcessing/Filters.swift) adds up the eight
neighbors through the clamped subscript and subtracts `8 * self[x, y]`. It
does not divide by 3. With this sign convention, the response is positive on
the dark side of an edge and negative on the bright side. The test
`filtersPreserveConstantImages` checks that a constant image gives exactly
zero.

### Check your understanding

1. Apply `[1 -2 1]` to (1, 1, 1, 4, 4, 4) with clamped borders. Where does
   the sign change?
2. Apply the 8-neighbor kernel to the center of this neighborhood:

   ```
   1 2 3
   1 2 3
   1 2 3
   ```

3. For the kernel `[1/4 1/2 1/4]` of Example 5.4, at which frequency
   $\omega$ is $H(\omega) = 3/4$, and how many pixels long is that wave?
4. With the table of Section 5.4, compare how much a $\sigma = 2$ blur
   followed by the second difference keeps of a wave with $\omega = 0.5$ and
   of one with $\omega = \pi$.

<details>
<summary>Answers</summary>

1. (0, 0, 3, −3, 0, 0). The sign changes between $x = 2$ and $x = 3$, where
   the step is.
2. $(1 + 2 + 3 + 1 + 3 + 1 + 2 + 3) - 8 \cdot 2 = 0$. The neighborhood is a
   linear ramp, and the Laplacian is zero on linear ramps.
3. $\tfrac12 + \tfrac12 \cos\omega = \tfrac34$ gives $\cos\omega = \tfrac12$,
   so $\omega = \pi/3$, a wave $2\pi / (\pi/3) = 6$ pixels long.
4. $\omega = 0.5$: $0.245 \cdot 0.608 \approx 0.149$. $\omega = \pi$:
   $4 \cdot 0.0008 = 0.0032$. The slow wave keeps about 47 times more.

</details>

---

## 6. What the blur and the Laplacian respond to together {#chapter-6}

The edge detector applies two filters, one after the other: the Gaussian blur
of Chapter 4, then the 3x3 Laplacian of Section 5.8. Chapter 7 finds the edges
in the result. This chapter first answers a simpler question: which patterns
in the input image give a large output?

Section 5.4 answered this question for waves: the two filters together pass a
band of frequencies, with the largest output near $\omega^\ast =
\sqrt2/\sigma$. An edge is not a wave, though. Chapter 7 needs to know where
the output near an edge is positive, where it is negative and where it is
zero, and the frequency view does not show that. This chapter answers the
question pixel by pixel instead.

The question is easier to answer for one filter than for two. With one kernel,
each output pixel is one weighted sum of the input pixels around it, and the
weights show which patterns make that sum large. Section 6.1 replaces the two
filters with one kernel, and Section 6.2 finds the shape of that kernel: a
negative disc inside a positive ring. The shape gives the sign of the output
near an edge. Sections 6.3 and 6.4 then compute the output for an edge and for
a line. They find:

* Each edge becomes a positive band on its dark side and a negative band on
  its bright side. The edge is at the zero between the two bands (Section
  6.3).
* Patterns that repeat every $2\sigma$ pixels or less disappear, and the
  zeros of two edges closer than about $2\sigma$ move away from the edges
  (Section 6.4).
* A thin line gives two zeros, one on each side of the line (Section 6.4).

The combined kernel is called the Laplacian of Gaussian. Marr and Hildreth
used it to define their edge detector (Chapter 7). The code does not build
this kernel. It applies the two filters one after the other, which gives the
same result (Section 6.1).

### 6.1 Two filters are one filter {#section-6-1}

Convolution is associative and commutative (Section 3.1), so the brackets can
move. With $L$ for the Laplacian kernel and $G$ for the Gaussian kernel,

$$
L \ast (G \ast f) = (L \ast G) \ast f .
$$

The left side is what the code computes: blur $f$, then apply $L$ to the
result. The right side applies one kernel, $L \ast G$, to $f$. This combined
kernel is the <a id="term-laplacian-of-gaussian"></a>**[Laplacian of Gaussian (LoG)](#glossary-laplacian-of-gaussian)**,
and the image that either side produces is the
<a id="term-response"></a>**[response](#glossary-response)**. (The response is
an image, unlike the frequency response of Section 5.3, which is a function
of $\omega$.)

**Example 6.1.** In 1D, take the blur `[1/4 1/2 1/4]` of Example 5.4 and the
second difference `[1 -2 1]` of Section 5.2. Their convolution is the
combined kernel:

$$
[1\ \ {-2}\ \ 1] \ast [\tfrac14\ \ \tfrac12\ \ \tfrac14] = [\tfrac14\ \ 0\ \ {-\tfrac12}\ \ 0\ \ \tfrac14] .
$$

To compute it, slide `[1 -2 1]` over the blur kernel padded with zeros,
`[0 0 1/4 1/2 1/4 0 0]`, as in Section 3.1 (both kernels are symmetric, so
the flip of the convolution changes nothing). For the center entry,
$1 \cdot \tfrac14 + (-2) \cdot \tfrac12 + 1 \cdot \tfrac14 = -\tfrac12$.
Apply the blur and then the second difference to a step that continues with
0 to the left and with 1 to the right:

| $x$               | 0   | 1    | 2    | 3     | 4     | 5   |
|-------------------|-----|------|------|-------|-------|-----|
| step              | 0   | 0    | 0    | 1     | 1     | 1   |
| blurred           | 0   | 0    | 0.25 | 0.75  | 1     | 1   |
| second difference | 0   | 0.25 | 0.25 | −0.25 | −0.25 | 0   |

The combined kernel gives the same last row in one step. For example, at
$x = 2$ its window covers $x = 0$ to $4$, which hold $(0, 0, 0, 1, 1)$, so
the output is $\tfrac14 \cdot 0 + 0 \cdot 0 - \tfrac12 \cdot 0 + 0 \cdot 1 +
\tfrac14 \cdot 1 = 0.25$. The output is positive on the dark side of the
step, negative on the bright side, and changes sign at the step.

In 2D, with the kernels of the code, $L \ast G$ is a $(2r+3) \times (2r+3)$
kernel, where $r$ is the radius of the Gaussian kernel (Section 4.2): the 3x3
Laplacian adds 1 to the radius. The code never builds it. The two sides of the
equation give the same image, except on the pixels of the image border. There,
the Laplacian reads past the border and gets clamped copies of the blurred
values, instead of blurred values of the clamped image (Section 3.2). Section
7.5 shows the effect: only the two end values change.

**From kernels to a formula.** The weights of $L \ast G$ are easier to
understand through a formula. $L \ast G$ is the kernel $L$ applied to the
array $G$, as if $G$ were a small image surrounded by zeros. The entries of
$G$ are samples of the smooth function $G_\sigma$ (Section 4.2), and $L$
applied to samples of a smooth function gives about 3 times its Laplacian at
each sample (Section 5.8). So $L \ast G$ is close to $3\,\nabla^2 G_\sigma$
sampled at the pixels: the Laplacian of the Gaussian function, times 3. The
factor 3 multiplies every output and does not move any zero (Section 5.8). The
rest of this chapter leaves the factor out and studies $\nabla^2 G_\sigma$.

### 6.2 The shape of the kernel {#section-6-2}

Start in 1D, with the Gaussian $g_\sigma$ of Definition 4.1. The chain rule
gives $g_\sigma'(x) = -\frac{x}{\sigma^2}\, g_\sigma(x)$, and the product
rule then gives

$$
g_\sigma''(x) = \frac{x^2 - \sigma^2}{\sigma^4}\, g_\sigma(x) ,
$$

which is zero at $x = \pm\sigma$. In 2D, $G_\sigma(x, y) = g_\sigma(x)\,
g_\sigma(y)$, so $\partial^2 G_\sigma / \partial x^2 = g_\sigma''(x)\,
g_\sigma(y)$ and $\partial^2 G_\sigma / \partial y^2 = g_\sigma(x)\,
g_\sigma''(y)$. Adding them:

$$
\nabla^2 G_\sigma(x, y) = \frac{x^2 + y^2 - 2\sigma^2}{\sigma^4}\, G_\sigma(x, y)
= -\frac{1}{\pi \sigma^4} \left( 1 - \frac{\rho^2}{2\sigma^2} \right) e^{-\rho^2/(2\sigma^2)},
\quad \rho^2 = x^2 + y^2 ,
$$

where $\rho$ is the distance from the center.

* At the center, the value is negative: $-1/(\pi\sigma^4)$. For
  $\sigma = 2$ this is $-0.020$; three times it, $-0.060$, is close to the
  center weight of $L \ast G$, $-0.054$ (Section 6.1).
* It crosses zero on the circle $\rho = \sqrt{2}\,\sigma$. This is farther
  out than the 1D zeros at $\pm\sigma$ because two second derivatives are
  added, so the constant term is $-2\sigma^2$ instead of $-\sigma^2$.
* Outside, it forms a shallow positive ring. Its peak, at $\rho = 2\sigma$,
  is only about 13.5% of the center's depth.
* Its positive and negative parts cancel, like the weights of the Laplacian
  kernel (Section 5.8), so uniform regions give zero response.

![The Laplacian of a $\sigma = 1$ Gaussian along $y = 0$. Right: the 2D kernel
seen from above.](images/log-cross-section.svg){alt="A line chart for x from
-4 to 4. The curve has a negative trough of -0.318 at 0, crosses zero at -1.41
and 1.41, rises to small positive peaks of 0.043 at -2 and 2, and returns to
0. The negative part is shaded orange and the positive parts blue. An inset
shows the 2D kernel from above: a dark disc inside a light ring."}

Its negative, $-\nabla^2 G_\sigma$, is called the **"Mexican hat"** because
of its profile.

**What the shape means.** The output at a pixel $p$ is the sum of the image
values around $p$, each multiplied by the kernel weight at its offset
(Section 3.1; the kernel is symmetric, so the flip of the convolution changes
nothing). The weights are negative inside the circle $\rho = \sqrt2\,\sigma$
and positive outside it, and they add up to zero. Write $W$ for the sum of
the positive weights; the negative weights then add up to $-W$. So the output
is

$$
W \times \bigl(\text{average brightness in the ring} - \text{average brightness in the disc}\bigr),
$$

where each average gives more weight to the pixels with larger kernel
weights. The output is zero where the image is flat. It is positive where $p$
and its near surroundings are darker than the ring around them, and negative
where they are brighter. This is the Sign property of Section 5.6, measured
over a disc of radius $\sqrt2\,\sigma$ instead of over the 8 neighbors.

### 6.3 The response to an edge {#section-6-3}

Section 6.2 gives the sign of the output near an edge. Center the kernel on a
pixel $p$ on the dark side, near the edge. The ring reaches farther from $p$
than the disc, so a larger share of the ring than of the disc lies across the
edge, on the bright side. The ring is then brighter on average than the disc,
and the output is positive. On the bright side, the same argument gives a
negative output. On the edge, the disc and the ring are each half bright and
half dark, and the output is 0. This section computes the whole curve.

![The disc and ring of $\nabla^2 G_\sigma$ centered at three pixels near a
step edge. The ring reaches farther across the edge than the
disc.](images/log-over-edge.svg){alt="Three panels, each a step edge seen
from above: dark on the left half, bright on the right half, with a dashed
vertical line at the edge. In each panel, an orange disc of radius 1.41 sigma
inside a blue ring out to 3 sigma is centered on a dot labeled p. Left: p is
1 sigma left of the edge; the disc is mostly dark, and the right part of the
ring is bright; label: ring brighter than disc, positive. Middle: p is on the
edge; disc and ring are each half dark and half bright; label: 0. Right: p is
1 sigma right of the edge; label: ring darker than disc, negative."}

Take a vertical step edge: brightness 0 for $x < 0$ and 1 for $x > 0$, the
same in every row. The blurred image is also the same in every row, so its
second derivative along $y$ is 0, and the Laplacian is the second derivative
along the row. The kernel $\nabla^2 G_\sigma$ depends only on the distance
from its center (Section 6.2), so a straight edge in any other direction gives
the same curve across it.

Let $b$ be the blurred step. As in Section 5.1, $b(x)$ is the share of the
Gaussian's weight that falls on the bright side when the Gaussian is centered
at $x$. Move the center from $x$ to $x + h$, for a small $h$. A slice of the
Gaussian $h$ wide crosses from the dark side to the bright side. The slice
sits at the edge, at distance $\lvert x \rvert$ from the center, where the
Gaussian has the height $g_\sigma(x)$ (it is symmetric), so the slice holds
about $g_\sigma(x)\, h$ of the weight. So $b(x + h) - b(x) \approx
g_\sigma(x)\, h$. Dividing by $h$ and letting $h$ shrink gives $b'(x) =
g_\sigma(x)$: the slope of the blurred step is the Gaussian itself, the middle
curve of the figure in Section 5.1. Differentiating once more, with
$g_\sigma'$ from Section 6.2, gives the response to the step:

$$
b''(x) = g_\sigma'(x) = -\frac{x}{\sigma^2}\, g_\sigma(x) .
$$

This is the bottom curve of the figure in Section 5.1. It is

* positive for $x < 0$, the dark side, and negative for $x > 0$, the bright
  side;
* zero at the edge, $x = 0$;
* largest in size at $x = \pm\sigma$, where the derivative of
  $x\, e^{-x^2/(2\sigma^2)}$ is zero;
* at $2\sigma$ from the edge, 45% of its largest size, and at $3\sigma$,
  5.5%.

So an edge becomes two bands, each about $3\sigma$ wide: a positive band on
the dark side and a negative band on the bright side. The edge is at the zero
between them. The Laplacian stage in the figure of Chapter 0 shows these
bands: a light (positive) line on the dark side of every outline and a dark
(negative) line on the bright side. Chapter 7 finds the edges by finding these
zeros.

Chapter 7 also uses two more properties of this curve:

* **Contrast.** For a step from brightness $a$ to brightness $a + c$, the
  response is $c\, b''(x)$, because convolution is linear (Section 3.1) and a
  constant gives no response.
* **Slope at the zero.** The slope of the response $b'' = g_\sigma'$ is
  $g_\sigma''$. At $x = 0$, the formula of Section 6.2 gives
  $g_\sigma''(0) = -1/(\sqrt{2\pi}\,\sigma^3)$. A larger $\sigma$ gives a
  flatter curve: doubling $\sigma$ divides the slope by 8.

### 6.4 Scale: what $\sigma$ removes and how nearby edges interact {#section-6-4}

$\sigma$ sets the size of the smallest pattern the detector can see, in two
ways. The blur erases patterns finer than about $2\sigma$. The bands of
Section 6.3, about $3\sigma$ wide, overlap when two edges are closer than
that, and the overlap moves the zeros. This has three effects.

**Fine patterns disappear.** A pattern that repeats every $\lambda$ pixels
has the frequency $\omega = 2\pi/\lambda$ (Definition 5.2), and the blur
multiplies it by $e^{-\sigma^2\omega^2/2}$ (Example 5.5):

| repeats every $\lambda$ = | $2\sigma$ | $3\sigma$ | $4\sigma$ | $8\sigma$ |
|---------------------------|-----------|-----------|-----------|-----------|
| the blur keeps            | 0.7%      | 11%       | 29%       | 73%       |

A pattern that repeats every $2\sigma$ pixels or less keeps under 1% of its
amplitude. For $\sigma = 2$, this removes texture and noise finer than 4
pixels. After the Laplacian, the largest output is for patterns that repeat
every $2\pi/\omega^\ast = \sqrt2\,\pi\,\sigma \approx 4.4\,\sigma$ pixels,
the peak of the band-pass filter in Section 5.4.

**Nearby edges move each other's zeros.** Convolution is linear, so the
response to two edges is the sum of their two responses. When the edges are
closer than the width of the bands, the sum moves the zeros. Take a dark line
of width $w$ on a bright background, such as a pen line on paper: a step down
at $x = -w/2$ and a step up at $x = +w/2$. By Section 6.3, the step up gives
$g_\sigma'(x - w/2)$, and the step down, with contrast $-1$, gives
$-g_\sigma'(x + w/2)$. The response is their sum:

$$
g_\sigma'(x - w/2) - g_\sigma'(x + w/2) .
$$

Its two zeros, found numerically, are:

| line width $w$ | true edges at    | zeros at         |
|----------------|------------------|------------------|
| $0.5\sigma$    | $\pm 0.25\sigma$ | $\pm 1.01\sigma$ |
| $\sigma$       | $\pm 0.5\sigma$  | $\pm 1.04\sigma$ |
| $2\sigma$      | $\pm\sigma$      | $\pm 1.20\sigma$ |
| $3\sigma$      | $\pm 1.5\sigma$  | $\pm 1.53\sigma$ |
| $4\sigma$      | $\pm 2\sigma$    | $\pm 2.00\sigma$ |

The zeros are always outside the true edges. For $w \ge 3\sigma$, they are
at most $0.03\sigma$ from the edges. At $w = 2\sigma$, each zero is
$0.2\sigma$ outside its edge. For narrower lines, the zeros stay about
$\sigma$ from the center of the line, whatever its width. So for a line
narrower than about $2\sigma$, the zeros do not show where its edges are.

**A thin line gives two zeros.** For $w$ much smaller than $\sigma$, the
response is the difference of $g_\sigma'$ at two points $w$ apart, so it is
about $w$ times the slope of $g_\sigma'$ (Section 5.2): $-w\, g_\sigma''(x)$.
This is zero at $x = \pm\sigma$ (Section 6.2), so a thin line gives two zeros
about $2\sigma$ apart: 4 pixels for $\sigma = 2$.

![The response to a dark line on a bright background, for three line
widths.](images/line-response.svg){alt="Three columns of two plots each, for
lines of width 0.5 sigma, 2 sigma and 5 sigma, with x from -6 sigma to 6
sigma. Top row: the brightness, 1 outside the line and 0 inside it, and the
blurred brightness. Bottom row: the response, positive (blue) inside and near
the line and negative (orange) outside it. Dashed lines mark the true edges of
the line, and dots mark the zeros of the response. For width 0.5 sigma the
zeros are at plus and minus 1.01 sigma, far outside the edges at plus and
minus 0.25 sigma. For width 2 sigma they are at plus and minus 1.2 sigma,
slightly outside the edges at plus and minus 1 sigma. For width 5 sigma they
are on the edges, at plus and minus 2.5 sigma."}

### In the code

[AnimationPlan.swift](../Sources/ImageProcessing/AnimationPlan.swift),
`PipelineStages.init`:

```swift
grayscale = image.grayscale()
blurred = grayscale.gaussianBlurred(sigma: options.blurSigma)
laplacian = blurred.laplacian()
```

`laplacian` is a `GrayImage` of signed `Float` values: positive on the dark
side of edges, negative on the bright side, and about zero in flat or
linearly shaded regions. $\sigma$ is `AnimationOptions.blurSigma`, currently
2 (Chapter 13).

### Check your understanding

1. Apply the combined kernel `[1/4 0 -1/2 0 1/4]` of Example 6.1 at $x = 3$
   of the step in that example.
2. A stripe pattern repeats every 6 pixels. How much of its amplitude does a
   $\sigma = 2$ blur keep?
3. `blurSigma` changes from 2 to 4. How does the slope of the response at
   the zero of a step change?

<details>
<summary>Answers</summary>

1. The window covers $x = 1$ to $5$, which hold $(0, 0, 1, 1, 1)$:
   $\tfrac14 \cdot 0 + 0 \cdot 0 - \tfrac12 \cdot 1 + 0 \cdot 1 +
   \tfrac14 \cdot 1 = -0.25$, the value in the table.
2. 6 pixels is $3\sigma$, so about 11% (Section 6.4).
3. It is divided by 8, because the slope is proportional to $1/\sigma^3$
   (Section 6.3).

</details>

---

## 7. Zero crossings: Marr-Hildreth edge detection {#chapter-7}

Chapter 6 showed that the response to an edge is a positive band on the dark
side and a negative band on the bright side, with the edge at the zero
between them. This chapter turns the response into edge pixels. Section 7.1
explains why the zero marks the edge. Sections 7.2 and 7.3 find the zeros on
the pixel grid, and Section 7.4 keeps only the strong ones. Sections 7.5 to
7.7 run the method by hand, and Section 7.8 lists its weaknesses.

### 7.1 Why a zero crossing marks an edge {#section-7-1}

Section 6.3 showed that the zero falls exactly on an ideal straight step. This
section shows why a zero marks an edge of any profile and any direction.

Across an edge, brightness changes fastest at the edge itself: $\lvert f'
\rvert$ has a maximum there, so $f''$ is zero and changes sign (Section 5.1).
In 2D, the brightness across the edge varies along the direction $n$
perpendicular to the edge, and its second derivative is $f_{nn}$ (Section
5.5). Computing $f_{nn}$ directly needs $n$ at every pixel, and $n$ is not
known before the edge is found. The Laplacian needs no direction. It is
isotropic (Section 5.6): the sum of the second derivatives along two
perpendicular directions is the same for every pair of directions. So it
equals the sum along $n$ and along the direction $t$ of the edge: $\nabla^2 f
= f_{nn} + f_{tt}$. Along a straight edge whose brightness does not change
along its length, $f_{tt} \approx 0$, so $\nabla^2 f \approx f_{nn}$: the
Laplacian is zero where $f_{nn}$ is. Applied to the blurred image, this gives:

> **Marr-Hildreth.** Edges are the zero crossings of
> $\nabla^2 (G_\sigma \ast f)$, the Laplacian of the blurred image. This is
> $(\nabla^2 G_\sigma) \ast f$, the response of Chapter 6.

At curved edges and corners $f_{tt} \neq 0$, which moves the zero crossing
slightly off the true edge (Section 7.8).

### 7.2 Detecting sign changes on a grid {#section-7-2}

A sampled response is almost never exactly zero at a sample. A zero crossing
shows up as two **neighboring samples with opposite signs**; the true zero
lies somewhere between them. The code compares each pixel with its four axis
neighbors (left, right, up, down).

Diagonal neighbors add nothing. If $p$ and a diagonal neighbor $q$ have
opposite signs, take a pixel $a$ that is an axis neighbor of both. Unless $a$
is exactly 0, it has the opposite sign to $p$ or to $q$, so the same sign
change also shows up between two axis neighbors.

**Gotcha.** The test is strict: the pixel must be `> 0` and the neighbor
`< 0`. If the response is **exactly** zero at a sample between a positive and
a negative sample, the positive sample has no negative neighbor and the zero
sample is not positive, so nothing is marked there. With floating-point data
this is rare. It mostly happens in perfectly symmetric synthetic images.

### 7.3 Marking only the positive side {#section-7-3}

Every sign change has two sides. Marking both would make edges two pixels
thick. The code marks only the **positive** pixel of each pair, so edges come
out one pixel thick.

**Which side is that?** The response is positive on the dark side of an edge
(Section 6.3, and the Sign property of Section 5.6). **Edges are therefore
placed on the darker side** of the true boundary, up to one pixel away from
the sub-pixel zero. For a black square on white, the marked pixels are the
outermost pixels of the square, except near its corners, where the crossings
bulge out by one pixel. The test `planOutlinesSquare` accepts stroke pixels up
to one pixel away from that outermost ring.

**Thin lines.** A thin dark line gives two zeros about $2\sigma$ apart
(Section 6.4). The response is positive between them, so the code marks a
pixel just inside each zero, and the line is drawn as **two** parallel
strokes, about 4 pixels apart for $\sigma = 2$. For a thin bright line, the
response is negative between the zeros, so the marked pixels lie just outside
them, about 6 pixels apart.

### 7.4 Strength and the relative threshold {#section-7-4}

Every sign change, however weak, is a zero crossing. Faint shading and noise
produce many of them. So each crossing needs a strength, and the weak ones
must be dropped.

Write $R(p)$ for the response (Section 6.1) at pixel $p$: the value of the
image `laplacian` at $p$.

**What to measure.** $R(p)$ alone is a poor strength. It depends on where the
true zero falls between $p$ and its negative neighbor: if the zero falls right
next to $p$, then $R(p) \approx 0$ even for a strong edge. The slope of the
response at the zero does not depend on that position, and it is proportional
to the contrast of the edge (Section 6.3; Marr and Hildreth made the same
observation). The difference $R(p) - R(q)$ between $p$ and a neighbor $q$,
called the **drop** from $p$ to $q$, is the slope across one pixel.

**Definition 7.1 (crossing and jump).** A pixel $p$ is a **crossing** when
$R(p) > 0$ and at least one of its 4-neighbors $q$ has $R(q) < 0$. For a
crossing,

$$
J_x(p) = \max\bigl(0,\; R(p) - R(p_{\text{left}}),\; R(p) - R(p_{\text{right}})\bigr),
$$

$$
J_y(p) = \max\bigl(0,\; R(p) - R(p_{\text{up}}),\; R(p) - R(p_{\text{down}})\bigr),
$$

$$
J(p) = \sqrt{J_x(p)^2 + J_y(p)^2} .
$$

$J_x$ is the largest drop to a horizontal neighbor, and $J_y$ the largest drop
to a vertical neighbor. $J(p)$ is the **jump**, or strength, of $p$; it is 0
for pixels that are not crossings. Reads outside the image are clamped, so
they return $R(p)$ itself and contribute a drop of 0.

$J_x$ and $J_y$ may come from neighbors that are positive: once the pixel is
known to be a crossing, the drops along both axes estimate the slope of the
response across the edge, whatever the edge's direction. The next paragraph
shows why $J$ combines the two drops instead of taking the larger one.

**Orientation independence.** Near a straight edge, let $n = (n_x, n_y)$ be
the unit vector across the edge (the direction $n$ of Section 7.1). The
response varies roughly linearly along $n$, with slope $s$. One pixel step
along $x$ moves $\lvert n_x \rvert$ pixels across the edge, so the horizontal
drop is about $s\,\lvert n_x \rvert$. Likewise the vertical drop is about
$s\,\lvert n_y \rvert$, so

$$
J \approx s \sqrt{n_x^2 + n_y^2} = s
$$

for every orientation. A simpler measure, the largest single drop to a
negative 4-neighbor, gives $J \approx s \max(\lvert n_x \rvert,
\lvert n_y \rvert)$ instead. That drops to $s/\sqrt2$ for a 45-degree edge,
so diagonal edges would need about 40% more contrast to pass the same
threshold. The test `crossingStrengthIgnoresEdgeOrientation` checks that a
vertical and a 45-degree step ($\sigma = 2$) get peak strengths within 5% of
each other. The actual difference is under 3%. With the largest single
drop, the 45-degree step would score 31% lower.

**Example 7.3.** Near a 45-degree edge, the responses around a pixel $p$
(center) are

```
 0.5   0.3   0.1
 0.3   0.1  -0.1
 0.1  -0.1  -0.3
```

The right neighbor is negative, so $p$ is a crossing.
$J_x = \max(0,\ 0.1 - 0.3,\ 0.1 + 0.1) = 0.2$, likewise $J_y = 0.2$, so
$J = \sqrt{0.08} \approx 0.28$. The response falls 0.2 per pixel along $x$
and along $y$, so across the edge (along the diagonal) it falls
$\sqrt{0.2^2 + 0.2^2} \approx 0.28$ per pixel: $J$ equals that slope. The
largest single drop, 0.2, would underrate this edge by a factor of $\sqrt2$.

**Why the threshold is relative.** $J$ is proportional to the contrast of
the edge (Section 6.3) and to any constant factor in the kernel, such as the
3 of the 8-neighbor Laplacian (Section 5.8). It also depends on $\sigma$: the
slope at the zero falls as $1/\sigma^3$ (Section 6.3), so doubling $\sigma$
divides $J$ by about 8. A fixed cutoff on $J$ would need a new value for
every image contrast and every $\sigma$. A fraction of the largest $J$ in the
image cancels every factor that scales all crossings alike: the contrast of
the whole image, the 3 of the kernel, and the $1/\sigma^3$ of sharp edges. So
the same fraction works for dim and bright images. It does not make $\tau$
independent of $\sigma$: the blur weakens noise more than edges, so a larger
$\sigma$ lowers the share of $J_{\max}$ that noise reaches (Sections 7.6 and
7.7).

**Definition 7.2 (relative threshold).** With $J_{\max} = \max_p J(p)$ over
the whole image and the threshold $\tau$ (`edgeThreshold`), pixel $p$ is an
edge pixel when

$$
J(p) > 0 \quad \text{and} \quad J(p) > \tau\, J_{\max} .
$$

**Edge cases.** With $\tau \ge 1$ nothing is marked, since $J > J_{\max}$
is impossible. With $\tau \le 0$, every crossing is marked, including those
caused by noise and rounding in smooth regions.

### 7.5 Worked example: a clean step {#section-7-5}

Sections 7.5 to 7.7 run the whole detector by hand on short 1D signals: a
clean step, the same step with noise, and a single noise spike. They use
$\sigma = 1$ instead of the current default, 2, so that the numbers stay
small.

**The signal.** $$
s = (0, 0, 0, 1, 1, 1), \qquad x = 0, \dots, 5 .
$$

The edge lies between $x = 2$ and $x = 3$. Because the border is clamped,
reads to the left return 0 and reads to the right return 1, so the blur sees
an infinitely long step.

**Blur.** The $\sigma = 1$ kernel (Section 4.2) has 7 taps:

```
k = -3        -2        -1         0         1         2         3
    0.004433  0.054006  0.242036  0.399050  0.242036  0.054006  0.004433
```

Each blurred value is the sum of the weights whose taps land on a 1. For
example, $b(2)$ covers $x = -1, \dots, 5$, and the taps at offsets $+1, +2,
+3$ land on ones: $0.242036 + 0.054006 + 0.004433 = 0.300475$.

| $x$    | 0        | 1        | 2        | 3        | 4        | 5        |
|----------|---------------|---------------|---------------|---------------|---------------|---------------|
| $s$    | 0        | 0        | 0        | 1        | 1        | 1        |
| $b$    | 0.004433 | 0.058439 | 0.300475 | 0.699525 | 0.941561 | 0.995567 |

The sharp step has become a smooth S-curve, symmetric about $x = 2.5$.

**Second derivative and zero crossing.** $d(x) = b(x-1) - 2b(x) + b(x+1)$, with clamped reads at the ends:

| $x$          | 0        | 1        | 2            | 3             | 4         | 5         |
|----------|---------------|---------------|---------------|---------------|---------------|---------------|
| $d$          | 0.054006 | 0.188031 | **0.157014** | **-0.157014** | -0.188031 | -0.054006 |
| sign         | +        | +        | +            | -             | -         | -         |

For example, $d(2) = 0.058439 - 2(0.300475) + 0.699525 = 0.157014$.

For a vertical edge in a 2D image (every row identical), the 8-neighbor
kernel reads three pixels from the column on each side and two from the
pixel's own column:

$$
3\,b(x{-}1) + 3\,b(x{+}1) + 2\,b(x) - 8\,b(x) = 3\,d(x).
$$

So the 2D response is exactly three times the table: $0.162017$, $0.564092$,
$0.471042$, $-0.471042$, $-0.564092$, $-0.162017$.

Applying `zeroCrossings`:

* Positive pixels: $x = 0, 1, 2$. Negative pixels: $x = 3, 4, 5$.
* $x = 0$ and $x = 1$ have only positive neighbors, so their jump is 0.
* $x = 2$ has the negative neighbor $x = 3$. Its jump is $0.157014 -
  (-0.157014) = 0.314028$ in 1D ($0.942084$ in 2D).
* This is the only crossing, so it is $J_{\max}$, and $J > \tau J_{\max}$
  holds for any $\tau < 1$.

**Result: only $x = 2$ is marked**, the last dark sample, as Section 7.3
predicts.

Observations:

* The largest values of $d$ are at $x = 1$ and $x = 4$. The extremes of the
  continuous response lie $\sigma$ from the edge (Section 6.3), at
  $x = 1.5$ and $x = 3.5$, between samples.
* The end values ($\pm 0.054006$) differ slightly from those of a truly
  infinite step ($\pm 0.049573$), because the Laplacian clamps the
  **blurred** values, not the original ones.
* Without the blur, $d = (0, 0, 1, -1, 0, 0)$. The same pixel is marked, so
  for a clean step the blur changes nothing. It matters for noise (Sections
  7.6 and 7.7).

### 7.6 Worked example: the step with noise {#section-7-6}

Now add noise of a few percent to a slightly smaller step:

$$
s = (0.05, 0.10, 0.01, 0.08, 0.05, 0.95, 0.91, 0.99, 0.93, 0.95).
$$

The true edge lies between $x = 4$ and $x = 5$.

| $x$ | $d$ without blur | $d$ after blur |
|----:|-----------------:|---------------:|
| 0 | 0.05 | 0.0018 |
| 1 | -0.14 | -0.0063 |
| 2 | 0.16 | 0.0545 |
| 3 | -0.10 | 0.1663 |
| 4 | 0.93 | **0.1333** |
| 5 | -0.94 | **-0.1329** |
| 6 | 0.12 | -0.1595 |
| 7 | -0.14 | -0.0552 |
| 8 | 0.08 | -0.0045 |
| 9 | -0.02 | 0.0024 |

Without blur, the positive pixels $x = 0, 2, 4, 6, 8$ all have a negative
neighbor, with jumps 0.19, 0.30, **1.87**, 1.06 and 0.22. With $\tau = 0.08$,
the current `edgeThreshold`, the cutoff is 0.15, and **all five** are marked:
four of them are noise.

After the $\sigma = 1$ blur, the crossings and their jumps are:

| crossing     | jump       | fraction of the largest | marked at $\tau = 0.08$ |
|--------------|------------|-------------------------|-------------------------|
| $x = 0$      | 0.0081     | 3%                      | no                      |
| $x = 2$      | 0.0608     | 23%                     | yes                     |
| $x = 4$      | **0.2661** | 100% (the real edge)    | yes                     |
| $x = 9$      | 0.0069     | 3%                      | no                      |

With the cutoff at 8%, $x = 4$ (the real edge) and $x = 2$ (noise) remain.
Blurring and thresholding removed three of the four false crossings. Removing
the last one requires either a threshold above 23% or a larger $\sigma$: with
$\sigma = 2$, the current default, the only crossing left is the edge at
$x = 4$.

### 7.7 Worked example: a single noise spike {#section-7-7}

Section 7.6 mixes many noise values, so it does not show how much the blur
weakens a single one. This section measures that.

Take a 1D signal that contains a clean unit step (Section 7.5) and, far from
it, one noisy sample of height 0.1 on a flat background. The step is the
strongest crossing, so it sets $J_{\max}$. As before, the strength of a
crossing is its **jump** (Section 7.4).

* **Without blur.** The second difference of the spike is
  $(\dots, 0, 0.1, -0.2, 0.1, 0, \dots)$, giving two sign changes with
  jump $0.1 - (-0.2) = 0.3$. The unblurred unit step gives jump 2 (Section
  7.5). The spike scores 15% of the step, above the current `edgeThreshold`
  of 8%, so it would be marked as an edge.
* **With a $\sigma = 1$ blur.** The second differences around the spike
  become

  ```
  0.000443  0.004514  0.013846  -0.003102  -0.031403  -0.003102  0.013846  0.004514  0.000443
  ```

  The jump is $0.013846 + 0.003102 = 0.016947$. The blurred step's jump is
  0.314028 (Section 7.5), so the spike now scores 5.4% and falls below the
  threshold.

Blurring reduced the noise's strength relative to the edge by a factor of
about three, and that difference decided whether the spike became an edge.

### 7.8 Weaknesses {#section-7-8}

The examples of Sections 7.5 to 7.7 show where the method works. It also
fails in known ways:

* **One strong edge sets the scale.** $J_{\max}$ comes from the single
  strongest crossing. A very high-contrast feature, such as a dark frame or a
  sun against shadow, raises the cutoff for the whole image and can suppress
  moderate edges everywhere else.
* **Closed contours.** Before thresholding, the zero crossings form closed
  curves, or curves that end at the image border: they are the boundary
  between the positive and the negative regions, and such a boundary has no
  loose ends.
  Thresholding then cuts them wherever the strength dips, producing gaps and
  fragments, often along a single object outline whose contrast varies.
* **Spurious and "phantom" edges.** $f''$ is zero at maxima of $\lvert f'
  \rvert$, and also at its **minima**. A double step (dark, mid-gray, bright)
  produces a crossing on the gray plateau where nothing changes. Smooth
  gradients with slight noise produce many weak crossings. The threshold
  removes most of them, but not all (Section 7.6).
* **Corners and curves.** The $f_{tt}$ term (Section 7.1) moves the zero
  crossings off the true edge near corners and along strongly curved
  contours. Near the corners of a square, they bulge outward (Section 7.3).
  Larger $\sigma$ makes the bulge longer.
* **Noise sensitivity.** A second derivative is more sensitive to noise
  than a first derivative, so it relies on the blur.
* **Thin lines become double strokes** (Sections 6.4 and 7.3), and
  **isoluminant edges are invisible** (Section 2.1).

### 7.9 Summary of the edge detector {#section-7-9}

1. Convert the image to luma: one brightness number per pixel (Chapter 2).
2. Blur with a Gaussian of standard deviation $\sigma$. This removes
   patterns that repeat every $2\sigma$ pixels or less, which includes most
   pixel noise (Chapter 4, Section 6.4).
3. Apply the 3x3 Laplacian (Sections 5.6 to 5.8). The response is positive
   on the dark side of an edge, negative on the bright side, and near zero in
   flat or evenly shaded areas (Section 6.3).
4. A positive pixel with a negative 4-neighbor is a crossing (Section 7.2).
   Its strength $J$ is how steeply the response drops across it (Section
   7.4).
5. Keep the crossings with $J > \tau J_{\max}$ (Section 7.4).

### In the code

`GrayImage.zeroCrossings(threshold:)` in
[EdgeDetection.swift](../Sources/ImageProcessing/EdgeDetection.swift):

1. `crossingStrengths()` computes $J$ for every pixel. It skips pixels with
   `value <= 0` and pixels whose four clamped neighbors are all `>= 0`.
   For the rest it stores `sqrt(jx * jx + jy * jy)`.
2. $J_{\max}$ is the largest strength in the image.
3. Return an `EdgeMap` where `isEdge` is `strength > 0 && strength >
   threshold * maxStrength`.

`EdgeMap` is a `width * height` array of `Bool` in row-major order. The test
`zeroCrossingsFindVerticalStep` checks that a dark-to-bright vertical step at
column 10 is marked at column 9, the dark side.

### Check your understanding

1. Redo Section 7.5 for the bright-to-dark step (1, 1, 1, 0, 0, 0). Which
   pixel is marked?
2. In Section 7.6 without blur, which pixels are marked with
   $\tau = 0.5$?

<details>
<summary>Answers</summary>

1. The blurred values become $1 - b(x)$, so every $d$ changes sign:
   $d = (-0.054, -0.188, -0.157, 0.157, 0.188, 0.054)$. The positive pixel
   with a negative neighbor is $x = 3$, again the darker side.
2. The cutoff is $0.5 \cdot 1.87 = 0.935$, so $x = 4$ (jump 1.87) and
   $x = 6$ (jump 1.06) are marked. The noise at $x = 6$ survives even this
   high threshold.

</details>

---

## 8. From edge pixels to strokes {#chapter-8}

The edge map is a set of pixels. Drawing requires **ordered sequences** of
points, called <a id="term-stroke"></a>[strokes](#glossary-stroke), that a pen can follow.

### 8.1 Connectivity {#section-8-1}

**Definition 8.1 (neighborhoods).** The **4-neighbors** of a pixel share an
edge with it (left, right, up, down). The **8-neighbors** add the four
diagonal pixels, which share only a corner.

```
4-neighbors      8-neighbors
  . # .            # # #
  # p #            # p #
  . # .            # # #
```

**Definition 8.2 (connectivity).** Two edge pixels are 4-connected
(8-connected) if a path of edge pixels joins them in which each step goes to
a 4-neighbor (8-neighbor). A <a id="term-connected-component"></a>**[connected component](#glossary-connected-component)** is a maximal set of
pixels that are connected to each other.

A one-pixel-wide diagonal line is 8-connected but not 4-connected. Under
4-connectivity it would break into isolated pixels. Digital topology has a
known paradox: if both the curves and the background use 8-connectivity, a
diagonal curve fails to separate the regions on its two sides. The standard
remedy pairs 8-connected curves with a 4-connected background.

**In this pipeline**, zero crossings are *detected* with 4-neighbors
(Section 7.2), and the resulting edge pixels are *traced* with 8-neighbors.
The positive-side boundary of a sign region is generally an 8-connected
chain, so 8-connected tracing follows it without breaks. For example, with
the signs on the left along a diagonal edge, the marked pixels (right) form a
pure diagonal. No two of them are 4-neighbors, so 4-connected tracing would
split the edge into four one-pixel strokes.

```
+ + + + -      . . . # .
+ + + - -      . . # . .
+ + - - -      . # . . .
+ - - - -      # . . . .
```

### 8.2 Endpoints and junctions {#section-8-2}

For an edge pixel $p$, let $N(p)$ be the number of edge pixels among its
8-neighbors.

* $N(p) = 1$: an <a id="term-endpoint"></a>**[endpoint](#glossary-endpoint)**, where an open curve ends.
* $N(p) = 2$: the interior of a simple curve.
* $N(p) \ge 3$: a <a id="term-junction"></a>**[junction](#glossary-junction)**, where branches meet.

On a staircase (diagonal) section of a curve, a pixel can also have 3
neighbors without being a real junction. Here $(1,0)$ has three neighbors,
$(0,0)$, $(1,1)$ and $(2,1)$, but the curve does not branch:

```
     x: 0 1 2 3
y = 0   # # . .
y = 1   . # # .
y = 2   . . # #
```

### 8.3 The tracing algorithm {#section-8-3}

The algorithm visits pixels in <a id="term-scan-order"></a>**[scan order](#glossary-scan-order)**, the row-major order of
Section 1.2: top row first, each row from left to right. It tries the
neighbors of a pixel in the **offset order** E, S, W, N, SE, SW, NW, NE.

```
visited := all false
starts  := endpoints, then every edge pixel in scan order
for each start p not yet visited:
    stroke := [p];  mark p visited;  heading := none
    loop:
        C := unvisited 8-neighbors of the current pixel
        if C is empty: stop
        if heading is none: next := first element of C in offset order
        else:               next := the element of C that turns the least
        heading := next - current
        mark next visited;  append next to stroke;  current := next
    end join:   if the current pixel touches a visited pixel that is not
                one of this stroke's last three pixels, append the one
                that turns the least
    start join: if p touches a pixel of an earlier stroke, prepend the one
                that continues the stroke's first step backward the best
    keep stroke if its pixel count >= minLength
```

The joins are explained in Sections 8.4 and 8.5.

**Why start from endpoints.** If an open curve were traced from a pixel in
its middle, the walk would follow one half; the other half would later
become a separate stroke. Starting from an endpoint produces the whole curve
in one stroke. Closed curves have no endpoints, so they are picked up by the
second part of the start list.

**Least turn.** With heading $h$ (the previous step) and candidate step
$c$, the code computes the cosine of the angle between them:

$$
\cos\theta = \frac{h \cdot c}{\lVert h \rVert\, \lVert c \rVert},
$$

where $h \cdot c = h_x c_x + h_y c_y$ is the dot product and
$\lVert h \rVert = \sqrt{h_x^2 + h_y^2}$ is the length of $h$.

It takes the candidate with the **largest** cosine, the straightest
continuation. For heading east:

```
candidate step:   E     NE/SE    N/S    NW/SW     W
cosine:          1.0   0.707    0.0   -0.707   -1.0
```

Ties go to the candidate that comes first in the offset order. On the first
step, with no heading yet, the offset order applies, which tries the
4-neighbors (E, S, W, N) before the diagonals (SE, SW, NW, NE).

**Junctions.** At a junction, the walk continues along the straightest
branch. The other branches are left unvisited and become separate strokes
later, started from their own endpoints or from scan order.

### 8.4 Worked example: a T junction {#section-8-4}

```
     x: 0 1 2 3 4 5 6           neighbor counts N(p)
y = 0   # # # # # # #           1 2 3 3 3 2 1
y = 1   . . . # . . .           . . . 4 . . .
y = 2   . . . # . . .           . . . 1 . . .
```

The endpoints, in scan order, are $(0,0)$, $(6,0)$ and $(3,2)$.

1. Start at $(0,0)$. The only candidate is $(1,0)$, which sets heading E.
2. At $(2,0)$ the candidates are $(3,0)$ (E, cosine 1) and $(3,1)$ (SE,
   cosine 0.707): go E.
3. At $(3,0)$: $(4,0)$ (cosine 1) beats $(3,1)$ (S, cosine 0).
4. At $(4,0)$: $(5,0)$ beats $(3,1)$ (SW, cosine $-0.707$).
5. The walk ends at $(6,0)$. **Stroke A** = the 7 pixels of the top row.
6. $(6,0)$ is already visited, so the next start is $(3,2)$. It steps to
   $(3,1)$, where every neighbor is visited. The walk stops there.
7. **End join.** $(3,1)$ touches three pixels of stroke A: $(2,0)$, $(3,0)$
   and $(4,0)$. With heading N, $(3,0)$ turns the least (cosine 1), so it is
   appended. **Stroke B** = $[(3,2), (3,1), (3,0)]$.

Without the end join, stroke B would end at $(3,1)$, one pixel short of the
junction pixel $(3,0)$, and a small gap would separate the branch from the
main line when drawn.

**Start join.** A stroke can also begin next to an earlier stroke. This
happens when its pixels have no endpoint, for example a branch whose free
end bends into an "L" (Section 8.7). Bend the stem of the T at the bottom:

```
     x: 0 1 2 3 4 5 6
y = 0   # # # # # # #
y = 1   . . . # . . .
y = 2   . . . # # . .
```

$(4,2)$ has two neighbors, $(3,2)$ and $(3,1)$, so the stem has no endpoint.
Stroke A is the top row, as before. The next start in scan order is
$(3,1)$. The walk goes S to $(3,2)$, because S comes before SE in the offset
order, then E to $(4,2)$, and stops. The end join finds nothing, because the
only visited neighbors of $(4,2)$ are this stroke's own last three pixels.
The start join looks at the neighbors of $(3,1)$ in stroke A: $(2,0)$,
$(3,0)$ and $(4,0)$. Going backward from the first step means heading N,
and $(3,0)$ continues that exactly (cosine 1), so it is prepended.
**Stroke B** = $[(3,0), (3,1), (3,2), (4,2)]$.

The test `traceAttachesBranchesToJunctions` covers both joins.

### 8.5 Closed contours {#section-8-5}

A closed loop has no endpoints, so its trace starts at its first pixel in
scan order and walks around it. The walk stops when every neighbor is
visited, which happens next to the start. For the 10-pixel rectangle

```
####
#..#
####
```

the walk visits $(0,0), (1,0), (2,0), (3,0), (3,1), (3,2), (2,2), (1,2),
(0,2), (0,1)$. The end join then appends $(0,0)$: it is a neighbor of
$(0,1)$, it is not one of the last three pixels, and it continues the
heading N exactly. The stroke has 11 points and its outline is closed
(test `traceClosesLoops`).

The end join ignores the stroke's own last three pixels: the current pixel,
the previous one, and the one before that. The previous pixel is always a
neighbor of the current one. The one before it is also a neighbor whenever
the walk cuts a corner, as in $(0,0) \to (1,0) \to (1,1)$. Joining to either
would draw a step backward instead of closing anything. Any earlier pixel of
the same stroke can be joined, so a "P" or "6" shape traced from the free end
of its stem closes onto the stem (test `traceClosesLoopsOntoTheirOwnStem`).

### 8.6 Dropping short strokes {#section-8-6}

Strokes with fewer than `minStrokeLength` pixels are discarded. Short
strokes are mostly noise, texture (grass, hair, fabric) or leftovers from
junctions. They make the drawing look speckled, add data to the page and add
little information. The length is a **pixel count**, not a Euclidean length:
a diagonal step counts as 1. Joined pixels (Sections 8.4 and 8.5) are
counted too.

Discarded strokes are also left out of the distance transform (Chapter 11),
so the fill does not grow out of them.

### 8.7 Limitations {#section-8-7}

* **Joins attach to one pixel.** A stroke end that touches several traced
  pixels is joined to only one of them, the one that turns the least.
* **Endpoint test.** An open curve whose last pixel forms an "L" with the
  next two pixels, for example $(0,0), (1,0), (1,1), \dots$, has $N = 2$ at
  its end, so the end is not recognized as an endpoint. If neither end of a
  curve is recognized, the trace starts mid-curve and the curve can split
  into two strokes.
* **Skipped pixels.** When the heading is diagonal, the walk can step past
  a pixel at a staircase corner. The skipped pixel later forms a stroke of
  one to three pixels (the pixel and its joins), which `minStrokeLength`
  drops.

### In the code

[StrokeTracing.swift](../Sources/ImageProcessing/StrokeTracing.swift):

* `Stroke` is `[Point]`.
* `EdgeMap.traceStrokes(minLength:)` computes `endpoints` (edge pixels with
  `neighbors(of:).count == 1`) and loops over `endpoints + edgePixels`,
  skipping visited pixels.
* "Visited" is stored as `visitOrder`: -1 for untraced pixels, otherwise a
  counter that grows across strokes. It tells the joins whether a neighbor
  belongs to an earlier stroke (order below the stroke's `firstOrder`) or to
  one of the current stroke's last three pixels.
* The private `trace(from:firstOrder:visitOrder:)` implements the walk and
  the two joins. `offsets` lists the 4-neighbors before the diagonals.
  `straightest(_:from:heading:)` picks the candidate with the largest cosine,
  or the first candidate when there is no heading. `alignment(_:_:_:)`
  returns the cosine. `max(by:)` keeps the first of several equal maxima.

Tests: `traceStartsAtEndpoints`, `traceDropsShortStrokes`,
`traceClosesLoops`, `traceClosesLoopsOntoTheirOwnStem`,
`traceAttachesBranchesToJunctions`.

---

## 9. Polyline simplification: Ramer-Douglas-Peucker {#chapter-9}

### 9.1 The problem {#section-9-1}

A traced stroke has one point per pixel, and on a slanted line those points
form a staircase. Drawing every point:

* wastes space in the page data (two integers per point);
* draws the staircase, making lines look jagged;
* gives the animation many tiny segments to process.

<a id="term-polyline"></a>**Definition 9.1 ([polyline](#glossary-polyline)).** A polyline is a sequence of points joined by
straight segments. **Simplification** keeps a subset of the points that
still follows the original within a tolerance $\varepsilon$.

### 9.2 Point-to-segment distance {#section-9-2}

For a point $p$ and a segment from $a$ to $b$, project $p$ onto the line
through $a$ and $b$:

$$
t = \frac{(p - a) \cdot (b - a)}{\lVert b - a \rVert^2}, \qquad
t_c = \min(1, \max(0, t)), \qquad
d = \lVert p - (a + t_c\,(b - a)) \rVert .
$$

$t$ is the position of the projection along the segment (0 at $a$, 1 at
$b$). Clamping $t$ to $[0, 1]$ measures the distance to the **segment**
rather than to the infinite line. When $a = b$, the distance is simply
$\lVert p - a \rVert$.

The original Douglas-Peucker formulation measures the perpendicular distance
to the infinite line. The segment version used here behaves better when the
two ends of a stroke are close together, as on a nearly closed loop: the
infinite line through two nearby points can point in any direction.

### 9.3 The algorithm {#section-9-3}

**Ramer-Douglas-Peucker (RDP).** Given a polyline $P_0, \dots, P_{n-1}$ and
tolerance $\varepsilon$:

1. Keep $P_0$ and $P_{n-1}$.
2. Find the interior point $P_m$ farthest from the segment $P_0 P_{n-1}$.
3. If its distance is greater than $\varepsilon$, keep $P_m$ and repeat on
   $P_0 \dots P_m$ and $P_m \dots P_{n-1}$. Otherwise drop every interior
   point.

Guarantee: every dropped point lies within $\varepsilon$ of the segment
between the two kept points around it.

**Tolerance.** $\varepsilon$ is in pixels. A digitized straight line strays
up to about half a pixel from the ideal line, so a tolerance a little above
0.5 flattens the staircase while keeping real bends. The current value of
`simplifyTolerance` is 0.8.

**Example 9.2.** The staircase $(0,0), (1,0), (2,1), (3,1), (4,2), (5,2),
(6,3)$ approximates a line of slope 1/2. The distance from $(x, y)$ to the
segment from $(0,0)$ to $(6,3)$ is $\lvert 3x - 6y \rvert / \sqrt{45}$, which
is 0.447 for $(1,0), (3,1), (5,2)$ and 0 for the others.

* With $\varepsilon = 0.8$: the largest distance is $0.447 \le 0.8$, so the
  result is $(0,0), (6,3)$, a single straight segment.
* With $\varepsilon = 0.4$: the three points tie at $0.447 > 0.4$. The code
  replaces its farthest candidate only on a strictly larger distance, so the
  first of them, $(1,0)$, is kept. On the sub-range $(1,0) \dots (6,3)$, the
  largest distance is $2/\sqrt{34} = 0.343 \le 0.4$. The result is $(0,0),
  (1,0), (6,3)$: one staircase step survives as a visible kink.

### In the code

[Polyline.swift](../Sources/ImageProcessing/Polyline.swift):

* `Array<Point>.simplified(tolerance:)` runs RDP with an explicit stack of
  index ranges instead of recursion, records kept points in a `keep` array,
  and returns them in their original order. A point is kept only when its
  distance is strictly greater than the tolerance.
* The private `segmentDistance(_:_:_:)` implements Section 9.2.
* `Array<Point>.length` adds up the segment lengths using
  `Point.distance(to:)`.

The test `simplifyCollapsesStraightLines` checks both a straight line and a
corner. `PipelineStages` simplifies every traced stroke with
`AnimationOptions.simplifyTolerance`.

---

## 10. Stroke ordering {#chapter-10}

### 10.1 The problem {#section-10-1}

The strokes must be drawn in some order, and each can be drawn in either
direction. Between strokes, the pen "jumps" from the end of one stroke to
the start of the next. Short jumps make the drawing look like a single pen
moving continuously; long jumps make it look scattered.

Minimizing the total jump distance is a variant of the <a id="term-travelling-salesman-problem"></a>**[travelling salesman
problem (TSP)](#glossary-travelling-salesman-problem)**: visit every stroke once, choosing both the order and the
direction. The code does not search for the shortest order. It builds an
order with a simple rule that usually gives short jumps.

### 10.2 Greedy nearest neighbor {#section-10-2}

**Algorithm.**

1. Start with the longest stroke, in its traced direction. The pen is at
   its last point.
2. Among the remaining strokes, find the endpoint (start *or* end) closest
   to the pen.
3. If the closest endpoint is a stroke's **end**, reverse that stroke so it
   starts there.
4. Append it, move the pen to its last point, and repeat.

**Quality.** Nearest neighbor is a classic TSP heuristic. In the worst case
its tour can be a factor $\Theta(\log n)$ longer than optimal (Rosenkrantz,
Stearns and Lewis, 1977). On typical inputs it is usually within about 25%
of optimal. Local improvement methods such as 2-opt can shorten the result
further.

**Remark.** The player does not animate the jumps. The pen moves instantly
to the next stroke, and drawing time depends only on stroke length (Section
12.5). The ordering therefore affects how continuous the drawing *looks*,
not how long it takes.

### 10.3 Longest first {#section-10-3}

The alternative sorts strokes by length, longest first, in their traced
direction. The main outlines appear first and the details later, but the
pen jumps around the image.

In both modes, length means the length of the **simplified** polyline,
because ordering runs after simplification.

### In the code

[StrokeOrdering.swift](../Sources/ImageProcessing/StrokeOrdering.swift):

* `StrokeOrder` has the cases `.nearest` and `.longest`, and
  `Array<Stroke>.ordered(by:)` dispatches between them.
* `.longest` sorts by `length` in descending order.
* `.nearest` calls the private `orderedByNearestEndpoint()`. It removes a
  chosen stroke from `remaining` by swapping it with the last element, which
  changes the order in which later candidates are scanned.

The test `nearestOrderReversesStrokesToShortenPenTravel` covers both modes.
`AnimationOptions.strokeOrder` selects the mode (currently `.nearest`).

---

## 11. The distance transform {#chapter-11}

### 11.1 Definition and purpose {#section-11-1}

**Definition 11.1.** Given a set $E$ of pixels (here, the pixels of the
traced strokes), the <a id="term-distance-transform"></a>**[distance transform](#glossary-distance-transform)** assigns to every pixel $p$ the
distance to the nearest pixel of $E$:

$$
D(p) = \min_{q \in E} \lVert p - q \rVert .
$$

The fill animation reveals pixels in order of $D$. Pixels on the strokes
appear first, and the image then grows outward from the lines.

### 11.2 Why exact Euclidean distance {#section-11-2}

The distance can be measured in several ways. For an offset $(\Delta x,
\Delta y)$:

| Metric                    | Formula                                              | Offset (4, 4) | Offset (5, 1) | Shape of a growing front |
|-----------------------|-----------------------------------|-------------|-------------|----------------|
| Manhattan ($L_1$)         | $\lvert\Delta x\rvert + \lvert\Delta y\rvert$        | 8             | 6             | diamond                  |
| Chessboard ($L_\infty$)   | $\max(\lvert\Delta x\rvert, \lvert\Delta y\rvert)$   | 4             | 5             | square                   |
| <a id="term-chamfer-distance"></a>[Chamfer 3-4](#glossary-chamfer-distance) | axis step 3, diagonal step 4, divided by 3           | 5.33          | 5.33          | octagon                  |
| Euclidean                 | $\sqrt{\Delta x^2 + \Delta y^2}$                     | 5.66          | 5.10          | circle                   |

Two passes over the image are enough to compute Manhattan and chessboard
distances. Chamfer distances approximate Euclidean distance with
weighted steps. But all three produce **visibly polygonal fronts**: a fill
growing from a single point would expand as a diamond, square or octagon.
The exact Euclidean transform produces round fronts, and along a curve, true
offset curves. Since the fill front is exactly what the viewer watches,
exactness matters here.

### 11.3 Separating rows and columns {#section-11-3}

Write $f(q) = 0$ for $q \in E$ and $f(q) = \infty$ otherwise. Then

$$
D^2(x, y) = \min_{x', y'} \left[ (x - x')^2 + (y - y')^2 + f(x', y') \right].
$$

A minimum over all pairs $(x', y')$ can be taken in two stages: for each
$x'$ find the best $y'$, then pick the best $x'$. The term $(x - x')^2$ does
not depend on $y'$, so it moves out of the inner minimum:

$$
D^2(x, y) = \min_{x'} \left[ (x - x')^2 + \underbrace{\min_{y'} \left( (y - y')^2 + f(x', y') \right)}_{C(x',\, y) \text{ (column pass)}} \right].
$$

1. **Column pass.** For each column $x'$, compute $C(x', y)$, the squared
   vertical distance to the nearest point of $E$ in that column.
2. **Row pass.** For each row $y$, compute $\min_{x'} [(x - x')^2 + C(x',
   y)]$.

This is **exact**, not an approximation: nothing was assumed beyond
rearranging a minimum over two variables. It works for the *squared*
distance because the square root of a sum does not split this way. The
square root is monotonic, so it can be taken at the very end.

**Example 11.2.** On a 5x4 grid with $E$ = the pixels $(1, 0)$ and $(4, 3)$,
using F for "far" (no point of $E$ in that column):

```
column pass C              row pass D^2               D
F  0  F  F  9              1  0  1  4  9              1.00 0.00 1.00 2.00 3.00
F  1  F  F  4              2  1  2  5  4              1.41 1.00 1.41 2.24 2.00
F  4  F  F  1              5  4  5  2  1              2.24 2.00 2.24 1.41 1.00
F  9  F  F  0             10  9  4  1  0              3.16 3.00 2.00 1.00 0.00
```

For example, $D^2(3, 1) = \min(4 + 1,\ 1 + 4) = 5$: both points of $E$ are
$\sqrt5$ away.

### 11.4 The 1D problem: lower envelope of parabolas {#section-11-4}

Both passes solve the same 1D problem. Given samples $f(0), \dots, f(n-1)$,
compute

$$
D_f(x) = \min_{p} \left[ (x - p)^2 + f(p) \right] \quad \text{for every } x .
$$

**Geometric view.** Each $p$ contributes an upward parabola with its vertex
at $(p, f(p))$. All the parabolas have the same shape, and $D_f$ is their
<a id="term-lower-envelope"></a>**[lower envelope](#glossary-lower-envelope)**, the pointwise minimum. Felzenszwalb and Huttenlocher compute the envelope
by scanning the parabolas once, from left to right.

**Intersection of two parabolas.** The parabolas with vertices at $p$ and
$q$ (with $p < q$) cross at exactly one point: in the equation below, the
$s^2$ terms cancel, which leaves a linear equation in $s$.

$$
(s - q)^2 + f(q) = (s - p)^2 + f(p)
\quad \Longrightarrow \quad
s = \frac{\left( f(q) + q^2 \right) - \left( f(p) + p^2 \right)}{2q - 2p}.
$$

To the right of $s$, the parabola from $q$ is lower.

**Algorithm.** Keep a stack of the parabolas that appear in the envelope,
`v[0..k]`, and the positions `z[i]` where parabola `v[i]` takes over from
`v[i-1]`. Set `z[0]` to $-\infty$, and use $+\infty$ as the end marker.

```
k = 0;  v[0] = 0;  z[0] = -inf;  z[1] = +inf
for q in 1 ..< n:
    loop:
        s = intersection(v[k], q)
        if s > z[k]: break
        k = k - 1                  # v[k] is hidden: pop it
    k = k + 1;  v[k] = q;  z[k] = s;  z[k+1] = +inf

k = 0
for x in 0 ..< n:
    while z[k+1] < x: k = k + 1
    D[x] = (x - v[k])^2 + f(v[k])
```

**Why popping is correct.** Parabola `v[k]` is the lowest only from `z[k]`
onward. If the new parabola $q$ is already lower from $s \le$ `z[k]` onward,
`v[k]` is never the lowest anywhere, so it can be removed.

**Example 11.3.** A row-pass input $f = (4, F, 1, 9, F, 0)$, where F is the
large "far" value. It says: the nearest edge in column 0 is 2 rows away,
columns 1 and 4 contain no edge, column 2 has one 1 row away, column 3 has
one 3 rows away, and column 5 has an edge in this row.

| $q$ | $f(q)$ | Computation                                                                       | Stack after (vertex : start)  |
|-----|--------|------------------------------------------------------|---------------------------------|
| 0   | 4      | initialize                                                                        | 0 : $-\infty$                 |
| 1   | F      | $s(0,1) \approx F/2 > -\infty$, push                                              | 0 : $-\infty$, 1 : $F/2$      |
| 2   | 1      | $s(1,2) \approx -F/2 \le F/2$, pop 1. $s(0,2) = (5 - 4)/4 = 0.25$, push     | 0 : $-\infty$, 2 : 0.25       |
| 3   | 9      | $s(2,3) = (18 - 5)/2 = 6.5 > 0.25$, push                                    | ..., 2 : 0.25, 3 : 6.5        |
| 4   | F      | $s(3,4) \approx F/2 > 6.5$, push                                                  | ..., 3 : 6.5, 4 : $F/2$       |
| 5   | 0      | pop 4 ($s \approx -F/2$). $s(3,5) = (25 - 18)/4 = 1.75 \le 6.5$, pop 3. $s(2,5) = (25 - 5)/6 = 3.33 > 0.25$, push | 0 : $-\infty$, 2 : 0.25, 5 : 3.33 |

The envelope is parabola 0 up to 0.25, parabola 2 from 0.25 to 3.33, and
parabola 5 after that. Evaluating at each $x$:

| $x$                | 0   | 1          | 2   | 3          | 4   | 5   |
|:-------------------|:---:|:----------:|:---:|:----------:|:---:|:---:|
| winning vertex     | 0   | 2          | 2   | 2          | 5   | 5   |
| $D^2$              | 4   | 2          | 1   | 2          | 1   | 0   |
| $D$                | 2   | 1.414      | 1   | 1.414      | 1   | 0   |

![The parabolas of Example 11.3 and their lower envelope.](images/parabola-envelope.svg){alt="Parabolas
for the vertices (0, 4), (2, 1), (3, 9) and (5, 0), drawn thin and gray for x
from -0.5 to 5.5. Their lower envelope is drawn thick and blue: parabola 0 up
to x = 0.25, parabola 2 from 0.25 to 3.33, and parabola 5 after that, with
dashed vertical lines at 0.25 and 3.33. Dots at x = 0 to 5 mark the squared
distances 4, 2, 1, 2, 1 and 0. Parabola 3 is never the lowest."}

Pixel 1's own column has no edge, yet it gets $\sqrt2$: the edge seen by
column 2 lies one column over and one row up or down, a diagonal neighbor.
Pixel 3's own column has an edge 3 rows away, but the diagonal route via
column 2 is shorter. Parabola 3 was pushed and later popped, because it is
never the lowest. A brute-force check of
$\min_p [(x - p)^2 + f(p)]$ gives the same values.

### 11.5 The "far" value {#section-11-5}

The code marks non-edge pixels with $10^{20}$ instead of $\infty$. With true
infinities, the intersection formula would compute $(\infty + q^2) - (\infty
+ v^2)$, which is NaN (not a number). Every comparison with NaN is false, so
the popping loop would never stop and the index would go negative. $10^{20}$
is far larger than any real squared distance, so far parabolas never win
inside the image. Because every column that contains an edge yields finite
values in every row, each row in the second pass has at least one finite
entry, and all final distances are exact.

### In the code

[DistanceTransform.swift](../Sources/ImageProcessing/DistanceTransform.swift):

* `EdgeMap.distanceTransform()` returns all `.infinity` when there are no
  edge pixels. Otherwise it sets `squared` to 0 or `far`, runs
  `squaredDistance1D` on every column and then every row, and takes square
  roots.
* The private `squaredDistance1D(_:)` is the algorithm of Section 11.4:
  `vertices` is `v` and `boundaries` is `z`.

The tests `distanceTransformIsEuclidean` and
`distanceTransformWithoutEdgesIsInfinite` cover both cases.

`PipelineStages` builds the mask with `EdgeMap(width:height:strokes:)` from
the **traced** strokes: not from every edge pixel, and not from the
simplified polylines. The fill thus grows only from lines that are actually
drawn, and dropped short strokes do not seed it.

### Check your understanding

1. Let $E = \{(0, 0)\}$. Compute $D(2, 1)$ with the column pass and the row
   pass.
2. Why do the two passes compute the squared distance and take the square
   root only at the end?

<details>
<summary>Answers</summary>

1. Column pass: $C(0, 1) = 1$, and the other columns are F. Row pass:
   $D^2(2, 1) = (2 - 0)^2 + C(0, 1) = 5$, so $D = \sqrt5 \approx 2.24$.
2. The minimum splits into two passes only because $(x - x')^2$ can move
   out of the inner minimum (Section 11.3). The square root of a sum cannot
   be split this way. The square root is monotonic, so taking it last gives
   the same nearest point.

</details>

---

## 12. Reveal levels and the browser animation {#chapter-12}

### 12.1 From distance to reveal level {#section-12-1}

`PipelineStages` turns each pixel's distance into one byte:

$$
\text{level}(p) = \operatorname{round}\left( 255 \cdot \frac{D(p)}{D_{\max}} \right),
\qquad D_{\max} = \max_p D(p).
$$

* Level 0 holds the stroke pixels (and any pixel with $D < D_{\max}/510$).
* Level 255 holds the pixels farthest from any stroke.
* Each level covers a band of distances $D_{\max}/255$ pixels wide. If
  $D_{\max} < 255$, each level is narrower than a pixel. If $D_{\max} >
  255$, several rings of pixels share a level.
* One byte per pixel keeps the page data small. It is sent as base64.

If there are no traced strokes, $D$ is infinite everywhere. In that case
every level is 0, and because the player shows all level-0 pixels at once
(Section 12.4), the whole image appears in one frame when the pixel pass
starts.

### 12.2 Ordering pixels: counting sort {#section-12-2}

The player needs pixel indices sorted by level. With only 256 possible keys,
a <a id="term-counting-sort"></a>**[counting sort](#glossary-counting-sort)** orders the pixels without comparing them with
each other:

1. Count the pixels at each level.
2. Prefix-sum the counts: `bucketStart[l]` becomes the number of pixels
   with level below $l$, which is where level $l$ starts in the output.
3. Copy `bucketStart` into `next`. Scan the pixels in index order: place
   pixel $i$ at position `next[level[i]]`, then add 1 to that entry.

**Example 12.1.** With levels $(2, 0, 1, 0, 2, 1, 0, 2)$ for pixels 0 to 7,
the counts are (3, 2, 3), so the buckets start at 0, 3 and 5, and the output
is $(1, 3, 6 \mid 2, 5 \mid 0, 4, 7)$.

The sort is **stable**: within a level, pixels stay in scan order (top to
bottom, left to right).

### 12.3 Shuffling within a level {#section-12-3}

In scan order, each band would fill in from top to bottom like a wiper.
Shuffling each bucket independently makes every band **dissolve in** evenly
instead, while bands still appear in order of distance.

The shuffle is <a id="term-fisher-yates-shuffle"></a>**[Fisher-Yates](#glossary-fisher-yates-shuffle)** (Durstenfeld's version). For $i$ from the
end of the bucket down to its second element, swap element $i$ with an
element chosen uniformly from the bucket's start up to and including $i$.
Every permutation is equally likely.

### 12.4 Fill timing {#section-12-4}

The pixel pass lasts a fixed time $T$ (the "Pixel pass" field; currently
6 s). The level-0 pixels, which lie under the strokes, appear at once when
the pass starts. After that, each animation frame reveals the next slice of
the sorted order, so pixels appear at a **constant rate** of $(N - N_0)/T$
pixels per unit time, where $N_0$ is the number of level-0 pixels.

The distance front, however, does not move at constant speed. Near the
strokes, the band of pixels between distances $d$ and $d + \Delta$ has area
of about $2 L \Delta$, where $L$ is the total stroke length: one band on
each side of every stroke. The front therefore advances at about
$(N - N_0) / (2 L T)$ pixels per unit time. As bands from neighboring strokes meet and the
remaining regions shrink, each level holds fewer pixels, and the front
speeds up. Images with many strokes fill their surroundings slowly at
first. Large empty areas fill quickly at the end.

The stroke layer stays opaque for the first 60% of the pixel pass, then
fades out linearly: its opacity is $\min(1, (1 - t)/0.4)$ at progress $t$.

### 12.5 Constant pen speed {#section-12-5}

The edge pass lasts a fixed time (the "Edge pass" field; currently 8 s). To
make the pen move at constant speed, progress is measured in <a id="term-arc-length"></a>**[arc
length](#glossary-arc-length)**, the distance along the strokes, rather than in points or strokes.

1. For each stroke with points $P_0, \dots, P_m$, compute the cumulative
   lengths $\ell_0 = 0$ and $\ell_j = \ell_{j-1} + \lVert P_j - P_{j-1}
   \rVert$. The stroke's length is $\ell_m$.
2. Give each stroke a global start offset: the sum of the lengths of all
   earlier strokes. The total length $\Lambda$ is the sum of all stroke
   lengths. Jumps between strokes are not counted.
3. At progress $t \in [0, 1]$, the pen has traveled $t\Lambda$. Each frame
   draws the part of the drawing between the previous frame's distance and
   the current one.
4. Inside a segment $[\ell_{j-1}, \ell_j]$, a distance $a$ maps to the point
   $P_{j-1} + u\,(P_j - P_{j-1})$ with $u = (a - \ell_{j-1}) / (\ell_j -
   \ell_{j-1})$.

**Example 12.2.** A stroke $(0,0), (3,4), (3,10)$ has cumulative lengths
$(0, 5, 11)$. Pen distance 8 falls in the second segment at $u = (8 - 5)/6 =
0.5$, which is the point $(3, 7)$.

The pen speed is $\Lambda$ divided by the edge-pass duration, so a detailed
drawing moves faster than a sparse one in the same time. Each frame's piece
starts with `moveTo` and continues with `lineTo`, and round line caps hide
the joins between frames. The line width is
$\max(1, \min(W, H)/400)$ pixels. Every coordinate gets $+0.5$ so that the
line passes through pixel centers (Section 1.3).

A pause separates the two passes (currently 400 ms).

### 12.6 What the fill shows {#section-12-6}

The revealed colors come from the embedded JPEG (currently quality 0.9), not
from the exact decoded bytes, so they carry slight compression artifacts.
The JPEG is embedded as a data URL so that the browser lets the page read
its pixels back even when it is opened from `file://`.

### In the code

* [AnimationPlan.swift](../Sources/ImageProcessing/AnimationPlan.swift):
  `revealLevels` is computed as
  `UInt8(($0 / farthest * 255).rounded())`. It falls back to all zeros when
  `farthest` is not finite or not positive.
* [SiteWriter.swift](../Sources/ImageAnimationCLI/SiteWriter.swift) writes
  `data.js` containing the size, the JPEG data URL, the strokes flattened as
  `[x0, y0, x1, y1, ...]`, and the base64 reveal levels.
* [player.js](../Sources/ImageAnimationCLI/Web/player.js):
  * `measureStrokes` computes the cumulative `offsets`, `start` and
    `length`;
  * `drawStrokes` and `traceRange` draw the pen range of each frame;
  * `sortByLevel` is the counting sort, and also returns the number of
    level-0 pixels; `shuffle` is the Fisher-Yates shuffle;
  * `copyPixels` copies revealed pixels from the decoded JPEG into the
    frame;
  * `animate` calls a step function with the previous and current progress
    on every frame;
  * `play` runs the edge pass, the pause, and the pixel pass with the fade.

---

## 13. Tuning the parameters {#chapter-13}

`AnimationOptions` in
[AnimationPlan.swift](../Sources/ImageProcessing/AnimationPlan.swift) holds
the processing parameters. Defaults may change; the values below are the
current ones.

| Field (CLI flag)                                    | Raising it                                                                                                                       | Lowering it                                                                                                                   |
|----------------------------|------------------------------------|------------------------------------|
| `blurSigma` (`--blur`), currently 2                 | Fewer, smoother, rounder strokes. Fine texture and small details disappear, edges bulge out at corners, nearby edges merge, edges move slightly. | More detail and more noise: texture, grain and JPEG artifacts become strokes. Below about 1 the blur barely works; at 0 or below it is skipped. |
| `edgeThreshold` (`--threshold`), currently 0.08     | Only the strongest edges survive. Outlines break into fragments where their contrast dips. At 1 or above: no edges.                 | Weaker edges appear, including shading and noise. At 0 or below: every sign change, a dense tangle in smooth areas.          |
| `minStrokeLength` (`--min-stroke`), currently 12    | Only long strokes remain: a cleaner, sparser drawing. Small closed features (eyes, letters) can vanish, and they no longer seed the fill. | More speckle and short fragments. At 1, single pixels are kept. An isolated pixel draws nothing (zero length) but still seeds the fill; a pixel next to a traced pixel is joined to it and draws a short segment.    |
| `simplifyTolerance` (no CLI flag), currently 0.8    | Fewer points, smaller `data.js`, more polygonal strokes that cut corners.                                                         | Strokes follow the pixel staircase and look jagged. At 0, only exactly collinear points are removed. The fill is unaffected either way. |
| `strokeOrder` (`--order`), currently `nearest`      | `nearest`: the drawing travels like one pen, each stroke starting near where the last one ended.                                  | `longest`: main outlines first, then details; the pen jumps around the image.                                                  |

Related settings outside `AnimationOptions`:

* **`--max-size`** (currently 800). Every pixel-based parameter is measured
  in pixels of the downscaled image (Section 1.6). Doubling the size while
  keeping `blurSigma` fixed is like halving the blur relative to the image
  content, so expect more detail and more noise. It also enlarges the
  page.
* **Edge pass and Pixel pass** (fields on the web page). They set the
  durations; the pen speed and fill rate follow from them.

**Common adjustments.**

* *The drawing is too busy.* Raise `blurSigma` first, which removes noise
  at its source. Then raise `minStrokeLength` to remove fragments. Then
  raise `edgeThreshold`.
* *Important outlines are missing while one very strong edge is drawn.*
  $J_{\max}$ comes from that edge (Section 7.8). Lower `edgeThreshold`.
* *Outlines are broken into dashes.* Lower `edgeThreshold`, or raise
  `blurSigma` so that contrast varies more smoothly along each contour.
* *Strokes look jagged.* Raise `simplifyTolerance` a little.
* *Strokes look like polygons.* Lower `simplifyTolerance`.
* *Thin dark lines appear doubled.* This is inherent to the method (Section
  7.3). The two strokes lie about $\sigma$ on each side of the line, so a
  larger `blurSigma` moves them apart instead of merging them. A larger
  `blurSigma` or `edgeThreshold` can remove both strokes: the blur averages a
  thin line into its background, which weakens its response relative to
  broad edges.

---

## 14. Glossary {#chapter-14}

* <a id="glossary-alpha"></a>**[Alpha](#term-alpha).** The opacity channel: 0 is transparent, 1 (or 255) is opaque.
* <a id="glossary-aliasing"></a>**[Aliasing](#term-aliasing).** False patterns created when a signal is sampled too coarsely
  without low-pass filtering first.
* <a id="glossary-arc-length"></a>**[Arc length](#term-arc-length).** Distance measured along a curve.
* <a id="glossary-band-pass-filter"></a>**[Band-pass filter](#term-band-pass-filter).** A filter that keeps a middle range of frequencies
  and suppresses both lower and higher ones. The LoG is one.
* <a id="glossary-chamfer-distance"></a>**[Chamfer distance](#term-chamfer-distance).** An approximation of Euclidean distance that uses
  weighted axis and diagonal steps.
* <a id="glossary-channel"></a>**[Channel](#term-channel).** One of the numbers stored per pixel (R, G, B, A, or gray).
* <a id="glossary-clamping"></a>**[Clamping (border)](#term-clamping).** Reading the nearest in-image pixel when a
  coordinate falls outside the image.
* <a id="glossary-connected-component"></a>**[Connected component](#term-connected-component).** A maximal set of pixels in which every pair is
  joined by a path of neighboring pixels from the set.
* <a id="glossary-convolution"></a>**[Convolution](#term-convolution).** A weighted sum of a neighborhood, with weights given by a
  kernel and applied at every pixel.
* <a id="glossary-counting-sort"></a>**[Counting sort](#term-counting-sort).** A sort for small integer keys, which
  counts each key and computes bucket offsets.
* <a id="glossary-decoder"></a>**[Decoder](#term-decoder).** Software that reads an
  encoded image file (JPEG, PNG, HEIC, ...) and reconstructs its pixel array.
* <a id="glossary-distance-transform"></a>**[Distance transform](#term-distance-transform).** An image whose value at each pixel is the distance
  to the nearest pixel of a given set.
* <a id="glossary-edge"></a>**[Edge](#term-edge).** A curve across which brightness changes abruptly.
* <a id="glossary-endpoint"></a>**[Endpoint](#term-endpoint).** An edge pixel with exactly one edge neighbor.
* <a id="glossary-fisher-yates-shuffle"></a>**[Fisher-Yates shuffle](#term-fisher-yates-shuffle).** An algorithm that produces a
  uniformly random permutation.
* <a id="glossary-frequency"></a>**[Frequency](#term-frequency) ($\omega$).** How fast a wave $\cos(\omega x)$ oscillates, in
  radians per pixel. The wave repeats every $2\pi/\omega$ pixels.
* <a id="glossary-frequency-response"></a>**[Frequency response](#term-frequency-response).** How much a filter scales a sinusoid of each
  frequency.
* <a id="glossary-gamma-encoding"></a>**[Gamma encoding](#term-gamma-encoding).** A nonlinear transfer function that spends more codes
  on dark tones; sRGB's is close to a power of 2.2.
* <a id="glossary-gaussian"></a>**[Gaussian](#term-gaussian).** The bell-shaped function $e^{-x^2/(2\sigma^2)}$, scaled so that
  the area under it is 1.
* <a id="glossary-gaussian-kernel"></a>**[Gaussian kernel](#term-gaussian-kernel).** A kernel whose weights are samples of the
  Gaussian, cut off at radius $\lceil 3\sigma \rceil$ and scaled to add up to
  1. It is the standard smoothing kernel.
* <a id="glossary-gradient"></a>**[Gradient](#term-gradient).** The vector of first partial derivatives. It points toward
  increasing brightness.
* <a id="glossary-isoluminant"></a>**[Isoluminant](#term-isoluminant).** Having equal brightness but different hue.
* <a id="glossary-isotropic"></a>**[Isotropic](#term-isotropic).** Responding the same way in every direction.
* <a id="glossary-junction"></a>**[Junction](#term-junction).** An edge pixel where three or more branches meet.
* <a id="glossary-kernel"></a>**[Kernel](#term-kernel).** The small weight array used in a convolution.
* <a id="glossary-laplacian"></a>**[Laplacian](#term-laplacian).** $\nabla^2 f = f_{xx} + f_{yy}$, the sum of second
  derivatives.
* <a id="glossary-laplacian-of-gaussian"></a>**[Laplacian of Gaussian (LoG)](#term-laplacian-of-gaussian).** The kernel that does a Gaussian blur
  and the Laplacian in one convolution. Its continuous form is
  $\nabla^2 G_\sigma$.
* <a id="glossary-linear-light"></a>**[Linear light](#term-linear-light).** A value
  proportional to the physical intensity of light, so doubling it doubles the
  light. Stored sRGB values are a gamma-encoded form of it.
* <a id="glossary-lower-envelope"></a>**[Lower envelope](#term-lower-envelope).** The pointwise minimum of a family of functions.
* <a id="glossary-low-pass-filter"></a>**[Low-pass filter](#term-low-pass-filter).** A filter that keeps low frequencies and removes
  high ones; an average of neighboring pixels is one.
* <a id="glossary-luma"></a>**[Luma](#term-luma).** A weighted sum of gamma-encoded R, G and B.
* <a id="glossary-luminance"></a>**[Luminance](#term-luminance).** A weighted sum of linear-light R, G and B that matches the
  eye's sensitivity.
* <a id="glossary-nyquist-frequency"></a>**[Nyquist frequency](#term-nyquist-frequency).** The highest frequency a grid can represent: half a
  cycle per sample, $\omega = \pi$.
* <a id="glossary-polyline"></a>**[Polyline](#term-polyline).** A sequence of points joined by straight segments.
* <a id="glossary-premultiplied-alpha"></a>**[Premultiplied alpha](#term-premultiplied-alpha).** Storing color channels already multiplied by
  alpha.
* <a id="glossary-response"></a>**[Response](#term-response) ($R$).** The value of the Laplacian-of-Gaussian image at a
  pixel: positive on the dark side of an edge, negative on the bright side.
* <a id="glossary-row-major-order"></a>**[Row-major order](#term-row-major-order).** Storing a 2D grid row by row.
* <a id="glossary-scan-order"></a>**[Scan order](#term-scan-order).** Visiting pixels in row-major order: top row
  first, each row from left to right.
* <a id="glossary-separable-kernel"></a>**[Separable kernel](#term-separable-kernel).** A 2D kernel that is the product of two 1D kernels,
  so it can be applied as two 1D passes.
* <a id="glossary-sigma"></a>**[Sigma](#term-sigma) ($\sigma$).** The standard deviation of the Gaussian, in pixels.
  It sets the scale of the detector.
* <a id="glossary-srgb"></a>**[sRGB](#term-srgb).** The standard color space of the web: Rec. 709 primaries, D65
  white, and a gamma-like transfer function.
* <a id="glossary-stroke"></a>**[Stroke](#term-stroke).** In this package, a sequence of points drawn as one continuous
  pen line.
* <a id="glossary-tap"></a>**[Tap](#term-tap).** One weight of a 1D kernel. A kernel of radius $r$ has
  $2r + 1$ taps.
* <a id="glossary-travelling-salesman-problem"></a>**[Travelling salesman problem (TSP)](#term-travelling-salesman-problem).** Finding the shortest tour that
  visits every point.
* <a id="glossary-zero-crossing"></a>**[Zero crossing](#term-zero-crossing).** A place where a signed function changes sign. On a
  grid, a pair of neighboring samples with opposite signs.

---

## 15. References {#chapter-15}

* D. Marr and E. Hildreth, "Theory of Edge Detection," *Proceedings of the
  Royal Society of London, Series B*, 207(1167):187-217, 1980.
* P. F. Felzenszwalb and D. P. Huttenlocher, "Distance Transforms of Sampled
  Functions," *Theory of Computing*, 8(19):415-428, 2012.
* D. H. Douglas and T. K. Peucker, "Algorithms for the Reduction of the
  Number of Points Required to Represent a Digitized Line or its Caricature,"
  *The Canadian Cartographer*, 10(2):112-122, 1973.
* U. Ramer, "An Iterative Procedure for the Polygonal Approximation of Plane
  Curves," *Computer Graphics and Image Processing*, 1(3):244-256, 1972.
* R. C. Gonzalez and R. E. Woods, *Digital Image Processing*, 4th ed.,
  Pearson, 2018. Chapter 3 covers spatial filtering and the Laplacian
  kernels; Chapter 10 covers edge detection and Marr-Hildreth.
* T. Porter and T. Duff, "Compositing Digital Images," *Computer Graphics
  (SIGGRAPH '84)*, 18(3):253-259, 1984.
* D. J. Rosenkrantz, R. E. Stearns and P. M. Lewis, "An Analysis of Several
  Heuristics for the Traveling Salesman Problem," *SIAM Journal on
  Computing*, 6(3):563-581, 1977.
* R. Durstenfeld, "Algorithm 235: Random Permutation," *Communications of
  the ACM*, 7(7):420, 1964.
* ITU-R Recommendation BT.601, *Studio Encoding Parameters of Digital
  Television for Standard 4:3 and Wide-Screen 16:9 Aspect Ratios*.
* ITU-R Recommendation BT.709, *Parameter Values for the HDTV Standards for
  Production and International Programme Exchange*.
* IEC 61966-2-1:1999, *Multimedia Systems and Equipment - Colour Measurement
  and Management - Part 2-1: Default RGB Colour Space - sRGB*.
