//
//  FeedOwnerTests.swift
//  YatteeTests
//
//  Tests for when a context notification may purge the subscriptions feed.
//

import Testing
import Foundation
@testable import Yattee

@Suite("Feed Owner Change")
struct FeedOwnerTests {
    private let accountA = DataContext.account(UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!)
    private let accountB = DataContext.account(UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!)

    // MARK: - The wake flap

    @Test("An unresolved identity is undetermined, never a change")
    func unresolvedIsUndetermined() {
        let loaded = FeedOwner(identityScope: "user-1", selectedContext: accountA)
        #expect(FeedOwner.change(from: loaded, to: nil) == .undetermined)
        #expect(FeedOwner.change(from: nil, to: nil) == .undetermined)
    }

    @Test("The same identity and selection coming back is unchanged")
    func sameOwnerIsUnchanged() {
        // A tokenless scope drops to unresolved on every activation and
        // resolves to the same value. That round trip must keep the feed.
        let loaded = FeedOwner(identityScope: "user-1", selectedContext: accountA)
        let resolvedAgain = FeedOwner(identityScope: "user-1", selectedContext: accountA)
        #expect(FeedOwner.change(from: loaded, to: resolvedAgain) == .unchanged)
    }

    // MARK: - Real moves still purge

    @Test("A different Apple account is a change")
    func differentIdentityIsChange() {
        let loaded = FeedOwner(identityScope: "user-1", selectedContext: accountA)
        let other = FeedOwner(identityScope: "user-2", selectedContext: accountA)
        #expect(FeedOwner.change(from: loaded, to: other) == .changed)
    }

    @Test("A different selected context is a change")
    func differentSelectionIsChange() {
        let loaded = FeedOwner(identityScope: "user-1", selectedContext: accountA)
        #expect(FeedOwner.change(from: loaded, to: FeedOwner(identityScope: "user-1", selectedContext: accountB)) == .changed)
        #expect(FeedOwner.change(from: loaded, to: FeedOwner(identityScope: "user-1", selectedContext: .local)) == .changed)
    }

    @Test("Nothing recorded yet is a change, as before this fix")
    func nothingLoadedIsChange() {
        let current = FeedOwner(identityScope: "user-1", selectedContext: .local)
        #expect(FeedOwner.change(from: nil, to: current) == .changed)
    }
}

// MARK: - Wake flap notification order

/// Pins the condition the account-change guards in Instance browse and
/// Playlists rely on: when the scope drops to unresolved, `.accountsDidChange`
/// arrives with the scope unresolved and the account list empty. A handler
/// that acted on it then discarded the feed, which the guards now prevent.
@Suite("Wake flap notification order", .serialized)
@MainActor
struct WakeFlapNotificationOrderTests {
    private final class Seen {
        var unresolvedWithNoAccounts = false
    }

    @Test("accountsDidChange arrives while unresolved with no accounts")
    func accountsDidChangeWhileUnresolved() async throws {
        let defaults = UserDefaults(suiteName: "yattee.tests.\(UUID().uuidString)")!
        let scope = CredentialIdentityScope(fixedScope: "identity-A", defaults: defaults)
        let accounts = AccountsManager(identityScope: scope, defaults: defaults)
        _ = accounts.addAccount(instanceID: UUID())
        #expect(!accounts.accounts.isEmpty)

        let seen = Seen()
        let token = NotificationCenter.default.addObserver(
            forName: .accountsDidChange, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                if scope.current == nil, accounts.accounts.isEmpty {
                    seen.unresolvedWithNoAccounts = true
                }
            }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        scope.setFixedScope(nil)
        try await Task.sleep(for: .milliseconds(200))

        #expect(seen.unresolvedWithNoAccounts)
    }
}
