# EdiJoon

Twelve ways to edit the same short film on Mac, iPad and iPhone. Each experiment asks where the controls should appear, what an agent can suggest, and how to keep the person editing in control.

![All twelve editing workspaces](Design/Overview.png)

## Explore the designs

Open [Design/index.html](Design/index.html) from a local copy of the repository. The gallery is self-contained. Use **1**, **2** or **3** for Mac, iPad or iPhone, **G** for the grid and **C** to compare. Click a preview to zoom. The 36 previews are native SwiftUI renders at representative window sizes. The mobile previews use the Mac rendering host, so system chrome and font metrics may differ on a device.

For hands-on editing, open [EdiJoon.xcodeproj](EdiJoon.xcodeproj) in Xcode and run the macOS or iOS scheme. Choose a design from the top left. On Mac, use **⇧⌘[** and **⇧⌘]** to cycle, **⌘J** to review an edit, and **⌘Z** to undo. The shared timeline stays with you as you switch designs.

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

## What runs locally

The sample sequence uses six original AI-generated stills from a fictional travel film, *Northbound*. The playhead advances through these shots at project time. The waveform, transcript and extra audio stems illustrate the interaction. There is no media decoder, sound playback, export, cloud model or project storage in this design prototype.

SwiftUI handles the display and input. A C++20 timeline works in integer frames at 30 fps. It handles splits, trims, removal, ordering, clip gain and undo/redo. No source media is copied into the edit history. Local presentation choices such as a grade, title, cue marks or board positions last only while their design is open. Relaunching restores the sample.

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

## Local builds

Requires Xcode with Swift 6 and the macOS 15 or iOS 18 SDK or later. The checked-in Xcode project builds without third-party packages. If you change the target structure, regenerate with XcodeGen using [project.yml](project.yml).

```sh
Scripts/build.sh test
Scripts/build.sh bundle
Scripts/build.sh ios
Scripts/build.sh render
```

Set `EDIJOON_SCRATCH` to a reusable absolute build directory if desired. The bundle command produces a locally signed Mac prototype. The iOS command builds for Simulator. Rendering updates the local gallery on macOS. Local checks do not use GitHub Actions.

## License

[MIT](LICENSE) © 2026 mim-Armand and EdiJoon contributors.
