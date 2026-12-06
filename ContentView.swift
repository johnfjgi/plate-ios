import SwiftUI
import AVFoundation
import PhotosUI

// MARK: - 相機預覽

final class PreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    /// (畫面座標, 相機座標)
    var onTap: (CGPoint, CGPoint) -> Void

    func makeCoordinator() -> Coord { Coord(onTap: onTap) }

    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.previewLayer.session = session
        v.previewLayer.videoGravity = .resizeAspectFill
        v.backgroundColor = .black
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coord.tapped(_:)))
        v.addGestureRecognizer(tap)
        return v
    }
    func updateUIView(_ uiView: PreviewView, context: Context) { context.coordinator.onTap = onTap }

    final class Coord: NSObject {
        var onTap: (CGPoint, CGPoint) -> Void
        init(onTap: @escaping (CGPoint, CGPoint) -> Void) { self.onTap = onTap }
        @objc func tapped(_ g: UITapGestureRecognizer) {
            guard let v = g.view as? PreviewView else { return }
            let p = g.location(in: v)
            onTap(p, v.previewLayer.captureDevicePointConverted(fromLayerPoint: p))
        }
    }
}

// MARK: - 座標換算（影像 → 畫面）

struct Mapper {
    let img: CGSize
    let view: CGSize
    let fit: Bool
    func map(_ r: CGRect) -> CGRect {
        guard img.width > 0, img.height > 0 else { return .zero }
        let s = fit ? min(view.width / img.width, view.height / img.height)
                    : max(view.width / img.width, view.height / img.height)
        let ox = (view.width - img.width * s) / 2, oy = (view.height - img.height * s) / 2
        return CGRect(x: r.minX * s + ox, y: r.minY * s + oy, width: r.width * s, height: r.height * s)
    }
}

let carNames = [2: "汽車", 3: "機車", 5: "公車", 7: "貨車"]
let accent = Color(red: 0.13, green: 0.89, blue: 0.60)
let warn = Color(red: 1, green: 0.8, blue: 0.2)
let plateRed = Color(red: 1, green: 0.23, blue: 0.42)

struct Overlay: View {
    @EnvironmentObject var s: Scanner
    let size: CGSize

    var body: some View {
        let m = Mapper(img: s.imageSize, view: size, fit: s.fitMode)
        ZStack(alignment: .topLeading) {
            ForEach(s.cars) { c in
                let r = m.map(c.rect)
                let col = c.hasPlate ? accent : warn
                Rectangle().stroke(col, lineWidth: 3)
                    .frame(width: r.width, height: r.height)
                    .position(x: r.midX, y: r.midY)
                Text("\(carNames[c.cls] ?? "車輛") \(Int(c.score * 100))%")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.black)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(col)
                    .position(x: r.minX + 40, y: max(10, r.minY - 10))
            }
            ForEach(s.plates) { p in
                let r = m.map(p.rect)
                Rectangle().stroke(plateRed, lineWidth: 3)
                    .frame(width: r.width, height: r.height)
                    .position(x: r.midX, y: r.midY)
                if let t = p.text {
                    Text(t)
                        .font(.system(size: 26, weight: .heavy, design: .rounded))
                        .foregroundColor(.black)
                        .padding(.horizontal, 10).padding(.vertical, 3)
                        .background(Color.white)
                        .overlay(Rectangle().stroke(Color.black, lineWidth: 3))
                        .fixedSize()
                        .position(x: min(max(r.midX, 80), size.width - 80),
                                  y: r.minY > 50 ? r.minY - 26 : r.maxY + 26)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
    }
}

// MARK: - 主畫面

struct ContentView: View {
    @EnvironmentObject var s: Scanner
    @EnvironmentObject var store: ReportStore
    @EnvironmentObject var locator: Locator
    @State private var pick: PhotosPickerItem? = nil
    @State private var showList = false
    @State private var listTab = 0
    @State private var toast: String? = nil
    @State private var reportBox: IDBox? = nil
    @State private var focusAt: CGPoint? = nil
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ZStack {
            GeometryReader { geo in
                ZStack {
                    Color.black
                    if let img = s.frozen {
                        Image(uiImage: img)
                            .resizable()
                            .aspectRatio(contentMode: s.fitMode ? .fit : .fill)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .clipped()
                    } else {
                        CameraPreview(session: s.session) { viewPt, devPt in
                            s.focus(at: devPt)
                            withAnimation(.easeOut(duration: 0.15)) { focusAt = viewPt }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { withAnimation { focusAt = nil } }
                        }
                        if let f = focusAt {
                            RoundedRectangle(cornerRadius: 4).stroke(Color.yellow, lineWidth: 1.5)
                                .frame(width: 74, height: 74).position(f)
                                .allowsHitTesting(false).transition(.scale(scale: 1.4).combined(with: .opacity))
                        }
                    }
                    Overlay(size: geo.size)
                }
            }
            .ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                Spacer()
                bottomPanel
            }

            if s.recording { recordingOverlay }

            if let t = toast {
                Text(t).padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.black.opacity(0.8)).cornerRadius(10)
                    .transition(.opacity)
            }
        }
        .onChange(of: pick) { item in
            guard let item = item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: data) {
                    s.analyze(photo: img)
                }
                pick = nil
            }
        }
        .onChange(of: phase) { p in s.setActive(p == .active) }
        .onChange(of: showList) { _ in s.setBlocked(showList || reportBox != nil) }
        .onChange(of: reportBox?.id) { _ in s.setBlocked(showList || reportBox != nil) }
        .sheet(isPresented: $showList) {
            RecordList(tab: $listTab, openReport: { id in openReport(id, closingList: true) })
                .environmentObject(s).environmentObject(store)
        }
        .sheet(item: $reportBox) { box in
            ReportSheet(id: box.id, onRecord: record)
                .environmentObject(store).environmentObject(locator)
        }
    }

    var topBar: some View {
        HStack(spacing: 10) {
            if s.busy || !s.ready { ProgressView().tint(.white) }
            Text(s.status).font(.footnote).foregroundColor(.white.opacity(0.85)).lineLimit(1)
            Spacer()
            if s.frozen == nil {
                if s.hot {
                    Label("降溫中", systemImage: "thermometer.high").font(.caption2).foregroundColor(.orange)
                } else {
                    Text("\(s.fps) 次/秒").font(.caption2).foregroundColor(.white.opacity(0.6))
                }
                Button { s.autoFreeze.toggle() } label: {
                    Text(s.autoFreeze ? "自動定格 開" : "自動定格 關")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 10).frame(height: 32)
                        .background(s.autoFreeze ? accent : Color.black.opacity(0.4))
                        .foregroundColor(s.autoFreeze ? .black : .white)
                        .clipShape(Capsule())
                }
                Button { s.setTorch(!s.torch) } label: {
                    Image(systemName: s.torch ? "flashlight.on.fill" : "flashlight.off.fill")
                        .frame(width: 40, height: 40).background(.black.opacity(0.4)).clipShape(Circle())
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(LinearGradient(colors: [.black.opacity(0.75), .clear], startPoint: .top, endPoint: .bottom))
        .foregroundColor(.white)
    }

    var bottomPanel: some View {
        VStack(spacing: 10) {
            if s.frozen == nil {
                HStack(spacing: 8) {
                    ForEach([1.0, 2.0, 3.0, 5.0], id: \.self) { z in
                        Button("\(Int(z))×") { s.setZoom(z) }
                            .font(.system(size: 13, weight: .bold))
                            .frame(width: 44, height: 32)
                            .background(abs(s.zoom - z) < 0.1 ? Color.white : Color.black.opacity(0.5))
                            .foregroundColor(abs(s.zoom - z) < 0.1 ? .black : .white)
                            .clipShape(Capsule())
                    }
                }
            }
            HStack(spacing: 8) {
                if s.frozen != nil {
                    panelButton("繼續", "play.fill", bg: Color(white: 0.18)) { s.resume() }
                } else {
                    panelButton("定格", "camera.viewfinder", bg: accent, fg: .black) { s.snap() }
                        .disabled(!s.ready)
                }
                PhotosPicker(selection: $pick, matching: .images) {
                    VStack(spacing: 4) {
                        Image(systemName: "photo").font(.system(size: 18))
                        Text("照片").font(.system(size: 12, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .background(Color(white: 0.18)).foregroundColor(.white).cornerRadius(12)
                }
                .disabled(!s.ready)
                panelButton("檢舉", "exclamationmark.bubble.fill", bg: plateRed) { newReport() }
                panelButton("紀錄", "list.bullet", bg: Color(white: 0.18)) { showList = true }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if s.records.isEmpty {
                        Text("辨識到的車牌會出現在這裡，點一下可複製")
                            .font(.footnote).foregroundColor(.gray).frame(height: 54)
                    }
                    ForEach(s.records.prefix(30)) { r in
                        Button { copy(r.plate) } label: { chip(r) }
                    }
                }
            }
        }
        .padding(12)
        .background(Color(red: 0.07, green: 0.09, blue: 0.13).opacity(0.96))
    }

    func panelButton(_ t: String, _ icon: String, bg: Color, fg: Color = .white, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 18))
                Text(t).font(.system(size: 12, weight: .semibold))
            }
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(bg).foregroundColor(fg).cornerRadius(12)
        }
    }

    // MARK: 檢舉

    func newReport() {
        let (img, plate) = s.snapshot()
        let r = store.create(photo: img, plate: plate)
        openReport(r.id, closingList: false)
    }

    func openReport(_ id: UUID, closingList: Bool) {
        if closingList {
            showList = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { reportBox = IDBox(id: id) }
        } else {
            reportBox = IDBox(id: id)
        }
    }

    func record(_ id: UUID) {
        if s.frozen != nil { s.resume() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            s.startRecording(seconds: 10) { url in
                if let u = url { store.attachVideo(id, from: u) }
                reportBox = IDBox(id: id)
            }
        }
    }

    var recordingOverlay: some View {
        VStack {
            HStack(spacing: 8) {
                Circle().fill(Color.red).frame(width: 10, height: 10)
                Text("錄影中 \(max(0, 10 - Int(s.recProgress * 10))) 秒").font(.system(size: 15, weight: .semibold))
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(.black.opacity(0.7)).foregroundColor(.white).clipShape(Capsule())
            .padding(.top, 60)
            Spacer()
            Button { s.stopRecording() } label: {
                ZStack {
                    Circle().stroke(Color.white.opacity(0.3), lineWidth: 5)
                    Circle().trim(from: 0, to: s.recProgress).stroke(Color.red, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    RoundedRectangle(cornerRadius: 6).fill(Color.red).frame(width: 28, height: 28)
                }
                .frame(width: 78, height: 78)
            }
            .padding(.bottom, 230)
        }
    }

    func chip(_ r: Record) -> some View {
        VStack(spacing: 1) {
            Text(r.plate).font(.system(size: 19, weight: .heavy, design: .rounded)).foregroundColor(.black)
            Text(r.date, style: .time).font(.system(size: 10)).foregroundColor(.gray)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Color.white)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.black, lineWidth: 2))
        .cornerRadius(6)
    }

    func copy(_ p: String) {
        UIPasteboard.general.string = p
        withAnimation { toast = "已複製 \(p)" }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { withAnimation { toast = nil } }
    }
}

// MARK: - 紀錄清單

struct IDBox: Identifiable { let id: UUID }

struct RecordList: View {
    @EnvironmentObject var s: Scanner
    @EnvironmentObject var store: ReportStore
    @Environment(\.dismiss) var dismiss
    @Binding var tab: Int
    var openReport: (UUID) -> Void
    @State private var confirmClear = false
    @State private var showProfile = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $tab) {
                    Text("辨識紀錄").tag(0)
                    Text("檢舉案件").tag(1)
                }
                .pickerStyle(.segmented).padding(.horizontal).padding(.vertical, 8)
                if tab == 0 { plates } else { ReportList(open: openReport).environmentObject(store) }
            }
            .navigationTitle(tab == 0 ? "辨識紀錄" : "檢舉案件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("關閉") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    if tab == 0 {
                        ShareLink(item: s.csv, preview: SharePreview("車牌紀錄.csv")) {
                            Image(systemName: "square.and.arrow.up")
                        }
                    } else {
                        Button { showProfile = true } label: { Image(systemName: "person.crop.circle") }
                    }
                }
            }
            .confirmationDialog("確定清除全部紀錄？", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("清除全部", role: .destructive) { s.clearRecords() }
            }
            .sheet(isPresented: $showProfile) { ProfileView().environmentObject(store) }
        }
    }

    var plates: some View {
        List {
            if s.records.isEmpty {
                Text("還沒有紀錄").foregroundColor(.gray)
            }
            ForEach(s.records) { r in
                HStack {
                    Text(r.plate).font(.system(size: 20, weight: .bold, design: .rounded))
                    Spacer()
                    Text(r.date, format: .dateTime.month().day().hour().minute().second())
                        .font(.footnote).foregroundColor(.gray)
                }
                .contentShape(Rectangle())
                .onTapGesture { UIPasteboard.general.string = r.plate }
            }
            .onDelete { s.deleteRecords(at: $0) }
            if !s.records.isEmpty {
                Button("清除全部", role: .destructive) { confirmClear = true }
            }
        }
    }
}
