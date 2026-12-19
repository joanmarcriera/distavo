import XCTest
@testable import DistavoCore

/// What opens at launch (docs/app-tour.md, "At launch"). Pinned after the owner reported the Settings window opening
/// beside What's New after an update: for an existing user nothing but the what's-new window may open.
final class LaunchPlannerTests: XCTestCase {

    private func windows(onboarded: Bool, journeyShown: Bool = false, testHome: Bool = false,
                         current: String? = "1.25.0", lastSeen: String? = "1.24.0",
                         edition: TourEdition = .direct, testLastSeen: String? = nil) -> [LaunchWindow] {
        LaunchPlanner.windows(didOnboard: onboarded, journeyShown: journeyShown, inTestHome: testHome,
                              current: current, lastSeen: lastSeen, showAfterUpdates: true, edition: edition,
                              testLastSeen: testLastSeen)
    }

    func testAnExistingUserWithANewVersionGetsOnlyWhatsNew() {
        for e in TourEdition.allCases {
            XCTAssertEqual(windows(onboarded: true, edition: e), [.whatsNew], "\(e)")
            // whatever the journey flag says: an existing user never gets the journey or Settings by themselves
            XCTAssertEqual(windows(onboarded: true, journeyShown: true, edition: e), [.whatsNew], "\(e)")
            XCTAssertEqual(windows(onboarded: true, journeyShown: false, edition: e), [.whatsNew], "\(e)")
        }
    }

    func testAnExistingUserOnTheSameOrANewerVersionGetsNothing() {
        XCTAssertEqual(windows(onboarded: true, lastSeen: "1.25.0"), [])
        XCTAssertEqual(windows(onboarded: true, lastSeen: "1.26.0"), [])
    }

    func testAnExistingUserNeverGetsSettingsAtLaunchInAnySituation() {
        for lastSeen in [nil, "1.0.0", "1.24.0", "1.25.0", "garbage"] {
            for current in [nil, "1.25.0", "garbage", "2.0.0"] {
                for shown in [true, false] {
                    for tests in [true, false] {
                        let w = windows(onboarded: true, journeyShown: shown, testHome: tests, current: current, lastSeen: lastSeen)
                        XCTAssertFalse(w.contains(.settings) || w.contains(.journey) || w.contains(.fullTour), "\(String(describing: lastSeen)) \(String(describing: current))")
                    }
                }
            }
        }
    }

    func testANewUserGetsTheJourneyThenTheFullTour() {
        XCTAssertEqual(windows(onboarded: false, lastSeen: nil), [.journey, .fullTour])
    }

    func testANewUserWhoAlreadySawTheJourneyGetsSettingsThenTheFullTour() {
        XCTAssertEqual(windows(onboarded: false, journeyShown: true, lastSeen: nil), [.settings, .fullTour])
    }

    func testANewUserInATestHomeGetsSettingsOnlyUnlessTheTestAsksForATourDecision() {
        // The journey is never shown there, and the tour decision runs only under DISTAVO_TEST_TOUR_LAST_SEEN.
        XCTAssertEqual(windows(onboarded: false, testHome: true, lastSeen: nil), [.settings])
        XCTAssertEqual(windows(onboarded: false, testHome: true, lastSeen: nil, testLastSeen: "none"), [.settings, .whatsNew])
        XCTAssertEqual(windows(onboarded: false, testHome: true, lastSeen: nil, testLastSeen: "1.25.0"), [.settings])
    }

    func testInATestHomeTheForcedLastSeenReplacesTheStoredOneAndNeverMakesAFullTour() {
        XCTAssertEqual(windows(onboarded: true, testHome: true, lastSeen: "1.25.0", testLastSeen: "1.24.0"), [.whatsNew])
        XCTAssertEqual(windows(onboarded: true, testHome: true, lastSeen: "1.24.0", testLastSeen: "1.25.0"), [])
        XCTAssertEqual(windows(onboarded: true, testHome: true, lastSeen: "1.24.0"), [], "not asked for = nothing opens")
        for forced in [nil, "none", "1.0.0", "1.24.0", "1.25.0", "garbage"] {
            for onboarded in [true, false] {
                XCTAssertFalse(windows(onboarded: onboarded, testHome: true, lastSeen: nil, testLastSeen: forced).contains(.fullTour))
                XCTAssertFalse(windows(onboarded: onboarded, testHome: true, lastSeen: nil, testLastSeen: forced).contains(.journey))
            }
        }
    }

    func testThePlanCarriesTheSameTourTheWindowsNameSoTheAppNeedsNoSecondDecision() {
        for onboarded in [true, false] {
            for testHome in [true, false] {
                for forced in [nil, "none", "1.24.0"] as [String?] {
                    let plan = LaunchPlanner.plan(didOnboard: onboarded, journeyShown: false, inTestHome: testHome, current: "1.25.0",
                                                  lastSeen: "1.24.0", showAfterUpdates: true, edition: .direct, testLastSeen: forced)
                    switch plan.tour {
                    case .full: XCTAssertTrue(plan.windows.contains(.fullTour) && !plan.windows.contains(.whatsNew))
                    case .whatsNew: XCTAssertTrue(plan.windows.contains(.whatsNew) && !plan.windows.contains(.fullTour))
                    case .nothing: XCTAssertFalse(plan.windows.contains(.whatsNew) || plan.windows.contains(.fullTour))
                    }
                }
            }
        }
    }

    func testTheOptOutSuppressesOnlyTheAutomaticWhatsNew() {
        XCTAssertEqual(LaunchPlanner.windows(didOnboard: true, journeyShown: false, inTestHome: false, current: "1.25.0",
                                             lastSeen: "1.24.0", showAfterUpdates: false, edition: .direct), [])
        XCTAssertEqual(LaunchPlanner.windows(didOnboard: false, journeyShown: false, inTestHome: false, current: "1.25.0",
                                             lastSeen: nil, showAfterUpdates: false, edition: .direct), [.journey, .fullTour])
    }

    func testTheFirstRunSplitMatchesWhatTheAppDoes() {
        XCTAssertEqual(LaunchPlanner.firstRun(journeyShown: false, inTestHome: false), .journeyThenTour)
        XCTAssertEqual(LaunchPlanner.firstRun(journeyShown: true, inTestHome: false), .settingsThenTour)
        XCTAssertEqual(LaunchPlanner.firstRun(journeyShown: false, inTestHome: true), .settingsThenTour)
    }
}
