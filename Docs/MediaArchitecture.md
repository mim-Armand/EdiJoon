# Media architecture

The timeline uses integer frames on an exact rational project clock. Playback uses the media clock. A slow UI update can skip a playhead position without delaying the audio or asking the viewer to decode a backlog of frames.

## What runs where

| Work | Owner | Scheduling and bounds |
| --- | --- | --- |
| Gestures, selections, revisions | SwiftUI, AppKit or UIKit and CutCore | The UI thread serializes edits. One C++ transaction appends a batch to independent lane ends. The cut supports 32 tracks, 4,096 clips and 24 hours. |
| File access and metadata | MediaSource and ImportBatch | At most three asynchronous probes. Results return in selection order. The main actor commits only if the originating revision still matches. |
| Playback graph | MediaComposer actor | Builds one immutable AVComposition per edit from source intervals. A cancelled or superseded build cannot replace a newer player item. |
| Audio and picture playback | AVPlayer and AVPlayerLayer | One clock and one composition. AVFoundation schedules decoding and audio output. Main-queue callbacks project time onto the edit grid at most once per changed frame. |
| Color effects | MediaEffects | A serial worker processes effects using render-context buffers. Cancellation waits for all earlier requests to complete. |
| Still frames | StillFrames actor | Deduplicates requests and batches up to eight times per source and quality. Up to three batches run, with one slot reserved for interactive work. The memory cache targets 80 MiB or 384 images. |
| Waveforms | WaveformReader and CutCore | A serial utility executor confines synchronous PCM reads. C++ reduces interleaved samples to peaks. A multiresolution pyramid uses at most about 2 MiB per source. |

## Playback and edits

Media stays local. A source owns the security-scoped grant and immutable identity. The registry releases files no longer reachable from the active cut, project library, undo and redo history, or clipboard. Trims, splits, range copies and undo retain source offsets. Callers can cancel import before commit. Unsupported files are named separately and the valid subset can still import.

Simple projects use visible spans. For layers, transforms, stills and text, preview and export share compositing decisions. A timed index bounds the caption lookup. Explicit gaps and padded tails preserve project time. The first imported picture supplies the automatic canvas. A custom canvas overrides that choice. Changing rates regrids timeline and source boundaries together. The live preview is capped at 1920 × 1080 or the portrait equivalent. Each input is oriented and fitted into that canvas. An audio-only interval has a waveform monitor in the UI.

Each audible track contributes source intervals, gain, fades and stereo pan. Mute and solo decisions are applied before the master gain. A second synchronized contribution supplies the part of the gain above unity. Loud overlapping signals can clip. Preview a selected range to check its level.

The player seeks to the selected start and uses an exclusive end time. The UI parks on the final included frame. A generation token rejects obsolete callbacks, including asynchronous seeks and playback failures. Pause, an edit, or leaving the workspace detaches observers. The sample reel alone uses a simulated clock.

## Precision editing

Trim and roll previews read the two source offsets directly. Only release or a single-frame step sends a transaction to CutCore. A snap index caches project edges and legal start intervals per revision and lifted fragment. Pointer updates search that index and sorted source marks. Moving within a lane updates only the placement preview.

Loop playback uses exclusive end times on the existing player item. The transport retires the previous pass’s callbacks before seeking again. A committed change rebuilds the composition and starts a fresh pass around the new cut.

Fade durations use project frames. An outgoing clip owns the crossfade with its immediate neighbor. The mixer extends only audio, using spare source samples before and after the join, and schedules complementary linear gain ramps. Overlaps can require a second playback track on a lane. Splits keep fades at original edges. Shortening or separating clips can shorten or remove transitions.

## Project files and export

The first video sets the timeline rate from its nominal frame rate and minimum frame duration. The audio-only and illustrative grids start at 30 fps. Adding the first video to existing audio converts edit boundaries and source offsets in a single undoable transaction. The C++ history stores the format with each sequence. New material at a different cadence is sampled in real time on this grid. Variable frame rates are normalized to the nominal rate. Fractions such as 24000/1001 survive seeks, splits, saves and export.

A versioned JSON project stores integer edit decisions and a reference for each distinct source, including media retained only in the library. The reader validates ranges, track assignments, gains, source references, clip IDs and effects before opening files. Linked projects use bookmarks and, for unique names, matching files alongside the document. **Open Offline** retains the unavailable sources’ original references, formats and lengths. **Project care → Relink** checks folder matches by name, streams, format, frame count and available byte count. It asks the editor to resolve ambiguous matches and applies the selected replacements together.

An `.edijoonbundle` document package uses `Project.json` and `Media/<UUID>/<filename>` directories. Package entries contain no security bookmarks or original paths. Media transfers use bounded chunks, cancellation checks, a staged destination and a coordinated manifest commit. Updates reuse existing assets and add files for new sources. Undo and saved versions may reference older media. A fresh portable copy collects only the timeline and library, and requires all originals to be available.

Basic linked and portable edits use versions 1 and 2. Projects with audio fades use versions 3 and 4. Edits with advanced settings such as additional tracks, stills, text, mixer changes, custom canvases or an empty timeline use versions 5 and 6. Projects with creator metadata use versions 7 and 8. Specialist audio, picture, scene links, review notes and exchange metadata opt into versions 9 and 10. Older edits retain their existing formats. The writer packs shared LUT data once per project and the reader validates and expands references before projecting the sequence. Alternate sequences store flat edit records referencing the same media table. Source coordinates track markers, automation and keyframes through trims. Up to 16 reference JPEGs fit inside the existing 64 MB document limit. An in-place format upgrade first saves the previous manifest locally. If the backup fails, the upgrade stops. The reader rejects unfamiliar versions to protect editing decisions it cannot preserve.

Opening a project starts a fresh undo history and invalidates outstanding agent proposals. Undo and the editing clipboard stay in memory. Autosave takes a snapshot after a two-second pause or ten seconds of continuous changes. A single background writer checks the previous manifest before replacing a document. Newer edits remain dirty. Untitled edits go to Application Support. Draft discovery is independent of the twelve recent URLs stored on the device.

**Project care → Versions** previews local recovery points and restores a separate draft. Each point stores a manifest and still needs its linked or packaged media. The writer keeps a previous manifest at most once every five minutes, up to 30 automatic versions or 128 MiB per project. Manual and pre-upgrade versions are exempt from those limits. History follows renames inside EdiJoon and otherwise uses the document path on this device.

**Project care → Storage** shows source and cache sizes and checks Photos import copies against the active edit, undo history, recent projects, drafts and saved versions. Documents outside the scan can still use a copy. Moving an unused import into recovery keeps the bytes on disk for restoration. It leaves Photos originals, external files and packaged media alone.

The offline export worker composes the visible timeline or a marked range at the selected size and rate, reuses the audio mix and color instructions and streams decoded samples into AVAssetWriter. The writer applies backpressure. It produces H.264 or HEVC video in MOV or MP4, and audio in M4A or PCM WAV. Validation checks dimensions, frame rate, duration and expected streams before the finished file is offered to Files or moved to its destination on Mac. Unsupported encoding combinations report an error. Export rereads the sources and does not depend on the displayed preview.

## GPU and CPU behavior

The ungraded video path uses the system compositor. Graded timelines and thumbnail downsampling use shared Core Image contexts. When available, Metal runs the filters. If the Metal device is missing or rendering fails, the same job retries with the software context. Set `EDIJOON_FORCE_CPU=1` to exercise EdiJoon’s software path. This switch leaves system codec, display and AVPlayer hardware decisions to AVFoundation. Unsupported codecs still need conversion.

Paused viewers and the live compositor share Core Image operations. Small filmstrip cells use lightweight SwiftUI approximations. These previews are for editing, with no color-managed HDR mastering or pixel-equivalence guarantee.

## Performance checks

A sorted index per layer enables binary playhead lookups. The timeline reuses projected clip geometry until the viewport, lens, layer display or cut changes. Thumbnail sampling refines the largest remaining gaps with a heap. Visible cells are culled before image work. A covered reference is sampled every sixth project frame during playback.

Local C++ microbenchmark on the development Mac, comparing the previous sampler with this change. Each call selected frame positions from a 108,000-frame clip with no marks. Both builds used Apple Clang C++20 with `-O3 -DNDEBUG`. Each entry is the median per-call duration across 15 batches.

| Positions requested | Previous | New |
| ---: | ---: | ---: |
| 16 | 0.31 µs | 0.43 µs |
| 64 | 4.97 µs | 1.76 µs |
| 1,024 | 1.63 ms | 0.047 ms |
| 4,096 | 15.84 ms | 0.269 ms |

These timings measure only position selection. The smallest case pays a fraction of a microsecond in extra overhead. Decoding, rendering and input latency require separate measurements.

Run `Scripts/build.sh test` and `EDIJOON_FORCE_CPU=1 Scripts/build.sh test` with the same `EDIJOON_SCRATCH` directory. Local tests generate H.264 and PCM fixtures. They inspect decoded pixels, audio amplitudes, effects, gap timing, playback boundaries and undo. Automated player tests mute hardware output.

## Background jobs and preview quality

The preview cache stores waveform envelopes, stills and optional proxy movies under a single byte budget. A playback lease protects a proxy while the player reads it. Clearing the cache hides leased entries until the last reader releases them. Export, reference frame output and compact copies read originals. A shot with speed changes uses a new local source, keeping the original available for another edit.

The render queue serializes writes. A job directory contains a linked snapshot, a status record and a completed output. Opening the queue recovers completed outputs and allows retrying interrupted jobs. Snapshot links still depend on the referenced files. Removing a job deletes its local output. Copy finished work elsewhere before removing it.

Compact collection merges overlapping source intervals and rebases clip offsets, automation, image motion, clip markers and priority marks to each trimmed recording. It keeps still images whole. Unused media, saved comparisons and inactive sequences are omitted.

## Studio workflows

A nested scene is an editable alternate cut linked to a rendered library source. Only the source plays in the parent. Graph validation rejects direct or indirect cycles. Refresh renders once, checks the live edit revision, then switches all referencing cuts in a single undo transaction. Compact collection keeps only the active rendered media. Use a full portable project to preserve editable children, review notes and sharing history.

Cut comparison accumulates start and end events on one frame clock. It maintains the difference between active shots and text on the two sides. The two players start on a common host clock and only the current version plays sound. A clean external feed reuses the prepared video composition, mutes its own player and checks drift periodically during playback.

Shared folders contain a small team policy and immutable portable projects. A revision record names its parent versions and appears after media collection and a coordinated permission and parent check. A provider can deliver updates out of order. Missing parents block publication until synchronization finishes. Simultaneous offline publications create separate heads that require an explicit resolution. This is a cooperative file protocol. It provides no account authentication or server-side locking. Device identities and role checks are local. Manifest and preview digests catch mismatched transfers. Preview files are optional, staged in the bounded cache and checked against original track duration. Audio and final exports continue reading the originals.

## Next steps

1. Instrument import-to-first-picture, seek latency, missed display deadlines, memory pressure and audiovisual drift. Capture p50 and p95 for 1080p and 4K variable-frame-rate footage on real phones, tablets and Macs, including older devices and thermal throttling.
2. Profile proxy selection and preview cache hit rates during rapid seeks on physical devices. Check memory use with 4K variable-rate recordings.
3. Exercise camera and microphone route changes, interrupted screen recordings and long exports on devices. Extend migration tests with each new schema version.
