import XCTest
@testable import LiveCore

final class DisplayRedactorTests: XCTestCase {
    private func activity(_ body: String, output: String = "", kind: ActivityKind = .terminal) -> Activity {
        var activity = Activity(id: "task", session: "session", group: "group", kind: kind,
                                title: String(body.prefix(100)), detail: "/example/workspace", body: body,
                                context: ActivityContext(threadID: "session", conversationTitle: "测试任务"))
        activity.output = output
        return activity
    }

    private func batch(_ activity: Activity, completed: Bool = false, names: [String: String]? = nil) -> ActivityBatch {
        let completion = ActivityCompletion(activity: activity, outcome: .completed, finishedAt: Date())
        return ActivityBatch(active: completed ? [] : [activity], completed: completed ? [completion] : [],
                             recentHistory: completed ? [completion] : [], conversationNames: names, turns: [], endedTurns: [])
    }

    func testCredentialsAreMaskedBeforeCommandTitleAndOutputAreDisplayed() {
        let body = #"""
        export DB_PASSWORD='demo password 71' API_KEY="example-api-83"
        curl -H 'Authorization: Bearer example-bearer-92' -u 'demo-user:example-basic-25' https://demo-user:example-url-88@example.invalid
        ssh -i '/example/private-demo.pem' example.invalid
        sshpass -p 'example-ssh-92' ssh example.invalid
        mysql -pexample-db-63 --host=localhost
        """#
        let output = #"""
        password: demo password 71
        {"clientSecret":"example-client-93","access_token":"example-access-85","password":"123456"}
        example-api-83
        """#
        var redactor = DisplayRedactor()
        let original = activity(body, output: output)
        let displayed = redactor.redact(batch(original)).active[0]
        let strings = displayed.title + "\n" + displayed.body + "\n" + displayed.output
        for secret in ["demo password 71", "example-api-83", "example-bearer-92", "example-basic-25", "example-url-88", "/example/private-demo.pem", "example-ssh-92", "example-db-63", "example-client-93", "example-access-85", "123456"] {
            XCTAssertFalse(strings.contains(secret), "Sensitive fixture value remained visible")
        }
        XCTAssertTrue(displayed.body.contains("DB_PASSWORD='********'"))
        XCTAssertTrue(displayed.body.contains("API_KEY=\"********\""))
        XCTAssertTrue(displayed.body.contains("demo-user:********@example.invalid"))
        XCTAssertTrue(displayed.body.contains("ssh -i '********'"))
        XCTAssertTrue(displayed.output.contains("\"clientSecret\":\"********\""))
        XCTAssertTrue(original.body.contains("example-api-83"))
    }

    func testPrivateKeysTokensAndEscapedAssignmentsAreMasked() {
        let source = #"""
        let apiKey: String = "example-literal-002"
        let command = "{\"password\":\"example-escaped-003\"}"
        password = """
        example-multiline-004
        example-multiline-005
        """
        -----BEGIN OPENSSH PRIVATE KEY-----
        example-private-key-line-006
        example-private-key-line-007
        -----END OPENSSH PRIVATE KEY-----
        ghp_examplefixture008
        sk-proj-examplefixture009
        eyJexample010.eyJexample011.example012
        """#
        // Use a distinct raw multiline delimiter in the fixture for a literal triple-quoted value.
        var redactor = DisplayRedactor()
        let displayed = redactor.redact(batch(activity(source, kind: .file))).active[0].body
        for secret in ["example-literal-002", "example-escaped-003", "example-multiline-004", "example-multiline-005", "example-private-key-line-006", "example-private-key-line-007", "ghp_examplefixture008", "sk-proj-examplefixture009", "eyJexample010.eyJexample011.example012"] {
            XCTAssertFalse(displayed.contains(secret), "Sensitive fixture value remained visible")
        }
        XCTAssertTrue(displayed.contains("-----BEGIN OPENSSH PRIVATE KEY-----"))
        XCTAssertTrue(displayed.contains("-----END OPENSSH PRIVATE KEY-----"))
        XCTAssertEqual(displayed.split(separator: "\n", omittingEmptySubsequences: false).count,
                       source.split(separator: "\n", omittingEmptySubsequences: false).count)
    }

    func testRepeatedValuesAndHistoryAreRedactedWithoutChangingSource() {
        var redactor = DisplayRedactor()
        let first = activity("export SERVICE_TOKEN=example-repeat-002")
        _ = redactor.redact(batch(first))
        var second = activity("printf example-repeat-002", output: "example-repeat-002")
        second.context.conversationTitle = "token: example-repeat-002"
        let safe = redactor.redact(batch(second, completed: true, names: ["session": "token: example-repeat-002"]))
        for completion in safe.completed + safe.recentHistory {
            XCTAssertFalse(completion.activity.body.contains("example-repeat-002"))
            XCTAssertEqual(completion.activity.output, "********")
            XCTAssertFalse(completion.activity.title.contains("example-repeat-002"))
            XCTAssertFalse(completion.activity.context.windowName.contains("example-repeat-002"))
        }
        XCTAssertEqual(safe.conversationNames?["session"], "token: ********")
        XCTAssertEqual(second.output, "example-repeat-002")
    }

    func testCredentialCollectionsAndHeadersAreMasked() {
        let source = #"""
        {"api_keys":["fixture-collection-1", "fixture-collection-2"]}
        Set-Cookie: session=fixture-cookie-1; auth=fixture-cookie-2
        Authorization: Digest response=fixture-digest-3, nonce=fixture-digest-4
        SSHPASS=fixture-sshpass-5 sshpass -e ssh example.invalid
        HashIDSalt="fixture-salt-6" OTP=193827
        """#
        var redactor = DisplayRedactor()
        let masked = redactor.redact(batch(activity(source))).active[0].body
        for secret in ["fixture-collection-1", "fixture-collection-2", "fixture-cookie-1", "fixture-cookie-2", "fixture-digest-3", "fixture-digest-4", "fixture-sshpass-5", "fixture-salt-6", "193827"] {
            XCTAssertFalse(masked.contains(secret), "Sensitive fixture value remained visible")
        }
        XCTAssertTrue(masked.contains("\"api_keys\":[********]"))
        XCTAssertTrue(masked.contains("Set-Cookie: ********"))
    }

    func testIncompleteQuotedValueIsMaskedBeforeLiveOutputCanRevealIt() {
        var redactor = DisplayRedactor()
        let partial = activity("echo", output: "password=\"example-partial")
        let first = redactor.redact(batch(partial)).active[0].output
        XCTAssertEqual(first, "password=\"********")
        let complete = activity("echo", output: "password=\"example-partial-extended\"\nready")
        let second = redactor.redact(batch(complete)).active[0].output
        XCTAssertEqual(second, "password=\"********\"\nready")
    }
}
