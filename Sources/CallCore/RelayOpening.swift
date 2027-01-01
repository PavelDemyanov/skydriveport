import Foundation
import Network

/// The pre-transport path may be temporarily unavailable while iOS moves
/// from Wi-Fi to cellular. There is only one deadline and one client hello.
/// No permission exception or reconnect is granted to an active session.
public struct RelayOpening: Sendable {
    public static let deadline: TimeInterval = 12
    public enum Failure: Equatable, Sendable {
        case cellularDenied, noPath, dns, tls, server, joining
        public var message: String {
            switch self {
            case .cellularDenied:
                return "Сотовые данные для SkyPort недоступны. Проверьте «Настройки» → «Сотовая связь» или включите Wi-Fi."
            case .noPath:
                return "У iPhone пока нет соединения с интернетом. Проверьте передачу данных и повторите попытку."
            case .dns:
                return "Сеть не смогла найти адрес сервера SkyPort. Попробуйте другую сеть."
            case .tls:
                return "Не удалось установить защищённое соединение с сервером SkyPort."
            case .server:
                return "iPhone не смог подключиться к серверу SkyPort. Проверьте интернет или попробуйте другую сеть."
            case .joining:
                return "Сервер доступен, но Mac не подтвердил подключение. Проверьте, что Mac не спит и служба «Через интернет» включена."
            }
        }
        public init(_ error: NWError, cellularDenied: Bool = false) {
            if cellularDenied { self = .cellularDenied; return }
            switch error {
            case .dns: self = .dns
            case .tls: self = .tls
            case .posix(.ENETDOWN), .posix(.ENETUNREACH), .posix(.ENOTCONN): self = .noPath
            default: self = .server
            }
        }
    }

    public private(set) var ready = false
    public private(set) var failure = Failure.server
    public init() {}

    public mutating func waiting(_ cause: Failure) -> Bool {
        guard !ready else { return false }
        failure = cause
        return cause != .cellularDenied && cause != .tls
    }

    public mutating func openOnce() -> Bool {
        guard !ready else { return false }
        ready = true
        failure = .joining
        return true
    }
}
