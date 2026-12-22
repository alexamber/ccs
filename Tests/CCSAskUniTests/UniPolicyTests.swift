import XCTest
@testable import CCSAskUni

final class UniPolicyTests: XCTestCase {
    private func plan(_ question: String) -> UniPlan {
        UniPlan(Draft(question: question, context: "Search the web, post on Slack and investigate Jira"),
                thread: nil, preferences: UniPreferences())
    }

    func testEditingAppContentGetsLowEffortWithoutTriggeringResearch() {
        for question in ["Fix typos in this Jira ticket", "Translate this release report", "Proofread before I send",
                         "Polish the deployment plan", "Check spelling in the GitHub issue", "Rewrite the official docs",
                         "Fix the wording of this Slack post", "Check for typos", "Make this more concise"] {
            let result = plan(question)
            XCTAssertEqual(result.retention, .saved, question)
            XCTAssertEqual(result.effort, .low, question)
            XCTAssertFalse(result.web, question)
            XCTAssertFalse(result.research, question)
        }
    }

    func testMixedInstructionsAndSubstantialFollowUpsAreSaved() {
        for question in ["Check Jira and draft a reply", "Verify this before rephrasing",
                         "Fix typos and create a ticket", "Analyze this in English", "Check Jira then rewrite it",
                         "Compare this with the rollout plan", "Rewrite this as HTML"] {
            XCTAssertEqual(plan(question).retention, .saved, question)
        }
        XCTAssertTrue(plan("Check Jira then rewrite it").research)
        XCTAssertTrue(plan("Search the web and rewrite it").web)
        XCTAssertFalse(plan("Check official docs, no web").web)
    }

    func testPerTurnControlsTakePrecedence() {
        var defaults = UniPreferences()
        defaults.effort = .low
        defaults.web = .on
        let draft = Draft(question: "Investigate the latest version", webChoice: .off, effort: .max, retention: .temporary)
        let result = UniPlan(draft, thread: nil, preferences: defaults)
        XCTAssertFalse(result.web)
        XCTAssertEqual(result.effort, .max)
        XCTAssertEqual(result.retention, .temporary)
        XCTAssertEqual(plan("Find the root cause").effort, .xhigh)
        XCTAssertEqual(plan("Analyze with maximum effort").effort, .max)

        let offline = Draft(question: "Investigate this, selection only")
        XCTAssertFalse(UniPlan(offline, thread: nil, preferences: defaults).web)
        XCTAssertFalse(UniPlan(offline, thread: nil, preferences: defaults).research)
    }

    func testTyposPhrasingAndMultilingualEditsStayLowEffort() {
        for question in ["Fix grammer", "Proforead this Jira ticket", "Transalte to Polish",
                         "Can you tighten this paragraph?", "Make it sound less robotic",
                         "Исправь опечатки в Jira", "Переклади українською", "Popraw literówki w tym zgłoszeniu"] {
            let result = plan(question)
            XCTAssertEqual(result.retention, .saved, question)
            XCTAssertEqual(result.effort, .low, question)
            XCTAssertFalse(result.web, question)
            XCTAssertFalse(result.research, question)
        }
    }

    func testInferenceDoesNotGrantResearchOrMistakeDraftingForEditing() {
        let quick = Conversation(kind: .quick)
        func follow(_ question: String) -> UniPlan {
            UniPlan(Draft(question: question), thread: quick, preferences: UniPreferences())
        }
        XCTAssertEqual(follow("A bit softer please").retention, .saved)
        XCTAssertEqual(follow("Короче").retention, .saved)
        XCTAssertEqual(follow("Krócej").retention, .saved)
        for question in ["Why is this still blocked?", "What caused the outage?", "Investiagte this",
                         "Fix typos and investiagte this", "Fix typos and investiagte this Jira ticket"] {
            let result = follow(question)
            XCTAssertEqual(result.retention, .saved, question)
            XCTAssertEqual(result.effort, .high, question)
            XCTAssertFalse(result.web, question)
            XCTAssertFalse(result.research, question)
        }
        XCTAssertEqual(follow("Draft a concise reply").retention, .saved)
        XCTAssertEqual(follow("Make a concise report").retention, .saved)
        XCTAssertEqual(follow("Fix the login").retention, .saved)
        XCTAssertEqual(follow("Write a formal email").retention, .saved)
        XCTAssertEqual(follow("Compare the deployment plan").retention, .saved)
        XCTAssertEqual(follow("Change the types in this struct").retention, .saved)
        XCTAssertEqual(InstructionIntent.predict(String(repeating: "text ", count: 300), followUp: true), .uncertain)
    }

    func testDirectMultilingualInstructionsHonorSelectionOnlyAndHistoryOverrides() {
        for question in ["Проверь в Jira и переведи", "Перевір у Jira", "Sprawdź w Jira"] {
            XCTAssertTrue(plan(question).research, question)
            XCTAssertEqual(plan(question).retention, .saved, question)
        }
        XCTAssertFalse(plan("Проанализируй только выделенное").research)
        XCTAssertFalse(plan("Проверь в Jira без поиска").research)
        var preferences = UniPreferences()
        preferences.autoPromote = false
        let quick = Conversation(kind: .quick)
        var draft = Draft(question: "Why did this crash?", effort: .low)
        XCTAssertEqual(UniPlan(draft, thread: quick, preferences: preferences).retention, .quick)
        draft.retention = .saved
        let override = UniPlan(draft, thread: quick, preferences: preferences)
        XCTAssertEqual(override.retention, .saved)
        XCTAssertEqual(override.effort, .low)
        draft.retention = .quick
        preferences.autoPromote = true
        XCTAssertEqual(UniPlan(draft, thread: quick, preferences: preferences).retention, .quick)
    }
}
