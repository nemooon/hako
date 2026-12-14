import XCTest
@testable import Hako

final class ProfileWindowTests: XCTestCase {
    func testCanCreate() {
        XCTAssertTrue(ProfileForm.canCreate(name: "new", resources: .colimaDefault, existing: ["default"]))
        XCTAssertFalse(ProfileForm.canCreate(name: "k8s", resources: .colimaDefault, existing: ["default", "k8s"]))
        XCTAssertFalse(ProfileForm.canCreate(name: "", resources: .colimaDefault, existing: []))
        XCTAssertFalse(ProfileForm.canCreate(name: "K8S", resources: .colimaDefault, existing: ["default", "k8s"]))
        XCTAssertFalse(ProfileForm.canCreate(name: "colima-k8s", resources: .colimaDefault, existing: ["default", "k8s"]))
        XCTAssertFalse(ProfileForm.canCreate(name: "new", resources: ProfileResources(cpus: 0, memoryGiB: 2, diskGiB: 100), existing: []))
    }

    func testCanUpdate() {
        var p = ColimaProfile(name: "work", running: true)
        p.cpus = 2; p.memoryGiB = 4; p.diskGiB = 60
        XCTAssertFalse(ProfileForm.canUpdate(p, to: ProfileResources(cpus: 2, memoryGiB: 4, diskGiB: 60))) // 変わっていない
        XCTAssertTrue(ProfileForm.canUpdate(p, to: ProfileResources(cpus: 4, memoryGiB: 4, diskGiB: 60)))
        XCTAssertFalse(ProfileForm.canUpdate(p, to: ProfileResources(cpus: 2, memoryGiB: 4, diskGiB: 50)))  // 縮小
        XCTAssertFalse(ProfileForm.canUpdate(ColimaProfile(name: "x", running: false),
                                             to: ProfileResources(cpus: 4, memoryGiB: 4, diskGiB: 60)))   // 値が取れていない
    }

    func testCanDelete() {
        XCTAssertFalse(ProfileForm.canDelete(ColimaProfile(name: "default", running: false)))
        XCTAssertTrue(ProfileForm.canDelete(ColimaProfile(name: "work", running: true)))
    }
}
