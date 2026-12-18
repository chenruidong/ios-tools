import SwiftUI

struct HostEditorView: View {
    @Environment(\.dismiss) private var dismiss

    let existingHost: MacHost?
    let initialPasswordSaved: Bool
    let onSave: (MacHost, String?, Bool) -> Void

    @State private var name: String
    @State private var host: String
    @State private var portText: String
    @State private var username: String
    @State private var password: String = ""
    @State private var clearSavedPassword: Bool = false
    @State private var companionHost: String
    @State private var companionPortText: String

    init(
        existingHost: MacHost? = nil,
        initialPasswordSaved: Bool = false,
        onSave: @escaping (MacHost, String?, Bool) -> Void
    ) {
        self.existingHost = existingHost
        self.initialPasswordSaved = initialPasswordSaved
        self.onSave = onSave
        _name = State(initialValue: existingHost?.name ?? "")
        _host = State(initialValue: existingHost?.host ?? "")
        _portText = State(initialValue: String(existingHost?.port ?? 5900))
        _username = State(initialValue: existingHost?.username ?? "")
        _companionHost = State(initialValue: existingHost?.companionHost ?? "")
        _companionPortText = State(initialValue: String(existingHost?.companionPort ?? CompanionEndpointResolver.defaultPort))
    }

    private var trimmedHost: String {
        host.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var parsedPort: UInt16 {
        UInt16(portText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 5900
    }

    private var parsedCompanionPort: UInt16 {
        UInt16(companionPortText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? CompanionEndpointResolver.defaultPort
    }

    private var canSave: Bool {
        !trimmedHost.isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Display Name (e.g. Mac mini)", text: $name)
                        .textInputAutocapitalization(.words)
                    TextField("Tailscale Hostname or IP (e.g. macmini.tailnet.ts.net)", text: $host)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    HStack {
                        Text("Port")
                        Spacer()
                        TextField("5900", text: $portText)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 90)
                    }
                } header: {
                    Text("Tailscale Connection")
                } footer: {
                    Text("Use your Mac's Tailscale MagicDNS FQDN (e.g. macmini.tailxxxx.ts.net) or 100.x.y.z IP. macOS Screen Sharing uses port 5900.")
                }

                Section {
                    TextField("macOS Username (e.g. alex)", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField(
                        initialPasswordSaved && !clearSavedPassword ? "Saved in Keychain (leave blank to keep)" : "Password (optional — prompt on connect)",
                        text: $password
                    )
                    if initialPasswordSaved && !clearSavedPassword {
                        Button("Remove Saved Password", role: .destructive) {
                            clearSavedPassword = true
                            password = ""
                        }
                    }
                } header: {
                    Text("macOS Screen Sharing Login")
                } footer: {
                    Text("Enter your Mac account short username and password for built-in macOS Screen Sharing (Apple Diffie-Hellman). Passwords are stored only in iOS Keychain.")
                }

                Section {
                    TextField("Companion FQDN (optional, e.g. mac.tailnet.ts.net)", text: $companionHost)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    HStack {
                        Text("Companion Port")
                        Spacer()
                        TextField("\(CompanionEndpointResolver.defaultPort)", text: $companionPortText)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 90)
                    }
                } header: {
                    Text("Focus Mode Companion (Optional)")
                } footer: {
                    Text("Auto-detected when Host is a .ts.net name. Enables native iOS Mission Control cards with real app icons and instant Accessibility text reading.")
                }
            }
            .navigationTitle(existingHost == nil ? "Add Mac" : "Edit Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        let updated = MacHost(
                            id: existingHost?.id ?? UUID(),
                            name: displayName.isEmpty ? trimmedHost : displayName,
                            host: trimmedHost,
                            port: parsedPort,
                            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                            lastConnectedAt: existingHost?.lastConnectedAt,
                            companionHost: companionHost.trimmingCharacters(in: .whitespacesAndNewlines),
                            companionPort: parsedCompanionPort
                        )
                        onSave(updated, password.isEmpty ? nil : password, clearSavedPassword)
                        dismiss()
                    }
                    .disabled(!canSave)
                }
            }
        }
    }
}
