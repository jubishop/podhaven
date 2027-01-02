// Copyright Justin Bishop, 2027

#if canImport(UIKit)
public import UIKit

extension UIImage {
  public static func solidColor(_ color: UIColor) -> UIImage {
    let size = CGSize(width: 100, height: 100)
    return UIGraphicsImageRenderer(size: size)
      .image { context in
        color.setFill()
        context.fill(CGRect(origin: .zero, size: size))
      }
  }
}
#endif
