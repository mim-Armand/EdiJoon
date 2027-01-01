# EdiJoon

EdiJoon is an open-source video and audio editor for Mac, iPad and iPhone. The **Tandem** workspace pairs a large playhead view and reference monitor with OUT and IN previews, a layered timeline and a picture overview.

[Support](Docs/Support.md) · [Privacy Policy](Docs/Privacy.md)

[Watch the selection demo](Design/TandemSelection.mp4) · [Video range on iPhone](Design/portrait/iphone-picture.png) · [Audio range on iPhone](Design/portrait/iphone-sound.png)

![Tandem on iPhone with unfolded and folded tracks and selections](Design/TandemPortrait.png)

## Welcome

![Welcome screen on Mac with example projects and an audio draft](Design/Welcome.png)

EdiJoon opens to **Welcome** on Mac, iPad and iPhone. Choose **New Project** for an empty timeline, **Open Project** for a linked file or portable project, or select a card under **Recent projects** or **Drafts**. Use **Welcome to EdiJoon** in the editor’s project menu to come back. The **…** menu includes **Open Sample Project**.

Cards show the duration and a frame near the saved playhead, or a waveform for audio-only projects. If a preview is unavailable, you can still open the card to locate missing media. Opening a file from Finder or Files takes you straight to that project.

### Choose Joon’s portrait

Open **Settings** and choose **Chai**, **Tehran ’76**, **The Poet** or **Colorist**. Your choice appears on Welcome, the Joon button and edit reviews. **All four** is the default. It keeps the group icon and picks one portrait for the editor each time you launch EdiJoon.

The choice also updates the Home Screen icon on supported iPhones and iPads. On Mac, it changes the Dock icon while EdiJoon is running. Finder keeps the group icon. The preference stays on your device.

### Find a project

On Welcome or in **Open Recent…**, type part of a project name or press **⌘F** to focus search. Switch between **Recent projects** and **Drafts** to use the same search in either list. Words can appear in any order, and accents and capitalization don’t matter.

Choose **Sort by** to order projects by name, date modified or timeline duration in either direction. EdiJoon remembers each tab’s order on this device. Choose **Recently opened** to restore the original history order. Projects with an unknown date or duration appear last.

### Manage a project

Use the **…** button beside a project in **Recent projects** or **Drafts**. You can also right-click or long-press a card.

- **Rename** changes the file name in its current folder.
- **Duplicate** suggests a free name you can edit. A linked copy shares the original recordings and has its own edits. A portable copy includes its own media.
- **Choose Thumbnail** lets you scrub the saved timeline or step one frame at a time, including with the arrow keys. Choose **Use Frame** to save that timeline position without moving the playhead. Audio-only projects show the waveform at the chosen position. Choose **Automatic** and **Use Automatic** to follow the saved playhead again.
- **Delete Project** asks before moving the project to Trash, including any media inside a portable project. External recordings stay in place. If a storage provider does not support Trash, EdiJoon leaves the project in place.
- **Remove from Recent** only clears that card from history.

If Files grants access to just one document, EdiJoon may ask you to select its containing folder to allow the change.

## Try your own media

1. Choose **New Project**. On iPhone or iPad, tap **Photos** and select images and videos in timeline order, or tap **Files** for stills, video and audio files. On Mac, choose **Import Media** or drop files into the window.
2. The first import sets the starting timeline. Use **Import** on Mac or **+** on iPhone and iPad to add more clips. Later imports append video with linked sound on V1/A1 and standalone audio on A2. You can also add tracks and place material on them from the library. Undo removes the latest addition.
3. Press **Play** or **Space**. Drag a selection to audition part of the edit. Check the waveform and try **Effects** to change the volume of a range.

The Photos picker shares only the images and videos you select. EdiJoon stores a local copy of each item so a draft or linked project can reopen after you change or delete the original in Photos. These copies use device storage and remain after undo or project deletion because other projects can reference them. Use **Save a Copy with Media…** to transfer the edit to another device.

Files and Finder imports stay in place. Keep those source files available for linked projects and local drafts. Compatibility depends on the tracks and codecs AVFoundation can play and compose. Try H.264/AAC in MP4, MOV, or a PCM WAV file.

On Mac, drop media from Finder or choose **Import Media** to grant EdiJoon access. Open project files through Finder or the file picker. Absolute paths passed to `--import` work only for files the app can already read.

If you’re moving from a local build that predates App Sandbox, choose **Save a Copy with Media…** in the older build first. Open that copy in the TestFlight app. The new app stores drafts and recordings in its container. For older drafts, unused takes and queued renders, check `~/Library/Application Support/com.github.mim-Armand.EdiJoon/` in Finder. Open projects or import the media you want to keep and relink missing sources.

## Editing tools

Open the mint grid next to Import or press **⇧⌘T**. On a hardware keyboard, **⌥⌘1** through **⌥⌘8** open the panels in order. Turn on **Larger editing controls** in the grid for more space around controls.

Choose **Find a command** or press **⌘F** in the grid to search Edit, Create and Studio together. Try **detach sound**, **voiceover** or **blur faces**. Press Return to open a single available match. **All tools** takes you to the group that contains the open tool.

1. **Media library** keeps sources available after their last clip is removed. Add media without placing it, search by filename, then compare an excerpt with the playhead. Set **In** and **Out** with I and O. Both endpoints are included. For stills, choose a duration. Append, insert, overwrite or replace the selected clip while keeping its length.
2. **Scene & range** selects whole clips across tracks or the portions between marked frames. Group, copy, move or delete the selection, or save the interval for export. Undo restores deleted clips even after the timeline is cleared.
3. **Tracks & sync** adds, renames, reorders and locks tracks. Choose **Show on timeline** to reveal a track. Hide picture, mute audio or solo one or more tracks. Detach audio and trim it separately for a J-cut or L-cut. If the sound slips, check the offset here and resync or relink.
4. **Canvas** offers automatic source matching or a project aspect ratio, long edge and frame rate. Rate changes round edit points to the new clock.
5. **Picture** crops and transforms each layer. Use **Inset** for picture-in-picture. Try a fade to color or dissolve when adjacent shots have spare frames.
6. **Titles & captions** places text, lower thirds and credits. Import and edit SRT or WebVTT cues, export a separate subtitle file or burn captions into the picture.
7. **Mixer** adjusts gain and stereo pan. Watch the track and master peaks while playing imported sound.
8. **Project care** shows local versions, offline sources and storage. Restore a version as a copy. For missing files, choose a folder and confirm ambiguous matches. Recovery points store editing decisions and still need the original media. Moving a Photos copy into recovery leaves it on disk.

## Creator tools

Choose **Editing tools → Create** or open a panel from the Tools menu. For a first edit, open **Practice & help** and try splitting and muting a four-second sound clip. The lesson has its own undo history. You can search by task to find a tool.

- **Media library** organizes recordings with bins, tags, favorite and rejected ranges, and saved searches. Match the frame at the playhead or find other uses. Choose tracks and audio channels when working with multistream recordings.
- **Capture & proxies** lets you preview a camera or record the screen. On iPhone and iPad, screen capture covers this app. Check the selected input and avoid displaying private information while recording. Generated proxies speed up preview. Set a cache budget or clear cached waveforms, previews and proxies here. Keep the original files for export.
- **Slip & slide** previews a different part of the same recording or moves a shot by adjusting its two neighbors. Trim a clip first to give it spare frames.
- **Markers & timecode** accepts a frame number or hours, minutes, seconds and frames separated by colons. Add a searchable timeline note, clip marker or chapter. Use **Shuttle & compare** for forward review or silent reverse scrubbing at 1×, 2× or 4×. Save up to 16 stills with the project, compare them side by side or drag the wipe. Export the frame as a PNG.
- **Color & motion** includes color correction, keyframes, easing, shake reduction and horizon adjustment. Speed, reverse and freeze create local media. The original stays in the library. Use the timeline to check the sound.
- **Sequences** keeps multiple cuts with their own tracks, settings and markers. They share the library and reference stills. Duplicate a sequence before trying another cut.
- **Render queue** saves each job with its own edit decisions. Keep the app open and the sources available. After an interruption, choose **Retry**. Export chapter times or queue one file per chapter. A compact portable copy includes the active sequence and used source intervals with trim and transition margins. Check what will travel, including hidden picture, muted audio and metadata embedded in copied frames. Use **Save a Copy with Media** to keep full originals.
- **Controls & layouts** saves panel sizes and control spacing on this device. Reassign Split, Move, Mark and Trim here. The keyboard table below lists the defaults. The interface follows the system language, with Spanish and Persian translations. Timeline time runs left to right.

## Studio tools

Open **Editing tools → Studio** on Mac, iPad or iPhone. Import your own recordings to use analysis, rendering and delivery. The illustrated sample works for practicing frame feedback. Use the Studio submenu in the Mac command bar for direct access.

- **Multicam** aligns two to six recordings by timecode or waveform. Check the offsets, choose the continuous sound source and set angle changes.
- **Nested scenes** turns a whole cut or complete shots from a marked range into a reusable playback file. Open its original shots, edit and choose **Refresh all uses**. Keep the same length and media layout. Refresh inner scenes before outer scenes. Exporting a cut with a stale render or sharing a project with a stale scene requires a refresh.
- **Compare cuts** plays the overlapping part of two sequences side by side. Match starts, a common marker name or the source frame at the playhead. Listen to the active cut and jump between changes.
- **Advanced picture** supports feathered masks, green keying, tracked blur with manual corrections, variable speed, scopes, color lookup tables and input color profiles. Check fast motion and the edges of a key at full size.
- **Advanced sound** adjusts sync and trim with sample precision. Group dialogue, music and effects and export aligned stems. **Transcript edit** uses caption timing to move or remove passages. Preview the result with sound.
- **Joon → Assist** also opens **Suggested rough cut** and **Privacy review**. Build a separate sequence from favorite takes or phrases. Scan one shot and all captions, check the proposed regions and listen before applying. The scan samples at most 24 frames per shot. Check the entire export for missed information. Mutes also redact overlapping captions in every language in the active cut. Check other sequences separately. Projects, proxies, raw batch inputs and earlier versions can still contain sensitive material.
- **Frame feedback** stores a version label, frame, author, comment and drawing. Resolve a note or reopen it at the current frame on a later cut. Drawings stay out of video exports.
- **Masters & versions** offers supported ProRes and HDR formats, transparent graphics, a ZIP of PNG frames, 24-bit PCM, CMX 3600 EDL and reframed versions. Check the interchange report for details lost on a round trip. Review and adjust tracked framing before queueing. EDL exchange supports a single track of non-drop straight cuts. Speed ramps create SDR recordings. Scopes sample the graded source before compositing.
- **External display** puts the picture on an extended screen. Turn off display mirroring to keep controls on your device. **Batch presets** saves trims, audio fades, gain, look, title and output choices on this device. Select original recordings and preview before queueing.

### Work across devices

Choose **Sync & handoff** and use one dedicated folder per project in iCloud Drive or another shared file provider. Set up the project, publish and save your local edit. Each version collects the library and timeline with original recordings. Turn on preview transfer to include available proxies. Check storage and let the provider finish syncing.

On the other device, select the same folder and open a version to make an independent offline copy. Share its device code with the owner to request publishing access. Only the editor holding the active sequence lock can publish a whole project. Move the lock after changing sequences. Publish before handing off.

Refresh when you reconnect. If versions diverge, open a shared copy or deliberately publish your local edit as the next version. Prior versions remain available. There is no automatic edit merge. Use this with trusted collaborators. Device roles coordinate publication inside the app. Use your storage provider’s permissions to control access to the files.

## Voice, sound and subtitles

On Mac, EdiJoon requests microphone access when you choose **Record after 3 seconds** for a voiceover, or start a camera or screen recording with **Include microphone** selected. Opening Voiceover, previewing a camera or display, and changing the toggle leave the microphone off. For a screen take, EdiJoon checks that the selected display is available before asking for microphone access.

Playback follows your Mac’s current sound output, including interfaces with both inputs and outputs. Until you choose whether to grant microphone access, EdiJoon plays through the output channels of a combined interface and processes audio from files. It leaves your Mac’s sound settings alone. You can also play and export with microphone access denied. Recording runs inside **EdiJoon.app**. The app no longer installs, launches or needs a separate recorder.

On Mac, compact copies preserve HLG or PQ HDR and transparency with a combined audio interface, even before you decide on microphone access. For these movies, EdiJoon copies the selected ProRes frames directly or re-encodes the selected video interval. It reads sound from the file and keeps the tracks separate as 48 kHz, 24-bit PCM. Use **Save a Copy with Media** if you need the original encoding, Dolby Vision metadata or a format the Mac can’t trim.

Choose **Allow** if you want to record audio in **EdiJoon**. If you previously granted access to **EdiJoon Recorder**, macOS may ask once for EdiJoon itself. macOS remembers that choice for voiceover, camera and screen takes across relaunches and updates signed with the same identity. If you previously denied access, change it in **System Settings → Privacy & Security → Microphone**. Camera and screen access have separate controls. If macOS asks you to reopen EdiJoon after granting screen access, relaunch it and start the take again.

Place the playhead where the narration should start. In **Voice & sound → Record voiceover**, connect headphones if you want to hear yourself. Start the three-second countdown, watch the input meter, then stop and listen. You can discard a take and try again. Add the take before leaving the panel to keep it on a new audio track. Undo removes that edit in one step.

Open a recording in **Voice & sound**. Draw the volume curve with a finger, Pencil or pointer, or set a level at an exact frame. To lower music under dialogue, select the music and choose an overlapping voice track. Automatic ducking detects louder passages on that track and adds editable volume points. Use a track with isolated speech for best results. **Cleanup** reduces low-level noise, hum, sibilance and room tails. **Tone** adjusts EQ, compression and peak limiting. Listen to the clip and switch Bypass to compare, then apply your changes. **Master loudness** measures the stereo mix and suggests a gain change toward your target, subject to a −1 dBFS sample peak ceiling and the mixer’s gain limit. Measure again after applying.

In **Titles & captions → Transcribe speech**, select a recording, spoken language and optional speaker name. Recognition runs on device when available. Other languages require explicit permission to send audio from that clip to Apple. Edit words, timing and speaker labels in the generated captions. You can rename a speaker across one language track. Choose the language before importing SRT or WebVTT, then select the language to burn into the movie or export as a separate subtitle file. Set text direction to Automatic, Left to right or Right to left for individual cues.

## Save and reopen a project

Use the menu in the upper left on any device. On Mac you can also use **File**.

- **Save Project** writes a small `.edijoon` file with your timeline, clip positions and source ranges, volume, color effects, priority marks, project format, playhead and active clip. **Save Project As…** creates a separate version. On Mac, closing the window or quitting prompts you about any remaining unsaved edits.
- **Open Project…** restores those decisions with a fresh undo history. You can also open a project from Finder or Files. If media has moved, choose **Locate…**, select the original or a compatible replacement and save the project to remember the new link.
- A linked project references footage in place. Choose **Save a Copy with Media…** to move it to another device. Project files may reveal file names and location information in bookmarks. Share the exported movie when someone just needs to watch.

## Autosave and Open Recent

Autosave is on by default. Change it under **Settings → Projects**. EdiJoon saves after two seconds without edits, during continuous editing and before switching projects. Untitled work becomes a local draft. Choose **Save Project** to give a draft a permanent name and location. If the file changed elsewhere, use **Save Project As…** to preserve both edits.

Choose **Open Recent…** in the project menu for the last 12 projects and the **Drafts** tab. The Mac File menu also lists recent projects directly. History and drafts are local to this device. Clearing the list keeps your files and drafts. Drafts link to original media.

## Move an edit between devices

1. Choose **Save a Copy with Media…** after importing footage. Review the number of files and the estimated size. Choose a fresh name and destination.
2. Transfer the entire `.edijoonbundle` package via AirDrop or iCloud Drive. Let it finish transferring before opening it on the other device.
3. Choose **Open Project…** on your Mac, iPad or iPhone and select the package. Edits and new imports save inside the opened package. Creating the copy leaves your original project open.

A portable copy includes the full audio and video files used in the timeline, including trimmed-out material. It keeps effects, layers, marks, frame rate and resolution. The destination device must support the original codecs. Changes to separate copies do not sync automatically. Removing a clip from an opened package leaves its media available for undo. Make a fresh copy with media to include only sources in the current edit.

## Export the edit

Choose **Export** after importing media. Review the file name, resolution, frame rate and audio. On iPhone and iPad, choose **Photos → Save to Photos** to add a new movie to your library. Allow EdiJoon to add videos when prompted. You can always choose **Files** instead.

Choose the full edit or the interval marked in **Scene & range**. Use MOV or MP4 for movies, M4A or WAV for audio, including the mix from a video project. Check the estimated size, available space and warnings before rendering. Save frequently used settings as a preset. Cancelling during rendering leaves the destination untouched. On Mac, export protects source files, including clips retained for Undo. On iPhone and iPad, Files handles replacement confirmation. Choose a new name to preserve the original.

By default, the first imported picture sets the canvas and timeline clock. A 3840 × 2160 clip at 29.97 fps uses that resolution and the exact 30000/1001 rate. Portrait orientation is respected. Mixed formats fit inside the same canvas at their original speed. Variable-rate footage uses a constant project rate based on its nominal frame rate. The editor caps the live preview at 1080p. Export defaults to the project dimensions and reports unsupported formats if encoding fails.

## Customize the timeline

Open **Settings** from the project menu or press **⌘,** on Mac. Switch off **Fish-eye magnification** or adjust strength from 10% to 200%. Hover or drag over the miniature timeline to test the setting. The precision hairline and frame previews remain available with magnification off. Preferences persist on the device.

## Edit a selection

Drag across a picture or waveform in either direction. Drag either gold handle to refine the first or last frame. Each handle stops at the other end or the edge of the shot. VoiceOver actions adjust individual boundaries by one frame.

The toolbar opens just above the selection. Use the frame count below the overview to check the length and the adjacent buttons to visit the first or last frame. **Space** previews the range.

| Tool | What it does |
| --- | --- |
| Cut | Copies the selected frames into EdiJoon’s clipboard and leaves a gap. |
| Copy | Keeps the clip in place and saves just the selection, including its gain and color. |
| Delete | Removes the selected frames without replacing the clipboard. |
| Ripple | Deletes the interval and pulls later clips forward. **All tracks** includes hidden and overlapping clips and adjusts captions, titles, markers and the marked export range. Frame feedback stays with the reviewed version. |
| Move | Tap a free destination or drag the selection to another time or layer. Green indicates a valid destination. Red indicates an occupied one. |
| Effects | Select video for Monochrome, Warm, Cool, Vivid or Original. Select audio for mute and volume changes. |
| Clear | Dismisses the selection without editing the clip. |

Audio and picture stay linked during structural edits. Color and volume changes affect only the selected medium and frames. Other clips keep their timing unless you choose Ripple or close a gap. Each edit takes one undo.

The clipboard button appears after **Cut** or **Copy**. Paste at the playhead, choose a location, or append to the project. Pasting at the playhead tries the source track first, then other compatible tracks. If none have room, choose a free destination. The clipboard lasts for the current session.

To keep a clip’s start time when moving it, open **More clip tools** and choose **Move to track**. Track numbers distinguish tracks with the same name. Locked, occupied or incompatible destinations are unavailable.

## Refine a cut

Select a clip, then choose **Trim, roll and fade** beside the scissors or press **T**. The timeline zooms in for small clips. Drag the bright handle or slide horizontally anywhere on the tracks. Tap **−** or **+** to adjust a single frame. Release to commit one edit. Drag well above or below the tracks to cancel. **Done** restores the regular controls.

- **Trim start** and **Trim end** shorten a shot or restore footage up to the source or a neighboring clip. The counts show how many frames you can move each way. To close empty space without trimming, seek into a gap and choose its lane under **More clip tools**.
- **Roll start** or **Roll end** moves the cut between touching clips on the same lane. Watch the last outgoing and first incoming frames together. Extending one shot shortens the other by the same amount.
- **Fade in** and **Fade out** adjust a clip’s sound. Drag inward to lengthen the fade. **Crossfade** overlaps the two recordings using spare source audio and leaves picture timing intact. If there is no spare audio, trim a shot, close the gap and try again. A crossfade replaces single fades on the shared edge. The tool menu includes duration presets and **Remove fade**.
- **Loop** plays around the selected edge. Choose how many seconds to hear on each side from the tool menu. Adjust the cut while looping to hear the change after release. The sample project is silent.
- Fades follow the audible part of a clip, even when the picture runs longer. Keep splits and selection edges clear of existing fades when applying a look or changing volume. A crossfade needs room for its full duration on each side of the cut. EdiJoon warns you if a split would shorten a fade.
- **Snapping** aligns either end of a moving clip or selection with nearby edges, priority frames and the playhead. It also helps when trimming and rolling. The gold line shows the winning position. Use the opposing arrows to toggle snapping or hold Shift on Mac to bypass it.

Projects that use audio fades need a version of EdiJoon that supports them. Keep a separate copy if you need to return to an older build.

## Navigate the edit

- **Fold tracks** with the V and A chevrons. A folded picture shows the visible cut. Folded audio combines waveforms. Hover over audio for a taller waveform.
- **Inspect** a frame by hovering or holding a finger still. The lens magnifies nearby frames and the bubble shows the previous, current and next frames. Click or release inside the timeline to seek. Move away or lift outside to cancel.
- **Pan** using the ruler, a gap, the picture overview or Option-drag. Pinch to zoom. Drag either end of the overview window to change its span. Double-tap the overview to fit the project.
- **Move a whole shot** using its striped grip, a double-tap and drag, or the Move tool. V2 plays above V1. When both overlap, the reference viewer shows the lower clip unless a different frame is pinned or being previewed.
- **Move standalone audio** with the Move tool or a double-tap and drag on the waveform. Each pair of video and audio rows shares placement space.
- **Maximize** the playhead or reference by double-tapping or using its corner arrows. Tap OUT or IN to visit a nearby cut.

| Mac shortcut | Action |
| --- | --- |
| ⌘N, ⌘O | New project, open project |
| ⌘S, ⇧⌘S | Save, save as |
| ⌘E, ⌘, | Export, settings |
| ⌘I | Import media |
| ⌘X, ⌘C, ⌘V, Delete | Cut, copy, paste at playhead, delete |
| ⌘Z, ⇧⌘Z | Undo, redo |
| ⇧Delete | Ripple delete on the selected lane |
| T, S | Open trim tools, toggle snapping |
| ←, →, Space while trimming | Adjust by one frame or toggle loop playback |
| L, W | Fold video, fold audio |
| 1, 2 | Maximize playhead, maximize reference |
| F, ⇧F | Toggle viewer size, fill window |
| Esc | Cancel placement, restore a viewer or deselect |
| ←, →, Space | Step by one frame or play |
| M, B, K | Move a shot, split at playhead, mark a priority frame |
| P, I | Pin reference, inspect the cut |
| ⌘J | Open Joon |

## Sample project and editing limits

*Passages* is the silent 23-second example with illustrated waveforms. Imported media uses decoded pictures and sound. The editor starts with the first picture and audio tracks of each source. The sample and audio-only projects start at 30 fps. The first two tracks accept linked clips. Projects support up to 32 tracks and 4,096 clips. The example can be saved and reopened. Export requires imported media. There is no hosted AI.

See the [media architecture and performance plan](Docs/MediaArchitecture.md) for playback, background work, Metal and CPU fallback, and measurement details.

SwiftUI draws the workspace. AppKit and UIKit capture gestures. Cached thumbnails and waveform paths keep selection drags lightweight. The C++20 core stores edits in integer project frames and commits range edits as single undoable operations.

## Collaborate with an agent

Open **Joon → Review**, choose a clip and try “trim 6 frames then mute”. Local requests use a limited English vocabulary. Choose a marked interval inside one clip to change its volume or remove that range. You can also paste a proposal or an ordered JSON array of up to 64 operations. Compare playback before and after, then apply the whole list with one undo step or discard it.

In **Sharing**, check the exact JSON before sending it. Anonymous clip labels are on by default. You can include caption text or separately render and preview a marked excerpt. Text, voices, images and burned captions can identify people. Nothing is sent automatically.

For example, on a fresh cut, this shortens the second shot by 24 frames. Copy the actual `projectID` and `revision` from the snapshot first.

```json
{"projectID":"4FC02A0F-1E8B-48E0-B17E-EF658ECF6652","revision":0,"clipID":2,"action":"trim","value":24}
```

| Action | Value |
| --- | --- |
| trim | Positive whole frames to remove from the tail, leaving at least one |
| split | Whole frames from the clip start to the cut, strictly inside the shot |
| move | Include `layer` (zero-based track number) and set `value` to the absolute start frame. Omit `layer` and pass −1 or 1 for a single-frame nudge. |
| volume | Linear gain from 0 through 2 |
| remove | 0, leaving other clips in place |

The snapshot includes each shot’s project `position`, source `in` frame and `layer`, gain and look. A placement must fit entirely on its row within the 24-hour project range. The review checks the project ID, revision and stable clip ID. Undo advances the revision so an old proposal cannot silently reapply. The shared operations and validation are in [Agent.swift](Sources/Studio/Agent.swift) and [CutCore.h](Sources/CutCore/include/CutCore.h).

## Local builds

Requires Xcode with Swift 6 and the macOS 15 or iOS 18 SDK or later. The checked-in Xcode project builds without third-party packages. If you change the target structure, regenerate with XcodeGen using [project.yml](project.yml).

```sh
Scripts/build.sh test
Scripts/build.sh bundle
Scripts/build.sh ios
Scripts/build.sh render
```

Set `EDIJOON_SCRATCH` to a reusable absolute build directory if desired. The bundle command produces one locally signed **EdiJoon.app**. Set `EDIJOON_BUNDLE_DIR` to publish it to another folder. The iOS command builds for Simulator. The render command writes Tandem screenshots to Design/Tandem. Local checks do not use GitHub Actions.

### Mac signing and TestFlight

For Mac playback and recording tests, use the signed Xcode app target or `Scripts/build.sh bundle`. The script selects a unique Apple Development identity and verifies hardened runtime, sandbox, recording and file permissions. Set `EDIJOON_MAC_SIGN_IDENTITY` to a specific identity hash if necessary. Use the same team and bundle ID for each update. The SwiftPM executable supports tests and rendering.

To prepare a Mac TestFlight build, increment the Mac build number in `project.yml`, run `xcodegen generate`, select the EdiJoon_macOS scheme and archive for Any Mac. Validate the signed Mac App Store package before uploading it to the existing EdiJoon record. Keep the signing team in `Resources/Signing.local.xcconfig` with `DEVELOPMENT_TEAM[sdk=macosx*]` or select it locally in Xcode.

For live recording tests, copy only EdiJoon.app to an empty folder. Explicitly start a voiceover, grant microphone access and confirm the saved file contains audio. Relaunch and repeat with a camera and screen take, then replace EdiJoon.app with a new build signed with the same identity. Confirm no second microphone prompt. Verify that disabling **Include microphone** produces silent movies. To verify on a combined interface, start a fresh test build with microphone permission undecided. Play a movie to the end, measure levels and export with sound. Confirm that playback uses the same output, input stays idle and microphone access is still undecided on relaunch. Repeat with access denied. For screen recording, check a display take with and without the microphone and verify the decoded tracks. Camera preview and the microphone toggle should also leave permission undecided.

### iPhone and iPad signing

Sign in to your Apple Developer account in Xcode. Create the git-ignored file `Resources/Signing.local.xcconfig` with your team ID in place of the placeholder.

```xcconfig
DEVELOPMENT_TEAM[sdk=iphoneos*] = YOUR_TEAM_ID
```

If your team does not own EdiJoon’s registered bundle ID, add `PRODUCT_BUNDLE_IDENTIFIER[sdk=iphoneos*] = com.example.MyEdiJoon` to the same local file, using a unique identifier for your team.

Open `EdiJoon.xcodeproj`, select `EdiJoon_iOS` and choose a connected device to run the app. For each subsequent upload, increase the platform’s `CURRENT_PROJECT_VERSION` in `project.yml`, regenerate with `xcodegen generate`, select Any iOS Device and choose Product → Archive.

For a release candidate, choose Distribute App → App Store Connect in Organizer. Preserve the project’s build number and leave TestFlight Internal Only off so the same build can go through TestFlight and App Review. Use TestFlight Internal Only for builds intended exclusively for internal testing. Signing certificates and keys stay in your keychain. Verify the processed build and version in App Store Connect before selecting it for review.

### App icon artwork

The [four transparent portraits](Sources/Studio/Art) are shared by the editor and the [icon generator](Scripts/MakeIcons.swift). The generated [icon catalog](Resources/Icons.xcassets) is checked in. To refresh it after changing the art, run these commands from the project root with `EDIJOON_SCRATCH` set to your build directory.

```sh
xcrun swiftc -module-cache-path "$EDIJOON_SCRATCH/modules" Sources/Studio/JoonArtwork.swift Scripts/MakeIcons.swift -o "$EDIJOON_SCRATCH/make-icons"
"$EDIJOON_SCRATCH/make-icons"
```

## License

[MIT](LICENSE) © 2026 mim-Armand and EdiJoon contributors.
