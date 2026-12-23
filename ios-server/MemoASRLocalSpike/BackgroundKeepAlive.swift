import Foundation
import CoreLocation
import Combine

@MainActor
final class BackgroundKeepAlive: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var isRunning: Bool = false
    @Published private(set) var authStatus: CLAuthorizationStatus = .notDetermined
    @Published private(set) var heartbeatCount: Int = 0
    @Published private(set) var uptimeSeconds: Int = 0
    @Published private(set) var lastLocationText: String = "없음"
    @Published private(set) var lastLocationDate: Date?
    @Published private(set) var lastError: String?

    private let locationManager = CLLocationManager()
    private var timer: Timer?
    private var startDate: Date?
    private var pendingAlwaysUpgrade: Bool = false

    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        locationManager.distanceFilter = kCLDistanceFilterNone
        locationManager.pausesLocationUpdatesAutomatically = false
        locationManager.showsBackgroundLocationIndicator = true
        authStatus = locationManager.authorizationStatus
    }

    var authStatusText: String {
        switch authStatus {
        case .notDetermined: return "미결정 (NotDetermined)"
        case .restricted: return "제한됨 (Restricted)"
        case .denied: return "거부됨 (Denied)"
        case .authorizedWhenInUse: return "앱 사용 중만 (WhenInUse)"
        case .authorizedAlways: return "항상 허용 (Always)"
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
            self.lastLocationText = String(format: "%.4f, %.4f (±%.0fm)", lat, lon, acc)
            self.lastLocationDate = ts
            self.lastError = nil
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let message = error.localizedDescription
        Task { @MainActor [weak self] in
            self?.lastError = message
        }
    }
}
