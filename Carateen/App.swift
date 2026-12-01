import SwiftUI
import AVFoundation

@main
struct CarateenApp: App {
    init() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
    }
    var body: some Scene {
        WindowGroup { SplashHost { RootView() }.preferredColorScheme(.dark) }
    }
}
