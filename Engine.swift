import Foundation
import CoreGraphics
import Vision
import CoreML
import Accelerate

struct Det {
    var rect: CGRect
    var score: Float
    var cls: Int
}

// MARK: - 影像轉換

enum Img {
    static let space = CGColorSpaceCreateDeviceRGB()

    /// 把 img 的 crop 區域畫進 w×h 的 RGBA 緩衝區；letterbox 時保持比例並以灰色補邊
    static func render(_ img: CGImage, crop: CGRect, w: Int, h: Int, letterbox: Bool)
        -> (buf: [UInt8], scale: CGFloat, dx: CGFloat, dy: CGFloat)? {
        let c = crop.integral.intersection(CGRect(x: 0, y: 0, width: img.width, height: img.height))
        guard c.width >= 2, c.height >= 2, let cropped = img.cropping(to: c) else { return nil }
        var buf = [UInt8](repeating: 114, count: w * h * 4)
        var scale: CGFloat = 1, dx: CGFloat = 0, dy: CGFloat = 0
        let ok: Bool = buf.withUnsafeMutableBytes { p -> Bool in
            guard let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            let cw = CGFloat(cropped.width), ch = CGFloat(cropped.height)
            var dw = CGFloat(w), dh = CGFloat(h)
            if letterbox {
                scale = min(CGFloat(w) / cw, CGFloat(h) / ch)
                dw = (cw * scale).rounded(); dh = (ch * scale).rounded()
                dx = (CGFloat(w) - dw) / 2; dy = (CGFloat(h) - dh) / 2
            }
            ctx.draw(cropped, in: CGRect(x: dx, y: CGFloat(h) - dy - dh, width: dw, height: dh))
            return true
        }
        return ok ? (buf, scale, dx, dy) : nil
    }

    /// RGBA uint8 → 平面 RGB float（0~1），用 Accelerate 向量運算
    static func chwFloat(_ buf: [UInt8], w: Int, h: Int) -> [Float] {
        let n = w * h
        var f = [Float](repeating: 0, count: 3 * n)
        var scale: Float = 1 / 255
        buf.withUnsafeBufferPointer { src in
            f.withUnsafeMutableBufferPointer { dst in
                for c in 0..<3 {
                    let d = dst.baseAddress! + c * n
                    vDSP_vfltu8(src.baseAddress! + c, 4, d, 1, vDSP_Length(n))
                    vDSP_vsmul(d, 1, &scale, d, 1, vDSP_Length(n))
                }
            }
        }
        return f
    }

    static func hwcRGB(_ buf: [UInt8], w: Int, h: Int) -> [Float] {
        var u = [Float](repeating: 0, count: w * h * 3)
        var j = 0
        for i in stride(from: 0, to: buf.count, by: 4) {
            u[j] = Float(buf[i]); u[j + 1] = Float(buf[i + 1]); u[j + 2] = Float(buf[i + 2]); j += 3
        }
        return u
    }
}

func iou(_ a: CGRect, _ b: CGRect) -> CGFloat {
    let i = a.intersection(b)
    if i.isNull { return 0 }
    let inter = i.width * i.height
    return inter / (a.width * a.height + b.width * b.height - inter + 1e-6)
}

func nms(_ d: [Det], thr: CGFloat) -> [Det] {
    var keep: [Det] = []
    for x in d.sorted(by: { $0.score > $1.score }) where keep.allSatisfy({ iou($0.rect, x.rect) < thr }) {
        keep.append(x)
    }
    return keep
}

// MARK: - Core ML 模型包裝

final class CMModel {
    let model: MLModel
    let inName: String

    init?(name: String) {
        guard let url = Bundle.main.url(forResource: name, withExtension: "mlmodelc", subdirectory: "Compiled") else {
            print("model not found", name); return nil
        }
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .all
        guard let m = try? MLModel(contentsOf: url, configuration: cfg),
              let n = m.modelDescription.inputDescriptionsByName.keys.first else { return nil }
        model = m; inName = n
    }

    /// 回傳每個輸出的 (資料, 形狀)
    func run(_ data: [Float], shape: [Int]) -> [(data: [Float], shape: [Int])] {
        guard let arr = try? MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: .float32) else { return [] }
        let p = arr.dataPointer.bindMemory(to: Float.self, capacity: data.count)
        data.withUnsafeBufferPointer { src in p.update(from: src.baseAddress!, count: data.count) }
        guard let fp = try? MLDictionaryFeatureProvider(dictionary: [inName: MLFeatureValue(multiArray: arr)]),
              let out = try? model.prediction(from: fp) else { return [] }
        return out.featureNames.sorted().compactMap { name -> (data: [Float], shape: [Int])? in
            guard let a = out.featureValue(for: name)?.multiArrayValue else { return nil }
            let shaped = MLShapedArray<Float>(converting: a)
            return (shaped.scalars, a.shape.map { $0.intValue })
        }
    }
}

// MARK: - 台灣車牌格式

enum TWPlate {
    static let templates = ["LLL-DDDD", "LL-DDDD", "DDDD-LL", "LLL-DDD", "DDD-LLL", "LL-DDD", "DDD-LL"]
    static let toD: [Character: Character] = ["O": "0", "D": "0", "Q": "0", "B": "8", "S": "5", "Z": "2", "G": "6", "I": "1", "L": "1", "T": "7"]
    static let toL: [Character: Character] = ["0": "D", "8": "B", "5": "S", "2": "Z", "6": "G", "1": "T", "4": "A"]

    /// 回傳 (格式化車牌, 修正字數)
    static func fit(_ raw: String) -> (String, Int)? {
        let s = Array(raw.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) })
        var best: (String, Int)? = nil
        for tp in templates {
            let pat = Array(tp.replacingOccurrences(of: "-", with: ""))
            guard pat.count == s.count else { continue }
            var out = "", fix = 0, ok = true
            for (i, c) in s.enumerated() {
                if pat[i] == "D" {
                    if c.isNumber { out.append(c) } else if let m = toD[c] { out.append(m); fix += 1 } else { ok = false; break }
                } else {
                    if c.isLetter { out.append(c) } else if let m = toL[c] { out.append(m); fix += 1 } else { ok = false; break }
                }
            }
            guard ok, fix <= 1 else { continue }
            let dash = tp.firstIndex(of: "-")!.utf16Offset(in: tp)
            let txt = String(out.prefix(dash)) + "-" + String(out.dropFirst(dash))
            if best == nil || fix < best!.1 { best = (txt, fix) }
        }
        return best
    }
}

// MARK: - 推論引擎

final class Engine {
    let car: CMModel?
    let det: CMModel?
    let ocr: CMModel?
    static let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ_")
    static let vehicleClasses: Set<Int> = [2, 3, 5, 7] // car, motorcycle, bus, truck

    init() {
        car = CMModel(name: "car_det")
        det = CMModel(name: "plate_det")
        ocr = CMModel(name: "plate_ocr")
    }

    var ok: Bool { det != nil && ocr != nil }

    /// YOLOv8n（COCO）車輛偵測，輸入 320
    func detectCars(_ img: CGImage) -> [Det] {
        guard let m = car else { return [] }
        let S = 320
        let full = CGRect(x: 0, y: 0, width: img.width, height: img.height)
        guard let r = Img.render(img, crop: full, w: S, h: S, letterbox: true),
              let first = m.run(Img.chwFloat(r.buf, w: S, h: S), shape: [1, 3, S, S]).first,
              first.shape.count == 3 else { return [] }
        let f = first.data, shape = first.shape
        let C = shape[1], A = shape[2]
        var res: [Det] = []
        for j in 0..<A {
            var bc = -1; var bs: Float = 0
            for c in Engine.vehicleClasses where 4 + c < C {
                let s = f[(4 + c) * A + j]
                if s > bs { bs = s; bc = c }
            }
            guard bs > 0.35 else { continue }
            let cx = CGFloat(f[j]), cy = CGFloat(f[A + j]), w = CGFloat(f[2 * A + j]), h = CGFloat(f[3 * A + j])
            let rect = CGRect(x: (cx - w / 2 - r.dx) / r.scale, y: (cy - h / 2 - r.dy) / r.scale,
                              width: w / r.scale, height: h / r.scale)
            res.append(Det(rect: rect, score: bs, cls: bc))
        }
        return nms(res, thr: 0.45)
    }

    /// YOLOv9-t 車牌偵測，輸入 384；輸出 boxes [1,N,4]（xyxy）與 scores [1,N,1]
    func detectPlates(_ img: CGImage, thr: Float) -> [Det] {
        guard let m = det else { return [] }
        let S = 384
        let full = CGRect(x: 0, y: 0, width: img.width, height: img.height)
        guard let r = Img.render(img, crop: full, w: S, h: S, letterbox: true) else { return [] }
        let outs = m.run(Img.chwFloat(r.buf, w: S, h: S), shape: [1, 3, S, S])
        guard let boxes = outs.first(where: { $0.shape.last == 4 }),
              let scores = outs.first(where: { $0.shape.last == 1 }) else { return [] }
        let b = boxes.data, s = scores.data
        var res: [Det] = []
        for i in 0..<min(s.count, b.count / 4) where s[i] >= thr {
            let x1 = (CGFloat(b[i * 4]) - r.dx) / r.scale, y1 = (CGFloat(b[i * 4 + 1]) - r.dy) / r.scale
            let x2 = (CGFloat(b[i * 4 + 2]) - r.dx) / r.scale, y2 = (CGFloat(b[i * 4 + 3]) - r.dy) / r.scale
            res.append(Det(rect: CGRect(x: x1, y: y1, width: x2 - x1, height: y2 - y1), score: s[i], cls: 0))
        }
        return nms(res, thr: 0.5)
    }

    /// fast-plate-ocr，輸入 128×64 RGB uint8
    func readOnnx(_ img: CGImage, rect: CGRect) -> (String, Float)? {
        guard let m = ocr,
              let r = Img.render(img, crop: rect, w: 128, h: 64, letterbox: false),
              let out = m.run(Img.hwcRGB(r.buf, w: 128, h: 64), shape: [1, 64, 128, 3]).first else { return nil }
        let p = out.data
        let K = Engine.alphabet.count, slots = p.count / K
        var s = "", probs: [Float] = []
        for k in 0..<slots {
            var bi = 0
            for c in 1..<K where p[k * K + c] > p[k * K + bi] { bi = c }
            if Engine.alphabet[bi] != "_" { s.append(Engine.alphabet[bi]); probs.append(p[k * K + bi]) }
        }
        guard s.count >= 4 else { return nil }
        return (s, probs.reduce(0, +) / Float(probs.count))
    }

    /// Apple Vision 文字辨識
    func readVision(_ img: CGImage, rect: CGRect, accurate: Bool) -> [(String, Float)] {
        let pad = CGRect(x: rect.minX - rect.width * 0.06, y: rect.minY - rect.height * 0.12,
                         width: rect.width * 1.12, height: rect.height * 1.24)
            .intersection(CGRect(x: 0, y: 0, width: img.width, height: img.height)).integral
        guard pad.width > 4, pad.height > 4, let crop = img.cropping(to: pad) else { return [] }
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = accurate ? .accurate : .fast
        req.usesLanguageCorrection = false
        req.recognitionLanguages = ["en-US"]
        let h = VNImageRequestHandler(cgImage: crop, options: [:])
        try? h.perform([req])
        let obs = (req.results ?? []).sorted { $0.boundingBox.minX < $1.boundingBox.minX }
        var out: [(String, Float)] = []
        for o in obs {
            for c in o.topCandidates(3) { out.append((c.string, c.confidence)) }
        }
        let joined = obs.compactMap { $0.topCandidates(1).first?.string }.joined()
        if obs.count > 1 { out.append((joined, obs.compactMap { $0.topCandidates(1).first?.confidence }.min() ?? 0)) }
        return out
    }

    /// 合併兩種辨識結果，回傳最可信的台灣車牌
    func read(_ img: CGImage, rect: CGRect, precise: Bool) -> (String, Float)? {
        var cands: [String: Float] = [:]
        var sure = false
        if let o = readOnnx(img, rect: rect) {
            let s = o.0, c = o.1
            if let f = TWPlate.fit(s) {
                cands[f.0, default: 0] += c - Float(f.1) * 0.15
                sure = f.1 == 0 && c > 0.85
            }
            else if c > 0.92 && s.count >= 5 { cands[s, default: 0] += c - 0.25 }
        }
        // 車牌模型很有把握時，即時模式就不再跑 Apple 文字辨識（省電）
        if sure && !precise { return cands.max(by: { $0.value < $1.value }).map { ($0.key, min($0.value, 1.5)) } }
        for (s, c) in readVision(img, rect: rect, accurate: true) {
            let clean = s.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
            // 從長字串中找出符合格式的片段
            let chars = Array(clean)
            for L in [7, 6, 5] where chars.count >= L {
                for i in 0...(chars.count - L) {
                    if let f = TWPlate.fit(String(chars[i..<(i + L)])) {
                        cands[f.0, default: 0] += c * 0.8 - Float(f.1) * 0.15
                    }
                }
            }
        }
        guard let best = cands.max(by: { $0.value < $1.value }), best.value > (precise ? 0.4 : 0.55) else { return nil }
        return (best.key, min(best.value, 1.5))
    }
}
