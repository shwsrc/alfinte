import MapKit
import SwiftUI

struct SearchScreen: View {
    @ObservedObject var places: PlaceBook
    let onPick: (Place) -> Void

    @StateObject private var search = PlaceSearch()
    @State private var failed = false
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let typed = search.typedCoordinate {
                    row(typed.coordinateText, "Ir para esta coordenada") { onPick(typed) }
                } else if search.text.isEmpty {
                    saved
                    recent
                    if places.saved.isEmpty && places.recent.isEmpty {
                        Text("Os lugares que você salvar ou visitar aparecem aqui.")
                            .foregroundStyle(.secondary)
                            .listRowSeparator(.hidden)
                    }
                } else {
                    ForEach(search.results, id: \.self) { result in
                        row(result.title, result.subtitle) {
                            Task {
                                if let place = await search.resolve(result) { onPick(place) } else { failed = true }
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollDismissesKeyboard(.immediately)
            .safeAreaInset(edge: .top) { field }
            .toolbar(.hidden, for: .navigationBar)
            .alert("Não encontrei esse lugar", isPresented: $failed) {
                Button("OK") {}
            } message: {
                Text("Confira a internet ou tente outro nome.")
            }
        }
        .onAppear { focused = true }
    }

    private var field: some View {
        HStack(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Cidade, endereço ou coordenada", text: $search.text)
                    .focused($focused)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit { if let typed = search.typedCoordinate { onPick(typed) } }
            }
            .padding(.horizontal, 14)
            .frame(height: 46)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            Button("Cancelar") { dismiss() }.foregroundStyle(.primary)
        }
        .padding(.horizontal, Theme.margin)
        .padding(.vertical, 14)
        .background(Color(.systemBackground))
    }

    @ViewBuilder private var saved: some View {
        if !places.saved.isEmpty {
            Section("Salvos") {
                ForEach(places.saved) { place in
                    row(place.name, place.detail.isEmpty ? place.coordinateText : place.detail) { onPick(place) }
                        .swipeActions {
                            Button("Remover", role: .destructive) { places.toggle(place) }
                        }
                }
            }
        }
    }

    @ViewBuilder private var recent: some View {
        if !places.recent.isEmpty {
            Section {
                ForEach(places.recent) { place in
                    row(place.name, place.detail.isEmpty ? place.coordinateText : place.detail) { onPick(place) }
                }
            } header: {
                HStack {
                    Text("Recentes")
                    Spacer()
                    Button("Limpar") { places.clearRecent() }.font(.subheadline)
                }
            }
        }
    }

    private func row(_ title: String, _ detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).foregroundStyle(.primary)
                if !detail.isEmpty {
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
