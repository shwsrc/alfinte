import CoreLocation
import UIKit

@MainActor
final class AppModel: ObservableObject {
    /// Alfinete colocado no mapa, ainda sem mudar.
    @Published private(set) var selected: Place?
    /// Lugar em que o iPhone está agora, quando simulado.
    @Published private(set) var current: Place?
    /// Etapa em andamento, mostrada no cartão.
    @Published private(set) var progress: String?
    @Published private(set) var failure: CoreFailure?
    @Published private(set) var isPaired = PairingStore.load() != nil
    @Published private(set) var log: [String] = []
    @Published var showsSetup = false

    let places = PlaceBook()
    let keepAlive = KeepAlive()
    private(set) lazy var pairing = PairingService(keepAlive: keepAlive)

    /// Mudança que parou por causa do túnel; retomada quando a pessoa volta ao app.
    private var pending: Place?
    private var watcher: Task<Void, Never>?
    private var naming: Task<Void, Never>?

    var isBusy: Bool { progress != nil }

    #if targetEnvironment(simulator)
    /// Estados de exemplo para fotografar as telas no simulador.
    func showSample(_ name: String) {
        let santiago = Place(name: "Plaza de Armas", detail: "Santiago, Chile", latitude: -33.43783, longitude: -70.65045)
        isPaired = name != "preparo"
        showsSetup = name == "preparo"
        guard ["alfinete", "mudou", "erro"].contains(name) else { return }
        selected = santiago
        if name == "mudou" { current = santiago }
        if name == "erro" { failure = CoreFailure(kind: .tunnel, detail: "") }
    }
    #endif

    // MARK: Alfinete

    func drop(at coordinate: CLLocationCoordinate2D) {
        guard CLLocationCoordinate2DIsValid(coordinate), !isBusy else { return }
        let place = Place(name: "Ponto no mapa", detail: "", latitude: coordinate.latitude, longitude: coordinate.longitude)
        select(place)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        naming = Task {
            guard let found = await PlaceNamer.describe(coordinate), !Task.isCancelled,
                  selected?.id == place.id else { return }
            selected?.name = found.name
            selected?.detail = found.detail
        }
    }

    func select(_ place: Place) {
        guard !isBusy else { return }
        naming?.cancel()
        failure = nil
        pending = nil
        selected = place
    }

    func dismissSelection() {
        guard !isBusy else { return }
        naming?.cancel()
        selected = nil
        failure = nil
        pending = nil
    }

    // MARK: Mudança

    func move(to place: Place) async {
        guard !isBusy else { return }
        guard isPaired else {
            pending = place
            showsSetup = true
            return
        }
        failure = nil
        pending = nil
        progress = "Mudando"
        defer { progress = nil }
        do {
            if current != nil, await Core.isAlive() {
                try await Core.move(latitude: place.latitude, longitude: place.longitude)
            } else {
                try await connect(at: place)
            }
            arrived(at: place)
        } catch {
            fail(error, place: place)
        }
    }

    func returnHome() async {
        guard !isBusy else { return }
        progress = "Voltando"
        watcher?.cancel()
        watcher = nil
        do { try await Core.stop() } catch { note(error) }
        if current != nil { keepAlive.stop() }
        current = nil
        selected = nil
        failure = nil
        progress = nil
        note("Localização real restaurada")
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    /// Chamado quando o app volta para a tela.
    func becameActive() async {
        if let place = pending, !showsSetup, isPaired {
            await move(to: place)
        } else {
            await checkSession()
        }
    }

    func setupFinished() {
        isPaired = PairingStore.load() != nil
        showsSetup = false
        guard let place = pending, isPaired else { return }
        Task { await move(to: place) }
    }

    func pairingChanged() {
        isPaired = PairingStore.load() != nil
        UserDefaults.standard.removeObject(forKey: "porta")
    }

    func forgetPairing() {
        PairingStore.delete()
        pairing.reset()
        pairingChanged()
    }

    // MARK: Interno

    private func arrived(at place: Place) {
        if current == nil { keepAlive.start() }
        let named = selected?.id == place.id ? selected! : place
        current = named
        selected = named
        places.visit(named)
        note("Posição: \(named.coordinateText)")
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        watch()
    }

    private func fail(_ error: Error, place: Place) {
        let failure = error as? CoreFailure ?? CoreFailure(kind: .other, detail: error.localizedDescription)
        self.failure = failure
        note(failure)
        if [.tunnel, .port, .connect, .lost].contains(failure.kind) { pending = place }
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        if current != nil { Task { await checkSession() } }
    }

    private func connect(at place: Place) async throws {
        guard let pairing = PairingStore.load() else { throw CoreFailure(kind: .pairing, detail: "sem pareamento") }
        progress = "Conectando"
        try await openTunnel(pairing)

        let cryptex = DeveloperImage.usesCryptex
        if try await !Core.imageReady(cryptex: cryptex) {
            progress = "Baixando componentes da Apple"
            let directory = try await DeveloperImage.prepare()
            progress = "Preparando o iPhone"
            do {
                try await Core.mountImage(cryptex: cryptex, directory: directory)
            } catch {
                DeveloperImage.discard()
                throw error
            }
            // Os serviços novos só aparecem em um túnel novo.
            try await openTunnel(pairing)
        }
        progress = "Mudando"
        try await Core.start(latitude: place.latitude, longitude: place.longitude)
    }

    /// Tenta a última porta que funcionou, depois a padrão, depois as anunciadas na rede.
    private func openTunnel(_ pairing: Data) async throws {
        var tried: Set<UInt16> = []
        var worst: CoreFailure?

        func attempt(_ port: UInt16) async throws -> Bool {
            guard port > 0, tried.insert(port).inserted else { return false }
            do {
                try await Core.open(pairing: pairing, port: port)
                UserDefaults.standard.set(Int(port), forKey: "porta")
                return true
            } catch let error as CoreFailure {
                note(error)
                if [.tunnel, .localNetwork].contains(error.kind) { throw error }
                if worst == nil || worst?.kind == .port { worst = error }
                return false
            }
        }

        let known = UInt16(exactly: UserDefaults.standard.integer(forKey: "porta")) ?? 0
        if try await attempt(known) { return }
        if try await attempt(49152) { return }
        for port in await PortFinder.search() where try await attempt(port) { return }
        throw worst ?? CoreFailure(kind: .port, detail: "nenhuma porta respondeu")
    }

    /// Confere a sessão de tempos em tempos e reconecta se o túnel cair.
    private func watch() {
        watcher?.cancel()
        watcher = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled else { return }
                await self?.checkSession()
            }
        }
    }

    private func checkSession() async {
        guard let place = current, !isBusy, await !Core.isAlive(), !isBusy, current == place else { return }
        progress = "Reconectando"
        defer { progress = nil }
        do {
            try await connect(at: place)
            failure = nil
            note("Reconectado")
        } catch {
            let failure = error as? CoreFailure ?? CoreFailure(kind: .lost, detail: error.localizedDescription)
            if self.failure != failure { note(failure) }
            self.failure = failure
        }
    }

    private func note(_ error: Error) {
        if let failure = error as? CoreFailure {
            note("\(failure.kind.rawValue): \(failure.detail)")
        } else {
            note(error.localizedDescription)
        }
    }

    private func note(_ line: String) {
        log.append("\(Date.now.formatted(date: .omitted, time: .standard))  \(line)")
        if log.count > 80 { log.removeFirst(log.count - 80) }
    }
}
