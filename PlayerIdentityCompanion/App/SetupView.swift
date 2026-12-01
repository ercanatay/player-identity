import SwiftUI

/// §95.3 setup: how to put the Mac's sync folder into iCloud Drive, the folder picker, and the notification note (§95.5).
struct SetupView: View {
    let model: CompanionModel
    @Environment(\.dismiss) private var dismiss
    @State private var showPicker = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(CompanionL10n.text(.setupSteps))
                }
                Section {
                    Button {
                        showPicker = true
                    } label: {
                        Label(CompanionL10n.text(.setupChoose), systemImage: "folder.badge.plus")
                    }
                    if let problem = model.problemKey {
                        Text(CompanionL10n.text(problem)).font(.callout).foregroundStyle(.red)
                    }
                }
                Section {
                    Button {
                        Task { await LocalNotifier.requestAuthorization() }
                    } label: {
                        Label(CompanionL10n.text(.notifyAllow), systemImage: "bell.badge")
                    }
                } footer: {
                    Text(CompanionL10n.text(.notifyNote))
                }
            }
            .navigationTitle(CompanionL10n.text(.setupTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(CompanionL10n.text(.actionClose)) { dismiss() }
                }
            }
            .sheet(isPresented: $showPicker) {
                FolderPicker { url in
                    showPicker = false
                    Task {
                        await model.chooseFolder(url)
                        if model.snapshot != nil { dismiss() }
                    }
                }
                .ignoresSafeArea()
            }
        }
    }
}
