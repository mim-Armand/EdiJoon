# EdiJoon

**Tandem** is the default EdiJoon editor on Mac, iPad and iPhone. It pairs a large playhead view and a reference monitor with small OUT and IN previews. The timeline has two independent video layers and their linked audio.

## Edit in Tandem

[Watch the 13-second demo](Design/TandemRanges.mp4) of folding tracks, hovering over audio and selecting clip ranges. The silent recording uses scripted gestures in the native prototype.

![Four iPhone portraits showing expanded tracks, folded tracks, a video range and an audio range](Design/TandemPortrait.png)

Open an iPhone simulator capture at full resolution: [All layers](Design/portrait/iphone-expanded.png) · [Collapsed](Design/portrait/iphone-folded.png) · [Video selection](Design/portrait/iphone-picture.png) · [Audio selection](Design/portrait/iphone-sound.png).

Use the **V** and **A** chevrons independently. Fold video to see the visible cut on one row or audio to see the combined waveform. Hover over audio to give the waveform more room. The video rows return to their previous height when the pointer leaves.

Drag across a clip body or waveform in either direction to select a range. The gold outline stays within that clip. The readout shows the track and frame count. Jump to either end, play the range with **Space**, or clear it with **×**. The playhead stays parked during selection. The striped grip still moves the shot.

Double-click or double-tap the playhead or reference view, or use its corner arrows, to give it the entire viewing area. The timeline stays available. Tap OUT or IN to visit the adjacent frame. Use **Fill window** for the whole workspace with playback controls. On tall screens the crop button switches between fitting the entire frame and filling the view. It only changes the preview.

| Shortcut | Result |
| --- | --- |
| 1, 2 | Maximize the playhead or reference |
| F | Maximize the playhead or restore all viewers |
| Shift-F | Toggle the full window |
| Esc | Step back from a maximized view or clear the range |
| L | Fold or expand video layers |
| W | Fold or expand audio layers |
| M | Toggle the Move tool |

Drag the striped grip on **Deep blue** left until it sits above **First light** at six seconds. **V2** plays over **V1**. The reference shows the same instant on V1 during an overlap unless you have pinned a frame or are skimming. Click the lower clip or its reference to select and edit it while V2 keeps playing on top. OUT and IN show adjacent visible shots, including the frame where V1 resumes.

Drag vertically to change layers and horizontally to change timing. The outline shows the destination and snaps to nearby free edges. A red drop preview means the destination is occupied. Releasing there or outside the video tracks cancels the move. The clip menu also offers a layer change and one-frame nudges. Each move takes one undo. Moving, trimming and removing leave other shots in place. Uncovered gaps play black.

## Explore the paired views

![Twelve native editing layouts during a skim](Design/PairedOverview.png)

Watch the [Tandem demo](Design/Tandem.mp4). The pointer zooms in, previews several shots, leaves the timeline and then clicks to select a frame. This silent recording uses scripted gestures in the native prototype.

Open [Design/index.html](Design/index.html) locally. **Grid** shows the collection. **Compare** puts two designs side by side. Toggle **Rest / Skim** to compare the parked and expanded timelines, or press **D** to watch the demo. Use **1**, **2** and **3** for Mac, iPad and iPhone. The 72 new screenshots are SwiftUI renders at representative sizes on a Mac. On-device typography and system controls can differ.

| Design | Interaction to try | Mac | iPad | iPhone |
| --- | --- | --- | --- | --- |
| 01 Tandem | Keep the main frame large with a second monitor over OUT and IN. | [Mac](Design/fusions/01-review.png) | [iPad](Design/fusions/ipad/01-review.png) | [iPhone](Design/fusions/iphone/01-review.png) |
| 02 Balance | Pull the handle between two views to change their relative size. | [Mac](Design/fusions/02-review.png) | [iPad](Design/fusions/ipad/02-review.png) | [iPhone](Design/fusions/iphone/02-review.png) |
| 03 Inset | Drag the reference image and snap it to a corner. | [Mac](Design/fusions/03-review.png) | [iPad](Design/fusions/ipad/03-review.png) | [iPhone](Design/fusions/iphone/03-review.png) |
| 04 Triptych | Keep the current frame centered. Skim to replace its earlier or later neighbor. | [Mac](Design/fusions/04-review.png) | [iPad](Design/fusions/ipad/04-review.png) | [iPhone](Design/fusions/iphone/04-review.png) |
| 05 Wipe | Pull a divider across the current frame to reveal a second shot. | [Mac](Design/fusions/05-review.png) | [iPad](Design/fusions/ipad/05-review.png) | [iPhone](Design/fusions/iphone/05-review.png) |
| 06 Shelf | See the previous exit, reference and following entrance beneath the big picture. | [Mac](Design/fusions/06-review.png) | [iPad](Design/fusions/ipad/06-review.png) | [iPhone](Design/fusions/iphone/06-review.png) |
| 07 Portrait | Move a 9:16 guide to check a vertical crop alongside the wide original. | [Mac](Design/fusions/07-review.png) | [iPad](Design/fusions/ipad/07-review.png) | [iPhone](Design/fusions/iphone/07-review.png) |
| 08 Switcher | Tap a shot in the contact sheet to pin it as the comparison. | [Mac](Design/fusions/08-review.png) | [iPad](Design/fusions/ipad/08-review.png) | [iPhone](Design/fusions/iphone/08-review.png) |
| 09 Detail | Drag a focus box to inspect a small region at 3×. | [Mac](Design/fusions/09-review.png) | [iPad](Design/fusions/ipad/09-review.png) | [iPhone](Design/fusions/iphone/09-review.png) |
| 10 Cascade | Tap the exposed edge of an overlapping card to visit that frame. | [Mac](Design/fusions/10-review.png) | [iPad](Design/fusions/ipad/10-review.png) | [iPhone](Design/fusions/iphone/10-review.png) |
| 11 Scope | Align horizontal movement in two panoramic views. | [Mac](Design/fusions/11-review.png) | [iPad](Design/fusions/ipad/11-review.png) | [iPhone](Design/fusions/iphone/11-review.png) |
| 12 Cinema | Keep a small reference in the corner of an edge-to-edge picture. | [Mac](Design/fusions/12-review.png) | [iPad](Design/fusions/ipad/12-review.png) | [iPhone](Design/fusions/iphone/12-review.png) |

## Work with the two views

- **Skim** to see a candidate frame in the second view. The three-frame popover shows the exact frame at the hairline with its −1 and +1 neighbors. At the beginning and end of the sequence, unavailable frames stay blank.
- **Pin** a reference with **P**. Move to another shot. A skim temporarily replaces the reference and leaving brings it back. Editing the sequence clears the pin.
- **Inspect a cut** with **I**. OUT is the last frame of the preceding clip. IN is the first frame of the following clip. Tap one to visit that frame. Choose **Enlarge program** in the design menu for a single large viewer.
- **Change the tracks** with **L** for video and **W** for audio. Folding preserves the layers and their timing.
- **Navigate the whole edit** with the picture strip. Drag the highlighted region to pan, or pull either end to change zoom. Tap to center and double-tap to fit. The red marker shows the playhead. The other marker follows the skim.

On smaller devices the design menu includes the pin, waveform and enlarged program controls. The playhead, cut and undo history stay with you as you change designs.

## Try the gestures

Run the macOS or iOS scheme in [EdiJoon.xcodeproj](EdiJoon.xcodeproj). Choose a timeline at the top left. On Mac, **⇧⌘[** and **⇧⌘]** cycle through the active collection. The question mark opens a gesture guide.

- **Preview.** Hover or hold a finger still for 320 ms. A hairline shows the exact candidate frame above it. The timeline gradually expands nearby and compresses the surrounding area without losing the visible ends. Click or lift inside the strip to seek. Move the pointer away without clicking or lift outside to cancel.
- **Navigate.** Drag the ruler, a gap or the overview to pan. On Mac, scroll or hold **⌥** while dragging. Pinch or use **⌘** or **⌥** with the scroll wheel to zoom around the pointer. Tap the zoom value to fit the full edit. Reduce Motion disables the animated warp and momentum.
- **Read a clip.** Its first and last frames anchor the strip. If only one fits, the endpoint closest to the saved playhead wins. **K** marks a frame for priority. Remaining slots repeatedly divide the largest gaps. Markers follow their source frames across splits.
- **Move.** Double-tap and drag, hold the striped grip, drag it directly with a mouse or enable **Move** with **M**. Drop the clip in free space on either video track. One **⌘Z** undoes the whole move.
- **Edit.** Use the arrows for single frames, **Space** for playback and **B** to split. The extra tools include trim, mute, move and remove. **⌘J** opens Joon on Mac.

## What runs locally

*Passages* is a silent 23-second sample with six animated scenes drawn in SwiftUI. The waveform and audio controls illustrate the design. This prototype has no media import, decoder, sound output, export, hosted AI or project storage. Relaunching restores the sample.

SwiftUI draws the interface and caches miniature frames. AppKit and UIKit deliver gestures. The C++20 core works in integer frames at 30 fps and handles splits, trims, removal, ordering, clip gain and undo/redo. [TimeLens.cpp](Sources/CutCore/TimeLens.cpp) computes thumbnail samples, zoom, pan and nine invertible time mappings so drawing and hit testing agree.

## Collaborate with an agent

Select **Joon** and share a JSON snapshot. A collaborator can return one proposed operation. Paste it into Joon, inspect the change and choose **Apply** or **Discard**. The quick suggestions are deterministic examples. No project information leaves the device automatically.

For example, on a fresh cut, this shortens the second shot by 24 frames. Copy the actual `projectID` and `revision` from the snapshot first.

```json
{"projectID":"4FC02A0F-1E8B-48E0-B17E-EF658ECF6652","revision":0,"clipID":2,"action":"trim","value":24}
```

| Action | Value |
| --- | --- |
| trim | Positive whole frames to remove from the tail, leaving at least one |
| split | Whole frames from the clip start to the cut, strictly inside the shot |
| move | Include `layer` (0 for V1, 1 for V2) and set `value` to the absolute start frame. Omit `layer` and pass −1 or 1 for a single-frame nudge, or a one-shot reorder in the earlier still-image studies. |
| volume | Linear gain from 0 through 2 |
| remove | 0, keeping at least one shot in the project |

The snapshot includes each shot’s project `position`, source `in` frame and `layer`. A placement must fit entirely on its row within the 24-hour project range. The review checks the project ID, revision and stable clip ID. Undo advances the revision so an old proposal cannot silently reapply. The shared operations and validation are in [Agent.swift](Sources/Studio/Agent.swift) and [CutCore.h](Sources/CutCore/include/CutCore.h).

## Earlier timelines

Use the collection picker in the gallery or choose **Original 9 timelines** in the app. The [first timeline overview](Design/TimelineOverview.png) and [Glide demo](Design/Glide.mp4) are also available.

<details>
<summary>Browse the original nine timelines</summary>

| Design | Interaction to try | Mac | iPad | iPhone |
| --- | --- | --- | --- | --- |
| 01 Glide | Skim picture and waveform together while the red playhead stays parked. | [Mac](Design/timelines/01-review.png) | [iPad](Design/timelines/ipad/01-review.png) | [iPhone](Design/timelines/iphone/01-review.png) |
| 02 Loupe | Inspect a frame in a round magnifier above a perforated filmstrip. | [Mac](Design/timelines/02-review.png) | [iPad](Design/timelines/ipad/02-review.png) | [iPhone](Design/timelines/iphone/02-review.png) |
| 03 Match | Compare the current shot and a candidate side by side, with neighboring frames below. | [Mac](Design/timelines/03-review.png) | [iPad](Design/timelines/ipad/03-review.png) | [iPhone](Design/timelines/iphone/03-review.png) |
| 04 Tide | Line up a cut with a peak on the enlarged waveform. | [Mac](Design/timelines/04-review.png) | [iPad](Design/timelines/ipad/04-review.png) | [iPhone](Design/timelines/iphone/04-review.png) |
| 05 Slate | Reorder numbered shot cards and check their opening and closing frames. | [Mac](Design/timelines/05-review.png) | [iPad](Design/timelines/ipad/05-review.png) | [iPhone](Design/timelines/iphone/05-review.png) |
| 06 Navigator | Zoom into a small range and drag the overview above it to move across the edit. | [Mac](Design/timelines/06-review.png) | [iPad](Design/timelines/ipad/06-review.png) | [iPhone](Design/timelines/iphone/06-review.png) |
| 07 Theatre | Review shots over the full-bleed picture with a low-profile strip. | [Mac](Design/timelines/07-review.png) | [iPad](Design/timelines/ipad/07-review.png) | [iPhone](Design/timelines/iphone/07-review.png) |
| 08 Stagger | Check adjoining shots on alternating lanes without changing their sequence. | [Mac](Design/timelines/08-review.png) | [iPad](Design/timelines/ipad/08-review.png) | [iPhone](Design/timelines/iphone/08-review.png) |
| 09 Shuttle | Step through the two frames before and after a possible cut. | [Mac](Design/timelines/09-review.png) | [iPad](Design/timelines/ipad/09-review.png) | [iPhone](Design/timelines/iphone/09-review.png) |

</details>

## Earlier studies

The design menu includes **Earlier studies**. In the gallery use **?** and follow the link to the [original twelve concepts](Design/Overview.png). These use six original AI-generated stills from *Northbound*. Grade and Compare explore color adjustment and treatment previews.

<details>
<summary>Browse all twelve</summary>

| Design | Interaction to try | Mac | iPad | iPhone |
| --- | --- | --- | --- | --- |
| 01 Cutline | Scrub the ruler and split a shot. | [Mac](Design/shots/01.png) | [iPad](Design/shots/ipad/01.png) | [iPhone](Design/shots/iphone/01.png) |
| 02 Orbit | Open the radial controls over the image. | [Mac](Design/shots/02.png) | [iPad](Design/shots/ipad/02.png) | [iPhone](Design/shots/iphone/02.png) |
| 03 Script | Seek to a word and cut a phrase. | [Mac](Design/shots/03.png) | [iPad](Design/shots/ipad/03.png) | [iPhone](Design/shots/iphone/03.png) |
| 04 Duet | Compare a local suggestion with the current cut. | [Mac](Design/shots/04.png) | [iPad](Design/shots/ipad/04.png) | [iPhone](Design/shots/iphone/04.png) |
| 05 Mixer | Adjust dialogue gain for the selected shot. | [Mac](Design/shots/05.png) | [iPad](Design/shots/ipad/05.png) | [iPhone](Design/shots/iphone/05.png) |
| 06 Canvas | Drag cards to arrange them. Use arrows to resequence. | [Mac](Design/shots/06.png) | [iPad](Design/shots/ipad/06.png) | [iPhone](Design/shots/iphone/06.png) |
| 07 Precision | Inspect both sides of a cut and trim by frame. | [Mac](Design/shots/07.png) | [iPad](Design/shots/ipad/07.png) | [iPhone](Design/shots/iphone/07.png) |
| 08 Story | Reorder the contact sheet to change the narrative. | [Mac](Design/shots/08.png) | [iPad](Design/shots/ipad/08.png) | [iPhone](Design/shots/iphone/08.png) |
| 09 Poster | Position a title in a vertical composition. | [Mac](Design/shots/09.png) | [iPad](Design/shots/ipad/09.png) | [iPhone](Design/shots/iphone/09.png) |
| 10 Grade | Shape a look with three color wheels. | [Mac](Design/shots/10.png) | [iPad](Design/shots/ipad/10.png) | [iPhone](Design/shots/iphone/10.png) |
| 11 Compare | Wipe between the original and a proposed treatment. | [Mac](Design/shots/11.png) | [iPad](Design/shots/ipad/11.png) | [iPhone](Design/shots/iphone/11.png) |
| 12 Pulse | Snap to a cue and split on the grid. | [Mac](Design/shots/12.png) | [iPad](Design/shots/ipad/12.png) | [iPhone](Design/shots/iphone/12.png) |

</details>

## Local builds

Requires Xcode with Swift 6 and the macOS 15 or iOS 18 SDK or later. The checked-in Xcode project builds without third-party packages. If you change the target structure, regenerate with XcodeGen using [project.yml](project.yml).

```sh
Scripts/build.sh test
Scripts/build.sh bundle
Scripts/build.sh ios
Scripts/build.sh fusions
Scripts/build.sh timelines
Scripts/build.sh render
```

Set `EDIJOON_SCRATCH` to a reusable absolute build directory if desired. The bundle command produces a locally signed Mac prototype. The iOS command builds for Simulator. Use fusions for the twelve paired layouts, timelines for the first nine timelines and render for the original workspaces. To launch an individual paired design, pass --paired followed by its number, 1 through 12. Local checks do not use GitHub Actions.

## License

[MIT](LICENSE) © 2026 mim-Armand and EdiJoon contributors.
