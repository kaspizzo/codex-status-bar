import Testing
@testable import CodexBarCore

@Suite
struct CodexBarMenuLayoutTests {
    @Test
    func appearanceIncludesAllDisplaySettings() {
        #expect(CodexBarMenuLayout.appearanceMenuTitles == [
            "Group chats by project",
            "Show Recent chats",
            "Show timer",
            "Show 5-hour usage",
            "Show weekly usage",
            "Show usage resets",
            "Color",
            "Animation",
        ])
    }
}
