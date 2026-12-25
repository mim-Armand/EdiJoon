# Media architecture

The timeline stores editing decisions on a 30 fps grid. Playback uses the media clock. A slow UI update can skip a playhead position without delaying the audio or asking the viewer to decode a backlog of frames.

## What runs where

| Work | Owner | Scheduling and bounds |
| --- | --- | --- |
| Gestures, selections, revisions | SwiftUI, AppKit or UIKit and CutCore | The UI thread serializes edits. One C++ transaction appends a batch to independent lane ends. The cut supports 4,096 clips and 24 hours. |
| File access and metadata | MediaSource and ImportBatch | At most three asynchronous probes. Results return in selection order. The main actor commits only if the originating revision still matches. |
| Playback graph | MediaComposer actor | Builds one immutable AVComposition per edit from source intervals. A cancelled or superseded build cannot replace a newer player item. |
| Audio and picture playback | AVPlayer and AVPlayerLayer | One clock and one composition. AVFoundation schedules decoding and audio output. Main-queue callbacks project time onto the edit grid at most once per changed frame. |
| Color effects | MediaEffects | A serial worker processes effects using render-context buffers. Cancellation waits for all earlier requests to complete. |
| Still frames | StillFrames actor | Deduplicates requests and batches up to eight times per source and quality. Up to three batches run, with one slot reserved for interactive work. The memory cache targets 80 MiB or 384 images. |
| Waveforms | WaveformReader and CutCore | A serial utility executor confines synchronous PCM reads. C++ reduces interleaved samples to peaks. A multiresolution pyramid uses at most about 2 MiB per source. |

## Playback and edits

Media stays local. A source owns the security-scoped grant and immutable identity. The registry releases files no longer reachable from the active cut, undo and redo history, or clipboard. Trims, splits, range copies and undo retain source offsets. Callers can cancel import before commit. Unsupported files are named separately and the valid subset can still import.

The composer flattens visible picture spans before decoding. V2 covers V1 only when it contains video. Explicit gaps and padded tails preserve project time. The first visible shot sets the preview aspect ratio, capped at 1920 × 1080 or the portrait equivalent. Each input is oriented and fitted into that canvas. An audio-only interval has a waveform monitor in the UI.

Both audio lanes remain audible under overlaps. Each clip contributes its source time range and linear gain. A second synchronized contribution supplies the part of the gain above unity. Loud overlapping signals can clip. Preview a selected range to check its level.

The player seeks to the selected start and uses an exclusive end time. The UI parks on the final included frame. A generation token rejects obsolete callbacks, including asynchronous seeks and playback failures. Pause, an edit, or leaving the workspace detaches observers. The sample reel alone uses a simulated clock.

## GPU and CPU behavior

The ungraded video path uses the system compositor. Graded timelines and thumbnail downsampling use shared Core Image contexts. When available, Metal runs the filters. If the Metal device is missing or rendering fails, the same job retries with the software context. Set `EDIJOON_FORCE_CPU=1` to exercise EdiJoon’s software path. This switch leaves system codec, display and AVPlayer hardware decisions to AVFoundation. Unsupported codecs still need conversion.

Paused viewers and the live compositor share Core Image operations. Small filmstrip cells use lightweight SwiftUI approximations. These previews are for editing, with no color-managed HDR mastering or pixel-equivalence guarantee.

## Performance checks

A sorted index per layer enables binary playhead lookups. The timeline reuses projected clip geometry until the viewport, lens, layer display or cut changes. Thumbnail sampling refines the largest remaining gaps with a heap. Visible cells are culled before image work. A covered reference is sampled at five frames per second during playback.

Local C++ microbenchmark on the development Mac, comparing the previous sampler with this change. Each call selected frame positions from a 108,000-frame clip with no marks. Both builds used Apple Clang C++20 with `-O3 -DNDEBUG`. Each entry is the median per-call duration across 15 batches.

| Positions requested | Previous | New |
| ---: | ---: | ---: |
| 16 | 0.31 µs | 0.43 µs |
| 64 | 4.97 µs | 1.76 µs |
| 1,024 | 1.63 ms | 0.047 ms |
| 4,096 | 15.84 ms | 0.269 ms |

These timings measure only position selection. The smallest case pays a fraction of a microsecond in extra overhead. Decoding, rendering and input latency require separate measurements.

Run `Scripts/build.sh test` and `EDIJOON_FORCE_CPU=1 Scripts/build.sh test` with the same `EDIJOON_SCRATCH` directory. Local tests generate H.264 and PCM fixtures. They inspect decoded pixels, audio amplitudes, effects, gap timing, playback boundaries and undo. Automated player tests mute hardware output.

## Next steps

1. Instrument import-to-first-picture, seek latency, missed display deadlines, memory pressure and audiovisual drift. Capture p50 and p95 for 1080p and 4K variable-frame-rate footage on real phones, tablets and Macs, including older devices and thermal throttling.
2. Use those traces to tune prefetch, downshift preview resolution under sustained load and add an optional proxy tier for long-GOP sources. Cancel speculative work before releasing interactive buffers.
3. Limit aggregate waveform memory with an evictable cache and persist peak tiles alongside future project bookmarks. Consider a dedicated Metal display layer only if measured frame delivery warrants it. Keep SwiftUI state and gesture handling on the main actor.
4. Add durable project storage, source relinking, selectable source tracks and a separate offline export pipeline. Test color and audio parity before sharing render settings with export.
