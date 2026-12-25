# EdiJoon

Nine interactive timeline designs for a native video and audio editor on Mac, iPad and iPhone. All nine share the same cut, frame clock, agent review and undo history.

![Nine timeline designs while skimming](Design/TimelineOverview.png)

## Compare the designs

Watch the [nine-second Glide demo](Design/Glide.mp4) to see the local magnification, a canceled preview and a click that sets the playhead. This silent clip uses scripted gestures in the native prototype with an illustrated pointer.

Open [Design/index.html](Design/index.html) locally. Choose **Grid** to see all nine or **Compare** to put two side by side. Toggle **Rest / Skim** to see how the timeline expands around the hairline. Use **1**, **2** or **3** to switch between Mac, iPad and iPhone. The 54 screenshots come from SwiftUI rendered at representative sizes on a Mac. On-device typography and system UI can differ.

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

## Try the gestures

Run the macOS or iOS scheme in [EdiJoon.xcodeproj](EdiJoon.xcodeproj). Choose a timeline at the top left. On Mac, **⇧⌘[** and **⇧⌘]** cycle through all nine. The question mark opens a gesture guide.

- **Preview.** Hover or hold a finger still for 320 ms. A hairline shows the exact candidate frame above it. The timeline gradually expands nearby and compresses the surrounding area without losing the visible ends. Click or lift inside the strip to seek. Move the pointer away without clicking or lift outside to cancel.
- **Navigate.** Drag immediately to pan with easing, scroll, or drag the overview. Pinch or use **⌘** or **⌥** with the scroll wheel to zoom around the pointer. Tap the zoom value to fit the full edit. Reduce Motion disables the animated warp and momentum.
- **Read a clip.** Its first and last frames anchor the strip. If only one fits, the endpoint closest to the saved playhead wins. **K** marks a frame for priority. Remaining slots repeatedly divide the largest gaps. Markers follow their source frames across splits.
- **Reorder.** Double-tap and drag, hold the striped grip, drag it directly with a mouse or enable **Move** with **M**. Release over a different clip to move there. Release outside to cancel. One **⌘Z** undoes the whole move.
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
| move | −1 for earlier, 1 for later |
| volume | Linear gain from 0 through 2 |
| remove | 0, keeping at least one shot in the project |

The review checks the project ID, revision and stable clip ID. Undo advances the revision so an old proposal cannot silently reapply. The shared operations and validation are in [Agent.swift](Sources/Studio/Agent.swift) and [CutCore.h](Sources/CutCore/include/CutCore.h).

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
Scripts/build.sh timelines
Scripts/build.sh render
```

Set `EDIJOON_SCRATCH` to a reusable absolute build directory if desired. The bundle command produces a locally signed Mac prototype. The iOS command builds for Simulator. The timelines command updates the new gallery captures on macOS. The render command refreshes the earlier studies. Local checks do not use GitHub Actions.

## License

[MIT](LICENSE) © 2026 mim-Armand and EdiJoon contributors.
