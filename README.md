# FilmPhysics

A native iPhone camera and darkroom that **develops** photos on a simulated film emulsion instead of applying a filter. Grain and halation come out of the same physically motivated model: crystals, dye clouds, light reflected from the film base, a negative with an orange mask, and a scan.

Everything runs on the device (Metal). No account, no cloud, no analytics, no tracking.

## Features

- **Camera**: Apple ProRAW Max at the full 48 MP sensor resolution by default (8064×6048 on the Pro main camera); Bayer RAW (DNG, 12 MP binned) or ProRAW 12 MP as alternatives, HEIF fallback with a clear label. Tap to focus/meter, hold to lock AE/AF, EV dial, manual ISO + shutter mode, Camera Control (exposure bias + zoom) on supported iPhones.
- **Import** RAW / DNG / ProRAW / JPEG / HEIF from Photos or Files. The original is stored unchanged.
- **Full-resolution development**: by default every frame is developed at its original size, so a 48 MP capture gives a 48 MP film scan (about 4× the time of 12 MP). Settings → Development resolution can cap it at 6048/4032/3072/2048 px. The app requests the increased memory limit, because one 48 MP half-float texture alone is about 390 MB.
- **Development queue**: serial and persisted. It shows progress, estimated time, pause/resume/cancel and *Fast develop*. It survives app restarts, pauses in the background and at a critical thermal state, and slows down when the iPhone runs hot.
- **Light table**: grid with stock/status filters and status badges.
- **Frame detail**: developed / compare slider / negative view, hold to see the original, EXIF, development time, thermal history, versions.
- **Exposure & Scan**: push/pull, white balance 2000–7500 K (3200/5500 presets), scan exposure/contrast/black/white point/saturation, back-reflection (remjet) and crystal size. Every change creates a new version; the original stays untouched.
- **Grain Microscope**: Photo/Grain, pinch and pan up to 1200×, scale bar in µm (36×24 mm film), full-frame minimap, Top/Side/3D/Orbit, All/Red/Green/Blue layers, show negative, show unexposed crystals. Dye clouds are regenerated from the crystal seed and the stored exposure map, so zooming re-renders the structure instead of scaling pixels.
- **Export**: JPEG (Display P3), 16-bit TIFF (re-rendered with the same seed), original RAW, save to Photos. Developed files carry no location data.
- **Statistics**: photos, attempts, active development time, time per thermal state, and average full development time per thermal state. Runs that span several thermal states are split proportionally.

## Film stocks

Fifteen films with our own names, modelled on classic analog film types. Each one is a set of physical parameters (crystal size by speed, threshold spread from the curve's gamma, spectral cross-talk, anti-halation backing, chemical process). No colour lookups.

| Stock | Type | Idea |
|---|---|---|
| **Universal 100** | Negative · Universal | The default. Clean all-round look close to an edited RAW: bright print whites, open shadows, fine grain, faint glow. |
| **Avenue 400** | Negative · Street | Balanced street negative, ISO 400 grain and a soft red-orange halation. |
| **Meridian 100R** | Slide · Standard | Daylight reversal film: neutral, clean whites, short latitude. |
| **Vivant 50R** | Slide · Vivid | Strong interlayer inhibition (negative cross-talk) pushes colours apart; the finest grain. |
| **Aster 100R** | Slide · Soft | Lower gamma, gentle separation, warm skin. |
| **Archive 64R** | Slide · Classic | Positive cross-talk mutes greens and skies, reds stay firm, hard shadows. |
| **Pacific 200N** | Negative · Data sheet | Rebuilt from published measurements of an ISO 200 consumer negative: density curves (fast + slow crystals), spectral sensitivity, MTF and RMS granularity 4, each checked by a test. |
| **Studio 160N** | Negative · Portrait | Low contrast, huge latitude, fine grain. |
| **Street 400N** | Negative · Everyday | Punchy, green-cyan shadows (fast green record), visible grain. |
| **Summer 200N** | Negative · Warm | Fast red / slow blue record: golden highlights. |
| **Cine 250D** | Negative · Cinema | Remjet backing (no halation), flat and wide, muted colour. |
| **Ember 640T** | Negative · Tungsten cine | No anti-halation backing: warm highlights, red-orange halation, teal shadows. |
| **Inverse 640T** | Negative · Experimental | Inverted wavelength physics: blue/cyan halation. |
| **Silverline 100** | B&W · Fine | Fine-grain panchromatic, long smooth scale. |
| **Nocturne BW** | B&W · Hard | Hard contrast, deep shadows, coarse silver grain. |

### Process physics

- **Reversal (slide) process**: the first developer turns exposed crystals into silver only; the remaining crystals form dye. In the simulation a crystal carries dye when it did *not* pass its threshold, so the same crystal field gives a positive. The slide is viewed as transmitted light (`10^−D`), not printed.
- **Push / pull**: rating the film at ISO·2^push gives the emulsion that much less light, and longer development lowers the effective thresholds (≈0.22 log E per stop, so shadows are lost), steepens the curve, adds chemical fog and grows the dye clouds.
- **Bleach bypass**: developed silver stays in the negative as neutral density proportional to the dye that formed: more contrast, less saturation.
- **Printing and projection**: a negative is exposed onto simulated colour paper (sigmoid paper curve, γ≈2). The printer exposure per channel is set so a mid-grey negative prints as neutral 18 % grey, like a lab's grey balance. This gives the soft roll-off into paper white and smooth blacks of a real print instead of a clipped linear scan. Slides are projected (`10^−D`) with a little viewing flare.
- **Colour resolution of the scan**: grain in each dye layer is independent, but lab scanners and paper resolve colour much more coarsely than brightness. The scan keeps luminance density at full resolution and takes colour differences from the density smoothed over ≈30 µm on the film, so grain reads as luminance, not as coloured pixel noise.

## Recipes

Like custom settings on a film camera, a recipe stores a film plus exposure, push/pull, bleach bypass, crystal size, halation and the scan (white balance, tint, saturation, brightness, contrast, shadows, highlights). Recipes appear as slots C1…Cn in the Film Simulation menu. The editor shows a live preview: the newest frame is decoded once into a small linear proxy and developed through the same Metal pipeline on every change. "Save as recipe" in Exposure & Scan turns a frame's settings into a recipe. Eight starter recipes are created on first launch.

## Interface

Black, white in a few steps and one red accent. No gradients, no other hues. Hairline rules, square image edges, condensed display type and monospaced readouts, laid out like a rangefinder: viewfinder with an EVF info line, an engraved EV dial with a red index, A/M mode, and the film/recipe slot top left.

## Pipeline

```
RAW/JPEG ─► 0 linear scene RGB (CIRAWFilter, no boost / tone mapping, fixed 5500 K)
         ─► 1 spectral approximation: 3×3 sensitivity matrix × stock colour balance × 2^EV
         ─► 4 halation: over-threshold mask → 3-gaussian PSF → routed into receiving layers
              (added to the exposure BEFORE development)
         ─► 3 stochastic development (Metal, 512 px tiles): crystals → dye clouds → density
         ─► 5 negative: T = 10^-(D + orange mask)
         ─► 6 scan: measure density, remove mask, white balance/exposure in density units,
              window + contrast S-curve → Display P3
```

### Approximations (on purpose)

- **No spectra.** Three channels and a per-stock sensitivity matrix.
- **Crystals** sit on a stratified grid (n per cell, each with a random position): a cheap layout similar to blue noise. Every crystal gets a log-normal size and a gaussian threshold in log exposure. Bigger crystals are more sensitive.
- **Development** is a threshold test: a crystal develops if the local log exposure is above its threshold. Because the thresholds are gaussian, the expected density follows `Dmin + range·Φ((logE − speed)/σ)`, with σ chosen from the stock's gamma. The H&D curve therefore comes out of the stochastic field; there is no lookup table.
- **Grain strength**: a real emulsion layer is many crystals thick, but only one sheet of crystals is rendered. The stochastic part of the density is treated as the average of `grainSheets` independent sheets (12 by default): the exact expected density is kept and only the fluctuation around it is scaled by 1/√12. Without this scaling one coarse sheet would make the grain several times too strong.
- **Dye clouds** are gaussians and their densities add (Beer–Lambert). The pixel footprint, together with a 5 µm scanner-lens PSF, is applied analytically per cloud. This models optics; it is not extra blur.
- **Halation** is a sum of three gaussians (≈70/180/420 µm) computed at quarter resolution. Because it re-exposes the emulsion, it produces real density and grain.
- **Orange mask**: perfect masking is assumed. The scanner subtracts the base density measured on unexposed film.
- **Microscope** regenerates crystals from the seed and tests them against the saved exposure map (≤1024 px, Float16), so no particle data is stored.
- **Resume**: an interrupted job restarts from the first tile. Halation and decoding are cheap, and tile results are not persisted.

The model is designed so that later versions can add finer simulation (size classes, development diffusion, separate latent image/bleach/fix stages) without a rewrite.

## Project layout

```
FilmPhysics/
  App/          app entry, importer, debug launch hooks
  Camera/       AVFoundation service + SwiftUI camera model/preview
  Pipeline/     Metal shaders, developer (tiling, halation, scan, export), source loader
  Simulation/   FilmMath (shared CPU reference of the shaders), grain map
  Models/       FilmStock, FrameRecord, parameters, stats
  Persistence/  FrameStore (JSON + files), DevelopmentQueue, settings
  Views/        camera, queue, light table, detail, exposure & scan, microscope, stats, settings
FilmPhysicsTests/  math + Metal image tests (Swift Testing)
```

## Build

Requirements: Xcode 26+ (with the Metal toolchain component), iOS 18+, iPhone, and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
xcodegen generate
open FilmPhysics.xcodeproj
```

Set your own `DEVELOPMENT_TEAM` and bundle ID in `project.yml` before signing.

Tests:

```bash
xcodebuild -project FilmPhysics.xcodeproj -scheme FilmPhysics -destination 'platform=iOS Simulator,name=iPhone 17 Pro' test
```

The tests cover the sensitivity matrix, curve monotonicity and gamma, PSF normalisation and colour routing, seed determinism, exposure → development probability, density vs. the curve, grain in shadows vs. highlights, negative/scan consistency, white balance, queue serialisation and resume. Metal image tests check warm halation for Ember, blue halation for Inverse, no colour in B&W, and reproducibility.

DEBUG launch arguments for automation: `-autoImport <path[,path]> [-stock <id>]` and `-debugMicroscope <top|side|3d|orbit> <zoom> [<x> <y>]`.
