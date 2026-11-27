import SwiftUI

struct ContentView: View {
    @EnvironmentObject var store: Store
    @State private var editorText: String = ""
    @State private var showSettings = false

    var body: some View {
        let _ = dlog("[ContentView] body")
        HSplitView {
            ClipboardPanel()
                .frame(minWidth: 320, idealWidth: 400)
            EditorView(text: $editorText)
                .frame(minWidth: 480)
        }
        .toolbar {
            Button(action: { showSettings.toggle() }) {
                Label("设置", systemImage: "gearshape")
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
                .environmentObject(store)
        }
    }
}
