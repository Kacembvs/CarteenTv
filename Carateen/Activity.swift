import SwiftUI

/// Avancement des synchronisations (catalogues, etc.) : un titre, une ligne de détail et un pourcentage global
@MainActor
final class Activity: ObservableObject {
    static let shared = Activity()      // synchronisation des catalogues
    static let episodes = Activity()    // lecture des épisodes d'une série
    @Published var title = ""
    @Published var detail = ""
    @Published var fraction: Double?
    @Published var active = false
    private var steps = 1
    private var step = 0

    func begin(_ title: String, steps: Int) {
        self.title = title; self.steps = max(1, steps); step = 0
        detail = ""; fraction = 0; active = true
    }
    func startStep(_ i: Int, _ detail: String) {
        step = i; self.detail = detail
        fraction = Double(i) / Double(steps)
    }
    /// Avancement à l'intérieur de l'étape en cours (0…1)
    func sub(_ f: Double, _ detail: String? = nil) {
        guard active else { return }
        fraction = (Double(step) + min(max(f, 0), 1)) / Double(steps)
        if let d = detail { self.detail = d }
    }
    func end() { active = false; fraction = nil; detail = "" }
}

struct ActivityBanner: View {
    @ObservedObject private var a: Activity
    init(_ activity: Activity = .shared) { a = activity }
    var body: some View {
        if a.active {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(a.title).font(.footnote.weight(.semibold))
                    Spacer()
                    if let f = a.fraction { Text("\(Int(f * 100)) %").font(.footnote.monospacedDigit()).foregroundStyle(.secondary) }
                }
                if let f = a.fraction { ProgressView(value: f) } else { ProgressView() }
                if !a.detail.isEmpty { Text(a.detail).font(.caption).foregroundStyle(.secondary) }
            }
            .padding(12)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        }
    }
}

/// Attente d'une lecture dont on ne connaît pas la durée : temps écoulé et estimation par rapport à la durée maximale
struct ElapsedLoading: View {
    let label: String
    let limit: Double
    @State private var start = Date()
    var body: some View {
        TimelineView(.periodic(from: start, by: 0.5)) { ctx in
            let e = ctx.date.timeIntervalSince(start)
            VStack(spacing: 6) {
                ProgressView(value: min(e / limit, 0.95))
                Text("\(label) \(Int(e)) s · estimation \(Int(min(e / limit, 0.95) * 100)) %")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding()
        }
    }
}
