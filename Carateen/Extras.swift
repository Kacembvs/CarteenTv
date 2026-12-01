import SwiftUI
import LocalAuthentication
import CryptoKit
import UniformTypeIdentifiers

// MARK: - Recherche tolérante (accents, majuscules, ponctuation, petites fautes)

enum Fuzzy {
    static func norm(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .lowercased()
            .map { $0.isLetter || $0.isNumber ? $0 : " " }
            .reduce(into: "") { $0.append($1) }
    }

    private static func distance(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return prev[b.count]
    }

    /// Tous les mots cherchés doivent se retrouver dans le titre (sous-chaîne, ou à une faute près pour les mots de 4 lettres et plus)
    static func matches(_ query: String, in title: String) -> Bool {
        let q = norm(query).split(separator: " ").map(String.init)
        if q.isEmpty { return true }
        let t = norm(title)
        let words = t.split(separator: " ").map(String.init)
        return q.allSatisfy { w in
            if t.contains(w) { return true }
            guard w.count >= 4 else { return false }
            return words.contains { tw in
                let a = Array(w), b = Array(tw.prefix(w.count + 1))
                return distance(a, b) <= 1 || distance(a, Array(tw)) <= 1
            }
        }
    }
}

// MARK: - Contrôle parental : mode enfant, code, Face ID

enum Parental {
    static func hash(_ c: String) -> String {
        SHA256.hash(data: Data(("carateen." + c).utf8)).map { String(format: "%02x", $0) }.joined()
    }
    static var hasCode: Bool { UserDefaults.standard.string(forKey: "parental.hash") != nil }
    static func setCode(_ c: String) { UserDefaults.standard.set(hash(c), forKey: "parental.hash") }
    static func check(_ c: String) -> Bool { UserDefaults.standard.string(forKey: "parental.hash") == hash(c) }

    /// Face ID / Touch ID (ou code de l'iPhone) pour remplacer la saisie du code parent
    static func biometric() async -> Bool {
        let ctx = LAContext()
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else { return false }
        return (try? await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Débloquer le contrôle parental")) ?? false
    }

    static var allowed: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "child.allowed") ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: "child.allowed") }
    }
}

/// Écran qui masque les Réglages tant que le mode enfant est actif
struct ChildLockView: View {
    var onUnlock: () -> Void
    @State private var code = ""
    @State private var wrong = false
    @AppStorage("theme") private var themeRaw = AppTheme.netflix.rawValue

    var body: some View {
        let t = AppTheme(rawValue: themeRaw) ?? .netflix
        VStack(spacing: 16) {
            Image(systemName: "lock.fill").font(.system(size: 44)).foregroundStyle(.secondary)
            Text("Mode enfant activé").font(.title3.bold())
            Text("Entre le code parent pour ouvrir les Réglages.").font(.subheadline).foregroundStyle(.secondary)
            SecureField("Code", text: $code).keyboardType(.numberPad).multilineTextAlignment(.center)
                .padding(12).background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                .frame(maxWidth: 200)
            if wrong { Text("Code incorrect").font(.footnote).foregroundStyle(.red) }
            Button {
                if Parental.check(code) { onUnlock() } else { wrong = true; code = "" }
            } label: { Text("Débloquer").frame(maxWidth: 200) }
                .buttonStyle(ThemedProminentStyle())
            Button { Task { if await Parental.biometric() { onUnlock() } } } label: {
                Label("Face ID", systemImage: "faceid")
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(t.bg.ignoresSafeArea())
    }
}

struct ParentalSection: View {
    @AppStorage("child.on") private var childOn = false
    @AppStorage("theme") private var themeRaw = AppTheme.netflix.rawValue
    @State private var newCode = ""
    @State private var info = ""

    var body: some View {
        Section("Contrôle parental") {
            SecureField(Parental.hasCode ? "Nouveau code (4 chiffres ou plus)" : "Choisir un code (4 chiffres ou plus)", text: $newCode)
                .keyboardType(.numberPad)
            Button(Parental.hasCode ? "Changer le code" : "Enregistrer le code") {
                if newCode.count >= 4 { Parental.setCode(newCode); newCode = ""; info = "Code enregistré." }
                else { info = "Le code doit faire au moins 4 chiffres." }
            }
            Toggle("Mode enfant", isOn: Binding(get: { childOn }, set: { on in
                if on && !Parental.hasCode { info = "Choisis d'abord un code parent."; return }
                childOn = on
            }))
            .tint((AppTheme(rawValue: themeRaw) ?? .netflix).controlTint)
            Text("Mode enfant : seules les séries marquées « Enfants » sur leur fiche s'affichent, et les Réglages demandent le code (ou Face ID).")
                .font(.footnote).foregroundStyle(.secondary)
            if !info.isEmpty { Text(info).font(.footnote).foregroundStyle(.secondary) }
        }
    }
}

// MARK: - Statistiques de visionnage

struct StatsSection: View {
    @ObservedObject private var lib = Library.shared

    private var top: [(String, Int)] {
        var c: [String: Int] = [:]
        lib.history.forEach { c[$0.show, default: 0] += 1 }
        return c.sorted { $0.value > $1.value }.prefix(3).map { ($0.key, $0.value) }
    }

    var body: some View {
        Section("Statistiques") {
            let h = Int(lib.watchSeconds) / 3600, m = (Int(lib.watchSeconds) % 3600) / 60
            LabeledContent("Temps regardé", value: h > 0 ? "\(h) h \(m) min" : "\(m) min")
            LabeledContent("Épisodes vus", value: "\(lib.watched.count)")
            ForEach(top, id: \.0) { LabeledContent($0.0, value: "\($0.1) récents") }
        }
    }
}

// MARK: - Sauvegarde et restauration (liste, favoris, historique, vus, réglages)

enum Backup {
    static let keys = ["lib.fav", "lib.mylist", "lib.later", "lib.liked", "lib.lists", "lib.hist", "lib.watched",
                       "stats.seconds", "child.allowed", "theme", "player", "autonext", "dlfile", "viewMode", "homeSource",
                       "baseURL", "baseURL.cartoony", "baseURL.arabictoons", "baseURL.nakanime", "baseURL.anisama", "baseURL.franime", "franime.host", "splash"]

    static func export() -> URL? {
        var out: [String: Any] = [:]
        for k in keys {
            guard let v = UserDefaults.standard.object(forKey: k) else { continue }
            if let d = v as? Data { out[k] = ["data": d.base64EncodedString()] } else { out[k] = v }
        }
        // vitesses mémorisées par série
        for (k, v) in UserDefaults.standard.dictionaryRepresentation() where k.hasPrefix("rate.") { out[k] = v }
        guard let data = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted]) else { return nil }
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmm"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Carateen-sauvegarde-\(f.string(from: Date())).json")
        try? data.write(to: url, options: .atomic)
        return url
    }

    static func restore(from url: URL) -> Bool {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        for (k, v) in o {
            guard keys.contains(k) || k.hasPrefix("rate.") else { continue }
            if let d = v as? [String: String], let b = d["data"], let raw = Data(base64Encoded: b) {
                UserDefaults.standard.set(raw, forKey: k)
            } else {
                UserDefaults.standard.set(v, forKey: k)
            }
        }
        return true
    }
}

struct BackupSection: View {
    @State private var exportURL: URL?
    @State private var importing = false
    @State private var info = ""

    var body: some View {
        Section("Sauvegarde") {
            Button("Préparer une sauvegarde") { exportURL = Backup.export() }
            if let u = exportURL { ShareLink("Enregistrer / envoyer la sauvegarde", item: u) }
            Button("Restaurer une sauvegarde") { importing = true }
            if !info.isEmpty { Text(info).font(.footnote).foregroundStyle(.secondary) }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { r in
            if case .success(let u) = r {
                info = Backup.restore(from: u) ? "Sauvegarde restaurée. Relance l'app pour tout recharger." : "Fichier de sauvegarde illisible."
            }
        }
    }
}
