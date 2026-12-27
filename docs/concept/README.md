# Rebuilding the YeeX concept illustration

From the root of YeeX run

```sh
./Scripts/build-concept.py
```

The [builder](../../Scripts/build-concept.py) writes the [self-contained SVG](../yeex-concept.svg) and the [README WebP](../yeex-concept.webp). Either output can be missing. Edit the sources below and rebuild to keep both files in sync.

The build uses Python 3.9 or later with the standard library, `rsvg-convert` and ImageMagick 7 with WebP support. On macOS, install missing dependencies with `brew install python librsvg imagemagick`. The artwork builds offline without fonts, model access or an app build.

## Source files

| To change | Edit |
| --- | --- |
| Composition, crops, lighting, viewer and connector outlines | [layout.svg.in](layout.svg.in) |
| Shuffle arrows and their shadows | [shuffle.svg](shuffle.svg) |
| Labels, cable path, socket spacing and pin geometry | [build-concept.py](../../Scripts/build-concept.py) |
| Handwritten letters | [glyphs.json](glyphs.json), with advance width and SVG path for each character in a 20-unit cap height |
| Five miniature objects | [models.png](models.png), a 1254 × 840 sheet with 418 × 418 cells and four pixels of bottom padding |
| Coconut and straw | The builder reads the foreground groups from the app’s [YeeXIcon.svg](../../Resources/YeeXIcon.svg). Adjust their size and position in the layout’s `drink` group. |

The [drawing guide](models-guide.svg) preserves the five original sketches used for the miniatures. ImageGen supplied their surface detail and shading. The PNG stores the approved pixels for repeatable builds. Editing the guide alone has no effect on the output. To replace a miniature, update its cell in the PNG and retain the sheet dimensions. The top row contains the keys, folder and trackpad. The calendar and A–Z occupy the first two cells of the bottom row.

The layout uses Python format fields for the sheet, arrow group, coconut, lettering, plug pins, socket holes and cable. Both pins and all three sides of the socket triangle use the same pitch. One curve controls all eight strokes that give the cable its shape.

## Verify the exports

```sh
./Scripts/build-concept.py --check
```

This renders to a temporary directory and exits with a nonzero status if either export is missing or differs byte for byte. The original build used librsvg 2.63.5 and ImageMagick 7.1.2-10. Renderer or WebP encoder versions can affect the bytes. The SVG renders at 2160 × 3026. The WebP is 1728 × 2421 at quality 93.
