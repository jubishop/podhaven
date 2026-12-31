// Copyright Justin Bishop, 2026

import FactoryKit
import SwiftUI

// iOS 26 and 27 can deadlock an app whose keyboard comes back while SwiftUI animates, as when
// UIKit restores it behind a closing sheet or a popped screen
// (http://openradar.appspot.com/FB22832280). So editing ends before a sheet, alert, dialog,
// popover, or new screen opens, and as a context menu does, and never starts again as a screen
// reappears.
extension ApplicationProviding {
  // Call as a navigation stack's path is written: by the time a view sees the change, a tapped
  // link has already pushed its screen. A pop, which only removes screens, keeps editing.
  func endEditing<Screen: Equatable>(before path: [Screen], replaces oldPath: [Screen]) {
    guard !oldPath.starts(with: path) else { return }
    endEditing()
  }
}

extension View {
  // `present` opens what `item` holds from the binding it is given, which follows `item` once
  // editing has ended, an update later.
  func keyboardSafe<Item: Identifiable, Presenter: View>(
    _ item: Binding<Item?>,
    @ViewBuilder present: @escaping (Self, Binding<Item?>) -> Presenter
  ) -> some View {
    KeyboardSafePresenter(item: item) { present(self, $0) }
  }

  func keyboardSafe<Presenter: View>(
    _ isPresented: Binding<Bool>,
    @ViewBuilder present: @escaping (Self, Binding<Bool>) -> Presenter
  ) -> some View {
    let item = Binding(
      get: { isPresented.wrappedValue ? PresentedFlag() : nil },
      set: { isPresented.wrappedValue = $0 != nil }
    )
    return keyboardSafe(item) { view, item in
      present(
        view,
        Binding(
          get: { item.wrappedValue != nil },
          set: { item.wrappedValue = $0 ? PresentedFlag() : nil }
        )
      )
    }
  }

  // UIKit hides the keyboard under a context menu but leaves its text field focused, so without
  // this, it brings the keyboard back as the menu closes.
  func keyboardSafeContextMenu<Items: View>(@ViewBuilder items: () -> Items) -> some View {
    gesture(MenuTouches()).contextMenu(menuItems: items)
  }

  // `onAppear` runs again each time a pop uncovers the view, so focus a text field from here.
  func onFirstAppear(perform action: @escaping () -> Void) -> some View {
    modifier(FirstAppearance(action: action))
  }
}

private struct PresentedFlag: Identifiable {
  let id = 0
}

private struct KeyboardSafePresenter<Item: Identifiable, Presenter: View>: View {
  @DynamicInjected(\.uiApplication) private var uiApplication

  @Binding var item: Item?
  @ViewBuilder let present: (Binding<Item?>) -> Presenter

  // The last item that editing ended for. It stays up until editing has ended for its replacement.
  @State private var ready: Item?

  var body: some View {
    present(Binding(get: { item == nil ? nil : ready }, set: { item = $0 }))
      .onChange(of: item?.id, initial: true) { _, id in
        if id != nil { uiApplication.endEditing() }
        ready = item
      }
  }
}

private struct MenuTouches: UIGestureRecognizerRepresentable {
  func makeUIGestureRecognizer(context: Context) -> MenuTouchRecognizer { MenuTouchRecognizer() }
}

private struct FirstAppearance: ViewModifier {
  let action: () -> Void

  @State private var hasAppeared = false

  func body(content: Content) -> some View {
    content.onAppear {
      guard !hasAppeared else { return }
      hasAppeared = true
      action()
    }
  }
}
