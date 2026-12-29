import Foundation

extension Bundle {
    var richerVersion: String {
        object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.4.1"
    }
}
