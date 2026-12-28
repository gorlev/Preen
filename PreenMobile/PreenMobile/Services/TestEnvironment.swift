// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The iPhone's counterpart of the Mac app's `TestEnvironment`, for the code
/// both share.
enum TestEnvironment {
    static let isActive = NSClassFromString("XCTestCase") != nil
}
