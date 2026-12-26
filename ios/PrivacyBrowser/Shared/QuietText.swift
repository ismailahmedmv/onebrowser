import SwiftUI

extension Color {
    /// For captions and explanations. Lighter than the main text, but easier to
    /// read on a light background than the system's secondary colour.
    static let quietText = Color(uiColor: .label).opacity(0.7)
}
