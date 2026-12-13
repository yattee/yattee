//
//  FeedOwner.swift
//  Yattee
//
//  Whose subscriptions feed is on screen, so a context notification purges it
//  only when the owner really moved.
//

import Foundation

/// The login a subscriptions feed was loaded for: the Apple account's
/// credential scope and the selected data context.
struct FeedOwner: Equatable, Sendable {
    let identityScope: String
    let selectedContext: DataContext

    /// How the owner moved between the loaded feed and now.
    enum Change: Equatable, Sendable {
        /// The identity scope is unresolved, so nobody can tell yet. The
        /// resolution posts another notification, which decides.
        case undetermined
        /// Same Apple account, same selection: the feed on screen is still
        /// this login's own.
        case unchanged
        /// A different Apple account or selection: the feed belongs to
        /// somebody else and must go.
        case changed
    }

    /// Compares the owner a feed was loaded for with the current one.
    ///
    /// A tokenless credential scope (no iCloud Drive, as on tvOS) drops to
    /// unresolved on every activation and resolves to the same value. Each step
    /// posts `.dataContextDidChange`, and treating that as a move purged the
    /// feed on every wake. `AppEnvironment.refreshCachesForEffectiveContext()`
    /// already refuses to purge on an unresolved scope; this applies the same
    /// rule to the view.
    static func change(from loaded: FeedOwner?, to current: FeedOwner?) -> Change {
        guard let current else { return .undetermined }
        guard let loaded else { return .changed }
        return loaded == current ? .unchanged : .changed
    }

    /// The owner a feed would be loaded for now, or `nil` while the identity
    /// scope is unresolved.
    @MainActor
    static func current(in appEnvironment: AppEnvironment) -> FeedOwner? {
        guard let scope = appEnvironment.credentialIdentityScope.current else { return nil }
        return FeedOwner(identityScope: scope, selectedContext: appEnvironment.accountsManager.currentContext)
    }
}
