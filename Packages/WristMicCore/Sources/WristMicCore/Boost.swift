import Foundation

/// Raises the quiet wrist mic to a normal level. Speech stays undistorted up to 0.7 of full scale;
/// above that it bends smoothly toward 1 instead of clipping.
public func boostedSample(_ sample: Int16) -> Float {
    let gain: Float = 4
    let boosted = gain * Float(sample) / 32768
    let knee: Float = 0.7
    guard abs(boosted) > knee else { return boosted }
    let overshoot = (abs(boosted) - knee) / (1 - knee)
    return copysign(knee + (1 - knee) * tanh(overshoot), boosted)
}
