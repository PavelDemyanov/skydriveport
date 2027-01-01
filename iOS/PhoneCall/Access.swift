import CallCore
import Foundation
import LocalAuthentication
import Security
import AVFoundation

/// Read the capability without prompting. Always evaluate the live context again for entry.
enum PhoneBiometry {
    case face, touch, unavailable
    init(_ type: LABiometryType) {
        switch type {
        case .faceID: self = .face
        case .touchID: self = .touch
        default: self = .unavailable
        }
    }
    static let device: Self = {
        let probe = LAContext()
        _ = probe.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        defer { probe.invalidate() }
        return Self(probe.biometryType)
    }()
    var name: String {
        switch self {
        case .face: return "Face ID"
        case .touch: return "Touch ID"
        case .unavailable: return "Биометрия"
        }
    }
    var symbol: String {
        switch self {
        case .face: return "faceid"
        case .touch: return "touchid"
        case .unavailable: return "lock.shield"
        }
    }
}

enum SecurityFailure: LocalizedError, Equatable {
    case notEnrolled, refused, unavailable, store, lost, locked, cancelled, interrupted
    case unavailableKey, damaged, passcode, timeout
    var errorDescription: String? {
        switch self {
        case .notEnrolled: return "Настройте биометрический вход в настройках iPhone."
        case .passcode: return "Включите код-пароль и настройте биометрический вход в настройках iPhone."
        case .refused:
            switch PhoneBiometry.device {
            case .touch: return "Touch ID не распознал отпечаток. Попробуйте ещё раз."
            case .face: return "Face ID не распознал лицо. Посмотрите на iPhone и повторите вход."
            case .unavailable: return "Не удалось подтвердить личность. Повторите вход."
            }
        case .unavailable: return "Биометрический вход недоступен. Проверьте настройки доступа SkyPort в настройках iPhone."
        case .locked: return "Биометрический вход временно заблокирован. Разблокируйте iPhone кодом и повторите вход в SkyPort."
        case .cancelled: return nil
        case .interrupted: return "iOS прервала проверку. Вернитесь в SkyPort и повторите вход."
        case .timeout: return "iPhone не завершил проверку входа. Разблокируйте его и повторите попытку."
        case .unavailableKey: return "Связка ключей пока недоступна. Разблокируйте iPhone и повторите вход. Новая привязка пока не нужна."
        case .damaged: return "Не удалось прочитать данные привязки. Привяжите Mac ещё раз."
        case .store: return "Не удалось записать ключ. Проверьте Связку ключей и повторите привязку."
        case .lost: return "Ключ привязки хранится только на том iPhone, где его создали. Если вы сменили телефон или биометрию, откройте «Новый QR» на Mac и в настройках SkyPort отсканируйте QR или введите восемь цифр."
        }
    }
    static func biometric(_ code: Int?) -> Self {
        switch code {
        case LAError.biometryLockout.rawValue: return .locked
        case LAError.biometryNotEnrolled.rawValue: return .notEnrolled
        case LAError.passcodeNotSet.rawValue: return .passcode
        case LAError.authenticationFailed.rawValue: return .refused
        case LAError.userCancel.rawValue, LAError.appCancel.rawValue: return .cancelled
        case LAError.systemCancel.rawValue, LAError.invalidContext.rawValue, LAError.notInteractive.rawValue:
            return .interrupted
        default: return .unavailable
        }
    }
    static func keychain(_ code: OSStatus) -> Self {
        switch code {
        case errSecItemNotFound: return .lost
        case errSecUserCanceled: return .cancelled
        case errSecDecode: return .damaged
        case errSecAuthFailed: return .refused
        default: return .unavailableKey
        }
    }
}

/// One context and a private worker per attempt. A cancelled UI request
/// never shares its context or a blocked keychain read with the next one.
final class BiometricAttempt: @unchecked Sendable {
    private let context = LAContext()
    private let worker = DispatchQueue(label: "org.skydriveport.authentication", qos: .userInitiated)
    init() {
        context.localizedFallbackTitle = ""
        context.localizedCancelTitle = "Отмена"
        context.touchIDAuthenticationAllowableReuseDuration = 0
    }
    func invalidate() { context.invalidate() }
    func start(loadKey: Bool, completion: @escaping (Result<Credential?,SecurityFailure>) -> Void) {
        worker.async { [self] in
            var error: NSError?
            let policy = LAPolicy.deviceOwnerAuthenticationWithBiometrics
            guard context.canEvaluatePolicy(policy, error: &error), PhoneBiometry(context.biometryType) != .unavailable else {
                return completion(.failure(.biometric(error?.code)))
            }
            context.evaluatePolicy(policy, localizedReason: "Открыть защищённый доступ к Mac") { [self] success, error in
                guard success else {
                    return completion(.failure(.biometric((error as NSError?)?.code)))
                }
                guard loadKey else { return completion(.success(nil)) }
                worker.async { [self] in
                    do { completion(.success(try Access.load(context:context))) }
                    catch { completion(.failure(error as? SecurityFailure ?? .unavailableKey)) }
                }
            }
        }
    }
}
enum Access {
    private static let service = "org.skydriveport.ios.v2"
    // Existing installs have no slot preference and still load "trusted-mac".
    // The alternate account has the exact same biometric access control.
    private static let slotKey = "skyport.alternateCredential"
    private static var alternate: Bool { UserDefaults.standard.bool(forKey:slotKey) }
    private static func query(_ second: Bool) -> [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:service, kSecAttrAccount as String:second ? "trusted-mac-next" : "trusted-mac",
         kSecAttrSynchronizable as String:false]
    }
    static func load(context: LAContext) throws -> Credential {
        var q = query(alternate)
        q[kSecUseAuthenticationContext as String] = context
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary,&result)
        guard status == errSecSuccess else { throw SecurityFailure.keychain(status) }
        guard let data = result as? Data,
              let value = try? JSONDecoder().decode(Credential.self,from:data) else { throw SecurityFailure.damaged }
        return value
    }
    static func store(_ credential: Credential) throws {
        try stage(credential)
        commitStaged()
    }
    static func stage(_ credential: Credential) throws {
        var error: Unmanaged<CFError>?
        guard let acl = SecAccessControlCreateWithFlags(nil,kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                                                        [.biometryCurrentSet],&error) else { throw SecurityFailure.store }
        var q = query(!alternate)
        q[kSecAttrAccessControl as String] = acl
        q[kSecValueData as String] = try JSONEncoder().encode(credential)
        try delete(!alternate)
        guard SecItemAdd(q as CFDictionary,nil) == errSecSuccess else { throw SecurityFailure.store }
    }
    static func commitStaged() {
        let prior = alternate
        UserDefaults.standard.set(!prior, forKey:slotKey)
        try? delete(prior)
    }
    static func discardStaged() { try? delete(!alternate) }
    static func remove() throws {
        try delete(!alternate)
        try delete(alternate)
        UserDefaults.standard.removeObject(forKey:slotKey)
    }
    private static func delete(_ second: Bool) throws {
        let status = SecItemDelete(query(second) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw SecurityFailure.store }
    }
}
