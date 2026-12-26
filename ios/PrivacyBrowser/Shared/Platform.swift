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

    /// iPad and Mac show sites' desktop versions unless the user asks otherwise.
    @MainActor static var prefersDesktopSites: Bool {
        UIDevice.current.userInterfaceIdiom != .phone
    }
}
