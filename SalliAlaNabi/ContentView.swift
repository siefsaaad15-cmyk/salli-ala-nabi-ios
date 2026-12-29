import SwiftUI
import AVFoundation
import FamilyControls
import ManagedSettings

struct Prayer: Identifiable {
    let id = UUID()
    let key: String
    let name: String
    var time: Date
}

struct Surah: Identifiable, Decodable {
    let number: Int
    let name: String
    let englishName: String
    let numberOfAyahs: Int
    var id: Int { number }
}
struct SurahListResponse: Decodable { let data: [Surah] }
struct Ayah: Identifiable, Decodable { let numberInSurah: Int; let text: String; var id: Int { numberInSurah } }
struct SurahDetail: Decodable { struct D: Decodable { let ayahs: [Ayah] }; let data: D }
struct TimingsResponse: Decodable {
    struct D: Decodable { let timings: [String: String] }
    let data: D
}

@MainActor
final class AppState: ObservableObject {
    @Published var prayers: [Prayer] = []
    @Published var now = Date()
    @Published var salawat = UserDefaults.standard.integer(forKey: "salawat")
    @Published var prayedKeys: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "prayed-\(AppState.dayKey())") ?? [])
    @Published var surahs: [Surah] = []
    @Published var ayahs: [Ayah] = []
    @Published var wirdDone = UserDefaults.standard.bool(forKey: "wird-\(AppState.dayKey())")
    @Published var shieldOn = false
    @Published var authStatus = "لسه ما طلبناش إذن Screen Time"
    @Published var selection = FamilyActivitySelection()
    private var player: AVPlayer?
    private let store = ManagedSettingsStore()

    static func dayKey() -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: Date())
    }

    var nextPrayer: Prayer? { prayers.first { $0.time > now } ?? prayers.first }
    var countdown: String {
        guard let n = nextPrayer else { return "--:--:--" }
        var diff = Int(n.time.timeIntervalSince(now))
        if diff < 0 { diff += 86400 }
        return String(format: "%02d:%02d:%02d", diff / 3600, (diff % 3600) / 60, diff % 60)
    }

    func load() async {
        if let data = UserDefaults.standard.data(forKey: "selection"),
           let sel = try? JSONDecoder().decode(FamilyActivitySelection.self, from: data) {
            selection = sel
        }
        await loadTimings()
        await loadSurahs()
    }

    func loadTimings() async {
        let url = URL(string: "https://api.aladhan.com/v1/timingsByCity?city=Damietta&country=Egypt&method=5")!
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let resp = try? JSONDecoder().decode(TimingsResponse.self, from: data) else { return }
        let names = [("Fajr", "الفجر"), ("Dhuhr", "الظهر"), ("Asr", "العصر"), ("Maghrib", "المغرب"), ("Isha", "العشاء")]
        let cal = Calendar.current
        prayers = names.compactMap { key, name in
            guard let raw = resp.data.timings[key] else { return nil }
            let parts = raw.prefix(5).split(separator: ":").compactMap { Int($0) }
            guard parts.count == 2,
                  let date = cal.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: Date()) else { return nil }
            return Prayer(key: key, name: name, time: date)
        }
    }

    func loadSurahs() async {
        let url = URL(string: "https://api.alquran.cloud/v1/surah")!
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let resp = try? JSONDecoder().decode(SurahListResponse.self, from: data) else { return }
        surahs = resp.data
    }

    func loadSurah(_ number: Int) async {
        ayahs = []
        let url = URL(string: "https://api.alquran.cloud/v1/surah/\(number)/quran-uthmani")!
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let resp = try? JSONDecoder().decode(SurahDetail.self, from: data) else { return }
        ayahs = resp.data.ayahs
    }

    func confirmPrayed(_ key: String) {
        prayedKeys.insert(key)
        UserDefaults.standard.set(Array(prayedKeys), forKey: "prayed-\(AppState.dayKey())")
    }

    func addSalawat() {
        salawat += 1
        UserDefaults.standard.set(salawat, forKey: "salawat")
    }

    func finishWird() {
        wirdDone = true
        UserDefaults.standard.set(true, forKey: "wird-\(AppState.dayKey())")
        setShield(false)
    }

    func playAdhan(_ urlString: String) {
        guard let url = URL(string: urlString) else { return }
        player = AVPlayer(url: url)
        player?.play()
    }

    func requestScreenTime() async {
        do {
            try await AuthorizationCenter.shared.requestAuthorization(for: .individual)
            authStatus = "الإذن اتفعّل ✅ اختار التطبيقات اللي تتقفل"
        } catch {
            authStatus = "الإذن اترفض أو الـ entitlement مش مفعّل في الشهادة: \(error.localizedDescription)"
        }
    }

    func saveSelection() {
        if let data = try? JSONEncoder().encode(selection) {
            UserDefaults.standard.set(data, forKey: "selection")
        }
        if shieldOn { setShield(true) }
    }

    func setShield(_ on: Bool) {
        shieldOn = on
        if on {
            store.shield.applications = selection.applicationTokens.isEmpty ? nil : selection.applicationTokens
            store.shield.applicationCategories = selection.categoryTokens.isEmpty ? nil : .specific(selection.categoryTokens)
        } else {
            store.shield.applications = nil
            store.shield.applicationCategories = nil
            store.clearAllSettings()
        }
    }
}

struct ContentView: View {
    @StateObject private var state = AppState()
    @State private var showPicker = false
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    private let adhans: [(String, String)] = [
        ("أذان الحرم المكي", "https://cdn.aladhan.com/audio/adhans/a1.mp3"),
        ("أذان ٢", "https://cdn.aladhan.com/audio/adhans/a2.mp3"),
        ("أذان ٣", "https://cdn.aladhan.com/audio/adhans/a3.mp3"),
        ("أذان ٤", "https://cdn.aladhan.com/audio/adhans/a4.mp3")
    ]

    var body: some View {
        TabView {
            home.tabItem { Label("الصلاة", systemImage: "moon.stars.fill") }
            quran.tabItem { Label("المصحف", systemImage: "book.fill") }
            lock.tabItem { Label("القفل", systemImage: "lock.shield.fill") }
        }
        .environment(\.layoutDirection, .rightToLeft)
        .task { await state.load() }
        .onReceive(timer) { state.now = $0 }
    }

    private var home: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    Text("صلّي على النبي ﷺ").font(.largeTitle.bold())
                    if let next = state.nextPrayer {
                        VStack(spacing: 6) {
                            Text("الصلاة الجاية: \(next.name)").font(.title3)
                            Text(state.countdown).font(.system(size: 52, weight: .bold, design: .rounded)).monospacedDigit()
                        }
                        .padding().frame(maxWidth: .infinity)
                        .background(Color.green.opacity(0.15)).cornerRadius(20)
                    }
                    ForEach(state.prayers) { p in
                        HStack {
                            Text(p.name).font(.headline)
                            Spacer()
                            Text(p.time, style: .time)
                            if state.prayedKeys.contains(p.key) {
                                Label("صليت ✅", systemImage: "checkmark.circle.fill").foregroundColor(.green)
                            } else {
                                Button("صليت؟") { state.confirmPrayed(p.key) }.buttonStyle(.borderedProminent)
                            }
                        }
                        .padding().background(Color.gray.opacity(0.1)).cornerRadius(14)
                    }
                    VStack(spacing: 10) {
                        Text("عدّاد الصلاة على النبي: \(state.salawat)").font(.title3.bold())
                        Button("صلّي على النبي ﷺ") { state.addSalawat() }
                            .font(.title2.bold()).padding().frame(maxWidth: .infinity)
                            .background(Color.green).foregroundColor(.white).cornerRadius(18)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        Text("الأذان").font(.headline)
                        ForEach(adhans, id: \.1) { name, url in
                            Button { state.playAdhan(url) } label: {
                                Label(name, systemImage: "play.circle.fill")
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding()
            }
            .navigationTitle("مواقيت دمياط")
        }
    }

    private var quran: some View {
        NavigationStack {
            List {
                Section {
                    if state.wirdDone {
                        Label("ورد النهارده خلص ✅", systemImage: "checkmark.seal.fill").foregroundColor(.green)
                    } else {
                        Button("تم، خلصت الورد") { state.finishWird() }
                    }
                }
                Section("المصحف كامل") {
                    ForEach(state.surahs) { surah in
                        NavigationLink("\(surah.number). \(surah.name) (\(surah.numberOfAyahs) آية)") {
                            ScrollView {
                                if state.ayahs.isEmpty { ProgressView().padding() }
                                Text(state.ayahs.map { "\($0.text) ﴿\($0.numberInSurah)﴾" }.joined(separator: " "))
                                    .font(.title3).lineSpacing(12).padding()
                            }
                            .navigationTitle(surah.name)
                            .task { await state.loadSurah(surah.number) }
                        }
                    }
                }
            }
            .navigationTitle("الورد والمصحف")
        }
    }

    private var lock: some View {
        NavigationStack {
            Form {
                Section("إذن التحكم في التطبيقات") {
                    Text(state.authStatus)
                    Button("اطلب إذن Screen Time") {
                        Task { await state.requestScreenTime() }
                    }
                    Button("اختار التطبيقات اللي تتقفل") { showPicker = true }
                    Toggle("قفل التطبيقات دلوقتي", isOn: Binding(
                        get: { state.shieldOn },
                        set: { state.setShield($0) }
                    ))
                    Text("القفل بيشتغل وقت الصلاة والورد. ملحوظة: صلاحية FamilyControls للتوزيع محتاجة موافقة Apple على الـ entitlement، ولازم تكون موجودة في بروفايل التوقيع اللي هتوقّع بيه في ESign.")
                        .font(.footnote).foregroundColor(.secondary)
                }
            }
            .navigationTitle("قفل التطبيقات")
            .familyActivityPicker(isPresented: $showPicker, selection: $state.selection)
            .onChange(of: state.selection) { _ in state.saveSelection() }
        }
    }
}
