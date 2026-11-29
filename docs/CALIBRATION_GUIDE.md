# Church projector calibration guide

Use this guide to map a single projector onto a wall cross and a ceiling. Complete the geometry work with a virtual output first, then refine it on the installed projector.

## Prepare the show

1. Load [Church Starter Show](../Examples/Church%20Starter.promapshow/README.md) or create a new show.
2. In **Project → Settings**, choose the required output frame rate and confirm **Launch in blackout** is enabled if the machine may restart during a service.
3. Open a virtual 1080p output. Confirm **Church Cross** and **Ceiling** are assigned to the same output. Their media, corners, mask points and brightness remain independent.
4. Connect NDI or capture inputs only after the mapping template opens. Assign one source to each surface; use the layer stack when multiple sources need to be composed on one surface.

## Calibrate the physical output

1. Close unrelated windows on the projector display, then open its ProMap output. Confirm the output resolution and orientation in macOS Displays settings.
2. Turn on **Surface Outlines** to identify each surface. Use **Grid** or **Checkerboard** to check scale and orientation. Keep master blackout available while walking between the workstation and projected surfaces.
3. Select **Church Cross**. Drag its four output corners to bound the physical cross. Enter precise corner values or use the symmetric horizontal/vertical keystone controls for fine correction.
4. Choose **Edit Mask** and adjust the numbered polygon vertices to the cross perimeter. Add vertices on edges where the physical outline bends. Use the source-space vertex fields for precise placement; use feather only when a soft edge is intentional.
5. Select **Ceiling** and set its four corners independently. Use **Mesh Warp** only if the ceiling cannot be fitted accurately by four corners. Keep its rectangular source mask unless the ceiling has an irregular boundary or an obstruction.
6. Assign each source and check the picture at normal viewing distance. Adjust **Input Selection** to fit or crop content without moving calibrated output corners. Tune brightness and colour correction per surface.
7. If two projectors overlap, set the edge blend width on each output only after their projected regions align. Test the overlap with a flat colour and a checkerboard; do not use edge blending to compensate for a geometry mismatch.
8. Turn the calibration pattern **Off**, clear blackout, and confirm the live picture on both surfaces. Lock each surface after calibration.

## Save and operate

1. Choose **Project → Save Mapping** for a reusable geometry preset.
2. Open **Playback**, select a cue, check its preview and press **Take Scene**. A scene restores its captured surface geometry and content state, so capture cues only after the geometry is correct.
3. Use **Project → Save Show** after adding media and scenes. Export a portable show bundle when local media must move with the project. Live NDI and camera sources remain external references.
4. Test the FreeShow HTTP controls from **ProMap → Settings → Network**. Use `/v1/status` to confirm cue names, output assignment and source references; test blackout and master intensity before the service.
5. Reopen the saved show and verify the cross and ceiling mappings before the first live use. Keep a separate backup of the calibrated mapping and show file.

## Acceptance checklist

- Both surfaces render through one projector output and can show different sources.
- The cross has no visible spill beyond its polygon at the normal audience viewing position.
- The ceiling perspective and content crop are correct from the installed projector position.
- Output resolution changes do not move normalized mapping coordinates.
- Saving and reopening the show restores surface geometry, source assignments and cue state.
- Blackout, individual surface blackout, cue TAKE and master intensity work from the operator UI and any configured external control.
- A sustained playback run completes without increasing late-frame rate or memory usage over time.

Record the projector model, Mac model, macOS version, output resolution, target frame rate, measured late-frame percentage and playback duration when doing the acceptance run. Do not treat the virtual output as proof of physical calibration or target-hardware performance.
