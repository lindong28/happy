import HappyCore

extension Strings {
    public enum ComputerFilter {
        public static var decisions: String { localized("native.decision.filter", "Needs your input") }
        public static var emptyDecisions: String { localized("native.decision.empty", "No pending questions or approvals") }
        public static var decisionsHint: String { localized("native.decision.hint", "Only active sessions on the selected computers are included.") }
        public static var clearDecisions: String { localized("native.decision.clear", "Show other sessions") }
        public static var title: String { localized("native.computerFilter.title", "Computer") }
        public static var all: String { localized("native.computerFilter.all", "All computers") }
        public static var unavailable: String { localized("native.computerFilter.unavailable", "Computer unavailable") }
        public static var myComputers: String { localized("native.computerFilter.myComputers", "My computers") }
    }
}
