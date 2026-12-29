import UIKit

/// What differs between iPhone, iPad and Mac, in one place.
enum Platform {
    /// True in the Mac app (Mac Catalyst).
    static let isMac: Bool = {
        #if targetEnvironment(macCatalyst)
        true
        #else
        false
        #endif
    }()

    /// True where the window looks like a desktop browser's (DesktopLayout):
    /// in the Mac app, and in the iPad app when it runs on a Mac.
    static let hasDesktopLayout = isMac || ProcessInfo.processInfo.isiOSAppOnMac

    /// Whether people can make One Browser their default browser. On iPhone
    /// and iPad only with Apple's entitlement (DEFAULT_BROWSER in project.yml).
    static let canBeDefaultBrowser: Bool = {
        #if targetEnvironment(macCatalyst) || DEFAULT_BROWSER
        true
        #else
        false
        #endif
    }()

    /// Where the default browser is chosen on iPhone and iPad: the list of
    /// default apps, or before iOS 18.3 this app's own page in Settings. Nil
    /// on Mac, where the sandbox stops an app from asking for it and there's
    /// no public link to the page.
    @MainActor static var defaultBrowserSettings: URL? {
        if isMac { return nil }
        if #available(iOS 18.3, *) { return URL(string: UIApplication.openDefaultApplicationsSettingsURLString) }
        return URL(string: UIApplication.openSettingsURLString)
    }

    /// iPad and Mac show sites' desktop versions unless the user asks otherwise.
    @MainActor static var prefersDesktopSites: Bool {
        UIDevice.current.userInterfaceIdiom != .phone
    }
}
