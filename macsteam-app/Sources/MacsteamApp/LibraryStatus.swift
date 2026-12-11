// Whether a game on the Import page is already in the user's library or waiting in the
// Import review list. Pure, so the matching rules can be tested on their own.
import Foundation

struct LibraryStatus: Equatable {
    /// The game is a top-level app in the macSteam+ config. A DLC entry doesn't count:
    /// having a DLC doesn't mean its base game is in the library.
    var inLibrary = false
    /// A file for the game is already in the review list (which dedupes by main app ID).
    var inReview = false

    static let none = LibraryStatus()
    var isNone: Bool { !inLibrary && !inReview }

    static func of(appID: Int, config: MacsteamConfig, reviewAppIDs: Set<Int>) -> LibraryStatus {
        LibraryStatus(inLibrary: config.apps.contains(appID) && config.appParents[appID] == nil,
                      inReview: reviewAppIDs.contains(appID))
    }
}
