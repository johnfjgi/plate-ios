import Foundation
import AVFoundation
import CoreImage
import UIKit

struct CarBox: Identifiable {
    let id = UUID()
    var rect: CGRect
    var cls: Int
    var score: Float
    var hasPlate = false
}

struct PlateBox: Identifiable {
    let id: Int
    var rect: CGRect
    var text: String?
}

struct Record: Identifiable, Codable {
    var id = UUID()
    var plate: String
    var date: Date
}

private struct Track {
    var id: Int
    var rect: CGRect
    var votes: [String: Float] = [:]
    var seen: Date
    var lastOCR = Date.distantPast
    var best: String? { votes.max(by: { $0.value < $1.value })?.key }
}

final class Scanner: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    @Published var cars: [CarBox] = []
    @Published var plates: [PlateBox] = []
    @Published var imageSize = CGSize(width: 1080, height: 1920)
    @Published var frozen: UIImage? = nil
    @Published var fitMode = false          // 照片用完整顯示，相機用填滿
    @Published var status = "載入模型中…"
    @Published var fps = 0
    @Published var ready = false
    @Published var busy = false
    @Published var torch = false
    @Published var zoom: CGFloat = 1
    @Published var records: [Record] = []
    @Published var recording = false
    @Published var hot = false              // 手機過熱，自動降速
    @Published var autoFreeze = UserDefaults.standard.object(forKey: "autoFreeze") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoFreeze, forKey: "autoFreeze") }
    }
    @Published var recProgress: Double = 0

    let session = AVCaptureSession()
    private let videoQ = DispatchQueue(label: "plate.video", qos: .userInitiated)
    private var engine: Engine?
    private var tracks: [Track] = []
    private var nextId = 1
    private var paused = false
    private var lastFrame: CGImage?
    private let ci = CIContext(options: [.useSoftwareRenderer: false])
    private var device: AVCaptureDevice?
    private var lastAdded: [String: Date] = [:]
    private var frameCount = 0
    private var fpsStart = Date()
    // 省電
    private var lastInfer = Date.distantPast
    private var lastCarRun = Date.distantPast
    private var lastCarDets: [Det] = []
    private var lastActivity = Date()
    private var blocked = false             // 有其他畫面蓋住相機時不辨識
    private var lastPB: CVPixelBuffer?
    // 對焦 / 自動定格
    private var manualFocusUntil = Date.distantPast
    private var lastPlateFocus = Date.distantPast
    private var autoFrozen: [String: Date] = [:]
    // 錄影
    private var writer: AVAssetWriter?
    private var wInput: AVAssetWriterInput?
    private var recStart: CMTime?
    private var recSeconds: Double = 10
    private var recDone: ((URL?) -> Void)?

    override init() {
        super.init()
        loadRecords()
        videoQ.async { [weak self] in
            let e = Engine()
            self?.engine = e
            DispatchQueue.main.async {
                self?.ready = e.ok
                self?.status = e.ok ? "對準車輛開始掃描" : "模型載入失敗"
            }
        }
        setupCamera()
    }

    // MARK: 相機

    private func setupCamera() {
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            guard let self = self else { return }
            guard granted else {
                DispatchQueue.main.async { self.status = "沒有相機權限，請到 設定 > 車牌掃描 開啟相機" }
                return
            }
            self.videoQ.async { self.configure() }
        }
    }

    private func configure() {
        session.beginConfiguration()
        session.sessionPreset = session.canSetSessionPreset(.hd1920x1080) ? .hd1920x1080 : .high
        guard let dev = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: dev), session.canAddInput(input) else {
            session.commitConfiguration()
            DispatchQueue.main.async { self.status = "找不到後鏡頭" }
            return
        }
        session.addInput(input)
        device = dev
        let out = AVCaptureVideoDataOutput()
        out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        out.alwaysDiscardsLateVideoFrames = true
        out.setSampleBufferDelegate(self, queue: videoQ)
        if session.canAddOutput(out) { session.addOutput(out) }
        if let conn = out.connection(with: .video) {
            if #available(iOS 17.0, *) {
                if conn.isVideoRotationAngleSupported(90) { conn.videoRotationAngle = 90 }
            } else if conn.isVideoOrientationSupported {
                conn.videoOrientation = .portrait
            }
        }
        session.commitConfiguration()
        if (try? dev.lockForConfiguration()) != nil {
            if dev.isFocusModeSupported(.continuousAutoFocus) { dev.focusMode = .continuousAutoFocus }
            if dev.isExposureModeSupported(.continuousAutoExposure) { dev.exposureMode = .continuousAutoExposure }
            if dev.isSmoothAutoFocusSupported { dev.isSmoothAutoFocusEnabled = true }
            if dev.isAutoFocusRangeRestrictionSupported { dev.autoFocusRangeRestriction = .far }
            // 相機降到 24 fps，夠用又省電
            if dev.activeFormat.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= 24 && 24 <= $0.maxFrameRate }) {
                dev.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 24)
                dev.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 24)
            }
            dev.unlockForConfiguration()
        }
        session.startRunning()
    }

    // MARK: 對焦

    /// 點螢幕對焦：devicePoint 是相機座標（0~1）
    func focus(at p: CGPoint) {
        guard let d = device, (try? d.lockForConfiguration()) != nil else { return }
        if d.isFocusPointOfInterestSupported && d.isFocusModeSupported(.autoFocus) {
            d.focusPointOfInterest = p; d.focusMode = .autoFocus
        }
        if d.isExposurePointOfInterestSupported && d.isExposureModeSupported(.continuousAutoExposure) {
            d.exposurePointOfInterest = p; d.exposureMode = .continuousAutoExposure
        }
        d.unlockForConfiguration()
        let until = Date().addingTimeInterval(5)
        videoQ.async { self.manualFocusUntil = until }
        // 5 秒後回到連續自動對焦
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.1) { [weak self] in
            guard let self = self, let d = self.device, Date() >= until,
                  (try? d.lockForConfiguration()) != nil else { return }
            if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
            d.unlockForConfiguration()
        }
    }

    /// 自動對焦到車牌（影像座標 → 相機座標；影像已轉成直式）
    private func focusOnPlate(_ r: CGRect, size: CGSize) {
        let now = Date()
        guard now > manualFocusUntil, now.timeIntervalSince(lastPlateFocus) > 1,
              let d = device, d.isFocusPointOfInterestSupported,
              (try? d.lockForConfiguration()) != nil else { return }
        let p = CGPoint(x: r.midY / size.height, y: 1 - r.midX / size.width)
        d.focusPointOfInterest = p
        if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
        if d.isExposurePointOfInterestSupported { d.exposurePointOfInterest = p }
        d.unlockForConfiguration()
        lastPlateFocus = now
    }

    func setTorch(_ on: Bool) {
        guard let d = device, d.hasTorch, (try? d.lockForConfiguration()) != nil else { return }
        d.torchMode = on ? .on : .off
        d.unlockForConfiguration()
        torch = on
    }

    func setZoom(_ z: CGFloat) {
        guard let d = device, (try? d.lockForConfiguration()) != nil else { return }
        let v = min(max(1, z), min(d.activeFormat.videoMaxZoomFactor, 8))
        d.ramp(toVideoZoomFactor: v, withRate: 8)
        d.unlockForConfiguration()
        zoom = v
    }

    // MARK: 每一幀

    /// 每次辨識的間隔：有車時約 6 次/秒，畫面沒東西 8 秒後降到 2 次/秒，過熱再降
    private var interval: TimeInterval {
        switch ProcessInfo.processInfo.thermalState {
        case .critical: return 2.0
        case .serious: return 0.7
        default: break
        }
        return Date().timeIntervalSince(lastActivity) > 8 ? 0.5 : 0.16
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if writer != nil { handleRecording(sampleBuffer); return }
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastPB = pb
        let now = Date()
        guard !paused, !blocked, let engine = engine, engine.ok,
              now.timeIntervalSince(lastInfer) >= interval else { return }
        lastInfer = now
        let ciImg = CIImage(cvPixelBuffer: pb)
        guard let cg = ci.createCGImage(ciImg, from: ciImg.extent) else { return }
        lastFrame = cg
        let r = process(cg, engine: engine, precise: false)
        if !r.cars.isEmpty || !r.plates.isEmpty { lastActivity = now }
        let fsize = CGSize(width: cg.width, height: cg.height)
        if let p = r.plates.max(by: { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }) {
            focusOnPlate(p.rect, size: fsize)
        }
        // 自動定格：同時看到車和穩定讀到的車牌
        if autoFreeze, let hit = r.cars.first(where: { $0.hasPlate }),
           let plate = r.plates.first(where: { p in p.text != nil && r.newPlates.contains(p.text!) &&
                                               hit.rect.contains(CGPoint(x: p.rect.midX, y: p.rect.midY)) })?.text,
           now.timeIntervalSince(autoFrozen[plate] ?? .distantPast) > 30 {
            autoFrozen[plate] = now
            let newOnes = r.newPlates
            DispatchQueue.main.async {
                for p in newOnes { self.addRecord(p) }
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            }
            analyzeStill(cg, fit: false, auto: true)
            return
        }
        frameCount += 1
        var newFps: Int? = nil
        if now.timeIntervalSince(fpsStart) > 1 {
            newFps = Int((Double(frameCount) / now.timeIntervalSince(fpsStart)).rounded())
            frameCount = 0; fpsStart = now
        }
        let size = CGSize(width: cg.width, height: cg.height)
        let isHot = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        DispatchQueue.main.async {
            guard self.frozen == nil else { return }
            self.imageSize = size
            self.cars = r.cars
            self.plates = r.plates
            if let f = newFps { self.fps = f }
            if self.hot != isHot { self.hot = isHot }
            for p in r.newPlates { self.addRecord(p) }
        }
    }

    /// 有其他畫面（檢舉、紀錄）蓋住相機時暫停辨識
    func setBlocked(_ b: Bool) { videoQ.async { self.blocked = b } }

    /// App 進背景時關相機
    func setActive(_ active: Bool) {
        videoQ.async {
            if active { if !self.session.isRunning && !self.session.inputs.isEmpty { self.session.startRunning() } }
            else {
                if self.writer != nil { self.finishRecording() }
                if self.session.isRunning { self.session.stopRunning() }
            }
        }
        if !active, torch { torch = false }
    }

    private func process(_ cg: CGImage, engine: Engine, precise: Bool)
        -> (cars: [CarBox], plates: [PlateBox], newPlates: [String]) {
        let now = Date()
        // 車輛框每 0.5 秒更新一次就夠了
        if precise || now.timeIntervalSince(lastCarRun) > 0.5 {
            lastCarDets = engine.detectCars(cg); lastCarRun = now
        }
        let carDets = lastCarDets
        let plateDets = Array(engine.detectPlates(cg, thr: precise ? 0.2 : 0.3).prefix(precise ? 8 : 3))
        var newPlates: [String] = []
        if precise { tracks = [] }
        for d in plateDets {
            var idx = tracks.firstIndex { iou($0.rect, d.rect) > 0.1 }
            if idx == nil {
                tracks.append(Track(id: nextId, rect: d.rect, seen: now)); nextId += 1
                idx = tracks.count - 1
            }
            let i = idx!
            tracks[i].rect = d.rect
            tracks[i].seen = now
            // 已經穩定讀到的車牌，每 3 秒才重讀一次
            let stable = (tracks[i].best.flatMap { tracks[i].votes[$0] } ?? 0) >= 2.5
            if !precise && stable && now.timeIntervalSince(tracks[i].lastOCR) < 3 { continue }
            tracks[i].lastOCR = now
            if let rd = engine.read(cg, rect: d.rect, precise: precise) {
                tracks[i].votes[rd.0, default: 0] += rd.1 * (precise ? 3 : 1)
                if let b = tracks[i].best, (tracks[i].votes[b] ?? 0) >= 1.6 || precise {
                    newPlates.append(b)
                }
            }
        }
        let keep = precise ? 1e9 : max(0.9, interval * 2.5)
        tracks.removeAll { now.timeIntervalSince($0.seen) > keep }
        let plates = tracks.map { PlateBox(id: $0.id, rect: $0.rect, text: $0.best) }
        let cars = carDets.map { d -> CarBox in
            let has = plates.contains { p in p.text != nil && d.rect.contains(CGPoint(x: p.rect.midX, y: p.rect.midY)) }
            return CarBox(rect: d.rect, cls: d.cls, score: d.score, hasPlate: has)
        }
        return (cars, plates, newPlates)
    }

    // MARK: 錄影（錄影時暫停辨識，保持流暢）

    func startRecording(seconds: Double = 10, completion: @escaping (URL?) -> Void) {
        videoQ.async {
            guard self.writer == nil else { return }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
            guard let w = try? AVAssetWriter(outputURL: url, fileType: .mp4) else {
                DispatchQueue.main.async { completion(nil) }; return
            }
            self.writer = w; self.wInput = nil; self.recStart = nil
            self.recSeconds = seconds; self.recDone = completion
            self.paused = false; self.tracks = []
            DispatchQueue.main.async {
                self.frozen = nil; self.cars = []; self.plates = []
                self.recording = true; self.recProgress = 0; self.status = "錄影中…"
            }
        }
    }

    func stopRecording() { videoQ.async { self.finishRecording() } }

    private func handleRecording(_ sb: CMSampleBuffer) {
        guard let w = writer else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sb)
        if wInput == nil {
            guard let pb = CMSampleBufferGetImageBuffer(sb) else { return }
            let settings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: CVPixelBufferGetWidth(pb),
                AVVideoHeightKey: CVPixelBufferGetHeight(pb),
                AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 8_000_000]
            ]
            let inp = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            inp.expectsMediaDataInRealTime = true
            guard w.canAdd(inp) else { finishRecording(); return }
            w.add(inp)
            guard w.startWriting() else { finishRecording(); return }
            w.startSession(atSourceTime: pts)
            wInput = inp; recStart = pts
        }
        if let inp = wInput, inp.isReadyForMoreMediaData { inp.append(sb) }
        let elapsed = CMTimeGetSeconds(CMTimeSubtract(pts, recStart ?? pts))
        let total = recSeconds
        DispatchQueue.main.async { self.recProgress = min(1, elapsed / total) }
        if elapsed >= total { finishRecording() }
    }

    private func finishRecording() {
        guard let w = writer else { return }
        let done = recDone, inp = wInput
        writer = nil; wInput = nil; recDone = nil
        guard let i = inp, w.status == .writing else {
            DispatchQueue.main.async { self.recording = false; self.status = "錄影失敗"; done?(nil) }
            return
        }
        i.markAsFinished()
        w.finishWriting {
            let ok = w.status == .completed
            DispatchQueue.main.async {
                self.recording = false
                self.status = ok ? "影片已加入檢舉" : "錄影失敗"
                done?(ok ? w.outputURL : nil)
            }
        }
    }

    /// 給檢舉用：目前畫面（定格優先）與最可能的車牌
    func snapshot() -> (UIImage?, String) {
        var img = frozen
        if img == nil {
            videoQ.sync {
                if let pb = self.lastPB {
                    let c = CIImage(cvPixelBuffer: pb)
                    if let cg = self.ci.createCGImage(c, from: c.extent) { img = UIImage(cgImage: cg) }
                } else if let cg = self.lastFrame { img = UIImage(cgImage: cg) }
            }
        }
        let plate = plates.filter { $0.text != nil }
            .max { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }?.text
            ?? records.first.map { Date().timeIntervalSince($0.date) < 120 ? $0.plate : "" } ?? ""
        return (img, plate)
    }

    // MARK: 定格 / 照片

    func snap() {
        videoQ.async {
            var cg = self.lastFrame
            if let pb = self.lastPB {
                let c = CIImage(cvPixelBuffer: pb)
                cg = self.ci.createCGImage(c, from: c.extent) ?? cg
            }
            guard let frame = cg else { return }
            self.analyzeStill(frame, fit: false)
        }
    }

    func analyze(photo: UIImage) {
        let maxSide: CGFloat = 2400
        let sc = min(1, maxSide / max(photo.size.width, photo.size.height))
        let size = CGSize(width: (photo.size.width * sc).rounded(), height: (photo.size.height * sc).rounded())
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
        let img = UIGraphicsImageRenderer(size: size, format: fmt).image { _ in photo.draw(in: CGRect(origin: .zero, size: size)) }
        guard let cg = img.cgImage else { return }
        videoQ.async { self.analyzeStill(cg, fit: true) }
    }

    private func analyzeStill(_ cg: CGImage, fit: Bool, auto: Bool = false) {
        guard let engine = engine, engine.ok else { return }
        paused = true
        DispatchQueue.main.async {
            self.frozen = UIImage(cgImage: cg); self.fitMode = fit
            self.imageSize = CGSize(width: cg.width, height: cg.height)
            self.cars = []; self.plates = []
            self.busy = true; self.status = "精準辨識中…"
        }
        let r = process(cg, engine: engine, precise: true)
        DispatchQueue.main.async {
            self.cars = r.cars; self.plates = r.plates; self.busy = false
            let found = r.plates.compactMap { $0.text }
            self.status = found.isEmpty ? "沒讀到車牌，靠近一點、正對車牌再試"
                : (auto ? "自動定格：" : "找到：") + found.joined(separator: "、")
            for p in r.newPlates { self.addRecord(p, force: true) }
        }
    }

    func resume() {
        videoQ.async {
            self.tracks = []
            self.paused = false
        }
        frozen = nil; cars = []; plates = []
        status = "對準車輛開始掃描"
    }

    // MARK: 紀錄

    private func addRecord(_ p: String, force: Bool = false) {
        let now = Date()
        if !force, let last = lastAdded[p], now.timeIntervalSince(last) < 30 { return }
        lastAdded[p] = now
        records.removeAll { $0.plate == p && now.timeIntervalSince($0.date) < 30 }
        records.insert(Record(plate: p, date: now), at: 0)
        if records.count > 500 { records.removeLast(records.count - 500) }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        saveRecords()
    }

    func deleteRecords(at offsets: IndexSet) {
        records.remove(atOffsets: offsets); saveRecords()
    }

    func clearRecords() {
        records = []; lastAdded = [:]; saveRecords()
    }

    var csv: String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return "車牌,時間\n" + records.map { "\($0.plate),\(f.string(from: $0.date))" }.joined(separator: "\n")
    }

    private func saveRecords() {
        if let d = try? JSONEncoder().encode(records) { UserDefaults.standard.set(d, forKey: "records") }
    }

    private func loadRecords() {
        if let d = UserDefaults.standard.data(forKey: "records"),
           let r = try? JSONDecoder().decode([Record].self, from: d) { records = r }
    }
}
