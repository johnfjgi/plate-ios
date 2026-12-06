import SwiftUI
import AVKit

// MARK: - 小元件

struct CopyRow: View {
    let label: String
    let value: String
    var onCopy: (String) -> Void

    var body: some View {
        Button { onCopy(value) } label: {
            HStack(alignment: .firstTextBaseline) {
                Text(label).foregroundColor(.secondary).frame(width: 72, alignment: .leading)
                Text(value.isEmpty ? "—" : value).foregroundColor(.primary).multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Image(systemName: "doc.on.doc").foregroundColor(accent)
            }
            .font(.subheadline)
        }
        .disabled(value.isEmpty)
    }
}

func remaining(_ d: Date) -> String {
    let s = Int(d.timeIntervalSinceNow)
    if s <= 0 { return "已超過 7 天，警方不予舉發" }
    let day = s / 86400, hr = (s % 86400) / 3600
    return day > 0 ? "剩 \(day) 天 \(hr) 小時可檢舉" : "剩 \(hr) 小時 \((s % 3600) / 60) 分可檢舉"
}

// MARK: - 單一檢舉

struct ReportSheet: View {
    @EnvironmentObject var store: ReportStore
    @EnvironmentObject var locator: Locator
    @Environment(\.dismiss) var dismiss
    @Environment(\.openURL) var openURL
    let id: UUID
    var onRecord: (UUID) -> Void

    @State private var r: Report? = nil
    @State private var toast: String? = nil
    @State private var locating = false
    @State private var showProfile = false
    @State private var playVideo = false

    var body: some View {
        NavigationStack {
            Group {
                if let rep = r { form(rep) } else { ProgressView() }
            }
            .navigationTitle("檢舉")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button { showProfile = true } label: { Image(systemName: "person.crop.circle") }
                }
            }
            .overlay(alignment: .bottom) {
                if let t = toast {
                    Text(t).font(.subheadline).padding(.horizontal, 14).padding(.vertical, 10)
                        .background(.black.opacity(0.85)).foregroundColor(.white).cornerRadius(10)
                        .padding(.bottom, 24).transition(.opacity)
                }
            }
            .sheet(isPresented: $showProfile) { ProfileView().environmentObject(store) }
            .sheet(isPresented: $playVideo) {
                if let u = store.url(r?.video) { VideoPlayer(player: AVPlayer(url: u)).ignoresSafeArea() }
            }
        }
        .onAppear {
            r = store.reports.first { $0.id == id }
            if let rep = r, rep.address.isEmpty { relocate() }
        }
    }

    private func binding<T>(_ kp: WritableKeyPath<Report, T>) -> Binding<T> {
        Binding(get: { r![keyPath: kp] }, set: { v in r![keyPath: kp] = v; commit() })
    }

    private func commit() {
        guard let rep = r else { return }
        store.update(rep)
        r = store.reports.first { $0.id == id }
    }

    private func flash(_ t: String) {
        withAnimation { toast = t }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { withAnimation { toast = nil } }
    }

    private func copy(_ v: String) {
        UIPasteboard.general.string = v
        flash("已複製")
    }

    private func relocate() {
        locating = true
        locator.locate { loc, city, addr in
            locating = false
            guard var rep = r else { return }
            if loc == nil { flash(locator.denied ? "沒有定位權限，請手動輸入地點" : "定位失敗，請手動輸入"); return }
            rep.latitude = loc?.coordinate.latitude; rep.longitude = loc?.coordinate.longitude
            if !addr.isEmpty { rep.address = addr }
            if !city.isEmpty { rep.city = city }
            r = rep; commit()
        }
    }

    @ViewBuilder
    private func form(_ rep: Report) -> some View {
        Form {
            // 證據
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        if let u = store.url(rep.photo), let img = UIImage(contentsOfFile: u.path) {
                            Image(uiImage: img).resizable().scaledToFill()
                                .frame(width: 120, height: 160).clipped().cornerRadius(10)
                        }
                        if rep.video != nil {
                            Button { playVideo = true } label: {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 10).fill(Color(white: 0.15))
                                    VStack(spacing: 6) {
                                        Image(systemName: "play.circle.fill").font(.system(size: 34))
                                        Text("影片").font(.caption)
                                    }.foregroundColor(.white)
                                }.frame(width: 120, height: 160)
                            }
                        }
                        Button { dismiss(); onRecord(id) } label: {
                            VStack(spacing: 6) {
                                Image(systemName: "record.circle").font(.system(size: 30)).foregroundColor(.red)
                                Text(rep.video == nil ? "錄 10 秒影片" : "重錄影片").font(.caption).foregroundColor(.primary)
                            }
                            .frame(width: 120, height: 160)
                            .background(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [5])))
                        }
                    }.padding(.vertical, 4)
                }
                Button {
                    store.saveToPhotos(rep) { ok in flash(ok ? "已存到相簿" : "沒有相簿權限") }
                } label: { Label("存證據到相簿", systemImage: "square.and.arrow.down") }
            } header: { Text("證據") } footer: {
                Text("多數違規需要連續影像，建議錄影。上傳檢舉網站時從相簿選取。")
            }

            // 違規資訊
            Section {
                HStack {
                    Text("車牌").foregroundColor(.secondary)
                    TextField("ABC-1234", text: binding(\.plate))
                        .multilineTextAlignment(.trailing)
                        .font(.system(.title3, design: .rounded).weight(.bold))
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                }
                DatePicker("時間", selection: binding(\.time), in: ...Date())
                HStack(alignment: .top) {
                    Text("地點").foregroundColor(.secondary)
                    TextField("定位中…", text: binding(\.address), axis: .vertical).multilineTextAlignment(.trailing)
                    Button { relocate() } label: {
                        if locating { ProgressView() } else { Image(systemName: "location.fill") }
                    }.buttonStyle(.borderless)
                }
                Picker("縣市", selection: binding(\.city)) {
                    Text("請選擇").tag("")
                    ForEach(Police.cities, id: \.self) { Text($0).tag($0) }
                }
                Picker("違規項目", selection: binding(\.violation)) {
                    ForEach(Violation.all, id: \.name) { Text($0.name).tag($0.name) }
                }
            } header: { Text("違規資訊") } footer: {
                Text(remaining(rep.deadline)).foregroundColor(rep.expired ? .red : .secondary)
            }

            Section {
                TextEditor(text: Binding(get: { rep.detail }, set: { v in
                    r?.detail = v; r?.detailEdited = true; commit()
                }))
                .frame(minHeight: 90)
                if rep.detailEdited {
                    Button("重新產生描述") { r?.detailEdited = false; commit() }.font(.footnote)
                }
            } header: { Text("違規事實") }

            // 送出
            Section {
                Button {
                    UIPasteboard.general.string = store.fullText(rep)
                    flash("已複製全部內容")
                } label: { Label("複製全部檢舉內容", systemImage: "doc.on.clipboard") }

                if let s = Police.sites[rep.city], let u = URL(string: s) {
                    Button {
                        UIPasteboard.general.string = store.fullText(rep)
                        openURL(u)
                    } label: {
                        HStack {
                            Image(systemName: "paperplane.fill")
                            Text("前往\(Police.agency(rep.city))檢舉").fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent).tint(accent).foregroundColor(.black)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                } else {
                    Text("請先選擇縣市").foregroundColor(.secondary)
                }
                Toggle("我已送出這筆檢舉", isOn: binding(\.submitted))
            } header: { Text("送出") } footer: {
                Text("按下會自動複製內容並開啟官方網站。請在網站上貼上、上傳證據，確認無誤後自行送出並完成 Email 驗證。")
            }

            // 檢舉人資料
            Section {
                if store.profile.isEmpty {
                    Button { showProfile = true } label: { Label("填寫檢舉人資料（只需一次）", systemImage: "person.badge.plus") }
                } else {
                    CopyRow(label: "姓名", value: store.profile.name, onCopy: copy)
                    CopyRow(label: "身分證", value: store.profile.idNumber, onCopy: copy)
                    CopyRow(label: "電話", value: store.profile.phone, onCopy: copy)
                    CopyRow(label: "Email", value: store.profile.email, onCopy: copy)
                    CopyRow(label: "地址", value: store.profile.address, onCopy: copy)
                }
            } header: { Text("檢舉人資料（點一下複製）") } footer: {
                Text("檢舉需實名，資料只存在這支手機裡。")
            }

            Section {
                CopyRow(label: "車牌", value: rep.plate, onCopy: copy)
                CopyRow(label: "時間", value: ReportStore.timeFmt.string(from: rep.time), onCopy: copy)
                CopyRow(label: "地點", value: rep.address, onCopy: copy)
                CopyRow(label: "事實", value: rep.detail, onCopy: copy)
            } header: { Text("逐項複製") }
        }
    }
}

// MARK: - 檢舉人資料

struct ProfileView: View {
    @EnvironmentObject var store: ReportStore
    @Environment(\.dismiss) var dismiss
    @State private var p = Profile()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("姓名", text: $p.name)
                    TextField("身分證字號", text: $p.idNumber)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                    TextField("手機", text: $p.phone).keyboardType(.phonePad)
                    TextField("Email", text: $p.email)
                        .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("通訊地址", text: $p.address)
                } footer: {
                    Text("交通違規檢舉採實名制。資料只存在這支手機，不會上傳到任何地方。部分網站的認證信可能收不到 Yahoo 信箱，建議用 Gmail。")
                }
            }
            .navigationTitle("檢舉人資料")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("儲存") { store.profile = p; store.saveProfile(); dismiss() }
                }
            }
            .onAppear { p = store.profile }
        }
    }
}

// MARK: - 檢舉清單

struct ReportList: View {
    @EnvironmentObject var store: ReportStore
    var open: (UUID) -> Void

    var body: some View {
        List {
            if store.reports.isEmpty {
                Text("還沒有檢舉案件。在掃描畫面按「檢舉」開始。").foregroundColor(.secondary)
            }
            ForEach(store.reports) { r in
                Button { open(r.id) } label: {
                    HStack(spacing: 12) {
                        if let u = store.url(r.photo), let img = UIImage(contentsOfFile: u.path) {
                            Image(uiImage: img).resizable().scaledToFill().frame(width: 48, height: 48).clipped().cornerRadius(8)
                        } else {
                            RoundedRectangle(cornerRadius: 8).fill(Color(white: 0.2)).frame(width: 48, height: 48)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(r.plate.isEmpty ? "未填車牌" : r.plate).font(.system(.headline, design: .rounded))
                                if r.video != nil { Image(systemName: "video.fill").font(.caption).foregroundColor(.secondary) }
                            }
                            Text("\(r.violation)・\(r.city.isEmpty ? "未定位" : r.city)").font(.caption).foregroundColor(.secondary)
                        }
                        Spacer()
                        if r.submitted {
                            Label("已送出", systemImage: "checkmark.circle.fill").labelStyle(.iconOnly).foregroundColor(accent)
                        } else {
                            Text(r.expired ? "已逾期" : remaining(r.deadline).replacingOccurrences(of: "可檢舉", with: ""))
                                .font(.caption2).foregroundColor(r.expired ? .red : warn)
                        }
                    }
                }
                .foregroundColor(.primary)
            }
            .onDelete { store.delete(at: $0) }
        }
    }
}
