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

    /// 界面是不是中文；发给模型的内置提示词据此选中文或英文
    static let interfaceIsChinese = Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true
}
