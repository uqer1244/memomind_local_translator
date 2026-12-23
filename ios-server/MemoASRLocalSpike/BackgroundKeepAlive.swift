import Foundation
import CoreLocation
import Combine

enum GPSPrecisionMode: String, CaseIterable, Identifiable {
    case powerSave
    case travel

    var id: String { rawValue }

    var title: String {
        switch self {
        case .powerSave: return "절전 · 3km"
        case .travel: return "여행 기록 · 25m"
        }
    }

    var shortTitle: String {
        switch self {
        case .powerSave: return "절전 3km"
        case .travel: return "여행 25m"
        }
    }

    var desiredAccuracy: CLLocationAccuracy {
        switch self {
        case .powerSave: return kCLLocationAccuracyThreeKilometers
        case .travel: return kCLLocationAccuracyNearestTenMeters
        }
    }

    var distanceFilter: CLLocationDistance {
        switch self {
        case .powerSave: return kCLDistanceFilterNone
        case .travel: return 25.0
        }
    }
}

@MainActor
final class BackgroundKeepAlive: NSObject, ObservableObject, CLLocationManagerDelegate {
    private static let precisionModeDefaultsKey = "memolocal.gps.precisionMode"

    @Published private(set) var isRunning: Bool = false
    @Published private(set) var authStatus: CLAuthorizationStatus = .notDetermined
    @Published private(set) var heartbeatCount: Int = 0
    @Published private(set) var uptimeSeconds: Int = 0
    @Published private(set) var lastLocation: CLLocation?
    @Published private(set) var lastLocationText: String = "없음"
    @Published private(set) var lastLocationDate: Date?
    @Published private(set) var lastError: String?
    @Published var precisionMode: GPSPrecisionMode {
        didSet {
            UserDefaults.standard.set(precisionMode.rawValue, forKey: Self.precisionModeDefaultsKey)
            applyPrecisionMode()
        }
    }

    var onLocationUpdate: ((CLLocation) -> Void)?

    private let locationManager = CLLocationManager()
    private var timer: Timer?
    private var startDate: Date?
    private var pendingAlwaysUpgrade: Bool = false

    override init() {
        let savedRaw = UserDefaults.standard.string(forKey: Self.precisionModeDefaultsKey)
        self.precisionMode = savedRaw.flatMap(GPSPrecisionMode.init(rawValue:)) ?? .travel
        super.init()
        locationManager.delegate = self
        applyPrecisionMode()
        locationManager.pausesLocationUpdatesAutomatically = false
        locationManager.showsBackgroundLocationIndicator = true
        authStatus = locationManager.authorizationStatus
    }

    private func applyPrecisionMode() {
        locationManager.desiredAccuracy = precisionMode.desiredAccuracy
        locationManager.distanceFilter = precisionMode.distanceFilter
    }

    var authStatusText: String {
        switch authStatus {
        case .notDetermined: return "권한 필요"
        case .restricted: return "시스템 제한됨"
        case .denied: return "거부됨"
        case .authorizedWhenInUse: return "앱 사용 중만"
        case .authorizedAlways: return "항상 허용"
        @unknown default: return "알 수 없음"
        }
    }

    var authStatusShort: String {
        switch authStatus {
        case .notDetermined: return "notDetermined"
        case .restricted: return "restricted"
        case .denied: return "denied"
        case .authorizedWhenInUse: return "whenInUse"
        case .authorizedAlways: return "always"
        @unknown default: return "unknown"
        }
    }

    func requestAuthorization() {
        lastError = nil
        switch locationManager.authorizationStatus {
        case .notDetermined:
            pendingAlwaysUpgrade = true
            locationManager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse:
            pendingAlwaysUpgrade = false
            locationManager.requestAlwaysAuthorization()
        case .authorizedAlways:
            pendingAlwaysUpgrade = false
        case .denied, .restricted:
            pendingAlwaysUpgrade = false
            lastError = "위치 권한이 거부되어 있습니다. 설정 앱에서 '항상'으로 변경하세요."
        @unknown default:
            break
        }
    }

    func start() {
        guard !isRunning else { return }
        lastError = nil

        let status = locationManager.authorizationStatus
        authStatus = status
        if status == .notDetermined {
            requestAuthorization()
        }

        locationManager.allowsBackgroundLocationUpdates = true
        locationManager.startUpdatingLocation()

        isRunning = true
        startDate = Date()
        heartbeatCount = 0
        uptimeSeconds = 0

        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.heartbeatCount += 1
                if let startDate = self.startDate {
                    self.uptimeSeconds = Int(Date().timeIntervalSince(startDate))
                }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        guard isRunning else { return }
        timer?.invalidate()
        timer = nil
        locationManager.stopUpdatingLocation()
        locationManager.allowsBackgroundLocationUpdates = false
        isRunning = false
        startDate = nil
    }

    // MARK: - CLLocationManagerDelegate

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.authStatus = status
            if status == .authorizedWhenInUse && self.pendingAlwaysUpgrade {
                self.pendingAlwaysUpgrade = false
                self.locationManager.requestAlwaysAuthorization()
            } else if status == .authorizedAlways {
                self.pendingAlwaysUpgrade = false
                self.lastError = nil
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last else { return }
        let lat = latest.coordinate.latitude
        let lon = latest.coordinate.longitude
        let acc = latest.horizontalAccuracy
        let ts = latest.timestamp
        Task { @MainActor [weak self] in
            guard let self else { return }
            if acc >= 0 {
                self.lastLocation = latest
            }
            self.lastLocationText = String(format: "%.4f, %.4f (±%.0fm)", lat, lon, acc)
            self.lastLocationDate = ts
            self.lastError = nil
            self.onLocationUpdate?(latest)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let message = error.localizedDescription
        Task { @MainActor [weak self] in
            self?.lastError = message
        }
    }
}
