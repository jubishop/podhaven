// Copyright Justin Bishop, 2027

package import FactoryKit
package import Foundation

extension Container {
  // In the Simulator the iOS share sheet can't reach the Mac, so debug exports
  // write straight to the host Desktop via the path the Simulator injects.
  package var simulatorHostDesktop: Factory<URL?> {
    Factory(self) {
      guard let hostHome = ProcessInfo.processInfo.environment["SIMULATOR_HOST_HOME"]
      else { return nil }
      return URL(filePath: hostHome).appending(path: "Desktop")
    }
  }
}
