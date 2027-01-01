// Copyright Justin Bishop, 2025

#if canImport(UIKit)
public import SwiftUI
public import UIKit

// Where a `SquareImage` gets its artwork, so that a target can load it in its own way. Its stored
// values, not a closure, tell SwiftUI whether the artwork changed.
public protocol SquareImageSource {
  associatedtype Body: View

  // Shows what `draw` returns for the artwork, or for nil while there is none.
  @MainActor func body(draw: @escaping (Image?) -> SquareImageContent) -> Body
}

public struct LoadedImageSource: SquareImageSource {
  fileprivate let image: UIImage?

  public func body(draw: @escaping (Image?) -> SquareImageContent) -> SquareImageContent {
    draw(image.map { Image(uiImage: $0) })
  }
}

// A square of artwork, or of a placeholder icon while there is none.
public struct SquareImage<Source: SquareImageSource>: View {
  private let size: CGFloat?
  @State private var internalSize: CGFloat = 0

  private let source: Source
  private let cornerRadius: CGFloat
  private let placeholderIcon: AppIcon

  private var currentSize: CGFloat {
    max(2, size ?? internalSize)
  }

  public init(
    source: Source,
    cornerRadius: CGFloat = 8,
    size: CGFloat? = nil,
    placeholderIcon: AppIcon = .noImage
  ) {
    self.source = source
    self.cornerRadius = cornerRadius
    self.size = size
    self.placeholderIcon = placeholderIcon
  }

  public var body: some View {
    source.body { image in
      SquareImageContent(
        image: image,
        cornerRadius: cornerRadius,
        size: currentSize,
        placeholderIcon: placeholderIcon
      )
    }
    .aspectRatio(1, contentMode: .fit)
    .onGeometryChange(for: CGSize.self) { geometry in
      geometry.size
    } action: { newSize in
      if size != nil { return }
      let newValue = min(newSize.width, newSize.height)
      if newValue > 0, internalSize != newValue {
        internalSize = newValue
      }
    }
    .frame(width: size, height: size)
    .clipped()
  }

  @ViewBuilder
  public func selectable(
    isSelecting: Bool,
    isSelected: Binding<Bool>
  ) -> some View {
    if !isSelecting {
      self
    } else {
      self
        .overlay {
          Rectangle()
            .fill(Color.black.opacity(isSelected.wrappedValue ? 0.0 : 0.5))
            .cornerRadius(cornerRadius)
            .allowsHitTesting(false)
        }
        .overlay(alignment: .bottomTrailing) {
          let buttonSize = max(24, currentSize * 0.2)
          let buttonPadding = max(8, currentSize * 0.08)
          Button(
            action: {
              isSelected.wrappedValue.toggle()
            },
            label: {
              (isSelected.wrappedValue ? AppIcon.selectionFilled : AppIcon.selectionEmpty)
                .label
                .labelStyle(.iconOnly)
                .font(.system(size: buttonSize))
                .foregroundColor(isSelected.wrappedValue ? .blue : .white)
                .background(
                  Circle()
                    .fill(Color.black.opacity(0.5))
                    .padding(-3)
                )
            }
          )
          .buttonStyle(.borderless)
          .padding(buttonPadding)
        }
    }
  }
}

extension SquareImage where Source == LoadedImageSource {
  public init(
    image: UIImage?,
    cornerRadius: CGFloat = 8,
    size: CGFloat? = nil,
    placeholderIcon: AppIcon = .noImage
  ) {
    self.init(
      source: LoadedImageSource(image: image),
      cornerRadius: cornerRadius,
      size: size,
      placeholderIcon: placeholderIcon
    )
  }
}

public struct SquareImageContent: View {
  fileprivate let image: Image?
  fileprivate let cornerRadius: CGFloat
  fileprivate let size: CGFloat
  fileprivate let placeholderIcon: AppIcon

  public var body: some View {
    if let image {
      image
        .resizable()
        .cornerRadius(cornerRadius)
    } else {
      ZStack {
        Color(.secondarySystemFill)
          .cornerRadius(cornerRadius)
        placeholderIcon.image
          .font(.system(size: size / 2))
          .frame(width: size / 2, height: size / 2)
      }
    }
  }
}
#endif
