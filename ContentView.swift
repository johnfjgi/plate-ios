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
    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.previewLayer.session = session
        v.previewLayer.videoGravity = .resizeAspectFill
        v.backgroundColor = .black
        return v
    }
    func updateUIView(_ uiView: PreviewView, context: Context) {}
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
    @State private var pick: PhotosPickerItem? = nil
    @State private var showList = false
    @State private var toast: String? = nil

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
                        CameraPreview(session: s.session)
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
        .sheet(isPresented: $showList) { RecordList().environmentObject(s) }
    }

    var topBar: some View {
        HStack(spacing: 10) {
            if s.busy || !s.ready { ProgressView().tint(.white) }
            Text(s.status).font(.footnote).foregroundColor(.white.opacity(0.85)).lineLimit(1)
            Spacer()
            if s.frozen == nil {
                Text("\(s.fps) fps").font(.caption2).foregroundColor(.white.opacity(0.6))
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
                    panelButton("繼續掃描", "play.fill", bg: Color(white: 0.18)) { s.resume() }
                } else {
                    panelButton("定格辨識", "camera.viewfinder", bg: accent, fg: .black) { s.snap() }
                        .disabled(!s.ready)
                }
                PhotosPicker(selection: $pick, matching: .images) {
                    Label("照片", systemImage: "photo").font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(Color(white: 0.18)).foregroundColor(.white).cornerRadius(12)
                }
                .disabled(!s.ready)
                panelButton("紀錄 \(s.records.count)", "list.bullet", bg: Color(white: 0.18)) { showList = true }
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
            Label(t, systemImage: icon).font(.system(size: 15, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(bg).foregroundColor(fg).cornerRadius(12)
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

struct RecordList: View {
    @EnvironmentObject var s: Scanner
    @Environment(\.dismiss) var dismiss
    @State private var confirmClear = false

    var body: some View {
        NavigationStack {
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
            }
            .navigationTitle("辨識紀錄")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("關閉") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    ShareLink(item: s.csv, preview: SharePreview("車牌紀錄.csv")) {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
                ToolbarItem(placement: .bottomBar) {
                    Button("清除全部", role: .destructive) { confirmClear = true }
                        .disabled(s.records.isEmpty)
                }
            }
            .confirmationDialog("確定清除全部紀錄？", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("清除全部", role: .destructive) { s.clearRecords() }
            }
        }
    }
}
