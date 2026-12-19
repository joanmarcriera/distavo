import Foundation

// What opens at launch (spec: docs/app-tour.md, "At launch"; `LaunchPlannerTests`). Pure, and the ONLY place that decides
// it: `WatcherController.runAfterLaunch` and the launch tour decision act on `LaunchPlanner.plan` and compute nothing of
// their own, so the tests cover what the app does:
//  * an existing user (`didOnboard`) is shown at most the what's-new window (`TourPlanner`), once per version; never the
//    setup journey, never the Settings window, never the full tour;
//  * a new user gets the setup journey first when it is shown (`SetupJourney.shouldShow`: once, never in a test home), the
//    full tour when it closes; when the journey is not shown, the Settings window opens as it always did and the full
//    tour follows at once;
//  * a test home (`DISTAVO_TEST_HOME`; UserDefaults is not redirected there) never shows the journey or the full tour, and
//    decides the tour only when `DISTAVO_TEST_TOUR_LAST_SEEN` is set (`testLastSeen`, "none" = never seen): from that
//    version, as an onboarded user. Without it nothing of the tour opens.

public enum LaunchWindow: Equatable, Sendable { case journey, settings, fullTour, whatsNew }

public enum FirstRunStart: Equatable, Sendable { case journeyThenTour, settingsThenTour }

/// The windows a launch opens, in order, and the tour (with its steps) that `.fullTour` / `.whatsNew` stand for.
public struct LaunchPlan: Equatable, Sendable {
    public var windows: [LaunchWindow]
    public var tour: TourPlan
}

public enum LaunchPlanner {

    /// How a first run starts. A test home never shows the journey (UserDefaults is not redirected there).
    public static func firstRun(journeyShown: Bool, inTestHome: Bool) -> FirstRunStart {
        !inTestHome && SetupJourney.shouldShow(didOnboard: false, alreadyShown: journeyShown) ? .journeyThenTour : .settingsThenTour
    }

    /// The whole launch decision. `testLastSeen` is the raw `DISTAVO_TEST_TOUR_LAST_SEEN` value (nil = not set).
    public static func plan(didOnboard: Bool, journeyShown: Bool, inTestHome: Bool, current: String?, lastSeen: String?,
                            showAfterUpdates: Bool, edition: TourEdition, recorderAvailable: Bool = true,
                            testLastSeen: String? = nil) -> LaunchPlan {
        var windows: [LaunchWindow] = []
        if !didOnboard {
            windows.append(firstRun(journeyShown: journeyShown, inTestHome: inTestHome) == .journeyThenTour ? .journey : .settings)
        }
        let tour: TourPlan
        if inTestHome {
            // A check on a copy: only when asked for, from the given last-seen version, and never a first-run tour.
            if let forced = testLastSeen {
                tour = TourPlanner.plan(current: current, lastSeen: forced == "none" ? nil : forced, onboarded: true,
                                        showAfterUpdates: showAfterUpdates, edition: edition, recorderAvailable: recorderAvailable)
            } else {
                tour = .nothing
            }
        } else {
            tour = TourPlanner.plan(current: current, lastSeen: lastSeen, onboarded: didOnboard, showAfterUpdates: showAfterUpdates,
                                    edition: edition, recorderAvailable: recorderAvailable)
        }
        switch tour {
        case .full: windows.append(.fullTour)
        case .whatsNew: windows.append(.whatsNew)
        case .nothing: break
        }
        return LaunchPlan(windows: windows, tour: tour)
    }

    /// The windows a launch opens, in order.
    public static func windows(didOnboard: Bool, journeyShown: Bool, inTestHome: Bool, current: String?, lastSeen: String?,
                               showAfterUpdates: Bool, edition: TourEdition, recorderAvailable: Bool = true,
                               testLastSeen: String? = nil) -> [LaunchWindow] {
        plan(didOnboard: didOnboard, journeyShown: journeyShown, inTestHome: inTestHome, current: current, lastSeen: lastSeen,
             showAfterUpdates: showAfterUpdates, edition: edition, recorderAvailable: recorderAvailable,
             testLastSeen: testLastSeen).windows
    }
}
