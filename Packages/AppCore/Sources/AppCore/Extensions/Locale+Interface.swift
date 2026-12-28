import Foundation

extension Locale {
    /// 日期文字跟随界面语言（系统语言没有对应翻译时，界面和日期都用英文），日月顺序跟随地区
    public static let interface: Locale = {
        var components = Locale.Components(locale: .current)
        components.languageComponents = Locale.Language.Components(
            identifier: Bundle.main.preferredLocalizations.first ?? "en"
        )
        return Locale(components: components)
    }()
}
