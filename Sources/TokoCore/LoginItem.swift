/// Opening at login, apart from the system calls.
public enum LoginItem {
    public enum State: Sendable { case off, on, needsApproval }

    /// Whether to register again at launch.
    ///
    /// An update of a locally built app can make macOS forget the login item.
    /// If the app is still the same one, though, it was the person who removed
    /// it in System Settings. The same goes for `needsApproval`.
    public static func shouldRegisterAgain(wanted: Bool, state: State, appHasChanged: Bool) -> Bool {
        wanted && state == .off && appHasChanged
    }
}
