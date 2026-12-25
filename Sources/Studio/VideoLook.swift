import SwiftUI

enum VideoLook: Int32, CaseIterable {
  case original, mono, warm, cool, vivid

  var title: String {
    switch self {
    case .original: "Original"
    case .mono: "Monochrome"
    case .warm: "Warm"
    case .cool: "Cool"
    case .vivid: "Vivid"
    }
  }
}

extension View {
  /// Use the same lightweight color adjustments on viewers and cached thumbnails.
  @ViewBuilder func videoLook(_ look: VideoLook) -> some View {
    switch look {
    case .original: self
    case .mono: self.saturation(0).contrast(1.13)
    case .warm: self.colorMultiply(Color(red: 1, green: 0.87, blue: 0.67)).brightness(0.04)
    case .cool: self.colorMultiply(Color(red: 0.66, green: 0.88, blue: 1)).brightness(0.04)
    case .vivid: self.saturation(1.6).contrast(1.16)
    }
  }
}
