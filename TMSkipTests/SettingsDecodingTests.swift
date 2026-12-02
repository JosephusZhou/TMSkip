import XCTest
@testable import TMSkip

/// Regression for PLAN-AutoScan PR1: adding a field to AppSettings must never
/// wipe an existing user's stored configuration (synthesized Codable would
/// throw KeyNotFound and silently reset everything to defaults).
final class SettingsDecodingTests: XCTestCase {
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    func testJSONMissingNewFieldsKeepsKnownValuesAndUsesDefaults() throws {
        // Simulates a v0.1.0 blob written before lastAutoScanAt/autoRuleSync.
        let oldJSON = """
        {
          "autoScanEnabled": false,
          "skipPaths": ["~/work"],
          "notificationsEnabled": false
        }
        """.data(using: .utf8)!

        let settings = try decoder.decode(AppSettings.self, from: oldJSON)

        // Known values survive.
        XCTAssertFalse(settings.autoScanEnabled)
        XCTAssertFalse(settings.notificationsEnabled)
        XCTAssertEqual(settings.skipPaths, ["~/work"])
        // Missing fields fall back to defaults instead of throwing.
        XCTAssertEqual(settings.scanInterval, .minutes30)
        XCTAssertEqual(settings.triggerMode, .intervalAndFSEvents)
        XCTAssertEqual(settings.applyPolicy, .notifyConfirm)
        XCTAssertTrue(settings.autoRuleSync, "新字段缺省时应为默认 true")
        XCTAssertNil(settings.lastAutoScanAt)
        XCTAssertEqual(settings.dailyScanHour, 9, "缺省每日小时应为 09")
        XCTAssertEqual(settings.dailyScanMinute, 0, "缺省每日分钟应为 00")
        XCTAssertEqual(settings.uiMode, .system, "缺省 uiMode 应为跟随系统")
        // Missing rule package falls back to the non-empty bundled snapshot.
        XCTAssertFalse(settings.rulePackage.rules.isEmpty)
        XCTAssertFalse(settings.roots.isEmpty)
    }

    func testEmptyObjectDecodesToDefaults() throws {
        let settings = try decoder.decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertTrue(settings.autoScanEnabled)
        XCTAssertTrue(settings.launchAtLogin)
        XCTAssertTrue(settings.noReinclude)
        XCTAssertTrue(settings.autoRuleSync)
        XCTAssertFalse(settings.rulePackage.rules.isEmpty)
        XCTAssertEqual(settings.skipPaths, AppSettings.defaultSkipPaths)
    }

    func testCorruptSingleFieldDoesNotWipeWholeConfig() throws {
        // An enum raw value this build doesn't know → that field defaults,
        // everything else survives.
        let json = """
        {
          "autoScanEnabled": false,
          "scanInterval": "bogus-value"
        }
        """.data(using: .utf8)!

        let settings = try decoder.decode(AppSettings.self, from: json)
        XCTAssertFalse(settings.autoScanEnabled)
        XCTAssertEqual(settings.scanInterval, .minutes30)
    }

    func testCorruptUIModeFallsBackToSystem() throws {
        // Unknown raw value for the new enum → defaults to .system, other
        // fields survive.
        let json = """
        {
          "uiMode": "neon-green",
          "autoScanEnabled": false
        }
        """.data(using: .utf8)!

        let settings = try decoder.decode(AppSettings.self, from: json)
        XCTAssertEqual(settings.uiMode, .system)
        XCTAssertFalse(settings.autoScanEnabled)
    }

    func testRoundTripPreservesNewFields() throws {
        var settings = AppSettings()
        settings.autoScanEnabled = false
        settings.autoRuleSync = false
        settings.lastAutoScanAt = Date(timeIntervalSince1970: 1_700_000_000)
        settings.scanInterval = .hours6
        settings.dailyScanHour = 16
        settings.dailyScanMinute = 45
        settings.uiMode = .dark

        let data = try encoder.encode(settings)
        let decoded = try decoder.decode(AppSettings.self, from: data)

        XCTAssertEqual(decoded, settings)
        XCTAssertFalse(decoded.autoRuleSync)
        XCTAssertEqual(decoded.scanInterval, .hours6)
        XCTAssertEqual(decoded.dailyScanHour, 16)
        XCTAssertEqual(decoded.dailyScanMinute, 45)
        XCTAssertEqual(decoded.lastAutoScanAt, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(decoded.uiMode, .dark)
    }

    func testOutOfRangeDailyTimeFallsBackToDefault() throws {
        let json = """
        {
          "dailyScanHour": 25,
          "dailyScanMinute": -3,
          "autoScanEnabled": false
        }
        """.data(using: .utf8)!

        let settings = try decoder.decode(AppSettings.self, from: json)
        XCTAssertEqual(settings.dailyScanHour, 9)
        XCTAssertEqual(settings.dailyScanMinute, 0)
        XCTAssertFalse(settings.autoScanEnabled)

        var bad = AppSettings()
        bad.dailyScanHour = -1
        bad.dailyScanMinute = 60
        let migrated = SettingsStore.migrate(bad)
        XCTAssertEqual(migrated.dailyScanHour, 9)
        XCTAssertEqual(migrated.dailyScanMinute, 0)
    }

    func testMissingCustomRulesDefaultsToEmpty() throws {
        // Old configs written before customRules existed must decode cleanly.
        let oldJSON = """
        {
          "autoScanEnabled": false
        }
        """.data(using: .utf8)!

        let settings = try decoder.decode(AppSettings.self, from: oldJSON)
        XCTAssertTrue(settings.customRules.isEmpty)
        XCTAssertFalse(settings.autoScanEnabled)
    }

    func testRoundTripPreservesCustomRules() throws {
        var settings = AppSettings()
        settings.customRules = [
            RuleDefinition(
                id: "custom-abc",
                name: "My build cache",
                excludes: ["build-cache"],
                ifExists: ["my-sentinel.txt"],
                group: "我的规则",
                isEnabled: false
            )
        ]

        let data = try encoder.encode(settings)
        let decoded = try decoder.decode(AppSettings.self, from: data)

        XCTAssertEqual(decoded.customRules, settings.customRules)
        XCTAssertEqual(decoded.customRules.first?.excludes, ["build-cache"])
        XCTAssertEqual(decoded.customRules.first?.ifExists, ["my-sentinel.txt"])
        XCTAssertFalse(decoded.customRules.first?.isEnabled ?? true)
    }
}
