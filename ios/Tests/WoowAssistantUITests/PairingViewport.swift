import Foundation
import CoreGraphics

/// A partially visible field can be reported hittable without accepting focus.
func pairingFieldFullyVisible(_ field: CGRect, scrollFrame: CGRect, appFrame: CGRect) -> Bool {
    let viewport = scrollFrame.intersection(appFrame)
    guard !field.isNull, !field.isInfinite, !field.isEmpty,
          !viewport.isNull, !viewport.isInfinite, !viewport.isEmpty else { return false }
    return viewport.contains(field)
}
