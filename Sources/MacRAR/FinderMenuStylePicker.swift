import SwiftUI
import AppKit
import MacRARCore

/// Ayarlar ▸ Finder ▸ Sağ tık menüsü ▸ Menü düzeni: iki düzen, sağ tık menüsünün küçük birer önizlemesiyle
/// (macOS'un Görünüm seçicisi gibi). Seçilen kartın çevresi vurgu renginde çizilir.
struct FinderMenuStylePicker: View {
    @Binding var selection: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Menü düzeni")
            HStack(alignment: .top, spacing: 16) {
                card(.submenu, title: "Tek grup")
                card(.flat, title: "Ayrı satırlar")
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func card(_ style: FinderMenuStyle, title: LocalizedStringKey) -> some View {
        let selected = selection == style.rawValue
        return Button {
            selection = style.rawValue
        } label: {
            VStack(spacing: 6) {
                MenuPreview(style: style)
                    .frame(width: 210, height: 118)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.25),
                                          lineWidth: selected ? 3 : 1)
                    )
                HStack(spacing: 4) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    Text(title)
                }
                .font(.callout)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Sağ tık menüsünün küçültülmüş çizimi: üstte ve altta sistem girdileri (gri çubuk), arada MacRAR girdileri.
private struct MenuPreview: View {
    let style: FinderMenuStyle

    /// Eklentinin menü simgesi (paketteki Finder eklentisinden); bulunamazsa genel bir sembol.
    private static let icon: NSImage? = {
        guard let url = Bundle.main.builtInPlugInsURL?
            .appendingPathComponent("MacRARFinder.appex/Contents/Resources/MenuIcon.pdf"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.isTemplate = true
        return image
    }()

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .windowBackgroundColor))
            HStack(alignment: .top, spacing: 4) {
                menu
                if style == .submenu { submenu.padding(.top, 34) }
            }
            .padding(8)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var menu: some View {
        VStack(alignment: .leading, spacing: 3) {
            placeholder(width: 46)
            placeholder(width: 62)
            divider
            placeholder(width: 54)
            if style == .submenu {
                row { Text(verbatim: "MacRAR") } trailing: { Image(systemName: "chevron.right").font(.system(size: 6, weight: .bold)) }
                    .padding(.horizontal, 3)
                    .background(RoundedRectangle(cornerRadius: 3).fill(Color.accentColor))
                    .foregroundStyle(.white)
            } else {
                row { Text(verbatim: "MacRAR · ") + Text("Arşive Ekle…") }
                row { Text(verbatim: "MacRAR · ") + Text("RAR’a Sıkıştır") }
                row { Text(verbatim: "MacRAR · ") + Text("ZIP’e Sıkıştır") }
            }
            divider
            placeholder(width: 40)
        }
        .frame(width: style == .submenu ? 96 : 194, alignment: .leading)
        .padding(5)
        .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.secondary.opacity(0.3), lineWidth: 0.5))
    }

    private var submenu: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Arşive Ekle…")
            Text("RAR’a Sıkıştır")
            Text("ZIP’e Sıkıştır")
        }
        .font(.system(size: 8))
        .lineLimit(1)
        .padding(5)
        .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.secondary.opacity(0.3), lineWidth: 0.5))
    }

    private func row<Label: View>(@ViewBuilder _ label: () -> Label) -> some View {
        row(label) { EmptyView() }
    }

    private func row<Label: View, Trailing: View>(@ViewBuilder _ label: () -> Label,
                                                  @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 3) {
            iconView
            label().font(.system(size: 8)).lineLimit(1)
            Spacer(minLength: 2)
            trailing()
        }
        .frame(height: 11)
    }

    @ViewBuilder private var iconView: some View {
        if let icon = Self.icon {
            Image(nsImage: icon).resizable().frame(width: 8, height: 8)
        } else {
            Image(systemName: "archivebox").font(.system(size: 7))
        }
    }

    private func placeholder(width: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 1.5)
            .fill(Color.secondary.opacity(0.35))
            .frame(width: width, height: 4)
            .frame(height: 8)
            .padding(.leading, 11)
    }

    private var divider: some View {
        Rectangle().fill(Color.secondary.opacity(0.25)).frame(height: 0.5)
    }
}
