import Foundation

/// The "Show Items: On Desktop" switch of System Settings > Desktop & Dock. The setting is
/// the Mac's own and is not copied into ours, so the two can never disagree.
public enum DesktopIcons {
    private static let domain = "com.apple.WindowManager" as CFString
    private static let key = "StandardHideDesktopIcons" as CFString

    public static var areHidden: Bool {
        get {
            CFPreferencesAppSynchronize(domain)
            return CFPreferencesGetAppBooleanValue(key, domain, nil)
        }
        set {
            CFPreferencesSetAppValue(key, newValue as CFBoolean, domain)
            CFPreferencesAppSynchronize(domain)
        }
    }
}
