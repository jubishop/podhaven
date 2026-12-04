// Copyright Justin Bishop, 2026

import SwiftUI

struct FeedbackPhotosView: View {
  let photos: [Data]

  var body: some View {
    if !photos.isEmpty {
      ScrollView(.horizontal) {
        HStack(spacing: 12) {
          ForEach(Array(photos.enumerated()), id: \.offset) { _, data in
            if let uiImage = UIImage(data: data) {
              Image(uiImage: uiImage)
                .resizable()
                .scaledToFit()
                .frame(height: 200)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
          }
        }
      }
    }
  }
}
