import SwiftUI

enum Theme {
    /// Vermelho de alfinete de mapa. Só para o alfinete e destaques pequenos.
    static let pin = Color("Alfinete")
    static let margin: CGFloat = 16
}

extension View {
    /// Superfície flutuante sobre o mapa: vidro no iOS 26+, material antes disso.
    @ViewBuilder
    func floating(radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if #available(iOS 26.0, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.12), radius: 14, y: 4)
        }
    }
}

struct MainButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(Color(.systemBackground))
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(Color.primary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .opacity(configuration.isPressed ? 0.75 : isEnabled ? 1 : 0.35)
    }
}

struct QuietButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(Color.primary.opacity(configuration.isPressed ? 0.14 : 0.07),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// Alfinete de cabeça redonda. A ponta marca a coordenada.
struct PinMark: View {
    let isCurrent: Bool

    var body: some View {
        VStack(spacing: -1) {
            Circle()
                .fill(isCurrent ? Theme.pin : Color(.label))
                .frame(width: 26, height: 26)
                .overlay(Circle().fill(Color(.systemBackground)).frame(width: 8, height: 8))
            Capsule()
                .fill(isCurrent ? Theme.pin : Color(.label))
                .frame(width: 3, height: 17)
        }
        .shadow(color: .black.opacity(0.25), radius: 3, y: 2)
    }
}
