import Foundation

extension Notification.Name {
    public static let appNavigateToSettings = Notification.Name("app.navigateToSettings")
    public static let apiKeyDidChange = Notification.Name("app.apiKeyDidChange")
    /// 设置页即将清空练习记录：持有「继续上次」会话引用的视图需在删除前放开未受保护的引用
    public static let practiceRecordsWillClear = Notification.Name("app.practiceRecordsWillClear")
    /// 历史详情页即将开始回放：进行中的实时会话需停掉自己的回放并关麦，避免回放声音被录进会话
    public static let standalonePlaybackWillStart = Notification.Name("app.standalonePlaybackWillStart")
    /// 练习会话写入了结束时间（原地结束或离页收尾）：练习页据此刷新「继续」横幅
    public static let practiceSessionDidEnd = Notification.Name("app.practiceSessionDidEnd")
}
