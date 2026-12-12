import SwiftUI
import AppKit

/// Where the setup SQL and the upgrade steps live.
private let setupInstructionsURL = URL(
    string: "https://github.com/TanMan138/Notification-Mirror/blob/main/android/README.md#3-create-the-table"
)!

struct MenuBarContentView: View {
    @Bindable var viewModel: MenuBarViewModel

    var body: some View {
        if !viewModel.isConfigured {
            Text("Not configured")
            Button("Set Up…") { SetupWindowController.shared.show() }
            Divider()
        } else {
            configuredMenu
        }

        // Launch at Login
        Toggle("Launch at Login", isOn: Binding(
            get: { viewModel.launchAtLogin },
            set: { viewModel.toggleLaunchAtLogin($0) }
        ))

        Divider()

        Button("Quit Notification Mirror") {
            NSApplication.shared.terminate(nil)
        }
        .keyboardShortcut("q", modifiers: .command)
    }

    @ViewBuilder
    private var configuredMenu: some View {
        // App Notifications submenu — enable/disable per app (checkmark = enabled)
        Menu("App Notifications") {
            if viewModel.mutingState == .tableMissing {
                Button("Re-run setup SQL to stop storing muted apps…") {
                    NSWorkspace.shared.open(setupInstructionsURL)
                }
                Divider()
            }
            if viewModel.appFilter.isEmpty {
                Text("No apps discovered yet")
                    .disabled(true)
            } else {
                Button("Enable All") {
                    Task { await viewModel.setAllAppsMirrored(true) }
                }
                Button("Disable All") {
                    Task { await viewModel.setAllAppsMirrored(false) }
                }
                Divider()
                ForEach(viewModel.appFilter.keys.sorted(), id: \.self) { appName in
                    Toggle(isOn: Binding(
                        get: { viewModel.appFilter[appName] ?? true },
                        // Written through first; the checkmark moves only once
                        // the write succeeds.
                        set: { mirrored in Task { await viewModel.setAppMirrored(appName, mirrored) } }
                    )) {
                        Label {
                            Text(appName)
                        } icon: {
                            AppIconView(base64: viewModel.appIcons[appName])
                        }
                        // Menus hide item images in apps built with the macOS 27
                        // SDK unless the icon is asked for.
                        .labelStyle(.titleAndIcon)
                    }
                }
            }
        }

        Divider()

        // Supabase Realtime connection status
        Text("Supabase Realtime: \(viewModel.realtimeConnectionStatus.rawValue)")
            .foregroundStyle(viewModel.realtimeConnectionStatus == .connected ? .primary : .secondary)

        Button("Change Project…") { SetupWindowController.shared.show() }

        Divider()
    }
}

private struct AppIconView: View {
    let base64: String?

    var body: some View {
        Group {
            if let base64, let data = Data(base64Encoded: base64), let nsImage = NSImage(data: data) {
                Image(nsImage: nsImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 16, height: 16)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            } else {
                Image(systemName: "app.fill")
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 16)
            }
        }
    }
}

#Preview {
    VStack {
        Text("Menu preview — use menu bar icon")
        MenuBarContentView(viewModel: MenuBarViewModel.shared)
    }
    .padding()
}
