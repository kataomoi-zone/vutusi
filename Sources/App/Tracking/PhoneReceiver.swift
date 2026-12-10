import Foundation
import Network

struct PhoneSettings: Equatable {
    var enabled = false
    var address = ""

    var host: NWEndpoint.Host? {
        if let ip = IPv4Address(address) { return .ipv4(ip) }
        if let ip = IPv6Address(address) { return .ipv6(ip) }
        return nil
    }

    static func load(_ defaults: UserDefaults) -> Self {
        Self(enabled: defaults.bool(forKey: "phoneEnabled"), address: defaults.string(forKey: "phoneAddress") ?? "")
    }

    func save(_ defaults: UserDefaults) {
        defaults.set(enabled, forKey: "phoneEnabled")
        defaults.set(address, forKey: "phoneAddress")
    }
}

@Observable @MainActor
final class PhoneReceiver {
    static let port: NWEndpoint.Port = 49983
    nonisolated static let maximumBytes = 8192
    private let queue = DispatchQueue(label: "vutusi.phone")
    private var listener: NWListener?
    var listeningPort: NWEndpoint.Port? { listener?.port }
    private var peer: NWConnection?
    private var trigger: NWConnection?
    private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var count = 0
    private(set) var rate = 0.0
    private var message = "Off"
    var status: String { rate > 0 ? String(format: "Receiving %.1f packets/s", rate) : message }

    func stop() {
        watchdog?.cancel()
        watchdog = nil
        listener?.cancel()
        listener = nil
        peer?.cancel()
        peer = nil
        trigger?.cancel()
        trigger = nil
        count = 0
        rate = 0
        message = "Off"
    }

    func configure(_ settings: PhoneSettings, port: NWEndpoint.Port = port, triggerPort: NWEndpoint.Port = port,
                   observe: @escaping @MainActor (String, Double) -> Bool) {
        stop()
        guard settings.enabled else { return }
        guard let host = settings.host else { message = "Enter a valid IP address"; return }
        message = "Waiting for the phone"
        do {
            let server = try NWListener(using: .udp, on: port)
            listener = server
            server.newConnectionHandler = { @Sendable [weak self, weak server] connection in
                guard case let .hostPort(remote, _) = connection.endpoint, remote.sameAddress(as: host)
                else { connection.cancel(); return }
                Task { @MainActor in
                    guard let self, let server, self.listener === server else { connection.cancel(); return }
                    self.peer?.cancel()
                    self.peer = connection
                    connection.start(queue: self.queue)
                    self.receive(connection, observe: observe)
                }
            }
            server.stateUpdateHandler = { @Sendable [weak self, weak server] state in
                Task { @MainActor in
                    guard let self, let server, self.listener === server else { return }
                    switch state {
                    case .ready: self.monitor(host, port: triggerPort)
                    case .failed(let error): self.stop(); self.message = error.localizedDescription
                    case .waiting(let error): self.message = error.localizedDescription
                    default: break
                    }
                }
            }
            server.start(queue: queue)
        } catch { message = error.localizedDescription }
    }

    private func receive(_ connection: NWConnection, observe: @escaping @MainActor (String, Double) -> Bool) {
        connection.receiveMessage { @Sendable [weak self] data, _, complete, error in
            let time = TrackingEnvelope.now
            let text = data.flatMap { complete && $0.count <= Self.maximumBytes ? String(data: $0, encoding: .utf8) : nil }
            Task { @MainActor in
                guard let self, self.peer === connection else { return }
                if let error {
                    self.message = error.localizedDescription
                    connection.cancel()
                    self.peer = nil
                    return
                }
                if let text, observe(text, time) { self.count += 1 }
                self.receive(connection, observe: observe)
            }
        }
    }

    private func monitor(_ host: NWEndpoint.Host, port: NWEndpoint.Port) {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            var lastTick = ContinuousClock.now
            var lastTrigger = lastTick - .seconds(2)
            while !Task.isCancelled {
                if let self {
                    let now = ContinuousClock.now
                    if now - lastTick >= .seconds(1) {
                        rate = Double(count) / ((now - lastTick) / .seconds(1))
                        count = 0
                        lastTick = now
                        if rate > 0 { message = "Waiting for the phone" }
                    }
                    if rate == 0, now - lastTrigger >= .seconds(2) {
                        lastTrigger = now
                        sendTrigger(host, port: port)
                    }
                } else { return }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func sendTrigger(_ host: NWEndpoint.Host, port: NWEndpoint.Port) {
        trigger?.cancel()
        let connection = NWConnection(host: host, port: port, using: .udp)
        trigger = connection
        connection.stateUpdateHandler = { @Sendable [weak self] state in
            let error: NWError
            switch state {
            case .waiting(let reason), .failed(let reason): error = reason
            default: return
            }
            Task { @MainActor in
                guard let self, self.trigger === connection else { return }
                self.message = error.localizedDescription
            }
        }
        connection.start(queue: queue)
        let token = "iFacialMocap_sahuasouryya9218sauhuiayeta91555dy3719|sendDataVersion=v2"
        connection.send(content: Data(token.utf8), completion: .contentProcessed { @Sendable [weak self] error in
            connection.cancel()
            Task { @MainActor in
                guard let self, self.trigger === connection else { return }
                self.trigger = nil
                if let error { self.message = error.localizedDescription }
            }
        })
    }
}

private extension NWEndpoint.Host {
    func sameAddress(as other: Self) -> Bool {
        switch (self, other) {
        case let (.ipv4(a), .ipv4(b)): a.rawValue == b.rawValue
        case let (.ipv6(a), .ipv6(b)): a.rawValue == b.rawValue && (b.interface == nil || a.interface == b.interface)
        default: false
        }
    }
}
