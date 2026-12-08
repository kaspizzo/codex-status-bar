import Testing
@testable import CodexBarCore

@Suite
struct CodexBarMenuLayoutTests {
    @Test
    func appearanceIncludesAllDisplaySettings() {
        #expect(CodexBarMenuLayout.appearanceMenuTitles == [
            "Group chats by project",
            "Show timer",
            "Show 5-hour usage",
            "Show weekly usage",
            "Color",
            "Animation",
        ])
    }
}
