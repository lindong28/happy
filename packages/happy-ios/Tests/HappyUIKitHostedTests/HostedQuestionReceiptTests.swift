#if canImport(UIKit)
@testable import HappyCore
import HappyWire
@testable import HappyUI
import UIKit
import XCTest

@MainActor
final class HostedQuestionReceiptTests: XCTestCase {
    private func descendants(_ view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }

    private func until(_ condition: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition())
    }

    func testColdOpenDrawsOnlyTheCommandTheButtonsActuallyAuthorize() throws {
        LegacyFonts.registerBundledFonts()
        let history = try JSONValue.decode(Data(#"""
        {"role":"session","content":{"id":"old","time":100,"turn":"t","role":"agent",
          "ev":{"t":"tool-call-start","name":"CodexBash","call":"t:cmd","title":"Run command","description":"pwd",
                "args":{"command":"pwd","parsed_cmd":[{"cmd":"pwd"}]}}}}
        """#.utf8))
        let request = try JSONValue.decode(Data(#"""
        {"requests":{"fresh-id":{"tool":"CodexBash","toolUseId":"t:cmd","arguments":{"command":"ls"},"createdAt":200}}}
        """#.utf8))
        let old = try XCTUnwrap(ChatNormalizer.normalize(id: "old", localId: nil, createdAt: 100, raw: history))
        guard case .agent = old.body else { return XCTFail("Invalid command history") }
        let text = ChatRowText(environment: nil, words: .english)
        let frame = CGRect(x: 0, y: 0, width: 360, height: 560)
        for order in ["same batch", "history first", "request first"] {
            var reducer = ChatReducer()
            switch order {
            case "same batch": _ = reducer.reduce([old], agentState: request)
            case "history first":
                _ = reducer.reduce([old])
                _ = reducer.reduce([], agentState: request)
            default:
                _ = reducer.reduce([], agentState: request)
                _ = reducer.reduce([old])
            }
            XCTAssertEqual(reducer.messages.count, 1)
            guard case .toolCall(let row) = try XCTUnwrap(reducer.messages.first) else { return XCTFail(order) }
            let entry = try XCTUnwrap(ChatRowRenderer.codexBashView(row.tool, root: nil, text: text))
            let words = entry.piece.draw(frame).0.compactMap { item -> String? in
                if case .text(let layout, _) = item { return layout.string.string }
                return nil
            }.joined(separator: " ")
            XCTAssertTrue(words.contains("ls"), words)
            XCTAssertFalse(words.contains("pwd"), words)
            let permission = try XCTUnwrap(row.tool.permission)
            let footer = ChatRowRenderer.permissionFooter(permission, tool: row.tool, busy: nil, flavor: "codex", text: text)
            let taps = footer.draw(frame).1.compactMap { hit -> ChatPermissionTap? in
                if case .permission(let tap) = hit.action { return tap }
                return nil
            }
            XCTAssertEqual(Set(taps.map(\.permissionId)), ["fresh-id"])
            XCTAssertEqual(Set(taps.map { $0.reply.allow }), [true, false])
        }
    }

    func testCompletedWrittenFormDrawsTheRecordedAnswerOrClosureInTheOriginalChat() throws {
        LegacyFonts.registerBundledFonts()
        let written = JSONValue.object(["id": .string("scope"), "header": .string("Scope"), "question": .string("Which area?"), "options": .array([])])
        let choice = JSONValue.object(["id": .string("when"), "header": .string("When"), "question": .string("When?"),
                                        "options": .array([.object(["label": .string("Today")])])])
        let original = ToolCall(callId: "original", name: "request_user_input", state: .completed, input: .object([:]), createdAt: 1)
        let text = ChatRowText(environment: nil, words: .english)
        for fields in [[written], [written, choice]] {
            let body = JSONValue.object(["kind": .string("form"), "form": .object(["questions": .array(fields)])])
            let pending = JSONValue.object(["communications": .object(["original": body])])
            XCTAssertNil(ChatRows.questionForm(original, agentState: pending))
            XCTAssertTrue(try AgentCommunications.usesFallback(XCTUnwrap(AgentCommunications.pending(pending).first)))
            for cancelled in [true, false] {
                var done = try XCTUnwrap(body.objectValue)
                done["status"] = .string(cancelled ? "cancelled" : "answered")
                if !cancelled {
                    done["answers"] = .object(["scope": .object(["custom": .string("original scope")]),
                                               "when": .object(["options": .array([.string("Today")])])])
                }
                let state = JSONValue.object(["communications": .object(["original": body]),
                                              "completedCommunications": .object(["original": .object(done)])])
                XCTAssertTrue(AgentCommunications.pending(state).isEmpty)
                let form = try XCTUnwrap(ChatRows.questionForm(original, agentState: state))
                let entry = ChatRowRenderer.questionForm(ChatQuestionState(form: form), toolId: "original", text: text)
                let (items, hits) = entry.piece.draw(CGRect(x: 0, y: 0, width: 360, height: 580))
                let words = items.compactMap { item -> String? in
                    if case .text(let layout, _) = item { return layout.string.string }
                    return nil
                }.joined(separator: " ")
                XCTAssertTrue(hits.isEmpty)
                XCTAssertTrue(words.contains(cancelled ? text.words.questionClosed : text.words.answerReceived.uppercased()), words)
                XCTAssertEqual(words.contains("original scope"), !cancelled)
                XCTAssertEqual(words.contains("Today"), !cancelled && fields.count == 2)
            }
        }
    }

    func testRefusedAnswerAndUnconfirmedCancellationKeepTheFormUntilDismissed() async throws {
        LegacyFonts.registerBundledFonts()
        let scene = try await hostedActiveScene()
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }
        let question = AgentQuestion(id: "scope", header: "Scope", question: "Which area?", options: [])
        let pending = PendingAgentCommunication(id: "original", createdAt: 1, kind: .form([question]))
        for submitting in [true, false] {
            var answers: [JSONValue] = []
            var cancellations = 0
            let sheet = AgentQuestionSheetController(pending: pending, submit: {
                answers.append($0)
                throw SessionActions.DecisionFailure.refused
            }, cancel: {
                cancellations += 1
                throw SessionActionError.noAnswer
            })
            host.present(sheet, animated: false)
            try await until { sheet.view.window != nil }
            let views = descendants(sheet.view)
            let input = try XCTUnwrap(views.compactMap { $0 as? UITextView }.first)
            let close = try XCTUnwrap(views.compactMap { $0 as? UIButton }.first {
                $0.attributedTitle(for: .normal)?.string == Strings.Common.cancel
            })
            let send = try XCTUnwrap(views.compactMap { $0 as? UIControl }.first {
                $0.accessibilityLabel == Strings.AgentQuestion.submit
            })
            input.text = "the original scope"
            sheet.textViewDidChange(input)
            let action: UIControl = submitting ? send : close
            action.sendActions(for: .touchUpInside)
            try await until { close.attributedTitle(for: .normal)?.string == Strings.AgentQuestion.dismiss }
            let expected = submitting
                ? Strings.AgentQuestion.receiptError(SessionActions.DecisionFailure.refused)
                : Strings.AgentQuestion.receiptError(SessionActionError.failed("relay lost reply"))
            XCTAssertTrue(descendants(sheet.view).contains {
                !$0.isHidden && $0.isAccessibilityElement && $0.accessibilityLabel == expected
            })
            XCTAssertTrue(host.presentedViewController === sheet)
            XCTAssertEqual(input.text, "the original scope")
            XCTAssertTrue(input.isEditable)
            XCTAssertTrue(send.isEnabled)
            close.sendActions(for: .touchUpInside)
            try await until { host.presentedViewController == nil }
            XCTAssertEqual(answers.count, submitting ? 1 : 0)
            XCTAssertEqual(cancellations, submitting ? 0 : 1)
        }
    }
}
#endif
