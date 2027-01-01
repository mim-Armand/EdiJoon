#if os(macOS)
  import CoreVideo
  import Foundation
  import IOSurface

  /// Preview messages contain the visible BGRA pixels in row order. The
  /// sender and receiver can have different IOSurface row alignments.
  enum RecorderFrame {
    private static let dimensions = 1...768

    static func pack(_ surface: IOSurface) -> (Int, Int, Data)? {
      let width = surface.width
      let height = surface.height
      guard dimensions.contains(width), dimensions.contains(height),
        surface.pixelFormat == kCVPixelFormatType_32BGRA, surface.planeCount == 0,
        surface.bytesPerElement == 4, surface.elementWidth == 1, surface.elementHeight == 1,
        let stride = checkedStride(surface, width: width, height: height)
      else { return nil }
      let row = width * 4
      var data = Data(count: row * height)
      guard surface.lock(options: .readOnly, seed: nil) == KERN_SUCCESS else { return nil }
      data.withUnsafeMutableBytes { bytes in
        copyRows(
          from: surface.baseAddress, stride: stride, to: bytes.baseAddress!, stride: row,
          row: row, height: height)
      }
      guard surface.unlock(options: .readOnly, seed: nil) == KERN_SUCCESS else { return nil }
      return (width, height, data)
    }

    static func unpack(width: Int, height: Int, data: Data) -> IOSurface? {
      guard dimensions.contains(width), dimensions.contains(height),
        data.count == width * height * 4,
        let surface = IOSurface(properties: [
          .width: width, .height: height, .bytesPerElement: 4,
          .pixelFormat: kCVPixelFormatType_32BGRA,
        ]),
        let stride = checkedStride(surface, width: width, height: height),
        surface.lock(options: [], seed: nil) == KERN_SUCCESS
      else { return nil }
      let row = width * 4
      data.withUnsafeBytes { bytes in
        copyRows(
          from: bytes.baseAddress!, stride: row, to: surface.baseAddress, stride: stride,
          row: row, height: height)
      }
      guard surface.unlock(options: [], seed: nil) == KERN_SUCCESS else { return nil }
      return surface
    }

    private static func checkedStride(_ surface: IOSurface, width: Int, height: Int) -> Int? {
      let stride = surface.bytesPerRow
      guard stride >= width * 4, stride <= surface.allocationSize / height else { return nil }
      return stride
    }

    private static func copyRows(
      from source: UnsafeRawPointer, stride sourceStride: Int,
      to destination: UnsafeMutableRawPointer, stride destinationStride: Int,
      row: Int, height: Int
    ) {
      if sourceStride == row && destinationStride == row {
        destination.copyMemory(from: source, byteCount: row * height)
        return
      }
      for y in 0..<height {
        destination.advanced(by: y * destinationStride).copyMemory(
          from: source.advanced(by: y * sourceStride), byteCount: row)
      }
    }
  }
#endif
