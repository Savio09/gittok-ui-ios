#if !SWIFT_PACKAGE
import Foundation

// SwiftPM synthesizes Bundle.module; the Xcode test target copies the same Fixtures folder.
private final class XcodeFixtureBundleMarker: NSObject {}
extension Bundle {
    static var module: Bundle { Bundle(for: XcodeFixtureBundleMarker.self) }
}
#endif
