import Foundation
import Testing
@testable import NativeUIReview

/// Photos in chats are files next to the conversation JSON.
@MainActor
struct ConversationImageTests {
    private let directory: URL
    private var url: URL { directory.appendingPathComponent("conversations.json") }
    private let photo = ChatMessage(role: .user, content: "What is this?",
                                    imageThumbnails: [.init(data: Data([1, 2])), .init(data: Data([3]), caption: "Back")])
    private let picture = ChatMessage(role: .assistant, content: "Here it is", imageThumbnailData: Data([9]))

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private var files: [String] {
        (FileManager.default.enumerator(atPath: directory.appendingPathComponent("Images").path)?.allObjects as? [String] ?? [])
            .filter { $0.contains("/") }
    }

    @Test func photosAndMadeImagesSurviveReopening() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConversationStore(fileURL: url)
        let id = UUID()
        store.saveConversation(id: id, messages: [photo, picture])
        store.flush()
        let json = try String(contentsOf: url, encoding: .utf8)
        #expect(!json.contains(Data([1, 2]).base64EncodedString()))

        let reopened = ConversationStore(fileURL: url)
        let messages = reopened.messages(for: id)
        #expect(messages[0].imageThumbnails == photo.imageThumbnails)
        #expect(messages[0].imageThumbnailData == Data([1, 2]))
        // Shown with the reply, but never sent to the model as a user's photo.
        #expect(messages[1].imageThumbnailData == Data([9]))
        #expect(messages[1].imageThumbnails.isEmpty)

        // Continuing the restored chat keeps its pictures.
        reopened.saveConversation(id: id, messages: messages + [ChatMessage(role: .user, content: "And now?")])
        reopened.flush()
        #expect(ConversationStore(fileURL: url).messages(for: id)[0].imageThumbnails == photo.imageThumbnails)
    }

    @Test func picturesGoWithTheirMessageTheirChatAndAWipe() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConversationStore(fileURL: url)
        let first = UUID(), second = UUID()
        store.saveConversation(id: first, messages: [photo, picture])
        store.saveConversation(id: second, messages: [photo])
        #expect(files.count == 5)
        store.update(id: first, messages: [picture])
        #expect(files.count == 3)
        store.delete(id: first)
        #expect(files.count == 2)
        #expect(store.messages(for: second)[0].imageThumbnails == photo.imageThumbnails)
        store.clearAllForWipe()
        #expect(files.isEmpty)
    }

    @Test func aMissingFileLeavesTheMessageReadable() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConversationStore(fileURL: url)
        let id = UUID()
        store.saveConversation(id: id, messages: [photo])
        try FileManager.default.removeItem(at: directory.appendingPathComponent("Images"))
        #expect(store.messages(for: id).first?.content == "What is this?")
        #expect(store.messages(for: id).first?.hasAttachedImages == false)
    }

    @Test func leftoverFoldersGoAtLaunchUnlessChatsWereSetAside() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConversationStore(fileURL: url)
        store.saveConversation(id: UUID(), messages: [photo])
        store.flush()
        let leftover = directory.appendingPathComponent("Images/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: true)
        let setAside = directory.appendingPathComponent("\(ConversationStore.unreadableCopyPrefix)x.json")
        try Data().write(to: setAside)
        _ = ConversationStore(fileURL: url)
        #expect(FileManager.default.fileExists(atPath: leftover.path))
        try FileManager.default.removeItem(at: setAside)
        _ = ConversationStore(fileURL: url)
        #expect(!FileManager.default.fileExists(atPath: leftover.path))
        #expect(files.count == 2)
    }

    @Test func onlyNewMessagesCountAsActivity() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConversationStore(fileURL: url)
        let id = UUID()
        store.saveConversation(id: id, messages: [photo])
        let date = try #require(store.conversations.first?.updatedAt)
        store.setPinned(true, for: id)
        store.setTitle("Photo", for: id)
        store.setMCPServerIDs([UUID()], for: id)
        store.saveConversation(id: id, messages: store.messages(for: id))
        #expect(store.conversations.first?.updatedAt == date)
        store.saveConversation(id: id, messages: [photo, picture])
        #expect(try #require(store.conversations.first?.updatedAt) > date)
    }

    @Test func aBackupBringsChatsAndPicturesToAnotherDevice() async throws {
        let other = directory.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConversationStore(fileURL: url)
        let id = UUID()
        var hidden = picture
        hidden.modelContent = "only the model sees this"
        store.saveConversation(id: id, messages: [ChatMessage(role: .system, content: "secret"), photo, hidden])
        store.saveConversation(id: UUID(), messages: [ChatMessage(role: .user, content: "Second")])
        let file = try await store.backup(store.conversations)
        defer { try? FileManager.default.removeItem(at: file) }

        let target = ConversationStore(fileURL: other.appendingPathComponent("conversations.json"))
        let first = try await target.importBackup(from: file)
        #expect(first.added == 2 && first.existing == 0)
        target.flush()
        let restored = ConversationStore(fileURL: other.appendingPathComponent("conversations.json")).messages(for: id)
        #expect(restored.map(\.content) == ["What is this?", "Here it is"])
        #expect(restored[0].imageThumbnails == photo.imageThumbnails)
        #expect(restored[1].imageThumbnailData == Data([9]) && restored[1].modelContent == nil)
        // The pictures stay files, and a second import changes nothing.
        #expect(target.conversations.allSatisfy { $0.messages.allSatisfy { ($0.images ?? []).allSatisfy { $0.data == nil } } })
        let again = try await target.importBackup(from: file)
        #expect(again.added == 0 && again.existing == 2)
    }

    @Test func anOldSingleChatExportStillImportsAndOtherFilesAreRefused() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var chat = StoredConversation(title: "Old export")
        chat.messages = [StoredMessage(ChatMessage(role: .user, content: "Hello"))]
        chat.assistantModelID = "api:someone-elses-provider"
        let file = directory.appendingPathComponent("chat.json")
        try encoder.encode(chat).write(to: file)
        let store = ConversationStore(fileURL: url)
        #expect(try await store.importBackup(from: file).added == 1)
        #expect(store.conversations.first?.title == "Old export")
        #expect(store.conversations.first?.assistantModelID == nil)
        for junk in ["[]", "[{\"a\":1}]", "{\"a\":1}", "not json"] {
            try Data(junk.utf8).write(to: file)
            await #expect(throws: (any Error).self) { try await store.importBackup(from: file) }
        }
        #expect(store.conversations.count == 1)
    }
}
