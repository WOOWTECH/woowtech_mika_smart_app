import XCTest
@testable import AssistantPersistence

final class BotServiceTests: XCTestCase {
    func testLegacyServiceRecordsStayStoredButDoNotBecomeSelectable() throws {
        var original = try BotServiceRecord(name: "Existing named service", address: "https://example.com")
        original.nativePairing = true
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        object.removeValue(forKey: "nativeVerified")
        let restored = try JSONDecoder().decode(BotServiceRecord.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(restored.name, original.name)
        XCTAssertEqual(restored.profileID, original.profileID)
        XCTAssertTrue(restored.enabled)
        XCTAssertFalse(restored.isSelectable)
        var registry = BotServiceRegistry(); try registry.add(restored)
        XCTAssertEqual(try JSONDecoder().decode(BotServiceRegistry.self, from: JSONEncoder().encode(registry)), registry)
        XCTAssertEqual(registry.services.count, 1)
    }

    func testVerificationSurvivesDisableAndReloadButNotIdentityRetirement() throws {
        var service = try BotServiceRecord(name: "Verified service", address: "https://example.com")
        service.nativePairing = true; service.nativeVerified = true
        var registry = BotServiceRegistry(); try registry.add(service)
        try registry.setEnabled(service.id, false)
        registry = try JSONDecoder().decode(BotServiceRegistry.self, from: JSONEncoder().encode(registry))
        XCTAssertTrue(registry.services[0].isSelectable)
        XCTAssertFalse(registry.services[0].enabled)
        try registry.setEnabled(service.id, true)
        XCTAssertTrue(registry.services[0].isSelectable)
        _ = try registry.retire(service.id, remove: false)
        XCTAssertFalse(registry.services[0].isSelectable)
        XCTAssertEqual(registry.services[0].name, service.name)
        XCTAssertEqual(registry.services.count, 1)
    }

    func testBrowsingRecordCannotClaimNativeVerification() throws {
        var service = try BotServiceRecord(name: "Browsing only", address: "https://example.com")
        XCTAssertFalse(service.isSelectable)
        service.nativeVerified = true
        XCTAssertFalse(service.isSelectable)
        XCTAssertThrowsError(try service.validate())
    }

    func testWebInvitationDerivesAndValidatesOriginWithoutAcceptingExtraFields() throws {
        let raw = "openmausbot://pair?address=https%3A%2F%2Fbot.example.com%3A443&code=ABCD-EFGH-IJKL"
        let invitation = try BotPairingLink.invitation(raw)
        XCTAssertEqual(invitation.origin.value, "https://bot.example.com")
        XCTAssertEqual(invitation.url, URL(string: "https://bot.example.com/pair#code=ABCD-EFGH-IJKL"))
        XCTAssertEqual(try BotPairingLink.invitation("https://bot.example.com/pair#code=ABCDEFGH").origin, invitation.origin)
        for invalid in ["openmausbot://pair?address=https%3A%2F%2Fbot.example.com&code=ABCDEFGH&token=x",
                        "openmausbot://pair?address=https%3A%2F%2Fbot.example.com&address=https%3A%2F%2Fevil.test&code=ABCDEFGH",
                        "openmausbot://pair?address=http%3A%2F%2F192.168.1.2&code=ABCDEFGH",
                        "https://user@bot.example.com/pair#code=ABCDEFGH",
                        "https://bot.example.com/pair?code=ABCDEFGH", "https://bot.example.com/pair#code=ABCDEFGH&next=x"] {
            XCTAssertThrowsError(try BotPairingLink.invitation(invalid))
        }
    }

    func testOldWebRecordsRequireExplicitRestorationWithoutNativeVerification() throws {
        let old = try BotServiceRecord(name: "Old", address: "https://bot.example.com")
        let another = try BotServiceRecord(name: "Another", address: "https://bot.example.com")
        var registry = BotServiceRegistry(); try registry.add(old); try registry.add(another)
        XCTAssertFalse(registry.services[0].isSelectable)
        XCTAssertFalse(registry.services[1].isSelectable)
        try registry.selectWebProfile(old.id)
        XCTAssertTrue(registry.services[0].isSelectable)
        XCTAssertNil(registry.services[0].nativeVerified)
        XCTAssertEqual(registry.services[0].profileID, old.profileID)
        XCTAssertFalse(registry.services[1].isSelectable)
        let decoded = try JSONDecoder().decode(BotServiceRegistry.self, from: JSONEncoder().encode(registry))
        XCTAssertEqual(decoded, registry)
        var native = try BotServiceRecord(name: "Native", address: "https://bot.example.com")
        native.nativePairing = true; native.nativeVerified = true
        try registry.add(native)
        XCTAssertThrowsError(try registry.selectWebProfile(native.id))
    }

    func testWebAndNativeProfilesAtSameOriginRemainDistinct() throws {
        var web = try BotServiceRecord(name: "Web", address: "https://bot.example.com")
        web.webProfileSelected = true
        var native = try BotServiceRecord(name: "Native", address: "https://bot.example.com")
        native.nativePairing = true; native.nativeVerified = true
        var registry = BotServiceRegistry(); try registry.add(web); try registry.add(native)
        let decoded = try JSONDecoder().decode(BotServiceRegistry.self, from: JSONEncoder().encode(registry))
        XCTAssertNotEqual(decoded.services[0].profileID, decoded.services[1].profileID)
        XCTAssertTrue(decoded.services.allSatisfy(\.isSelectable))
    }

    func testPairingRequiresSameHTTPSOriginAndExactFragmentShape() throws {
        let origin = try BotServiceOrigin("https://example.com")
        XCTAssertEqual(try BotPairingLink.validate("https://example.com/pair#code=abcdef_123", for: origin).host, "example.com")
        for raw in ["https://other.test/pair#code=abcdef", "http://example.com/pair#code=abcdef",
                    "https://example.com/pair?code=abcdef", "https://example.com/pair#code=abc",
                    "https://example.com/pair#code=abcdef&url=evil", "https://example.com/%70air#code=abcdef",
                    "https://user@example.com/pair#code=abcdef", "https://example.com/pair#code=abcdef%20",
                    "https://example.com/pair#code=abcdef\n"] {
            XCTAssertThrowsError(try BotPairingLink.validate(raw, for: origin), raw)
        }
    }
    /// Android woow.26 `BotPairingQrTest`: the server's phone QR is accepted for this service only, as its own pairing link.
    func testServersPhoneQrBecomesThisServicesOwnPairingLink() throws {
        let origin = try BotServiceOrigin("https://bot.example.com")
        for raw in ["openmausbot://pair?address=https%3A%2F%2Fbot.example.com&code=ABCD-EFGH-IJKL",
                    "openmausbot://pair?code=ABCD-EFGH-IJKL&address=https%3A%2F%2Fbot.example.com%2F"] {
            XCTAssertEqual(try BotPairingLink.validate(raw, for: origin).absoluteString, "https://bot.example.com/pair#code=ABCD-EFGH-IJKL", raw)
        }
        for raw in ["openmausbot://pair?address=https%3A%2F%2Fevil.example&code=ABCD-EFGH-IJKL",
                    "openmausbot://pair?address=http%3A%2F%2Fbot.example.com&code=ABCD-EFGH-IJKL",
                    "openmausbot://pair?address=https%3A%2F%2Fbot.example.com%2Fx&code=ABCD-EFGH-IJKL",
                    "openmausbot://pair?address=https%3A%2F%2Fbot.example.com",
                    "openmausbot://pair?code=ABCD-EFGH-IJKL",
                    "openmausbot://pair?address=https%3A%2F%2Fbot.example.com&code=ABCD-EFGH-IJKL&redirect=x",
                    "openmausbot://pair?address=https%3A%2F%2Fbot.example.com&code=ABCD&code=EFGH-IJKL",
                    "openmausbot://pair?address=https%3A%2F%2Fbot.example.com&code=AB%3CCD%3EEFGH",
                    "openmausbot://pair?address=https%3A%2F%2Fbot.example.com&code=abc",
                    "openmausbot://pair?address=https%3A%2F%2Fbot.example.com&code=ABCD-EFGH-IJKL#x",
                    "openmausbot://thread/abc?address=https%3A%2F%2Fbot.example.com&code=ABCD-EFGH-IJKL",
                    "openmausbot://pair/x?address=https%3A%2F%2Fbot.example.com&code=ABCD-EFGH-IJKL",
                    "openmausbot://user@pair?address=https%3A%2F%2Fbot.example.com&code=ABCD-EFGH-IJKL",
                    "openmausbot://pair?address=+https%3A%2F%2Fbot.example.com&code=ABCD-EFGH-IJKL",
                    "openmausbot://pair:8443?address=https%3A%2F%2Fbot.example.com&code=ABCD-EFGH-IJKL"] {
            XCTAssertThrowsError(try BotPairingLink.validate(raw, for: origin), raw)
        }
        // A LAN service paired over HTTP keeps its own scheme, as Android's `allowHttpLan = origin.insecureLan`.
        let lan = try BotServiceOrigin("http://192.168.2.30:8767", allowHTTPLAN: true)
        XCTAssertEqual(try BotPairingLink.validate("openmausbot://pair?address=http%3A%2F%2F192.168.2.30%3A8767&code=ABCDEFGH", for: lan).absoluteString,
                       "http://192.168.2.30:8767/pair#code=ABCDEFGH")
    }
    func testOriginsRejectCredentialsAndAmbiguousLocalAddresses() throws {
        XCTAssertEqual(try BotServiceOrigin("https://EXAMPLE.com:443/").value, "https://example.com")
        for address in ["https://user:pass@example.com", "https://example.com/pair#code=secret", "https://example.com?token=x",
                        "https://127.0.0.1", "https://127.1", "https://2130706433", "https://169.254.169.254",
                        "https://[::1]", "https://[::ffff:127.0.0.1]", "https://localhost", "https://example.com.",
                        "https://0x7f.0.0.1", "https://0x7f000001", "https://[fe80::1]", "https://[::]",
                        "http://example.com", "http://192.168.001.2", "https://example.com\\@other.com"] {
            XCTAssertThrowsError(try BotServiceOrigin(address, allowHTTPLAN: true), address)
        }
        // q1: a one-label name on the local network.
        XCTAssertEqual(try BotServiceOrigin("https://nas").value, "https://nas")
        XCTAssertEqual(try BotServiceOrigin("http://nas:8123", allowHTTPLAN: true).value, "http://nas:8123")
        XCTAssertThrowsError(try BotServiceOrigin("http://nas:8123"))
        XCTAssertThrowsError(try BotServiceOrigin("http://192.168.2.10"))
        XCTAssertEqual(try BotServiceOrigin("http://192.168.2.10:8123", allowHTTPLAN: true).value, "http://192.168.2.10:8123")
        let policy = try BotServiceOrigin("https://example.com")
        XCTAssertTrue(policy.allows(URL(string: "https://example.com/pair#code=ephemeral")!))
        XCTAssertFalse(policy.allows(URL(string: "https://example.com.evil.test/")!))
        XCTAssertFalse(policy.allows(URL(string: "https://example.com:444/")!))
    }

    func testSameOriginProfilesAreIndependentAndRetirementSurvivesReload() throws {
        var registry = BotServiceRegistry()
        let a = try BotServiceRecord(name: "Home", address: "https://example.com")
        let b = try BotServiceRecord(name: "Work", address: "https://example.com")
        try registry.add(a); try registry.add(b)
        XCTAssertNotEqual(a.profileID, b.profileID)
        _ = try registry.retire(a.id, remove: false)
        let restored = try JSONDecoder().decode(BotServiceRegistry.self, from: JSONEncoder().encode(registry))
        try restored.validate()
        XCTAssertFalse(restored.services[0].enabled)
        XCTAssertNotEqual(restored.services[0].profileID, a.profileID)
        XCTAssertEqual(restored.services[1], b)
        XCTAssertEqual(restored.retiredProfiles, [a.profileID])
    }

    func testTargetsCannotSupplyURLsOrReconnectDisabledService() throws {
        let service = try BotServiceRecord(name: "Work", address: "https://example.com")
        let fields = ["v":"1", "serviceId":service.id.uuidString, "eventId":"event_demo_0001",
                      "botId":"bot-1", "threadId":"seed-2", "reason":"finished"]
        let target = try BotNotificationTarget(fields: fields)
        XCTAssertEqual(try target.url(for: service).absoluteString, "https://example.com/?thread=seed-2&bot=bot-1")
        var disabled = service; disabled.enabled = false
        XCTAssertThrowsError(try target.url(for: disabled))
        var bad = fields; bad["url"] = "https://evil.test"; XCTAssertThrowsError(try BotNotificationTarget(fields: bad))
        bad = fields; bad["threadId"] = "seed&bot=other"; XCTAssertThrowsError(try BotNotificationTarget(fields: bad))
        bad = fields; bad["eventId"] = "event/invalid"; XCTAssertThrowsError(try BotNotificationTarget(fields: bad))
        bad = fields; bad["threadId"] = "seed-3"
        XCTAssertNotEqual(try BotNotificationTarget(fields: bad).deduplicationKey, target.deduplicationKey)
        XCTAssertThrowsError(try target.url(for: BotServiceRecord(name: "Other", address: service.origin)))
    }

    func testTargetsAcceptTheFourReasonsIncludingFailedRuns() throws {
        var fields = ["v":"1", "serviceId":UUID().uuidString.lowercased(), "eventId":"event_demo_0002",
                      "botId":"bot-1", "threadId":"seed-2", "reason":"finished"]
        for reason in ["finished", "permission", "attention", "failed"] {
            fields["reason"] = reason
            XCTAssertEqual(try BotNotificationTarget(fields: fields).reason, reason)
        }
        fields["reason"] = "error"; XCTAssertThrowsError(try BotNotificationTarget(fields: fields))
    }

    func testInvalidSnapshotAndAvatarFailClosed() throws {
        let record = try BotServiceRecord(name: "Work", address: "https://example.com")
        var registry = BotServiceRegistry(); try registry.add(record)
        XCTAssertThrowsError(try registry.add(record))
        XCTAssertEqual(registry.services.count, 1)
        var avatar = BotConversationAvatar(); avatar.color = 12
        XCTAssertThrowsError(try avatar.validate())
        avatar.color = 11; XCTAssertNoThrow(try avatar.validate())   // pearl white
        avatar.shape = 10; XCTAssertThrowsError(try avatar.validate())
        avatar.shape = 9; avatar.expression = 10; XCTAssertThrowsError(try avatar.validate())
        avatar.expression = 9; XCTAssertNoThrow(try avatar.validate())
        avatar.palette = 1; avatar.color = 6
        XCTAssertThrowsError(try avatar.validate())
        avatar.palette = 2; avatar.color = 0; avatar.jpeg = Data("not an image".utf8)
        XCTAssertThrowsError(try avatar.validate())
    }

    /// Avatars saved before the eleven-colour palette have no `palette` key: they must read as the six
    /// original colours, keep their look when upgraded, and not count as a customised conversation.
    func testLegacyAvatarKeepsItsLookWhenUpgraded() throws {
        let legacy = try JSONDecoder().decode(BotConversationAvatar.self, from: Data(#"{"robot":2,"color":3,"face":1}"#.utf8))
        XCTAssertEqual(legacy.palette, 1)
        XCTAssertNoThrow(try legacy.validate())
        XCTAssertEqual(legacy.colorIndex, 4)      // purple stays purple
        XCTAssertEqual(legacy.faceMode, 0)        // the old expression is not a face colour
        let upgraded = legacy.upgraded()
        XCTAssertEqual(upgraded.palette, 2)
        XCTAssertEqual(upgraded.color, 4)
        XCTAssertEqual(upgraded.robot, 2)
        XCTAssertFalse(legacy.isDefault)
        let plain = try JSONDecoder().decode(BotConversationAvatar.self, from: Data("{}".utf8))
        XCTAssertTrue(plain.isDefault)            // legacy blue robot == the new default
        XCTAssertTrue(BotConversationAvatar().isDefault)
        let round = try JSONDecoder().decode(BotConversationAvatar.self, from: JSONEncoder().encode(upgraded))
        XCTAssertEqual(round, upgraded)
    }

    /// Owner 11/28: the bubble helmet. Avatars saved before it read as the circle at rest, the earlier robot styles no
    /// longer count as a change, and the outline and expression survive a save.
    func testBubbleHelmetDefaultsAndRoundTrip() throws {
        let earlier = try JSONDecoder().decode(BotConversationAvatar.self, from: Data(#"{"robot":1,"color":1,"face":0,"palette":2}"#.utf8))
        XCTAssertEqual(earlier.shape, 2)
        XCTAssertEqual(earlier.expression, 0)
        XCTAssertTrue(earlier.isDefault)
        // Owner 11/29: values this build does not know read as the circle at rest too.
        let unknown = try JSONDecoder().decode(BotConversationAvatar.self, from: Data(#"{"color":1,"palette":2,"shape":42,"expression":-1}"#.utf8))
        XCTAssertEqual(unknown.shape, 2)
        XCTAssertEqual(unknown.expression, 0)
        XCTAssertNoThrow(try unknown.validate())
        var helmet = BotConversationAvatar(); helmet.shape = 9; helmet.expression = 5; helmet.color = 11
        XCTAssertFalse(helmet.isDefault)
        let round = try JSONDecoder().decode(BotConversationAvatar.self, from: JSONEncoder().encode(helmet))
        XCTAssertEqual(round, helmet)
    }
}
