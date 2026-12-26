import XCTest
@testable import ServerMonitor

final class ServerFormValidatorTests: XCTestCase {
    func testValidManagedKeyFormDefaultsPortTo22() {
        let result = ServerFormValidator.validate(
            name: "",
            host: "192.168.1.20",
            portText: "",
            username: "root",
            usesPassword: false,
            password: "",
            isEditingExistingPassword: false
        )
        XCTAssertEqual(result, .success(22))
    }

    func testRejectsEmptyHostOrInvalidPort() {
        let emptyHost = ServerFormValidator.validate(
            name: "Prod",
            host: "   ",
            portText: "22",
            username: "ubuntu",
            usesPassword: false,
            password: "",
            isEditingExistingPassword: false
        )
        if case .success = emptyHost { XCTFail("Expected failure for empty host") }

        let badPort = ServerFormValidator.validate(
            name: "Prod",
            host: "10.0.0.1",
            portText: "70000",
            username: "ubuntu",
            usesPassword: false,
            password: "",
            isEditingExistingPassword: false
        )
        if case .success = badPort { XCTFail("Expected failure for out-of-range port") }
    }

    func testPasswordAuthRulesForNewVsExistingServer() {
        let missingOnNew = ServerFormValidator.validate(
            name: "Web",
            host: "10.0.0.2",
            portText: "2222",
            username: "admin",
            usesPassword: true,
            password: "",
            isEditingExistingPassword: false
        )
        if case .success = missingOnNew { XCTFail("Expected failure when password missing on new server") }

        let blankPreservesOnEdit = ServerFormValidator.validate(
            name: "Web",
            host: "10.0.0.2",
            portText: "2222",
            username: "admin",
            usesPassword: true,
            password: "",
            isEditingExistingPassword: true
        )
        XCTAssertEqual(blankPreservesOnEdit, .success(2222))
    }
}
