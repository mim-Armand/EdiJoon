import AVFoundation
import MediaToolbox

/// A center-preserving balance. Stereo material keeps its original channels,
/// while a mono track is routed separately to left and right without creating a proxy.
enum StereoSide {
  case left, right

  func level(_ pan: Float) -> Float {
    max(0, min(1, self == .left ? 1 - pan : 1 + pan))
  }

  private enum Failure: LocalizedError {
    case channels
    var errorDescription: String? { "Couldn’t pan this audio. Center the track and try again." }
  }

  func route(_ track: AVMutableCompositionTrack) throws {
    let formats = track.formatDescriptions
    guard !formats.isEmpty else { throw Failure.channels }
    for format in formats {
      let original = format as! CMAudioFormatDescription
      guard let stream = CMAudioFormatDescriptionGetStreamBasicDescription(original),
        stream.pointee.mChannelsPerFrame == 1
      else { throw Failure.channels }
      var layout = AudioChannelLayout()
      layout.mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelDescriptions
      layout.mNumberChannelDescriptions = 1
      layout.mChannelDescriptions.mChannelLabel =
        self == .left ? kAudioChannelLabel_Left : kAudioChannelLabel_Right
      var replacement: CMAudioFormatDescription?
      var length = 0
      let cookie = CMAudioFormatDescriptionGetMagicCookie(original, sizeOut: &length)
      guard
        CMAudioFormatDescriptionCreate(
          allocator: kCFAllocatorDefault, asbd: stream,
          layoutSize: MemoryLayout<AudioChannelLayout>.size,
          layout: &layout, magicCookieSize: length, magicCookie: cookie, extensions: nil,
          formatDescriptionOut: &replacement) == noErr, let replacement
      else { throw Failure.channels }
      track.replaceFormatDescription(original, with: replacement)
    }
  }

  private struct Balance {
    let channel: Int
    let attenuation: Float
    var floatPCM = false
  }

  /// Process only the attenuated channel, in-place, in AVPlayer and offline
  /// renders. No allocation, locking, or dispatch in the render callback.
  static func tap(_ pan: Float) throws -> MTAudioProcessingTap {
    let context = UnsafeMutablePointer<Balance>.allocate(capacity: 1)
    context.initialize(to: Balance(channel: pan > 0 ? 0 : 1, attenuation: 1 - abs(pan)))
    var callbacks = MTAudioProcessingTapCallbacks(
      version: 0, clientInfo: UnsafeMutableRawPointer(context),
      init: { _, info, storage in storage.pointee = info },
      finalize: { tap in
        let state = MTAudioProcessingTapGetStorage(tap).assumingMemoryBound(to: Balance.self)
        state.deinitialize(count: 1)
        state.deallocate()
      },
      prepare: { tap, _, format in
        let state = MTAudioProcessingTapGetStorage(tap).assumingMemoryBound(to: Balance.self)
        state.pointee.floatPCM =
          format.pointee.mFormatID == kAudioFormatLinearPCM
          && format.pointee.mFormatFlags & kAudioFormatFlagIsFloat != 0
          && format.pointee.mBitsPerChannel == 32
      },
      unprepare: nil,
      process: { tap, requested, _, list, count, flags in
        guard MTAudioProcessingTapGetSourceAudio(tap, requested, list, flags, nil, count) == noErr
        else {
          count.pointee = 0
          return
        }
        let state = MTAudioProcessingTapGetStorage(tap).assumingMemoryBound(to: Balance.self)
          .pointee
        guard count.pointee > 0, state.floatPCM else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        let index = buffers.count == 1 ? 0 : state.channel
        guard index < buffers.count, let data = buffers[index].mData else { return }
        let buffer = buffers[index]
        let channels = Int(buffer.mNumberChannels)
        let start = buffers.count == 1 ? state.channel : 0
        guard start < channels else { return }
        let samples = data.assumingMemoryBound(to: Float.self)
        let n = min(
          count.pointee, Int(buffer.mDataByteSize) / MemoryLayout<Float>.stride / channels)
        for i in 0..<n { samples[start + i * channels] *= state.attenuation }
      })
    var result: MTAudioProcessingTap?
    guard
      MTAudioProcessingTapCreate(
        nil, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &result) == noErr,
      let result
    else {
      context.deinitialize(count: 1)
      context.deallocate()
      throw Failure.channels
    }
    return result
  }
}
