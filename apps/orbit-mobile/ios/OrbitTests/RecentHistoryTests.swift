import XCTest
@testable import Orbit

@MainActor final class RecentHistoryTests: XCTestCase {
    func testConversationNamesPersistPerHostWithoutChangingVisitsOrPins() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let mac = VisitID(host: "mac", item: "shared")
        let pc = VisitID(host: "pc", item: "shared")
        let history = RecentHistory(defaults: defaults)
        history.open(host: pc.host, project: "orbit", conversation: pc.item)
        history.setPinned(true, for: mac)
        history.renameConversation(mac, to: "  调整间距  ")

        let restored = RecentHistory(defaults: defaults)
        XCTAssertEqual(restored.conversationTitle(for: mac, fallback: "新会话"), "调整间距")
        XCTAssertEqual(restored.conversationTitle(for: pc, fallback: "原标题"), "原标题")
        XCTAssertEqual(restored.conversations.ids, [pc])
        XCTAssertTrue(restored.conversations.isPinned(mac))

        restored.renameConversation(pc, to: "另一台电脑")
        restored.forget(host: mac.host)
        XCTAssertEqual(restored.conversationTitle(for: mac, fallback: "原标题"), "原标题")
        XCTAssertEqual(restored.conversationTitle(for: pc, fallback: "原标题"), "另一台电脑")
        restored.renameConversation(pc, to: "  ")
        let cleared = RecentHistory(defaults: defaults)
        XCTAssertEqual(cleared.conversationTitle(for: pc, fallback: "最新标题"), "最新标题")
    }

    func testPinnedConversationsKeepSeparateOrderAcrossDevicesAndRestarts() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let mac = VisitID(host: "mac", item: "shared")
        let pc = VisitID(host: "pc", item: "shared")
        let other = VisitID(host: "mac", item: "other")
        let rows = [mac, pc, other]
        let history = RecentHistory(defaults: defaults)
        history.open(host: mac.host, project: "orbit", conversation: mac.item)
        history.setPinned(true, for: mac)
        history.setPinned(true, for: pc)
        history.open(host: other.host, project: "orbit", conversation: other.item)

        let restored = RecentHistory(defaults: defaults)
        func shortcuts(_ rows: [VisitID]) -> [VisitID] {
            restored.conversations.shortcuts(rows, limit: 1, updated: { _ in nil },
                                             by: { $0 }, agent: { _ in .codex }, title: \.item)
        }
        XCTAssertEqual(shortcuts(rows), [pc, mac, other])
        XCTAssertEqual(shortcuts([mac, other]), [mac, other])
        XCTAssertEqual(restored.conversations.ordered(rows, by: { $0 }), [other, mac, pc])
        restored.setPinned(false, for: mac)
        XCTAssertEqual(shortcuts(rows), [pc, other])
        XCTAssertEqual(shortcuts([mac, pc]), [pc])
        restored.forget(host: pc.host)
        let finalOrder = RecentHistory(defaults: defaults).conversations
        XCTAssertFalse(finalOrder.isPinned(pc))
        XCTAssertFalse(finalOrder.isPinned(mac))
        XCTAssertEqual(finalOrder.ids, [other, mac])
    }

    func testSameProjectNameFillsOnlyOneShortcutAcrossDevices() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = RecentHistory(defaults: defaults)
        let mac = VisitID(host: "mac", item: "/src/Orbit")
        let pc = VisitID(host: "pc", item: "D:/Orbit")
        let other = VisitID(host: "mac", item: "/src/JstCare")
        let third = VisitID(host: "mac", item: "/src/EasyCopy")
        let titles = [mac: "Orbit", pc: " orbit ", other: "JstCare", third: "EasyCopy"]
        let rows = [pc, other, mac, third]
        for recent in [mac, pc] {
            history.open(host: recent.host, project: recent.item)
            let shortcuts = history.projects.shortcuts(rows, limit: 3, updated: { _ in nil }, by: { $0 }, agent: { _ in .codex }, title: { titles[$0]! })
            XCTAssertEqual(shortcuts, [recent, other, third])
        }
    }

    func testSameFolderOpenedInDifferentAgentsFillsTwoShortcuts() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = RecentHistory(defaults: defaults)
        let codex = Project(id: "orbit", name: "Orbit", path: "/src/Orbit", count: 0)
        let antigravity = Project(id: "agy-orbit", name: "Orbit · Antigravity", path: "/src/Orbit", count: 0)
        for project in [codex, antigravity] {
            history.open(host: "mac", project: project.id)
        }
        let shortcuts = history.projects.shortcuts([codex, antigravity], limit: 3, updated: { _ in nil },
                                                    by: { VisitID(host: "mac", item: $0.id) },
                                                    agent: \.agent, title: \.folderName)
        XCTAssertEqual(shortcuts, [antigravity, codex])
    }

    func testOrdersOnlyCurrentACPItemsAndKeepsUnvisitedOrder() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = RecentHistory(defaults: defaults)
        for value in ["one", "two", "three", "four", "deleted", "two"] {
            history.open(host: "mac", project: value, conversation: value)
        }
        history.open(host: "pc", project: "one", conversation: "one")
        let restored = RecentHistory(defaults: defaults)
        let rows = ["new-z", "one", "new-a", "two", "three", "four"].map { VisitID(host: "mac", item: $0) }
        let pc = VisitID(host: "pc", item: "one")
        for order in [restored.projects, restored.conversations] {
            XCTAssertEqual(order.ordered(rows, by: { $0 }).map(\.item),
                           ["two", "four", "three", "one", "new-z", "new-a"])
            XCTAssertEqual(order.shortcuts(rows + [pc], limit: 3, updated: { _ in nil }, by: { $0 }, agent: { _ in .codex }, title: \.item),
                           [pc, VisitID(host: "mac", item: "two"), VisitID(host: "mac", item: "four")])
        }
        let chats = restored.conversations.shortcuts(rows + [pc], limit: 5,
                                                     updated: { _ in nil }, by: { $0 }, agent: { _ in .codex }, title: \.item)
        XCTAssertEqual(chats.map(\.item), ["one", "two", "four", "three", "new-z"])
        restored.forget(host: "mac")
        XCTAssertEqual(restored.projects.ids, [VisitID(host: "pc", item: "one")])
        XCTAssertEqual(RecentHistory(defaults: defaults).conversations.ids, [VisitID(host: "pc", item: "one")])
        let activity = Dictionary(uniqueKeysWithValues: rows.enumerated().map {
            ($0.element, Date(timeIntervalSince1970: Double($0.offset)))
        })
        XCTAssertEqual(VisitOrder().shortcuts(rows, limit: 3, updated: { activity[$0] }, by: { $0 }, agent: { _ in .codex }, title: \.item).map(\.item),
                       ["four", "three", "two"])
        XCTAssertEqual(restored.projects.shortcuts(rows + [pc], limit: 3, updated: { activity[$0] }, by: { $0 }, agent: { _ in .codex }, title: \.item),
                       [pc, VisitID(host: "mac", item: "four"), VisitID(host: "mac", item: "three")])
    }
}
