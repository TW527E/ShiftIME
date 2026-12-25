/// macOS 14 and later show the new input source next to the text cursor after a
/// switch. Earlier versions show nothing there, so ShiftIME has to do it.
public enum SystemInputSourceIndicator {
    public static var isAvailable: Bool {
        if #available(macOS 14, *) { return true }
        return false
    }
}
