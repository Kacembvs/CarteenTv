import UIKit
import ObjectiveC

/// « Quitter Carateen » : dans LiveContainer, on revient à la liste de ses applis au lieu de fermer tout LiveContainer.
/// Hors LiveContainer (AltStore classique), l'appli passe en arrière-plan puis se ferme proprement.
enum AppExit {
    /// Vrai quand Carateen tourne à l'intérieur de LiveContainer (son code est chargé dans le même processus).
    static var inLiveContainer: Bool { NSClassFromString("LCSharedUtils") != nil }

    static func quit() {
        if inLiveContainer, relaunchLiveContainerLauncher() { return }
        // Hors LiveContainer : retour à l'écran d'accueil, puis fermeture
        UIControl().sendAction(NSSelectorFromString("suspend"), to: UIApplication.shared, for: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { exit(0) }
    }

    /// Demande à LiveContainer de redémarrer sur sa propre interface (valeur « ui » prévue par LiveContainer).
    private static func relaunchLiveContainerLauncher() -> Bool {
        let udSel = NSSelectorFromString("lcUserDefaults")
        if UserDefaults.responds(to: udSel),
           let ud = (UserDefaults.self as AnyObject).perform(udSel)?.takeUnretainedValue() as? UserDefaults {
            ud.set("ui", forKey: "selected")
            ud.removeObject(forKey: "selectedContainer")
            ud.removeObject(forKey: "launchAppUrlScheme")
            ud.synchronize()
        } else {
            return false
        }
        guard let cls: AnyClass = NSClassFromString("LCSharedUtils") else { return false }
        let sel = NSSelectorFromString("launchToGuestAppWithClassicMode:")
        guard let m = class_getClassMethod(cls, sel) else { return false }
        typealias Fn = @convention(c) (AnyClass, Selector, UInt) -> Bool
        let fn = unsafeBitCast(method_getImplementation(m), to: Fn.self)
        return fn(cls, sel, 0)
    }
}
