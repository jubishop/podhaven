// Copyright Justin Bishop, 2027

package import AVFoundation

extension AVError {
  // macOS lacks this code, so its value is the system's own.
  package static let mediaServicesWereResetCode = -11819
}
