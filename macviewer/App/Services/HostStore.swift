import Foundation

@MainActor
final class HostStore: ObservableObject {
    @Published private(set) var hosts: [MacHost] = []

    private let storageKey = "macviewer.saved_hosts.v1"

    init() {
        load()
    }

    func add(_ host: MacHost, password: String?) {
        hosts.append(host)
        if let password, !password.isEmpty {
            KeychainStore.savePassword(password, for: host.id)
        }
        save()
    }

    func update(_ host: MacHost, password: String?, clearPassword: Bool = false) {
        if let idx = hosts.firstIndex(where: { $0.id == host.id }) {
            hosts[idx] = host
        } else {
            hosts.append(host)
        }
        if clearPassword {
            KeychainStore.deletePassword(for: host.id)
        } else if let password, !password.isEmpty {
            KeychainStore.savePassword(password, for: host.id)
        }
        save()
    }

    func delete(_ host: MacHost) {
        hosts.removeAll { $0.id == host.id }
        KeychainStore.deletePassword(for: host.id)
        save()
    }

    func password(for host: MacHost) -> String {
        KeychainStore.password(for: host.id) ?? ""
    }

    func hasSavedPassword(for host: MacHost) -> Bool {
        !(KeychainStore.password(for: host.id) ?? "").isEmpty
    }

    func markConnected(_ host: MacHost) {
        guard let idx = hosts.firstIndex(where: { $0.id == host.id }) else { return }
        hosts[idx].lastConnectedAt = Date()
        save()
    }

    func loadDemoHostsIfNeeded() {
        guard hosts.isEmpty else { return }
        hosts = [
            MacHost(name: "Mac mini", host: "macmini.tailnet.ts.net", port: 5900, username: "alex", lastConnectedAt: Date().addingTimeInterval(-300)),
            MacHost(name: "Mac Studio", host: "100.64.0.12", port: 5900, username: "alex", lastConnectedAt: Date().addingTimeInterval(-7200)),
            MacHost(name: "MacBook Air", host: "mba.tailnet.ts.net", port: 5900, username: "alex")
        ]
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([MacHost].self, from: data) else {
            return
        }
        hosts = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(hosts) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
    }
}
