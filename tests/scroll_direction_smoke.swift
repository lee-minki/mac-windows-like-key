import CoreGraphics
import Foundation

@main
struct ScrollDirectionSmoke {
    static func main() {
        let suite = "WinMacKey.ScrollDirectionSmoke." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        for mouse: Bool? in [nil, false, true] {
            defaults.set(mouse, forKey: ScrollDirection.mouseKey)
            for trackpad: Bool? in [nil, false, true] {
                defaults.set(trackpad, forKey: ScrollDirection.trackpadKey)
                let samples = [(0, 0, 0, mouse ?? true), (1, 2, 0, trackpad ?? false),
                               (1, 0, 2, trackpad ?? false), (1, 0, 0, false)]
                for (continuous, phase, momentum, reversed) in samples {
                    let event = CGEvent(scrollWheelEvent2Source: nil, units: .line,
                                        wheelCount: 2, wheel1: 2, wheel2: -3, wheel3: 0)!
                    event.setIntegerValueField(.scrollWheelEventIsContinuous, value: Int64(continuous))
                    event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase))
                    event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentum))
                    event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 1.25)
                    event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: -12)
                    event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 15)
                    event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: -2.75)
                    ScrollDirection.apply(to: event, defaults: defaults)
                    precondition(event.getIntegerValueField(.scrollWheelEventDeltaAxis1) == (reversed ? -2 : 2))
                    precondition(event.getIntegerValueField(.scrollWheelEventDeltaAxis2) == (reversed ? 3 : -3))
                    precondition(event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1) == (reversed ? -1.25 : 1.25))
                    precondition(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == (reversed ? -15 : 15))
                    precondition(event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2) == (reversed ? 2.75 : -2.75))
                    precondition(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) == (reversed ? 12 : -12))
                }
            }
        }
        print("Scroll direction combinations passed")
    }
}
