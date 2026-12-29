import SwiftUI
import UIKit

enum Links {
    static let store = URL(string: "https://apps.apple.com/app/clash-mi/id6744321968")!
    /// Perfil que só devolve o endereço 10.7.0.1 ao iPhone; o resto da internet segue direto.
    /// Fixado em um commit para o conteúdo não mudar depois.
    static let profile = URL(string: "clashmi://install-config?url=https%3A%2F%2Fraw.githubusercontent.com%2FStikDebug%2FStikDebug%2Fa70698fb4d720c8dfcbe98b444e28ebfb8fe2b36%2Floopback.yaml&name=Alfinete.yaml")!
    static let connect = URL(string: "clashmi://connect")!

    @MainActor
    static func openSettings() async {
        for address in ["App-prefs:", UIApplication.openSettingsURLString] {
            if let url = URL(string: address), await UIApplication.shared.open(url) { return }
        }
    }
}

struct SetupScreen: View {
    @ObservedObject var model: AppModel
    @ObservedObject var pairing: PairingService
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 34) {
                    Text("São três passos, uma vez só. Faça com o Wi-Fi ligado.")
                        .foregroundStyle(.secondary)

                    step(1, "Modo Desenvolvedor",
                         "Em Ajustes > Privacidade e Segurança > Modo Desenvolvedor, ative e deixe o iPhone reiniciar.") {
                        Button("Abrir Ajustes") { Task { await Links.openSettings() } }
                            .buttonStyle(QuietButton())
                    }

                    step(2, "Túnel local",
                         "Baixe o Clash Mi, adicione o perfil, selecione Alfinete.yaml e ligue a chave. O iPhone mostra como VPN, mas sua internet continua a mesma.") {
                        HStack(spacing: 10) {
                            Button("Baixar") { openURL(Links.store) }.buttonStyle(QuietButton())
                            Button("Adicionar perfil") { openURL(Links.profile) }.buttonStyle(QuietButton())
                        }
                    }

                    step(3, "Pareamento", pairingText) { pairingActions }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 12)
            }
            .navigationTitle("Preparar o iPhone")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fechar") { dismiss() }.tint(.primary)
                }
            }
        }
        .onChange(of: pairing.phase) { _, phase in
            if phase == .done { model.pairingChanged() }
        }
        .onDisappear {
            pairing.cancel()
            pairing.reset()
        }
    }

    private var pairingText: String {
        switch pairing.phase {
        case .idle:
            return model.isPaired ? "Este iPhone já está pareado."
                                  : "Autoriza o Alfinete a mudar a posição deste iPhone."
        case .preparing:
            return "Permita a localização e a rede local quando o iPhone perguntar."
        case .waiting:
            return "Agora vá em Ajustes > Privacidade e Segurança > Modo Desenvolvedor e toque em Parear com Alfinete. Depois volte para cá."
        case .confirming:
            return "Confirmando com o iPhone."
        case .done:
            return "Pronto. Este iPhone está pareado."
        case .failed(let reason):
            return reason
        }
    }

    @ViewBuilder private var pairingActions: some View {
        switch pairing.phase {
        case .idle where model.isPaired, .done:
            Button("Ir para o mapa") { model.setupFinished() }.buttonStyle(MainButton())
        case .idle:
            Button("Parear este iPhone") { pairing.start() }.buttonStyle(MainButton())
        case .preparing, .confirming:
            ProgressView().frame(maxWidth: .infinity, minHeight: 50)
        case .waiting:
            Button("Abrir Ajustes") { Task { await Links.openSettings() } }.buttonStyle(MainButton())
        case .failed:
            Button("Tentar de novo") { pairing.start() }.buttonStyle(MainButton())
        }
    }

    private func step(_ number: Int, _ title: String, _ text: String,
                      @ViewBuilder actions: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Text("\(number)")
                .font(.title2.weight(.semibold).monospacedDigit())
                .foregroundStyle(Theme.pin)
                .frame(width: 18, alignment: .leading)
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.title3.weight(.semibold))
                Text(text)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                actions().padding(.top, 6)
            }
        }
    }
}
