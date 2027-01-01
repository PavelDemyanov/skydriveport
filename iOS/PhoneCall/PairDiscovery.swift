import CallCore
import Foundation
import Network
import PairKit

/// Only active code invitations in the current LAN. An untrusted Bonjour name
/// is a routing hint. Authentication still runs on the chosen TCP connection.
@MainActor
final class PairDiscovery {
    private var browser: NWBrowser?
    private var endpoints = [PairAdvertisement: NWEndpoint]()
    private var settle: DispatchWorkItem?
    private var deadline: DispatchWorkItem?
    private var choosing = false
    var choose: (([PairAdvertisement]) -> Void)?
    var found: ((PairAdvertisement, CallLink) -> Void)?
    var failed: ((String) -> Void)?
    private let missing = "Mac не найден. Оставьте окно с кодом открытым. Проверьте общую сеть Wi-Fi и доступ к локальной сети в настройках iPhone."

    func start() {
        guard browser == nil else { return }
        let parameters = NWParameters()
        parameters.prohibitedInterfaceTypes = [.cellular]
        let client = NWBrowser(for: .bonjour(type: LocalPeer.serviceType, domain: "local."), using: parameters)
        browser = client
        client.stateUpdateHandler = { [weak self, weak client] state in
            DispatchQueue.main.async {
                guard let self, let client, self.browser === client else { return }
                if case .failed = state { self.failed?(self.missing) }
            }
        }
        client.browseResultsChangedHandler = { [weak self, weak client] results, _ in
            DispatchQueue.main.async {
                guard let self, let client, self.browser === client else { return }
                var matches = [PairAdvertisement: NWEndpoint]()
                for result in results {
                    guard let tag = PairAdvertisement(endpoint: result.endpoint) else { continue }
                    matches[tag] = result.endpoint
                    if matches.count > 16 { break }
                }
                self.update(matches)
            }
        }
        client.start(queue: .main)
        armTimeout(seconds: 15)
    }
    private func armTimeout(seconds: Double) {
        deadline?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.browser != nil else { return }
            self.failed?(self.choosing ? "Время выбора истекло. Проверьте код на Mac." : self.missing)
        }
        deadline = timeout
        DispatchQueue.main.asyncAfter(deadline: .now()+seconds, execute: timeout)
    }
    private func update(_ list: [PairAdvertisement: NWEndpoint]) {
        guard list.count <= 16 else { failed?("Найдено много компьютеров. Используйте QR-код."); return }
        endpoints = list
        guard settle == nil else { return }
        let debounce = DispatchWorkItem { [weak self] in
            guard let self, self.browser != nil else { return }
            self.settle = nil
            let options = self.endpoints.keys.sorted { $0.tag < $1.tag }
            if options.isEmpty {
                if self.choosing { self.failed?(self.missing) }
                return
            }
            if options.count == 1, !self.choosing, let only = options.first {
                self.select(only)
            } else {
                if !self.choosing { self.choosing = true; self.armTimeout(seconds: 30) }
                guard Set(options.map(\.tag)).count == options.count else {
                    self.failed?("Метки Mac совпали. Обновите коды на вашем Mac.")
                    return
                }
                self.choose?(options)
            }
        }
        settle = debounce
        DispatchQueue.main.asyncAfter(deadline: .now()+0.48, execute: debounce)
    }
    func select(_ name: PairAdvertisement) {
        guard browser != nil else { return }
        guard let endpoint = endpoints[name], let link = name.link(to: endpoint) else {
            failed?("Код уже недоступен. Обновите коды на Mac.")
            return
        }
        let notify = found
        cancel()
        notify?(name,link)
    }
    func cancel() {
        settle?.cancel()
        deadline?.cancel()
        settle = nil
        deadline = nil
        choosing = false
        let old = browser
        browser = nil
        old?.cancel()
        endpoints.removeAll()
        choose = nil
        found = nil
        failed = nil
    }
}
