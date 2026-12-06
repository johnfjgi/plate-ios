import Foundation
import CoreLocation
import Photos
import UIKit

// MARK: - 資料

struct Report: Identifiable, Codable, Equatable {
    var id = UUID()
    var plate: String
    var time: Date
    var address: String = ""
    var city: String = ""
    var latitude: Double? = nil
    var longitude: Double? = nil
    var violation: String = Violation.all[0].name
    var detail: String = ""
    var detailEdited = false
    var photo: String? = nil      // 檔名（存在 Documents/reports）
    var video: String? = nil
    var submitted = false
    var created = Date()

    var deadline: Date { time.addingTimeInterval(7 * 24 * 3600) }
    var expired: Bool { Date() > deadline }
}

struct Violation: Hashable {
    let name: String
    let fact: String   // 用在違規事實句子裡

    static let all: [Violation] = [
        Violation(name: "闖紅燈", fact: "闖紅燈"),
        Violation(name: "未停讓行人", fact: "行經行人穿越道，未暫停讓行人優先通行"),
        Violation(name: "逆向／駛入來車道", fact: "不依規定駛入來車道（逆向行駛）"),
        Violation(name: "行駛人行道", fact: "行駛人行道"),
        Violation(name: "違規轉彎", fact: "轉彎不依規定"),
        Violation(name: "違規迴轉", fact: "迴轉不依規定"),
        Violation(name: "變換車道未打方向燈", fact: "變換車道未依規定使用方向燈"),
        Violation(name: "轉彎未打方向燈", fact: "轉彎未依規定使用方向燈"),
        Violation(name: "違規超車", fact: "超車不依規定"),
        Violation(name: "危險駕駛／蛇行逼車", fact: "任意以迫近、驟然變換車道等方式危險駕駛"),
        Violation(name: "機車未戴安全帽", fact: "騎乘機車未依規定戴安全帽"),
        Violation(name: "開車使用手機", fact: "駕駛中以手持方式使用行動電話"),
        Violation(name: "人行道／斑馬線停車", fact: "於人行道或行人穿越道停車"),
        Violation(name: "不依順行方向停車", fact: "不依順行方向停車"),
        Violation(name: "平交道違規", fact: "通過鐵路平交道不依規定"),
        Violation(name: "其他（自行描述）", fact: "")
    ]

    static func find(_ name: String) -> Violation { all.first { $0.name == name } ?? all[0] }
}

struct Profile: Codable, Equatable {
    var name = ""
    var idNumber = ""
    var phone = ""
    var email = ""
    var address = ""
    var isEmpty: Bool { name.isEmpty || idNumber.isEmpty || phone.isEmpty || email.isEmpty }
}

// MARK: - 各縣市檢舉網址（警政署「各警察機關交通違規檢舉專區網頁」）

enum Police {
    static let sites: [String: String] = [
        "臺北市": "https://prsweb.tcpd.gov.tw/index.php?catid=10",
        "新北市": "https://www.traffic.police.ntpc.gov.tw/mp-27.html",
        "桃園市": "https://www.typd.gov.tw/index.php?catid=33",
        "臺中市": "https://suggest.police.taichung.gov.tw/traffic/index.jsp",
        "臺南市": "https://www.tnpd.gov.tw/TrafficMailbox/Index/b591d651-e97c-70ae-1e46-b8b0a7d23064",
        "高雄市": "https://policemail.kcg.gov.tw/Index.aspx",
        "基隆市": "https://www.klg.gov.tw/cht/index.php",
        "新竹市": "https://tra.hccp.gov.tw/hsin/cases/statement",
        "嘉義市": "https://trn.ccpb.gov.tw/",
        "新竹縣": "https://traffic.hchpb.gov.tw/",
        "苗栗縣": "https://trv.mpb.gov.tw/Home/Report/",
        "彰化縣": "https://www.chpb.gov.tw/ViolatePetition/C005400",
        "南投縣": "https://jiaowei.ncpd.gov.tw/sc11/rwd/rincase1.aspx",
        "雲林縣": "https://trv.ylhpb.gov.tw/Home/Report/",
        "嘉義縣": "https://www.cypd.gov.tw/TrafficMailbox/f21e7f75-04e2-082d-d2ae-1d038340ed7b",
        "屏東縣": "https://trafficmailbox.ptpolice.gov.tw/",
        "宜蘭縣": "https://ppl.report.ilcpb.gov.tw/index.php?catid=11",
        "花蓮縣": "http://hlpb.twgov.mobi/order/index.php",
        "臺東縣": "https://www.ttcpb.gov.tw/chinese/home.jsp",
        "澎湖縣": "https://www.phpb.gov.tw/home.jsp?id=404",
        "金門縣": "https://kpb.kinmen.gov.tw/Content_List.aspx?n=40C0F63E039C5390",
        "連江縣": "https://www.lchpd.gov.tw/Chhtml/content/2668",
        "國道": "https://wos.hpb.gov.tw/RV"
    ]
    static let cities = ["臺北市", "新北市", "桃園市", "臺中市", "臺南市", "高雄市", "基隆市", "新竹市", "嘉義市",
                         "新竹縣", "苗栗縣", "彰化縣", "南投縣", "雲林縣", "嘉義縣", "屏東縣", "宜蘭縣", "花蓮縣",
                         "臺東縣", "澎湖縣", "金門縣", "連江縣", "國道"]

    static func normalize(_ s: String) -> String { s.replacingOccurrences(of: "台", with: "臺") }

    static func agency(_ city: String) -> String {
        if city == "國道" { return "國道公路警察局" }
        if city.isEmpty { return "警察局" }
        let gov: Set<String> = ["臺北市", "新北市", "桃園市", "臺中市", "臺南市", "高雄市", "嘉義市",
                                "新竹縣", "南投縣", "屏東縣", "宜蘭縣", "澎湖縣"]
        return gov.contains(city) ? "\(city)政府警察局" : "\(city)警察局"
    }
}

// MARK: - 儲存

final class ReportStore: ObservableObject {
    @Published var reports: [Report] = []
    @Published var profile = Profile()

    static let dir: URL = {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("reports")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    init() {
        if let d = try? Data(contentsOf: ReportStore.dir.appendingPathComponent("reports.json")),
           let r = try? JSONDecoder().decode([Report].self, from: d) { reports = r }
        if let d = UserDefaults.standard.data(forKey: "profile"),
           let p = try? JSONDecoder().decode(Profile.self, from: d) { profile = p }
    }

    func save() {
        if let d = try? JSONEncoder().encode(reports) {
            try? d.write(to: ReportStore.dir.appendingPathComponent("reports.json"))
        }
    }

    func saveProfile() {
        if let d = try? JSONEncoder().encode(profile) { UserDefaults.standard.set(d, forKey: "profile") }
    }

    func url(_ file: String?) -> URL? { file.map { ReportStore.dir.appendingPathComponent($0) } }

    func create(photo: UIImage?, plate: String) -> Report {
        var r = Report(plate: plate, time: Date())
        if let img = photo, let jpg = img.jpegData(compressionQuality: 0.9) {
            let name = "\(r.id.uuidString).jpg"
            try? jpg.write(to: ReportStore.dir.appendingPathComponent(name))
            r.photo = name
        }
        r.detail = ReportStore.makeDetail(r)
        reports.insert(r, at: 0)
        save()
        return r
    }

    func attachVideo(_ id: UUID, from tmp: URL) {
        guard let i = reports.firstIndex(where: { $0.id == id }) else { return }
        let name = "\(id.uuidString).mp4"
        let dst = ReportStore.dir.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: dst)
        do { try FileManager.default.moveItem(at: tmp, to: dst) } catch { return }
        reports[i].video = name
        save()
    }

    func update(_ r: Report) {
        guard let i = reports.firstIndex(where: { $0.id == r.id }) else { return }
        var r = r
        if !r.detailEdited { r.detail = ReportStore.makeDetail(r) }
        reports[i] = r
        save()
    }

    func delete(at offsets: IndexSet) {
        for i in offsets {
            for f in [reports[i].photo, reports[i].video] { if let u = url(f) { try? FileManager.default.removeItem(at: u) } }
        }
        reports.remove(atOffsets: offsets)
        save()
    }

    static let timeFmt: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_Hant_TW"); f.dateFormat = "yyyy年M月d日 HH時mm分"; return f
    }()

    static func makeDetail(_ r: Report) -> String {
        let v = Violation.find(r.violation)
        let place = r.address.isEmpty ? "（地點）" : r.address
        let plate = r.plate.isEmpty ? "（車牌）" : r.plate
        if v.fact.isEmpty { return "車號 \(plate) 於 \(timeFmt.string(from: r.time)) 在 \(place)，" }
        return "車號 \(plate) 於 \(timeFmt.string(from: r.time)) 在 \(place)\(v.fact)，請依法舉發。"
    }

    func fullText(_ r: Report) -> String {
        """
        車牌號碼：\(r.plate)
        違規時間：\(ReportStore.timeFmt.string(from: r.time))
        違規地點：\(r.address)
        違規項目：\(r.violation)
        違規事實：\(r.detail)
        """
    }

    /// 存證據到相簿（上傳到檢舉網站時比較好找）
    func saveToPhotos(_ r: Report, done: @escaping (Bool) -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else { DispatchQueue.main.async { done(false) }; return }
            PHPhotoLibrary.shared().performChanges({
                if let u = self.url(r.photo) { PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: u) }
                if let u = self.url(r.video) { PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: u) }
            }) { ok, _ in DispatchQueue.main.async { done(ok) } }
        }
    }
}

// MARK: - 定位 + 反查地址

final class Locator: NSObject, ObservableObject, CLLocationManagerDelegate {
    private let mgr = CLLocationManager()
    private let geocoder = CLGeocoder()
    private var waiting: [(CLLocation?, String, String) -> Void] = []
    @Published var denied = false

    override init() {
        super.init()
        mgr.delegate = self
        mgr.desiredAccuracy = kCLLocationAccuracyBest
    }

    /// 取得目前位置 → (位置, 縣市, 地址)
    func locate(_ done: @escaping (CLLocation?, String, String) -> Void) {
        waiting.append(done)
        switch mgr.authorizationStatus {
        case .notDetermined: mgr.requestWhenInUseAuthorization()
        case .denied, .restricted: denied = true; flush(nil, "", "")
        default: mgr.requestLocation()
        }
    }

    func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        switch m.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways: if !waiting.isEmpty { m.requestLocation() }
        case .denied, .restricted: denied = true; flush(nil, "", "")
        default: break
        }
    }

    func locationManager(_ m: CLLocationManager, didUpdateLocations locs: [CLLocation]) {
        guard let loc = locs.last else { return }
        geocoder.reverseGeocodeLocation(loc, preferredLocale: Locale(identifier: "zh_Hant_TW")) { pms, _ in
            guard let p = pms?.first else { self.flush(loc, "", ""); return }
            let (city, addr) = Locator.compose(p)
            self.flush(loc, city, addr)
        }
    }

    func locationManager(_ m: CLLocationManager, didFailWithError error: Error) { flush(nil, "", "") }

    private func flush(_ l: CLLocation?, _ c: String, _ a: String) {
        let w = waiting; waiting = []
        DispatchQueue.main.async { w.forEach { $0(l, c, a) } }
    }

    static func compose(_ p: CLPlacemark) -> (String, String) {
        var parts: [String] = []
        for s in [p.administrativeArea, p.subAdministrativeArea, p.locality, p.subLocality, p.thoroughfare] {
            guard let s = s.map(Police.normalize), !s.isEmpty, !parts.contains(s) else { continue }
            if let last = parts.last, last.contains(s) || s.contains(last) { if s.count > last.count { parts[parts.count - 1] = s }; continue }
            parts.append(s)
        }
        var addr = parts.joined()
        if let n = p.subThoroughfare, !n.isEmpty { addr += n.hasSuffix("號") ? n : n + "號" }
        if !addr.isEmpty { addr += "前" }
        let all = Police.normalize([p.administrativeArea, p.subAdministrativeArea, p.locality].compactMap { $0 }.joined())
        let city = Police.cities.first { all.contains($0) } ?? ""
        let road = (p.thoroughfare ?? "") + (p.name ?? "")
        let isFreeway = road.contains("國道") || road.contains("高速公路")
        return (isFreeway ? "國道" : city, addr)
    }
}
