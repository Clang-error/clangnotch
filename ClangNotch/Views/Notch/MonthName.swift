import Foundation

/// A Gregorian month's short name in the app's language; a formatter's symbols follow the Mac's.
func shortMonthName(_ month: Int) -> String {
    var english = Calendar(identifier: .gregorian)
    english.locale = Locale(identifier: "en_US")
    return L("\(month)월", english.shortMonthSymbols[month - 1])
}
