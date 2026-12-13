//
//  TVSidebarDetailContainer.swift
//  Yattee
//
//  Decorates a tvOS detail screen with a fixed 400pt left sidebar showing
//  a large SF Symbol and a title, matching the look of tvOS settings.
//

#if os(tvOS)
import SwiftUI

extension Notification.Name {
    static let yatteeTVForcePopDetail = Notification.Name("yatteeTVForcePopDetail")
}

struct TVSidebarDetailContainer<Content: View>: View {
    let content: Content
    var systemImage: String?
    var title: String?
    var showsDismissButton: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.appEnvironment) private var appEnvironment
    /// The section selected when this page appeared.
    @State private var section: SidebarItem?

    init(
        systemImage: String? = nil,
        title: String? = nil,
        showsDismissButton: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.content = content()
        self.systemImage = systemImage
        self.title = title
        self.showsDismissButton = showsDismissButton
    }

    var body: some View {
        content
            .focusSection()
            .safeAreaInset(edge: .leading) {
                if let systemImage {
                    VStack(spacing: 16) {
                        Image(systemName: systemImage)
                            .font(.system(size: 80))
                            .foregroundStyle(.secondary)
                        if let title {
                            Text(title)
                                .font(.title3)
                                .fontWeight(.semibold)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                    }
                    .allowsHitTesting(false)
                    .frame(width: 400)
                } else {
                    Spacer()
                        .frame(width: 400)
                        .allowsHitTesting(false)
                }
            }
            .toolbar {
                if showsDismissButton {
                    ToolbarItem(placement: .cancellationAction) {
                        Button {
                            dismiss()
                        } label: {
                            Label(String(localized: "common.done"), systemImage: "chevron.backward")
                        }
                    }
                }
            }
            .onAppear {
                if section == nil { section = appEnvironment?.navigationCoordinator.router.selection }
            }
            .onReceive(NotificationCenter.default.publisher(for: .yatteeTVForcePopDetail)) { _ in
                // A page in Settings or Remote Control is closed by the router
                // rebuilding that stack (NavigationRouter.stackIdentity). Its
                // dismiss() here would run after the selection moved, and it
                // popped the new section's stack: a page that push() had just
                // redirected to Home was lost.
                if let section, appEnvironment?.navigationCoordinator.router.sectionsWithOwnStack.contains(section) == true {
                    return
                }
                dismiss()
            }
    }
}
#endif
