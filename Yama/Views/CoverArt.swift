import SwiftUI

struct CoverArt: View {
    @Environment(AppModel.self) private var model
    let id: String?
    var size = 300
    var cornerRadius: CGFloat = 8

    @State private var image: UIImage?

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(.quaternary)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "music.note").font(.title2).foregroundStyle(.tertiary)
                }
            }
            .clipShape(.rect(cornerRadius: cornerRadius))
            .aspectRatio(1, contentMode: .fit)
            .task(id: id) {
                guard let id else { image = nil; return }
                image = model.images.cached(id: id, size: size)
                if image == nil { image = await model.images.image(id: id, size: size) }
            }
    }
}
