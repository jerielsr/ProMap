# Development status

## Status at a glance

| Phase | Status | Scope |
| --- | --- | --- |
| 1 — Rendering foundation | Implemented; hardware validation pending | Native shell, Metal rendering, local still/video media, opacity layers, display output, diagnostics workspace, measured GPU command time, process CPU/footprint and cached texture estimates, plus performance profiles |
| 2 — Projection mapping MVP | Implemented; installation acceptance still pending | Multi-surface output, projective corner warp, adjustable mesh warp, editable arbitrary polygon masks (including cross-shaped masks), independent source assignment, calibration patterns, surface controls, mapping files |
| 3 — Live production | In progress | Searchable clip grid with persistent favourites and recent media, intentional layer stack, drag-and-drop and button-based layer reordering, named collapsible layer groups, layer naming/duplication/locking, solo, per-layer masks, blend modes and source transforms, isolated per-mask media assignments, named scenes, cue reordering, operator notes, timed cue advancement, layer crossfades, direct-mask fade-through-black transitions, preview/program, persistent program monitor, show save/load, unique-name media relinking, debounced autosave with recovery, unclean-exit detection and portable media bundles are implemented; full crash/restart acceptance remains |
| 4 — Advanced inputs and effects | In progress | GPU surface/per-layer effects, editable shader-generated solid/gradient/starfield/cloud/colour-wash/noise/particle visuals and checkerboard/alignment-grid patterns, AVFoundation capture preview/format selection/status and reconnect, NDI discovery/manual source setup/audio-video receive and video send, bandwidth, hold/black/image/video disconnect fallback with automatic live recovery and format reporting, Syphon input/output, per-source audio controls, master volume, Core Audio output-device selection, scene-synchronized audio fades, NDI and local-video audio meters and adjustable input delay, adjustable 2×2–6×6 mesh warping with multi-point/row/column selection, source transforms, multiple include/intersection/cutout paths per surface and post-warp output exclusion masks are implemented; actual NDI target-receiver validation remains |
| 5 — External control and expansion | In progress | Optional HTTP/OSC control for blackout, actual master intensity, per-surface active/blackout/intensity, scenes and cues; token-protected remote calibration for corner/mask editing, output assignment and per-edge blend setup; MIDI Learn; separately assigned physical/virtual canvases and per-edge GPU blend falloff; and Stream Deck/Companion control with scene and blackout status feedback through HTTP are implemented; projector overlap validation remains |

Output windows can target independent physical displays or windowed virtual canvases. Virtual outputs simulate a chosen pixel canvas inside an ordinary macOS window; they do not create system-level virtual monitors. Preset and custom virtual sizes are available (custom canvases allow 320–7680 × 240–4320 pixels). Each surface is assigned to one saved output ID, and each output window composites only its assigned surfaces into its framebuffer. Mapping and show files preserve output IDs, display IDs and canvas dimensions. Edge blend falloff is set per output edge and still needs calibration with overlapping physical projectors.

The output can be raised above the macOS menu bar from **ProMap → Settings**. Each mask output can be assigned a separate media source from the clip grid; the layer stack remains available for surfaces that use layered content.

## Phase 1 exit checklist

- [x] Native SwiftUI/AppKit application and macOS 12 deployment target.
- [x] Prefer a high-performance Metal device and show the selected device name.
- [x] Import local still images and videos.
- [x] Composite multiple enabled layers with independent opacity.
- [x] Render the session in the editor preview and output window.
- [x] Master blackout and close output controls.
- [x] Measure successfully presented Metal frames and show the active output's rolling rate.
- [x] Reconcile open physical outputs when macOS reports display topology or resolution changes; retain output assignment and reopen an output after its saved display reconnects.
- [x] Show a live estimate of presentation intervals that exceed 1.5× the selected frame interval; this measures cadence only and does not claim GPU utilization.
- [x] Add a diagnostics workspace for active GPU/device type, target and presented rates, Metal GPU command time when available, app CPU, physical footprint, cached texture allocation, media input details and output/NDI/Syphon connection status.
- [x] Add Performance, Balanced and Full Detail profiles that adjust output frame rate and preview rate/resolution without changing output resolution or mapping coordinates.
- [x] Intel x86-64 and Apple Silicon builds compile.
- [ ] Run on macOS 12+ and verify actual projector routing and device diagnostics.
- [ ] Profile two simultaneous 1080p videos at 60 FPS on the 2019 Intel MacBook Pro.
- [ ] Run an extended playback session and check memory and frame pacing.

## Phase 2 — Projection mapping MVP

- [x] Resolution-independent surface and mask coordinates.
- [x] Four-corner projective mapping with geometry validation and numeric percent entry.
- [x] Adjustable GPU mesh warp with 2×2 through 6×6 cell grids, draggable control points, resolution-change interpolation, reset and inversion checks.
- [x] Select multiple mesh points with click/Shift-click or by row/column, and move the selected points in one constrained geometry edit.
- [x] Editable polygon masks and draggable corner/mask handles; use the general polygon editor for custom shapes. A ceiling mask uses its own independently editable surface and geometry.
- [x] Numeric corner and selected mask-vertex coordinates, whole-surface move/scale/rotate, per-corner reset and reset-all.
- [x] Mapping zoom/pan/fit, larger numbered handles, edge-midpoint vertex insertion, contextual vertex deletion, grid snap, grouped geometry undo/redo and surface duplication.
- [x] Add fine/medium/coarse horizontal and vertical keystone adjustment, a numbered vertex selector, larger drag targets and output-space vertex nudge controls.
- [x] Add draggable per-edge output handles and independent width controls for top, right, bottom and left edges; preserve mesh shape while adjusting corners or edges.
- [x] Add independent per-surface source zoom, position, rotation and flip controls without changing output geometry or mask paths.
- [x] Independent media assignment, visibility, blackout, brightness, opacity and geometry lock per surface.
- [x] Grid, checkerboard, color bars and surface-outline calibration patterns.
- [x] Save/load mapping geometry and relink source paths from the local media library when possible.
- [x] Right-click an output to close it; open a virtual 720p, 1080p or 4K output without a projector.
- [x] Unit tests for projective transforms, mask inclusion, quad validation, mapping serialization and show serialization.
- [ ] Validate pixel accuracy, calibration workflow and output behaviour on the church projector.
- [x] Add adjustable soft feathering to individual polygon masks.
- [x] Expand or contract all include/intersection/cutout paths per surface while retaining soft edge feathering; keep mask expansion bounded in live edits and saved mappings.
- [x] Add multiple included regions, intersection constraints and subtractive mask paths per surface, including soft-edged holes.
- [x] Apply imported still-image transparency or luminance as an additional source-space alpha mask; persist its reference in mapping/show files and portable bundles.
- [x] Add feathered output-space exclusion masks that apply after surface warping.
- [x] Shift-select surfaces assigned to one output and translate, scale or rotate their geometry together while preserving relative placement and recording one undo step.

Mask vertices use normalized source coordinates and warp with their surface. Choose **Polygon** and refine its points with **Edit Mask**; **Reset Shape** restores a rectangle. Points can be dragged, inserted on edges, selected by the numbered strip, nudged in output space, entered numerically in source space, or removed from the context menu. This general polygon workflow can shape crosses and other architecture without a named shape preset. Mask expansion grows or contracts each include/intersection/cutout path by up to 10% of source size, and edge feathering softens the adjusted boundary. Each surface also supports an imported image mask sampled by its transparency or luminance channel. All these masks use source UV and follow the mapped surface. A surface supports a main polygon plus up to seven additional include, intersect or cutout paths. Each output also supports up to eight feathered exclusion polygons in final output coordinates.

## Phase 3 — Live production and persistence

- [x] Capture, update and recall named scenes with per-scene mask and keystone geometry.
- [x] Crossfade layer opacity over 350 ms during scene recall.
- [x] Fade directly assigned mask content and visual-state changes through black during scene recall, including source swaps, blackout, visibility and brightness; scene geometry changes switch at the transition midpoint.
- [x] Step backward and forward through the captured scene list as a cue sequence.
- [x] Save/load show JSON containing surface mapping, layer states, scene states, source paths and playback positions.
- [x] Autosave changed sessions at a configurable 15-second to 5-minute interval and offer recovery on the next launch.
- [x] Debounce autosaves after session changes, keep the previous valid recovery file and fall back to it if the latest file is unreadable.
- [x] Mark active app sessions and identify an unclean exit in the autosave recovery prompt; clear the marker during normal termination.
- [x] Browse media in a clip grid, assign media directly to one mask without spilling into the full-canvas layer stack, and add layers explicitly.
- [x] Search the clip grid by title, type or live-source metadata; persist favourites and filter the grid to favourites.
- [x] Track recent media assignments and layer launches and show the most recent 24 clips in a persisted Recent filter.
- [x] Let local video clips loop or play once and hold the final frame; persist loop and 0.5×–2× playback speed per file, and expose timeline scrubbing, frame stepping and five-second seek controls.
- [x] Set per-clip in and out points from the playhead, constrain playback and looping to the selected range, and persist ranges in media preferences, scenes, scene previews and show files.
- [x] Capture and recall direct-mask video playback state, position, loop and speed through scene previews, scene TAKE and saved shows.
- [x] Reorder layers with drag-and-drop or forward/back controls, keep groups intact, and solo one or more layers; persist solo state with shows.
- [x] Create, reuse, rename and remove named layer groups; collapse groups in the composition stack and persist group membership through scenes and shows.
- [x] Rename and duplicate layers; lock transforms, opacity, effects, deletion and stack order while retaining live enable and solo controls. Persist names and locks with shows; scenes recall names without changing the operator's lock state.
- [x] Transform layer source content independently with horizontal/vertical zoom, position, rotation and flips; persist transforms in shows and scenes without changing surface geometry.
- [x] Add an editable, feathered and invertible polygon mask per layer; apply it after that layer's source transform and persist it through shows, scenes and preview copies.
- [x] Blend each composition layer using Normal, Add, Multiply, Screen, Overlay, Lighten, Darken or Difference; preserve the selected mode in shows and scene recalls while keeping older files on Normal.
- [x] Stage a scene in an independent preview session, with a persistent program monitor and explicit TAKE/CANCEL controls.
- [x] Persist Live Editor panel widths, allow direct divider resizing, and offer a startup workspace preference with Last Used, Live Editor, Playback and Diagnostics choices.
- [x] Configure scene fade duration from Settings; video preview copies are muted and use the saved scene playback position/state.
- [x] Reorder cues, save operator notes and configure per-cue auto-advance duration with an operator-controlled AUTO gate.
- [x] Offer a guided folder search when show media is missing; relink unique filename matches and leave ambiguous or absent files offline with a summary.
- [x] Package available media into a portable `.promapshow` folder with relative paths; missing media and live capture references remain external.
- [x] Detect an unexpectedly terminated ProMap process and offer its latest valid autosave on the next launch.

The Live Editor's mapping preview always renders the current Program session so its pixels and geometry handles match the projector. Playback keeps scene audition in its separate Preview monitor; staged video sources use muted player copies so audition does not seek, pause or change the volume of the live program source. Program and staged preview render through separate `RenderSession` snapshots and share the Metal device/texture cache. Taking a scene recalls its saved state with the configured crossfade.

## Phase 4 — Optional inputs and effects

- [x] Add real-time Metal surface colour correction for contrast, saturation, exposure, gamma and RGB gains, plus grayscale, sepia and invert looks.
- [x] Persist surface corrections in mapping/show files and recall them with scenes; older files without correction data continue to load.
- [x] Add opt-in AVFoundation live camera and external USB video sources with permission handling and stable show references.
- [x] Add ordered, enableable surface effects with Metal blur, chroma/luma key, brightness, saturation, hue rotation, tint, sharpen, vignette, threshold, grayscale, sepia, invert and pixelation, built-in reusable presets, and scene persistence.
- [x] Add per-layer effect stacks with enable, reorder, parameter, tint-color and built-in preset controls; show/scene serialization includes layer effects.
- [x] Save, apply and delete reusable effect-stack presets across surfaces and layers.
- [x] Select a supported capture-device resolution and common frame rate; persist the choice per device and show connection status.
- [x] Rebuild and resume AVFoundation capture when a known device reconnects; clear stale frames and show disconnected state while absent.
- [x] Add a throttled live thumbnail preview for capture sources in the media library, independent of projector assignment.
- [x] Add GPU-generated solid-colour, animated-gradient, starfield, cloud, colour-wash, noise, particle, checkerboard and alignment-grid presets as assignable media sources with portable show/mapping references.
- [x] Add controls to edit generator colours, speed, scale and animation direction after creation.
- [x] Evaluate NDI/Syphon availability: the [official NDI SDK page](https://ndi.video/for-developers/ndi-sdk/) lists macOS and Intel/ARM CPU support, while its [SDK FAQ](https://docs.ndi.video/all/faq/sdk/what-are-the-differences-between-the-ndi-sdk-and-the-ndi-advanced-sdk) says commercial software use requires licensing discussion; the [official Syphon framework](https://github.com/Syphon/Syphon-Framework) provides a Metal client/server API under a BSD-style license.
- [x] Add opt-in NDI network discovery, a live receiver, clip-grid assignment, show-reference restoration and runtime status. The receiver loads the installed macOS NDI runtime dynamically; NDI binaries are not bundled.
- [x] Configure NDI receive bandwidth and hold-last-frame, black, or looping silent image/video disconnect fallback with automatic live recovery; report received video resolution and frame rate in the clip tile.
- [x] Reuse a bounded pool of Metal-compatible pixel buffers for NDI receive frames; drop frames if the renderer keeps all pooled buffers in flight.
- [x] Add a manually configured NDI source by name and address, and preserve that reference through show restore.
- [x] Receive NDI audio with live mute/level controls and route it to the selected Core Audio output; NDI clips start muted.
- [x] Show a live NDI input audio meter and allow 0–500 ms audio delay for A/V sync; persist levels and delay in scenes and shows.
- [x] Publish the selected physical or virtual projector output as a named, video-only NDI source at up to 30 fps.
- [x] Reuse one shared GPU readback buffer for NDI output frames and drop capture requests while a frame is in flight.
- [ ] Verify NDI output discovery, frame format, latency and sustained playback in NDI Studio Monitor and the target receiver on the intended network.
- [ ] Add NDI output audio after defining a reliable program-audio mix and synchronization path.
- [x] Add Syphon Metal input discovery and output publishing. Input sources restore from stable show references and wrap incoming IOSurfaces as CVPixelBuffers for the existing Metal texture-cache path. Output publishes the selected projector canvas directly from its Metal drawable when a Syphon client is connected.
- [x] Embed a universal Syphon framework for Intel and Apple Silicon, retain its upstream source and license, and document the source revision/build steps in `ThirdParty/Syphon/README.md`.
- [ ] Verify NDI input/output interoperability, latency and sustained playback with the actual NDI runtime and receivers on the intended network; confirm runtime licensing and redistribution requirements before packaging a release.
- [x] Add per-source mute and volume controls; newly imported video is muted by default and audio settings save with scenes/shows.
- [x] Add a master volume setting that scales per-source AVPlayer and NDI receiver audio.
- [x] Enumerate Core Audio output devices and route AVPlayer video audio and NDI receiver audio to the selected device or macOS System Default.
- [x] Fade per-source video audio with scene opacity during scene transitions.
- [x] Add local-video audio meters and a configurable 0–500 ms audio delay using an AVFoundation audio tap; save clip delay with scenes and shows, and skip audio monitoring in silent scene-preview copies.
- [ ] Profile NDI and Syphon frame pacing, thumbnail work, and input audio meter/delay resource use on Intel hardware.
- [x] Add adjustable GPU mesh warping with configurable 2×2 through 6×6 cell grids and inversion prevention.
- [x] Add multiple included, intersecting and subtractive source-space mask paths per surface.
- [x] Add feathered post-warp output-space exclusion masks.

## Phase 5 — External control and expansion

- [x] Add optional local HTTP controls for blackout, cue stepping and taking scenes, plus a JSON status endpoint.
- [x] Apply master output intensity in the Metal render and expose GET/POST controls for FreeShow.
- [x] Control each mask's visibility, blackout and intensity independently through HTTP.
- [x] Offer named-mask HTTP routes as well as UUID routes for simpler FreeShow cue setup.
- [x] Add optional OSC input for blackout, cue stepping and taking scenes.
- [x] Keep listeners disabled by default and use loopback unless remote access is explicitly enabled.
- [x] Add an opt-in token-protected remote calibration page for surface selection, interactive corner and mask-vertex editing, numeric corner entry, brightness, calibration patterns, surface visibility, blackout and scene TAKE.
- [x] Assign a surface to a saved output and adjust that output's four edge-blend widths from remote calibration; expose blend values in output status and respect mapping lock.
- [x] Keep remote-network binding disabled by default and require a bearer token when enabled.
- [x] Add opt-in MIDI Learn for blackout, cue stepping and saved-scene TAKE; assignments persist across launches and all connected input sources are monitored.
- [x] Add configurable macOS menu shortcuts for blackout, output freeze, scene TAKE and previous/next cue, with unique key validation in Settings.
- [x] Open multiple physical and virtual output windows, assign each surface to a saved output, and preserve output configuration in mapping/show files.
- [x] Refresh physical output windows, saved canvas dimensions and screen selection after display topology changes; reconnect outputs that were open before a display was removed.
- [x] Select a 24/25/30/50/60 fps output rate and apply it to open projector windows.
- [x] Select a separate 5/10/15/30 fps editor and monitor preview rate.
- [x] Add per-edge smooth GPU blend falloff controls on output canvases.
- [ ] Validate overlap alignment and blend brightness with two physical projectors on the target installation.
- [x] Support Stream Deck and Bitfocus Companion through documented HTTP actions, with current scene name, blackout, output and freeze state available from the status endpoint.

The HTTP API is available at `http://127.0.0.1:<port>/v1/status`. Controls support JSON POST and query-string GET forms for simple automation: `/v1/blackout/on`, `/v1/blackout/off`, `/v1/blackout/toggle`, `/v1/output/active?value=true|false`, `/v1/output/blackout/on|off|toggle`, `/v1/output/intensity?value=0.0-1.0`, `/v1/surface/<UUID>/active?value=true|false`, `/v1/surface/<UUID>/blackout?value=true|false`, `/v1/surface/<UUID>/intensity?value=0.0-1.0`, `/v1/surface/active?name=Church%20Cross&value=false`, `/v1/surface/blackout?name=Ceiling&value=true`, `/v1/surface/intensity?name=Ceiling&value=0.5`, `/v1/cue/next`, `/v1/cue/previous`, `/v1/scene/<UUID>/take`, and `/v1/scene/take?name=Sunday%20Morning`. Named routes require a unique name and match case-insensitively. Equivalent POST requests use JSON such as `{"name":"Ceiling","active":false}`, `{"value":0.5}`, or `{"name":"Sunday Morning"}`. GET controls are provided for FreeShow's Send REST Command action, which accepts a URL, method, content type and payload; choose GET and leave the body fields empty. Master intensity scales rendered projector pixels and is shared by all output windows. The status response includes output-open and blackout state, master intensity, scene list, each surface's output assignment, source reference, visibility, intensity, corner coordinates and mask paths, and each output's edge-blend widths. OSC listens on the configured localhost UDP port and accepts `/promap/blackout` (boolean or integer argument; empty toggles), `/promap/cue/next`, `/promap/cue/previous`, and `/promap/scene/<UUID>/take`. Enabling local-network access changes the HTTP listener to all interfaces; use a bearer token on API requests and visit `/calibrate?token=<token>` on a trusted network. The remote interface can assign a surface using `POST /v1/surface/<UUID>/output` with `{"outputID":"<output-UUID>"}`, adjust four edge-blend widths using `POST /v1/output/<UUID>/blend` with `{"left":0.05,"right":0.05,"top":0,"bottom":0}`, and drag surface corners and main/additional mask vertices through `/v1/surface/<UUID>/corner/<index>` and `/v1/surface/<UUID>/mask/<main-or-path-UUID>/point/<index>` with output-normalized `{x,y}` positions. Blend widths range from 0 to 0.25 of the output dimension. These mapping controls honor the global mapping lock. HTTP is unencrypted, so remote access should be switched off when it is not needed.

Output freeze is controlled by `/v1/output/freeze/on`, `/off`, `/toggle`, or `/v1/output/freeze?value=true|false`; POST accepts `{"frozen":true}` or `{"value":false}`. `/v1/status` returns the `frozen` state for controller feedback. OSC `/promap/freeze` accepts a boolean/numeric value or toggles when sent without an argument.

## Validation record

- Added a self-contained church starter show bundle with a cross mask, independent ceiling surface, generated placeholder visuals and two recallable playback cues; added a separate projector calibration and acceptance guide. This sample is a workflow template and does not represent calibration or performance validation on the target installation.

- `xcodebuild test` passed 33 tests on macOS 26.7.3 with x86_64 execution on the Intel MacBook Pro, including image-mask persistence and undo, portable media-path remapping, live mask-expansion bounds, intersection-operation persistence, legacy-file compatibility, cross-mask inclusion, geometry undo, source-transform bounds, output-exclusion persistence, hue-effect bounds, recovery-session marker lifecycle, generated-source reference persistence, layer blend-mode persistence with legacy defaults, remote surface-output GET/POST parsing, blend-value validation, and mapping-lock enforcement for blend edits. The test target emits a linker warning because the installed XCTest framework targets macOS 14 while the app deployment target is macOS 12; the app itself continues to target macOS 12.
- A clean Debug build compiled for Intel x86-64 and Apple Silicon arm64; `lipo -info` confirmed both architectures in the app executable. The app deployment target is macOS 12.
- This validation host is a 2019 16-inch Intel MacBook Pro (MacBookPro16,1, 8-core i9, Radeon Pro 5500M with 4 GB). Metal enumeration reports the AMD device as high power and the renderer's device-selection rule prefers it. No external projector or NDI sender was connected during this run.
- An earlier network smoke check initialized the NDI runtime and discovery finder but found no external NDI sources.
- On 2026-11-25, a temporary local loopback smoke check against the installed NDI 6.0 runtime verified the no-SDK-headers dynamic-symbol bridge on this Intel host: the finder discovered a ProMap sender, a ProMap receiver connected to it, and all 180 paced 1920 × 1080 frames were received at a measured 30.10 FPS with no rejected sends. The installed `libndi.dylib` contains both x86_64 and arm64 slices. This confirms local runtime ABI, discovery, video send and receive, and sustained six-second 1080p cadence; it does not replace Studio Monitor/remote-receiver, network-latency or full-application rendering validation.
- The footer reports the measured frame rate for the active output. No target-hardware GPU performance, capture-card interoperability or church projector calibration run has been recorded; the 2019 Intel system still needs the two-video 60 FPS and extended-playback benchmarks above.
