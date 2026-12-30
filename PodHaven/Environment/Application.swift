// Copyright Justin Bishop, 2026

import CarPlay
import FactoryKit
import UIKit

extension Container {
  @MainActor var uiApplication: Factory<any ApplicationProviding> {
    Factory(self) { UIApplication.shared }
  }
}

extension UIApplication: ApplicationProviding {
  var hasCarPlayScene: Bool {
    connectedScenes.contains { $0.session.role == .carTemplateApplication }
  }

  func endEditing() {
    sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
  }
}
