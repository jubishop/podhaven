// Copyright Justin Bishop, 2025

import Foundation
import PodHavenData

extension DownloadData {
  init(url: URL) {
    self.init(url: url, data: url.dataRepresentation, validators: nil)
  }
}
