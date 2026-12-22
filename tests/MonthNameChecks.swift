import Foundation

var appSpeaksEnglish = false

@main
struct MonthNameChecks {
    static func main() {
        precondition(shortMonthName(1) == "1월" && shortMonthName(12) == "12월", "Korean")
        appSpeaksEnglish = true
        precondition((1...12).map(shortMonthName) == ["Jan", "Feb", "Mar", "Apr", "May", "Jun",
                                                      "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"],
                     "English whatever the Mac's language")
        print("PASS: month names follow the app's language")
    }
}
