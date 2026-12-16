# ProMap

ProMap is a native macOS projection-mapping application designed around a simple, low-overhead operator workflow for an Intel MacBook Pro. The control window manages media, mapped surfaces, projector windows, calibration, scenes and external triggers. A Metal renderer presents the mapped canvas on a selected physical display.

## Requirements

- macOS 12 Monterey or later
- Xcode with the macOS SDK and Metal Toolchain
- Intel x86_64 Mac with a Metal-capable GPU (the target is the 2019 16-inch MacBook Pro)
- Optional: official NDI SDK/runtime for Apple, with its license accepted separately

The Xcode target is built as x86_64. ProMap does not bundle NDI binaries or redistribute NDI SDK components. Without the runtime, local media, mapping and output continue to work.

## Build

Open `ProMap.xcodeproj`, select the **ProMap** scheme, choose a Mac destination, and build. Or run:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild -project ProMap.xcodeproj -scheme ProMap -configuration Debug \
  -destination 'platform=macOS' build CODE_SIGNING_ALLOWED=NO
```

## Basic operation

1. Import images and videos from **Sources**. Local video uses AVFoundation; stills are uploaded once to Metal-compatible pixel buffers.
2. Select a surface and assign a source. Add surfaces to divide one output canvas into independently assigned regions.
3. Drag numbered corner handles or enter normalized X/Y coordinates for perspective correction. Use the Inspector to move, scale, rotate, reset or lock a surface.
4. Select a physical display in **Settings → Outputs**, then open assigned projectors. An unassigned output remains a logical canvas visible in the control preview. Disconnecting a projector hides and releases its renderer without closing an animated `NSWindow`; its assignment is kept for a safe manual or configured reconnect.
5. Use **Calibrate** for white fill, RGB bars, checkerboard, grid, outlines and black-level patterns. Output starts black; use **Restore** when it is safe to show content.
6. Capture scenes from **Scenes & Cues**. Scene recall restores source assignments and visibility, not physical mapping geometry.

## Source order

Drag a source row by its grip in **Sources** to change the library order. Clear the search field before reordering. This changes the source list only; use surfaces and scenes to control what is on the output.

## Masks

Surface input masks use source coordinates before keystone warping. Surface output masks and output exclusions use projector coordinates after warping. Output exclusions belong to the selected output/canvas, so each physical or virtual projector canvas can have different polygons. Older projects with shared exclusions are migrated by copying each old zone to every existing output. Select a mask to highlight its outline and large, high-contrast point handles. Drag handles, click any mask edge to insert a vertex, or use the `+` button beside a point to insert before that specific edge; the point list also supports exact X/Y entry and removing extra vertices. **Reset** returns the polygon to its default rectangle. The Mapping toolbar has Undo/Redo for project edits, with continuous drags grouped into a single undo step. Masks support include, subtract and intersect operations, inversion, feathering, expansion and contraction. Image alpha/luminance masks can be attached to a surface. The area outside mapped surfaces remains black.

## Outputs

Each virtual output has an editable name and resolution, an optional physical display assignment, a canvas background (black by default), brightness, opacity and per-output contrast, saturation, gamma and temperature controls. Surfaces and exclusion zones are output-specific. Canvas background is applied only inside a mapped surface; pixels outside all surfaces stay black. Displays are identified by macOS display UUID, with resolution and refresh rate shown in Settings.

## Calibration

The calibration menu provides white fill, RGB bars, checkerboard, numbered grid, surface outlines, black-level steps and projector identification colours. During calibration, fullscreen outputs show surface names/IDs, corner markers, output-specific exclusion outlines and the projector/output identifier. Outline brightness and thickness are adjustable in Rendering settings; use **Flash surface to identify** in the surface inspector to blink one surface without changing its mapping.

## Optional NDI

Install the official NDI SDK/runtime for Apple, accept its license, and ensure an Intel-compatible runtime can be loaded. ProMap checks common NDI runtime locations dynamically. In **Settings → NDI**, enable the subsystem, choose bandwidth/fallback preferences, enter extra NDI host IPs if discovery requires them, or add a source by its advertised name/manual URL. The official finder accepts extra host IPs; macOS chooses the network route/interface for an address. The public receiver API used here does not expose interface binding or a generic latency-mode control, so ProMap does not pretend to set either. NDI source frames report dimensions, frame rate and alpha when the sender provides it. A stale source can hold the last frame, display black, or use a selected local fallback clip; a receiver stays configured so that it can resume after a network interruption.

The NDI SDK/runtime is a separate vendor download. ProMap does not silently install it, bundle it, or bypass its licensing requirements. NDI is video-only in this performance-focused build: audio capture/playback is omitted.

## Performance controls

In **Settings → Rendering**, choose output frame rate (15/24/30/60 fps), output render scale (50/75/100%), preview frame rate (6–30 fps), and preview render scale (25/50/75/100%). The defaults are 30 fps and 75% output resolution; the editor preview starts disabled so it cannot consume GPU time in an otherwise idle project. Enable it only when useful (default preview settings are 12 fps at 50%). The low-latency render queue is enabled by default and limits each output to one GPU frame in flight, dropping a frame under backpressure instead of presenting an increasingly stale queue. Lower internal render scales are stretched to the selected display size; they trade sharpness for GPU headroom. Each mapped surface is scissor-bounded to its corner extents to avoid shading the unused projector canvas. NDI frames without alpha are uploaded without a per-pixel CPU alpha-fixup; opacity is handled in the Metal shader.

In **Settings → General**, autosave is configurable from 10 minutes to 2 hours in 5-minute increments and defaults to 10 minutes.

## Scenes and cues

Scenes recall source assignment, visibility, surface opacity and the selected transition; physical mapping geometry is kept separate. Cues can be reordered and edited with an operator description/notes, a transition-duration override, timed advance, and an end-of-list action (hold, loop, or blackout). Cue timing is opt-in; cues remain manual until a delay is set. The cue editor can preview a scene on the selected virtual output without taking it to the projector.

## Companion and FreeShow HTTP control

Enable **Settings → External Control → HTTP control**, choose a port and bind address, then wait for the listener status to show **Listening**. Bind to `127.0.0.1` for a controller on the same Mac, select a specific active interface IP for a remote controller, or use `0.0.0.0` to listen on all interfaces. For another computer, use the LAN URL shown in Settings and allow the port through macOS Firewall.

### FreeShow Functions / Actions

1. In ProMap, right-click the source, scene, cue, surface or mask you want to control. Copy its **FreeShow API URL** and **FreeShow JSON body**. The URL is shared; the JSON has a unique trigger token for that element.
2. In FreeShow's **Functions** drawer, open **Manage emitters** (bottom right) and create an HTTP emitter. Set its receiver signal location to the copied URL and method `POST`. FreeShow sends emitter data as `application/json`.
3. Add a template to that emitter for each ProMap action. Add a field named `triggerToken` with the copied item token as its value, then give the template a recognizable name, such as “Take Cross Scene” or “Take Ceiling Scene.” FreeShow generates the JSON object from these named fields. Optionally add a `fadeMs` field with the value `500` for a 500 ms scene transition or mask fade.
4. In FreeShow's **Functions** tab, create an **Emit data** action. Select the ProMap HTTP emitter and the template for that action. Create one action per element/command; clicking an action is a quick way to test it.
5. Trigger the Function directly, assign it to a shortcut or custom scenario, or attach it to a slide (right-click the slide and add the action) so it runs as part of that slide.

FreeShow documents these emitter/action workflows in its [Actions guide](https://freeshow.app/docs/actions), [Functions guide](https://freeshow.app/docs/functions), and [API reference](https://freeshow.app/api). The HTTP emitter sets the JSON content type when it emits data.

The shared POST endpoint takes the copied body as JSON:

```http
POST /api/v1/
Content-Type: application/json

{"triggerToken":"<item-token>"}
```

The optional `fadeMs` value is milliseconds (0–60000); it fades masks and overrides scene/cue transition duration. No API token is needed for this shared item-trigger route. The API token shown in Settings is used for management GET routes; item trigger tokens are separate credentials. For Companion, use the copied direct GET URL: `GET /trigger/<item-token>`.

Other authenticated GET routes:

```text
GET /api/status?token=<api-token>
GET /api/blackout?state=on&token=<api-token>
GET /api/clear?token=<api-token>
GET /api/freeze?state=toggle&token=<api-token>
GET /api/next-cue?token=<api-token>
GET /api/previous-cue?token=<api-token>
GET /api/surface/<surface-id>/visible?state=off&token=<api-token>
GET /api/surface/<surface-id>/source/<media-id>?token=<api-token>
GET /api/mask/<mask-id>/toggle?token=<api-token>
GET /api/mask/<mask-id>/fade?state=on&duration=0.8&token=<api-token>
GET /api/scene/<scene-id>/take?token=<api-token>
```

Sources, scenes, cues, surfaces and masks have stable item-specific trigger tokens. Right-click an element to copy its token, the shared FreeShow URL and JSON body, or a direct Companion URL. Trigger tokens are bearer credentials, so share them only with intended controllers.

## Display safety and diagnostics

Output windows are borderless and assigned only to the selected display. If that display disconnects, ProMap closes that window, retains the assignment and never routes output to a different display automatically. Reopening on reconnection is configurable. Freeze stops advancing the current renderer frame; blackout and clear are independently available through the UI and HTTP API.

Diagnostics reports output FPS, CPU-side submission time, command-buffer GPU timing when available, process CPU/memory, late submissions, frames skipped under GPU backpressure, active decoders, NDI format and a source-frame memory estimate. GPU utilization and VRAM are explicitly reported as unavailable when macOS does not expose those counters to this renderer.

## Scope of this rebuild

This is a fresh, performance-oriented base rather than the previous large show-production application. It focuses on local image/video playback, a single NDI receiver, projective surface mapping, polygon and image alpha/luminance masks, physical/virtual output canvases, calibration patterns, cut/crossfade/fade-through-black/dip-to-colour/directional-wipe scene transitions, timed cue advancement and simple HTTP triggers. Output NDI publishing, advanced effect stacks, multi-input audio routing, mapping preset collections, multi-layer scene automation and deep GPU telemetry are not part of this initial rebuild.
