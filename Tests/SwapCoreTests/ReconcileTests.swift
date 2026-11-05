import XCTest
@testable import SwapCore

final class ReconcileTests: XCTestCase {
    func entry(_ email: String, uuid: String, org: String, kind: String = "oauth") -> Roster.Entry {
        Roster.Entry(email: email, organizationUuid: org, organizationName: "", alias: nil, disabled: false,
                     kind: kind, uuid: uuid, added: "")
    }

    func roster(_ entries: [Int: Roster.Entry]) -> Roster {
        Roster(raw: [:], sequence: entries.keys.sorted(), entries: entries, activeHint: nil)
    }

    func identity(_ email: String, uuid: String, org: String) -> Adder.Identity {
        Adder.Identity(email: email, organizationUuid: org, accountUuid: uuid, organizationName: "")
    }

    lazy var saved = roster([
        1: entry("me@octagon-lab.com", uuid: "U-OCT", org: "O-OCT"),
        2: entry("gwookiee@gmail.com", uuid: "U-GW", org: "O-GW"),
    ])
    let gwookiee = Adder.Identity(email: "gwookiee@gmail.com", organizationUuid: "O-GW", accountUuid: "U-GW", organizationName: "")

    func testTokenOfTheNamedAccountIsConsistent() {
        let owner = TokenOwner(uuid: "U-GW", email: "gwookiee@gmail.com", organizationUuid: "O-GW")
        XCTAssertEqual(Reconciler.plan(identity: gwookiee, owner: owner, roster: saved), .consistent)
    }

    func testTokenOfAnotherSavedAccountIsAdopted() {
        // The 2026-11-04 split: ~/.claude.json said gwookiee, the Keychain held octagon-lab's token.
        let owner = TokenOwner(uuid: "U-OCT", email: "me@octagon-lab.com", organizationUuid: "O-OCT")
        XCTAssertEqual(Reconciler.plan(identity: gwookiee, owner: owner, roster: saved), .adopt(1))
    }

    func testTokenOfAnUnsavedAccountIsForeign() {
        let owner = TokenOwner(uuid: "U-NEW", email: "new@x.io", organizationUuid: "O-NEW")
        XCTAssertEqual(Reconciler.plan(identity: gwookiee, owner: owner, roster: saved), .foreign(email: "new@x.io"))
        XCTAssertEqual(Reconciler.plan(identity: gwookiee, owner: owner, roster: nil), .foreign(email: "new@x.io"))
    }

    func testSameAccountInAnotherOrganizationIsNotAdopted() {
        let owner = TokenOwner(uuid: "U-OCT", email: "me@octagon-lab.com", organizationUuid: "O-TEAM")
        XCTAssertEqual(Reconciler.plan(identity: gwookiee, owner: owner, roster: saved), .foreign(email: "me@octagon-lab.com"))
    }

    func testSlotWithoutUuidMatchesByEmail() {
        let old = roster([1: entry("Me@Octagon-Lab.com", uuid: "", org: "O-OCT"), 2: entry("gwookiee@gmail.com", uuid: "U-GW", org: "O-GW")])
        let owner = TokenOwner(uuid: "U-OCT", email: "me@octagon-lab.com", organizationUuid: "O-OCT")
        XCTAssertEqual(Reconciler.plan(identity: gwookiee, owner: owner, roster: old), .adopt(1))
    }

    func testApiKeySlotsAreNeverAdopted() {
        let keys = roster([1: entry("me@octagon-lab.com", uuid: "U-OCT", org: "O-OCT", kind: "api_key")])
        let owner = TokenOwner(uuid: "U-OCT", email: "me@octagon-lab.com", organizationUuid: "O-OCT")
        XCTAssertEqual(Reconciler.plan(identity: gwookiee, owner: owner, roster: keys), .foreign(email: "me@octagon-lab.com"))
    }

    func testUnresolvableOwnerChangesNothing() {
        let noUuid = identity("gwookiee@gmail.com", uuid: "", org: "O-GW")
        let owner = TokenOwner(uuid: "U-OCT", email: nil, organizationUuid: "O-OCT")
        XCTAssertEqual(Reconciler.plan(identity: noUuid, owner: owner, roster: saved), .unknown)
    }

    func testMissingOrganizationInProfileStillMatchesByUuid() {
        let owner = TokenOwner(uuid: "U-GW", email: nil, organizationUuid: nil)
        XCTAssertEqual(Adder.matches(owner, email: "gwookiee@gmail.com", organizationUuid: "O-GW", accountUuid: "U-GW"), true)
    }
}
