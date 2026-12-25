import CoreGraphics
import Testing

@testable import StudioApp

@Test func lensSettingsKeepTheExistingDefaultAndBoundStoredValues() {
  #expect(LensSettings.scale(enabled: true, strength: 1) == 1)
  #expect(LensSettings.scale(enabled: true, strength: .nan) == 1)
  #expect(LensSettings.scale(enabled: true, strength: .infinity) == 1)
  #expect(LensSettings.scale(enabled: true, strength: -1) == LensSettings.range.lowerBound)
  #expect(LensSettings.scale(enabled: true, strength: 99) == LensSettings.range.upperBound)
}

@Test func disablingTheLensLeavesEveryHitTargetUnchanged() {
  let scale = LensSettings.scale(enabled: false, strength: 1.95)
  let lens = TimeLens(width: 390, focus: 93.57, strength: scale, profile: 0)
  #expect(scale == 0)
  for x: CGFloat in [0, 0.01, 51.2, 93.57, 150, 322.195, 390] {
    #expect(lens.warp(x) == x)
    #expect(lens.unwarp(x) == x)
  }
}

@Test(arguments: 0..<9)
func lensIntensityIncreasesMagnificationWithoutReversingTime(profile: Int) {
  let width: CGFloat = 1024
  for focus: CGFloat in [0, 0.01, 331, 512, 1023.99, 1024] {
    let probe = focus < width / 2 ? focus + 1 : focus - 1
    var previousGain: CGFloat = 1
    for strength in [0.1, 0.5, 1.0, 1.5, 2.0] {
      let lens = TimeLens(width: width, focus: focus, strength: strength, profile: profile)
      let gain = abs(lens.warp(probe) - focus)
      #expect(gain > previousGain)
      previousGain = gain
      #expect(lens.warp(focus) == focus)
      #expect(lens.warp(0) == 0 && lens.warp(width) == width)
      var previous: CGFloat = -1
      for tick in 0...48 {
        let x = width * CGFloat(tick) / 48
        let mapped = lens.warp(x)
        #expect(mapped > previous)
        #expect(abs(lens.unwarp(mapped) - x) < 1e-8)
        previous = mapped
      }
    }
  }
}
