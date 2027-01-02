// Copyright Justin Bishop, 2025

public import FactoryKit
import Logging
import PodHavenKit
public import SwiftUI

extension Container {
  @MainActor public var sheet: Factory<Sheet> {
    Factory(self) { Sheet() }.scope(.cached)
  }
}

@Observable @MainActor public class Sheet {
  public var config: SheetConfig?

  private static let log = Log.as(LogSubsystem.App.sheet)

  fileprivate init() {}

  // MARK: - Public Sheet Presentation

  public func callAsFunction<Content: View>(
    id: AnyHashable? = nil,
    @ViewBuilder content: @escaping () -> Content
  ) {
    if let id, config?.userID == id {
      Self.log.debug(
        """
        present: skipped — same id already presented
          id: \(id)
        """
      )
      return
    }

    let previousUserID = config?.userID
    config = SheetConfig(userID: id, content: content)
    Self.log.debug(
      """
      present
        userID: \(String(describing: id))
        previousUserID: \(String(describing: previousUserID))
      """
    )
  }

  public func dismiss() {
    let wasPresented = config != nil
    let previousUserID = config?.userID
    config = nil
    Self.log.debug(
      """
      dismiss
        wasPresented: \(wasPresented)
        previousUserID: \(String(describing: previousUserID))
      """
    )
  }
}

@Observable @MainActor public class SheetConfig: Identifiable {
  // Fresh per-presentation so .sheet(item:) sees an identity change on every call.
  public let id = UUID()

  public let userID: AnyHashable?
  public let content: AnyView

  init<Content: View>(userID: AnyHashable?, @ViewBuilder content: @escaping () -> Content) {
    self.userID = userID
    self.content = AnyView(content())
  }
}
