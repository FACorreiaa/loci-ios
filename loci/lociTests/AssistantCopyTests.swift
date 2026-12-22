import Foundation
import Testing

@testable import loci

struct AssistantCopyTests {
  /// App Store copy: the Settings row and its screen name no assistant.
  @Test func namesNoAssistant() {
    let copy = [AssistantCopy.label, AssistantCopy.subtitle, AssistantCopy.title]
    for line in copy {
      for name in ["Claude", "ChatGPT", "Gemini", "Muse", "Codex"] {
        #expect(!line.contains(name), "\(line) names \(name)")
      }
    }
  }

  /// A rename to another product name touches none of these.
  @Test func namesNoProduct() {
    for line in [AssistantCopy.label, AssistantCopy.subtitle, AssistantCopy.title] + AssistantCopy.examples {
      #expect(!line.contains("Lugarly") && !line.contains("Loci"))
    }
  }

  @Test func twoOrThreeExamples() {
    #expect((2...3).contains(AssistantCopy.examples.count))
  }

  @Test func guideIsThePublicMcpPage() {
    #expect(AppConfig.mcpGuideURL.absoluteString == "https://lociai.fyi/mcp?from=app")
  }
}
