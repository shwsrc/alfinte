import SwiftUI
import UIKit

struct SettingsScreen: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var asksToForget = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Pareamento", value: model.isPaired ? "Feito" : "Pendente")
                    Button("Preparar o iPhone") {
                        dismiss()
                        Task {
                            // A folha atual precisa sair antes de a próxima entrar.
                            try? await Task.sleep(for: .milliseconds(500))
                            model.showsSetup = true
                        }
                    }
                    Button("Ligar o túnel") { openURL(Links.connect) }
                    if model.isPaired {
                        Button("Apagar pareamento", role: .destructive) { asksToForget = true }
                            .disabled(model.current != nil)
                    }
                } footer: {
                    Text("Se você fechar o Alfinete pelo seletor de apps, a localização real volta.")
                }

                Section("Registro") {
                    if model.log.isEmpty {
                        Text("Nada por enquanto").foregroundStyle(.secondary)
                    } else {
                        Text(model.log.suffix(25).joined(separator: "\n"))
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                        Button("Copiar registro") { UIPasteboard.general.string = model.log.joined(separator: "\n") }
                    }
                }
            }
            .tint(.primary)
            .navigationTitle("Ajustes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { dismiss() }.tint(.primary)
                }
            }
            .confirmationDialog("Apagar o pareamento?", isPresented: $asksToForget, titleVisibility: .visible) {
                Button("Apagar", role: .destructive) { model.forgetPairing() }
            } message: {
                Text("Você vai precisar parear de novo para mudar de lugar.")
            }
        }
    }
}
