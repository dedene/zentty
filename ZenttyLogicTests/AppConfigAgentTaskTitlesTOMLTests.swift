import XCTest
@testable import Zentty

final class AppConfigAgentTaskTitlesTOMLTests: XCTestCase {

    func test_agent_task_titles_default_off_when_section_missing() {
        let decoded = AppConfigTOML.decode("""
            [agent_lists]
            always_show_task_lists = true
            """)

        XCTAssertEqual(decoded?.agentTaskTitles, .default)
        XCTAssertEqual(decoded?.agentTaskTitles.enabled, false)
    }

    func test_agent_task_titles_round_trip() {
        var config = AppConfig.default
        config.agentTaskTitles.enabled = true

        let encoded = AppConfigTOML.encode(config)
        let decoded = AppConfigTOML.decode(encoded)

        XCTAssertTrue(encoded.contains("[agent_task_titles]\nenabled = true"))
        XCTAssertEqual(decoded?.agentTaskTitles.enabled, true)
    }

    func test_agent_task_titles_rejects_non_bool_value() {
        XCTAssertNil(AppConfigTOML.decode("""
            [agent_task_titles]
            enabled = "yes"
            """))
    }
}
