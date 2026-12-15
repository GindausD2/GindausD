import SwiftUI
import UIKit

struct ProfileHubView: View {
    @EnvironmentObject private var authService: AuthService
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let onYourDay: () -> Void
    let onIsland: () -> Void
    let onMemory: () -> Void
    let onSettings: () -> Void
    let refreshID: UUID
    @State private var photo: UIImage?
    @State private var preferredName = ""

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                identityCard
                VStack(spacing: 0) {
                    hubButton("Your day", subtitle: "Reminders, places and your schedule", icon: "sun.horizon", action: onYourDay)
                    hubDivider
                    hubButton("Memory", subtitle: "Review what Max remembers", icon: "brain", action: onMemory)
                    hubDivider
                    hubButton("Dynamic Island", subtitle: "Set up voice and the Action Button", icon: "capsule", action: onIsland)
                    hubDivider
                    hubButton("Settings", subtitle: "Assistant, appearance and privacy", icon: "slider.horizontal.3", action: onSettings)
                }
                .glassCard(cornerRadius: 26, depth: .regular)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 32)
            .frame(maxWidth: 540)
            .frame(maxWidth: .infinity)
        }
        .onAppear(perform: reloadIdentity)
        .onChange(of: authService.currentUser) { _, _ in reloadIdentity() }
        .onChange(of: refreshID) { _, _ in reloadIdentity() }
    }

    private var identityCard: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 14))
        return layout {
            portrait
            VStack(alignment: .leading, spacing: 4) {
                Text(displayName.map { "Welcome, \($0)." } ?? "Welcome to Max.")
                    .font(.system(.title2, design: .rounded).weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                if authService.currentUser?.isDemo == true {
                    Text("Free trial").font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .glassCard(cornerRadius: 26, depth: .regular)
    }

    private var portrait: some View {
        Group {
            if let photo {
                Image(uiImage: photo).resizable().scaledToFill()
                    .frame(width: 62, height: 62).clipShape(Circle())
            } else {
                ZStack {
                    Circle().fill(LinearGradient(colors: [Color(hex: "#E1F2F9"), Color(hex: "#C2E1EF")], startPoint: .topLeading, endPoint: .bottomTrailing))
                    MaxLogoView(width: 34)
                }.frame(width: 62, height: 62)
            }
        }
        .overlay(Circle().strokeBorder(.white.opacity(0.8), lineWidth: 1.5))
        .padding(4)
        .overlay(Circle().strokeBorder(Color(hex: "#A2C8D8").opacity(0.28), lineWidth: 0.75))
        .shadow(color: Color(hex: "#84B9CD").opacity(0.12), radius: 24, y: 10)
        .accessibilityHidden(true)
    }

    private var hubDivider: some View { Divider().padding(.leading, 66).accessibilityHidden(true) }

    private func hubButton(_ title: String, subtitle: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.body.weight(.medium))
                    .frame(width: 38, height: 38)
                    .background(Color(hex: "#77B5CE").opacity(0.20), in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.body.weight(.semibold))
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .accessibilityElement(children: .combine)
    }

    private var displayName: String? {
        authService.currentUser?.displayName(preferredName: preferredName)
    }

    private func reloadIdentity() {
        photo = StorageService.shared.loadProfilePhoto()
        preferredName = StorageService.shared.loadSettings().userName.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Account controls stay one tap away without adding tabs to the conversation.
struct CompanionProfileSheet: View {
    @EnvironmentObject private var authService: AuthService
    @Environment(\.dismiss) private var dismiss
    var onClearHistory: (() -> Void)? = nil
    @State private var showDay = false
    @State private var showIsland = false
    @State private var showMemory = false
    @State private var showSettings = false
    @State private var refreshID = UUID()

    var body: some View {
        ZStack {
            CompanionCanvas()
            VStack(spacing: 0) {
                CompanionSheetHeader(title: "Your space", onClose: { dismiss() })
                ProfileHubView(
                    onYourDay: { showDay = true },
                    onIsland: { showIsland = true },
                    onMemory: { showMemory = true },
                    onSettings: { showSettings = true },
                    refreshID: refreshID
                )
            }
        }
        .presentationCornerRadius(34)
        .presentationDragIndicator(.hidden)
        .sheet(isPresented: $showDay) { CompanionView() }
        .sheet(isPresented: $showIsland) { IslandOverviewView() }
        .sheet(isPresented: $showMemory) { MemoryView() }
        .sheet(isPresented: $showSettings, onDismiss: { refreshID = UUID() }) {
            SettingsView(onClearHistory: onClearHistory).environmentObject(authService)
        }
    }
}
