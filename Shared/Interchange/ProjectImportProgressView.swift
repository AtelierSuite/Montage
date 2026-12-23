import SwiftUI

/// Shown while an imported project is read and its media copied in, or one
/// is written for another editor.
struct ProjectImportProgressView: View {
    var title: LocalizedStringKey = "ProjectImport.Importing"

    var body: some View {
        ProgressView {
            Text(title)
        }
        .padding(24)
    }
}
