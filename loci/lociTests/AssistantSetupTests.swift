import LociConnectProto
import Testing

@testable import loci

struct AssistantSetupTests {
  private static let url = "https://api.lociai.fyi/mcp"
  private static let message =
    "Create a custom connector named Loci. It is a remote MCP server using streamable HTTP at https://api.lociai.fyi/mcp. "
    + "It needs the header \"Authorization: Bearer <key>\". " + "Ask me for the key through your secure credential prompt, not in this chat. "
    + "Then list its tools to check that it works."

  private func instructions(prompt: String) -> Loci_Apikey_SetupInstructions {
    var instructions = Loci_Apikey_SetupInstructions()
    instructions.clientKind = "other"
    instructions.endpoint = Self.url
    instructions.prompt = prompt
    return instructions
  }

  @Test func theServersMessageIsShownAndShared() throws {
    let setup = try #require(AssistantSetup(instructions: instructions(prompt: Self.message)))
    #expect(setup.message == Self.message)
    #expect(setup.shareText == Self.message)
    #expect(setup.message.contains(Self.url))
    #expect(setup.message.contains("Loci"))
    #expect(setup.message.contains("secure credential prompt"))
  }

  /// The share sheet sends the message only, never a key.
  @Test func theSharedTextCarriesNoKey() throws {
    let setup = try #require(AssistantSetup(instructions: instructions(prompt: Self.message)))
    #expect(!setup.shareText.contains("loci_sk_"))
    #expect(!setup.shareText.contains("PASTE_YOUR_KEY_HERE"))
  }

  @Test(arguments: [
    "", "   \n", "Add Loci. Header: Authorization: Bearer loci_sk_abc123",
    "Add Loci. Header: Authorization: Bearer PASTE_YOUR_KEY_HERE__create_one_below",
  ]) func noUsableMessageMeansNoCard(prompt: String) { #expect(AssistantSetup(instructions: instructions(prompt: prompt)) == nil) }

  /// "muse" is only a setup to show; the key is made as "other", which the
  /// create Picker offers and the server stores.
  @MainActor @Test func theKindsLineUpWithTheServer() {
    #expect(AssistantSetup.setupKind == "muse")
    #expect(AssistantSetup.keyKind == "other")
    #expect(!McpKeysSection.clientKinds.contains { $0.value == AssistantSetup.setupKind })
    #expect(McpKeysSection.clientKinds.contains { $0.value == AssistantSetup.keyKind })
  }
}

/// Which blocks the key-shown-once screen offers: a key made from "Connect
/// your AI assistant" never gets the setup, whose every block inlines the key.
struct IssuedKeyExtrasTests {
  private static let message =
    "Create a custom connector named Loci. It is a remote MCP server using streamable HTTP at https://api.lociai.fyi/mcp. "
    + "It needs the header \"Authorization: Bearer <key>\". Ask me for the key through your secure credential prompt, not in this chat."

  private func assistant() throws -> AssistantSetup {
    var instructions = Loci_Apikey_SetupInstructions()
    instructions.prompt = Self.message
    return try #require(AssistantSetup(instructions: instructions))
  }

  @Test func anAssistantKeyGetsTheMessageAndNoSetup() throws {
    let assistant = try assistant()
    let extras = IssuedKeyExtras(assistant: assistant, createdKind: AssistantSetup.keyKind, hasSetup: true)
    #expect(extras == .assistant(message: Self.message))
    #expect(extras != .setup)
    if case .assistant(let message) = extras { #expect(!message.contains("loci_sk_")) }
  }

  @Test func anOrdinaryKeyKeepsItsSetup() {
    #expect(IssuedKeyExtras(assistant: nil, createdKind: "other", hasSetup: true) == .setup)
    #expect(IssuedKeyExtras(assistant: nil, createdKind: "claude_code", hasSetup: true) == .setup)
    #expect(IssuedKeyExtras(assistant: nil, createdKind: "codex", hasSetup: false) == .empty)
  }

  /// Opened from the assistant block but switched to another agent in the
  /// sheet: an ordinary key for that agent, with its setup.
  @Test func choosingAnotherAgentInTheSheetMakesAnOrdinaryKey() throws {
    #expect(IssuedKeyExtras(assistant: try assistant(), createdKind: "claude_code", hasSetup: true) == .setup)
  }
}
