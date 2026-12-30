import RothwireCore
import SwiftUI

@main
struct RothwireServerApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("Rothwire Server \(rothwireVersion)", id: "main") {
            ContentView()
                .environmentObject(model)
        }
        .defaultSize(width: 1040, height: 720)

        MenuBarExtra {
            MenuBarContent()
                .environmentObject(model)
        } label: {
            Image(systemName: model.menuBarSymbol)
        }
        .menuBarExtraStyle(.menu)
    }
}

struct MenuBarContent: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text("Rothwire Server – \(model.headline)")
        Divider()
        if model.daemonReachable, let status = model.status {
            let problems = status.checks.filter { $0.state == .error || $0.state == .warning }
            if problems.isEmpty {
                Text("Alle Checks OK")
            } else {
                ForEach(problems.prefix(6)) { check in
                    Text("\(checkSymbol(check.state)) \(check.title): \(check.actual)")
                }
            }
        } else {
            Text("Hintergrunddienst nicht erreichbar")
        }
        Divider()
        Button("Fenster öffnen") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("Jetzt prüfen & reparieren") {
            model.triggerReconcile()
        }
        .disabled(model.state == nil)
        Divider()
        Button("Rothwire Server beenden") {
            NSApp.terminate(nil)
        }
    }
}
