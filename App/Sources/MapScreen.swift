import MapKit
import SwiftUI

struct MapScreen: View {
    @ObservedObject var model: AppModel
    @ObservedObject var keepAlive: KeepAlive
    @ObservedObject var places: PlaceBook

    @State private var camera: MapCameraPosition = .userLocation(
        fallback: .region(.init(center: .init(latitude: -15.8, longitude: -56),
                                span: .init(latitudeDelta: 48, longitudeDelta: 48))))
    @AppStorage("satelite") private var satellite = false
    @State private var showsSearch = false
    @State private var showsSettings = false

    var body: some View {
        MapReader { proxy in
            Map(position: $camera) {
                UserAnnotation()
                if let current = model.current, !current.isSamePoint(as: model.selected) {
                    Annotation(current.name, coordinate: current.coordinate, anchor: .bottom) {
                        PinMark(isCurrent: true)
                            .onTapGesture { model.select(current) }
                    }
                }
                if let selected = model.selected {
                    Annotation(selected.name, coordinate: selected.coordinate, anchor: .bottom) {
                        PinMark(isCurrent: selected.isSamePoint(as: model.current))
                    }
                    .annotationTitles(.hidden)
                }
            }
            .mapStyle(satellite ? .hybrid(elevation: .realistic) : .standard(elevation: .realistic))
            .mapControls {
                MapScaleView()
            }
            .onTapGesture(coordinateSpace: .local) { point in
                if let coordinate = proxy.convert(point, from: .local) {
                    withAnimation(.snappy) { model.drop(at: coordinate) }
                }
            }
        }
        .safeAreaInset(edge: .top) { topBar }
        .safeAreaInset(edge: .bottom) { bottomCard }
        .animation(.snappy, value: model.selected)
        .animation(.snappy, value: model.current)
        .animation(.snappy, value: model.failure)
        .sheet(isPresented: $showsSearch) {
            SearchScreen(places: places) { place in
                showsSearch = false
                model.select(place)
                focus(place)
            }
        }
        .sheet(isPresented: $showsSettings) {
            SettingsScreen(model: model)
        }
        .sheet(isPresented: $model.showsSetup) {
            SetupScreen(model: model, pairing: model.pairing)
        }
        .onAppear {
            #if targetEnvironment(simulator)
            if let sample = UserDefaults.standard.string(forKey: "tela") {
                model.showSample(sample)
                if let place = model.selected { focus(place) }
                showsSearch = sample == "busca"
                return
            }
            #endif
            if !model.isPaired { model.showsSetup = true }
        }
    }

    private func focus(_ place: Place) {
        withAnimation(.easeInOut(duration: 0.8)) {
            camera = .region(.init(center: place.coordinate, latitudinalMeters: 4000, longitudinalMeters: 4000))
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Button { showsSearch = true } label: {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    Text("Cidade, endereço ou coordenada")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .frame(height: 50)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .floating(radius: 25)

            Menu {
                Picker("Mapa", selection: $satellite) {
                    Text("Mapa").tag(false)
                    Text("Satélite").tag(true)
                }
                Button("Ajustes", systemImage: "gearshape") { showsSettings = true }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 50, height: 50)
                    .contentShape(Circle())
            }
            .floating(radius: 25)
            .accessibilityLabel("Mais opções")
        }
        .padding(.horizontal, Theme.margin)
        .padding(.top, 6)
    }

    @ViewBuilder
    private var bottomCard: some View {
        if let place = model.selected {
            PlaceCard(model: model, places: places, place: place, confirmed: isConfirmed(place))
                .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if let current = model.current {
            Button {
                model.select(current)
                focus(current)
            } label: {
                HStack(spacing: 12) {
                    Circle().fill(Theme.pin).frame(width: 9, height: 9)
                    Text(current.name).font(.subheadline.weight(.medium)).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(model.progress ?? "Ver").font(.subheadline).foregroundStyle(.secondary)
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 18)
                .frame(height: 50)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .floating(radius: 25)
            .padding(.horizontal, Theme.margin)
            .padding(.bottom, 8)
        } else {
            Text("Toque no mapa para colocar um alfinete")
                .font(.subheadline)
                .padding(.horizontal, 18)
                .frame(height: 42)
                .floating(radius: 21)
                .padding(.bottom, 8)
                .transition(.opacity)
        }
    }

    /// O próprio iOS já entrega essa posição para os apps?
    private func isConfirmed(_ place: Place) -> Bool {
        guard let reported = keepAlive.reported else { return false }
        return reported.distance(from: .init(latitude: place.latitude, longitude: place.longitude)) < 2000
    }
}

struct PlaceCard: View {
    @ObservedObject var model: AppModel
    @ObservedObject var places: PlaceBook
    let place: Place
    let confirmed: Bool
    @Environment(\.openURL) private var openURL

    private var isHere: Bool { place.isSamePoint(as: model.current) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 4) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(place.name)
                        .font(.title3.weight(.semibold))
                        .lineLimit(2)
                    if !place.detail.isEmpty {
                        Text(place.detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Text(place.coordinateText)
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 8)
                iconButton(places.isSaved(place) ? "bookmark.fill" : "bookmark",
                           label: places.isSaved(place) ? "Remover dos salvos" : "Salvar lugar") { places.toggle(place) }
                iconButton("xmark", label: "Fechar") { model.dismissSelection() }
            }

            if let failure = model.failure {
                VStack(alignment: .leading, spacing: 8) {
                    Text(failure.localizedDescription)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                    if [.tunnel, .port, .connect, .pairing, .lost].contains(failure.kind) {
                        Button("Ligar o túnel") { openURL(Links.connect) }
                            .font(.subheadline.weight(.semibold))
                    }
                }
            } else if isHere {
                Text(confirmed ? "O iPhone está informando esta posição para os apps."
                               : "Posição enviada. Aguardando o iPhone confirmar.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            if let progress = model.progress {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(progress).font(.body.weight(.medium))
                }
                .frame(maxWidth: .infinity, minHeight: 50)
            } else if isHere {
                Button("Voltar para a localização real") { Task { await model.returnHome() } }
                    .buttonStyle(QuietButton())
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Quer se mudar para cá?").font(.subheadline).foregroundStyle(.secondary)
                    Button(model.failure == nil ? "Mudar para cá" : "Tentar de novo") {
                        Task { await model.move(to: place) }
                    }
                    .buttonStyle(MainButton())
                }
            }
        }
        .padding(18)
        .floating(radius: 28)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private func iconButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .padding(.top, -8)
    }
}
