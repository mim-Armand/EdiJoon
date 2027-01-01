#if os(macOS)
  import CoreVideo
  import Foundation
  import IOSurface
  import Testing

  @testable import StudioApp

  struct RecorderFrameTests {
    @Test func slowEditorDoesNotLookLikeCameraDisconnection() {
      let now = ContinuousClock.now
      var preview = MacRecording.PreviewProgress()
      preview.sent()
      #expect(!preview.isStalled(at: now + .seconds(20)))
      preview.acknowledged(at: now + .seconds(21))
      #expect(!preview.isStalled(at: now + .seconds(26)))
      #expect(preview.isStalled(at: now + .seconds(27)))
      preview.sent()
      #expect(!preview.isStalled(at: now + .seconds(40)))
    }

    @Test func previewExcludesPaddingAndPreservesPixelAndRowOrder() throws {
      let settings: [String: Any] = [
        kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        kCVPixelBufferBytesPerRowAlignmentKey as String: 64,
      ]
      var result: CVPixelBuffer?
      let status = CVPixelBufferCreate(
        nil, 3, 2, kCVPixelFormatType_32BGRA, settings as CFDictionary, &result)
      try #require(status == kCVReturnSuccess)
      let buffer = try #require(result)
      let stride = CVPixelBufferGetBytesPerRow(buffer)
      try #require(stride > 12)
      do {
        try #require(CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess)
        defer { _ = CVPixelBufferUnlockBaseAddress(buffer, []) }
        let pixels = try #require(CVPixelBufferGetBaseAddress(buffer))
        for y in 0..<2 {
          let row = pixels.advanced(by: stride * y)
          row.initializeMemory(as: UInt8.self, repeating: 255, count: stride)
          for x in 0..<12 {
            row.storeBytes(of: UInt8(y * 12 + x), toByteOffset: x, as: UInt8.self)
          }
        }
      }
      let image = try #require(CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue())
      let (width, height, data) = try #require(RecorderFrame.pack(image as IOSurface))
      #expect(width == 3)
      #expect(height == 2)
      #expect(data == Data(UInt8(0)..<24))

      let surface = try #require(RecorderFrame.unpack(width: width, height: height, data: data))
      #expect(surface.width == width)
      #expect(surface.height == height)
      #expect(surface.pixelFormat == kCVPixelFormatType_32BGRA)
      #expect(surface.bytesPerElement == 4)
      try #require(surface.lock(options: .readOnly, seed: nil) == KERN_SUCCESS)
      defer { _ = surface.unlock(options: .readOnly, seed: nil) }
      #expect(Data(bytes: surface.baseAddress, count: 12) == data.prefix(12))
      let second = surface.baseAddress.advanced(by: surface.bytesPerRow)
      #expect(Data(bytes: second, count: 12) == data.suffix(12))
    }

    @Test func smallestAndLargestFramesRoundTrip() throws {
      for size in [1, 768] {
        let bytes = Data(repeating: 201, count: size * size * 4)
        let surface = try #require(RecorderFrame.unpack(width: size, height: size, data: bytes))
        let (width, height, packed) = try #require(RecorderFrame.pack(surface))
        #expect(width == size)
        #expect(height == size)
        #expect(packed == bytes)
      }
    }

    @Test func rejectsMalformedDimensionsAndByteCountsBeforeAllocating() {
      for dimension in [Int.min, -1, 0, 769, Int.max] {
        let data = Data(count: dimension == 769 ? dimension * 4 : 0)
        #expect(RecorderFrame.unpack(width: dimension, height: 1, data: data) == nil)
        #expect(RecorderFrame.unpack(width: 1, height: dimension, data: data) == nil)
      }
      for count in [0, 23, 25] {
        #expect(RecorderFrame.unpack(width: 2, height: 3, data: Data(count: count)) == nil)
      }
    }

    @Test func rejectsUnsupportedOrOversizedSurfaces() throws {
      for (width, height, format) in [
        (3, 2, kCVPixelFormatType_32RGBA),
        (769, 2, kCVPixelFormatType_32BGRA),
        (2, 769, kCVPixelFormatType_32BGRA),
      ] {
        let surface = try #require(
          IOSurface(properties: [
            .width: width, .height: height, .bytesPerElement: 4, .pixelFormat: format,
          ]))
        #expect(RecorderFrame.pack(surface) == nil)
      }
    }
  }
#endif
