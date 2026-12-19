import SwiftUI

struct ContentView: View {
    @ObservedObject var controller: DashboardController
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if case .empty = controller.phase {
                OnboardingView(controller: controller)
            } else {
                mainDashboardView
            }
        }
        .sheet(isPresented: $controller.isShowingSettings) {
            SettingsView(controller: controller)
        }
        .sheet(item: $controller.presentedSafariURL) { url in
            SafariView(url: url)
                .ignoresSafeArea()
        }
        .onAppear {
            controller.start()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                controller.handleSceneDidBecomeActive()
            }
        }
    }

    private var mainDashboardView: some View {
        VStack(spacing: 0) {
            topBar
            loadingProgressBar
            if let banner = controller.bannerMessage {
                fallbackBanner(banner)
            }
            contentBody
        }
        .background(Color(.systemBackground))
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            if controller.canGoBack {
                Button {
                    controller.goBack()
                } label: {
                    Image(systemName: "chevron.backward")
                        .font(.body.weight(.semibold))
                        .frame(width: 32, height: 32)
                }
                .accessibilityLabel("Back")
            }

            macSwitcherMenu

            Spacer(minLength: 4)

            Button {
                controller.reload()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.body.weight(.medium))
                    .frame(width: 32, height: 32)
            }
            .accessibilityLabel("Reload")

            Button {
                controller.isShowingSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.body.weight(.medium))
                    .frame(width: 32, height: 32)
            }
            .accessibilityLabel("Manage Dashboard URLs")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(.secondarySystemBackground))
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    private var macSwitcherMenu: some View {
        Menu {
            Button {
                controller.connectAuto()
            } label: {
                if controller.connectionMode.isAuto {
                    Label("Auto (Default first)", systemImage: "checkmark")
                } else {
                    Label("Auto (Default first)", systemImage: "arrow.triangle.2.circlepath")
                }
            }

            Divider()

            ForEach(Array(controller.endpoints.enumerated()), id: \.element.id) { index, endpoint in
                Button {
                    controller.connectManual(endpoint: endpoint)
                } label: {
                    Label {
                        Text(menuRowTitle(endpoint, isDefault: index == 0))
                    } icon: {
                        Image(systemName: menuRowIcon(for: endpoint))
                    }
                }
            }

            Divider()

            Button {
                controller.refreshAllStatuses()
            } label: {
                Label("Check All Macs", systemImage: "antenna.radiowaves.left.and.right")
            }

            Button {
                controller.isShowingSettings = true
            } label: {
                Label("Manage URLs…", systemImage: "slider.horizontal.3")
            }
        } label: {
            HStack(spacing: 7) {
                StatusDot(outcome: activeStatusOutcome)
                Text(switcherTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if !controller.connectionMode.isAuto {
                    Text("Manual")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color(.tertiarySystemFill))
                        .clipShape(Capsule())
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(.tertiarySystemBackground))
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(Color(.separator).opacity(0.4), lineWidth: 0.75)
            )
        }
        .accessibilityLabel("Switch Mac dashboard")
    }

    private var switcherTitle: String {
        switch controller.phase {
        case .probing(let endpoint):
            return endpoint.map { "Checking \($0.displayName)…" } ?? "Checking…"
        case .connected(let endpoint, _, _):
            return endpoint.displayName
        case .allOffline:
            return "Offline"
        case .empty:
            return "Dashboard"
        }
    }

    private var activeStatusOutcome: ProbeOutcome? {
        switch controller.phase {
        case .connected(let endpoint, _, _):
            return controller.endpointStatuses[endpoint.id] ?? .healthy(latencyMs: 0)
        case .allOffline:
            return .unreachable(reason: "Offline")
        case .probing, .empty:
            return nil
        }
    }

    private func menuRowTitle(_ endpoint: DashboardEndpoint, isDefault: Bool) -> String {
        var parts = [endpoint.displayName]
        if isDefault {
            parts.append("Default")
        }
        if let status = controller.endpointStatuses[endpoint.id] {
            parts.append(status.shortDescription)
        }
        return parts.joined(separator: " · ")
    }

    private func menuRowIcon(for endpoint: DashboardEndpoint) -> String {
        if controller.activeEndpoint?.id == endpoint.id {
            return "checkmark.circle.fill"
        }
        switch controller.endpointStatuses[endpoint.id] {
        case .healthy:
            return "circle.fill"
        case .unreachable:
            return "exclamationmark.circle"
        case nil:
            return "circle"
        }
    }

    @ViewBuilder
    private var loadingProgressBar: some View {
        if controller.isLoadingPage && controller.estimatedProgress < 1.0 {
            ProgressView(value: max(0.08, controller.estimatedProgress))
                .progressViewStyle(.linear)
                .tint(.accentColor)
                .frame(height: 2)
        }
    }

    private func fallbackBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.triangle.branch")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.orange)

            Text(message)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(2)

            Spacer(minLength: 4)

            Button("Try Default") {
                controller.connectAuto()
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.bordered)
            .controlSize(.mini)

            Button {
                controller.dismissBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                    .padding(4)
            }
            .accessibilityLabel("Dismiss banner")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.12))
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    private var contentBody: some View {
        ZStack {
            DashboardWebView(
                command: controller.pendingCommand,
                currentEndpointURL: controller.activeEndpoint?.url,
                onLoadingChange: { controller.isLoadingPage = $0 },
                onProgressChange: { controller.estimatedProgress = $0 },
                onCanGoBackChange: { controller.canGoBack = $0 },
                onTitleChange: { controller.pageTitle = $0 },
                onOpenExternalURL: { controller.openExternalURL($0) },
                onNavigationError: { controller.handleWebNavigationError($0) },
                onPullToRefresh: { controller.reload() }
            )
            .opacity(shouldShowWebView ? 1 : 0)

            switch controller.phase {
            case .probing(let attempting):
                probingOverlay(attempting: attempting)
            case .allOffline(let attempts):
                offlineOverlay(attempts: attempts)
            case .connected:
                if let webError = controller.webError {
                    runtimeErrorOverlay(webError)
                }
            case .empty:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var shouldShowWebView: Bool {
        if case .connected = controller.phase, controller.webError == nil {
            return true
        }
        return false
    }

    private func probingOverlay(attempting: DashboardEndpoint?) -> some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
            Text(attempting.map { "Connecting to \($0.displayName)…" } ?? "Checking Mac dashboards…")
                .font(.headline)
            if let attempting {
                Text(attempting.hostSummary)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
    }

    private func runtimeErrorOverlay(_ error: WebLoadError) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 40))
                .foregroundStyle(.orange)

            Text("\(error.endpoint.displayName) Stopped Responding")
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)

            Text(error.message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            HStack(spacing: 12) {
                Button {
                    controller.reload()
                } label: {
                    Label("Retry", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)

                if controller.hasOtherEndpoints {
                    Button {
                        controller.failoverFromCurrent()
                    } label: {
                        Label("Fail Over to Next Mac", systemImage: "arrow.triangle.branch")
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
    }

    private func offlineOverlay(attempts: [ProbeAttempt]) -> some View {
        ScrollView {
            VStack(spacing: 20) {
                VStack(spacing: 10) {
                    Image(systemName: "bolt.horizontal.circle")
                        .font(.system(size: 46))
                        .foregroundStyle(.orange)

                    Text("No Mac Dashboard Reached")
                        .font(.title2.bold())
                        .multilineTextAlignment(.center)

                    Text("Make sure Tailscale is connected on this device and at least one Mac is awake.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 24)

                VStack(spacing: 0) {
                    ForEach(Array(attempts.enumerated()), id: \.element.id) { index, attempt in
                        HStack(spacing: 12) {
                            StatusDot(outcome: attempt.outcome)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(attempt.endpoint.displayName)
                                    .font(.subheadline.weight(.semibold))
                                Text(attempt.endpoint.hostSummary)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            Text(attempt.outcome.shortDescription)
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .multilineTextAlignment(.trailing)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)

                        if index < attempts.count - 1 {
                            Divider().padding(.leading, 35)
                        }
                    }
                }
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                HStack(spacing: 12) {
                    Button {
                        controller.connectAuto()
                    } label: {
                        Label("Retry", systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        controller.isShowingSettings = true
                    } label: {
                        Label("Manage URLs", systemImage: "slider.horizontal.3")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 28)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
    }
}
