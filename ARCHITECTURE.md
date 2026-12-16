# PlaylistBridge 架构设计文档（ARCHITECTURE.md）

> **版本**：v1.0（Step 1 架构设计基线）  
> **仓库**：`isuyu/urmusic`  
> **目标平台**：iOS 17.0+（iPhone 真机优先）  
> **技术栈**：Swift 5.9+ · SwiftUI · Observation (`@Observable`) · Swift Concurrency (`async/await`, `TaskGroup`, `actor`)  
> **核心原则**：零第三方重依赖，全原生 Apple 框架构建。

---

## 1. 项目概述与核心架构原则

**PlaylistBridge** 是一款面向 iOS 17.0+ 的原生音乐歌单跨平台迁移工具，核心链路为：

1. **解析源歌单**：支持 QQ 音乐分享链接（短链 302 跳转 + 直连）、内置 `WKWebView` JS 注入抓取（核心兜底）与纯文本/CSV 导入；
2. **统一清洗与双平台检索打分**：对曲目名称、多歌手、繁简中文、干扰后缀进行规范化，支持用户勾选迁移到 **Apple Music**、**YouTube Music** 或**同时导出到两个平台**；
3. **人工复核（Review UI）**：按平台分别以「精准匹配（≥85 分）/ 疑似匹配（50~84 分）/ 未找到（<50 分）」分组展示，支持候选切换与手动关键词重搜；
4. **分批写入与断点续传**：适配 Apple Music 100 首分批写入与 YouTube Data API v3 串行写入配额保护（`403 quotaExceeded` 自动保存断点，次日一键续传同一歌单）。

### 1.1 原生框架依赖清单（零第三方重依赖）

| 框架 | 用途 |
| --- | --- |
| `SwiftUI` + `Observation` | 声明式 UI、分段复核界面、`@Observable` 状态驱动 |
| `MusicKit` | Apple Music 授权、订阅能力检查、Catalog 搜索与 `MusicLibrary` 写入 |
| `WebKit` | 内置 `WKWebView` 加载 QQ 音乐 H5 页面并注入 `qq_extract.js` 抓取懒加载数据 |
| `AuthenticationServices` | `ASWebAuthenticationSession` 实现 Google OAuth 2.0 PKCE 授权 |
| `CryptoKit` | 生成 PKCE `S256` 摘要（`SHA256`）与状态哈希 |
| `Security` | Keychain 持久化 Google OAuth Access/Refresh Token |
| `Foundation` | `URLSession` 网络请求、繁简转换（`String.applyingTransform`）、原子文件持久化 |

不引入 CocoaPods、SPM 第三方重库或 GoogleSignIn SDK。

### 1.2 架构分层与依赖注入

采用 **MVVM + 面向协议的 Service 分层 + 统一依赖注入容器（`AppContainer`）**：

- **Views（SwiftUI）**：纯渲染与交互转发，通过 `@Environment(AppContainer.self)` 获取依赖或由 ViewModel 驱动，不包含网络或持久化逻辑；
- **ViewModels（`@MainActor @Observable`）**：管理页面状态、异步任务生命周期（取消/重试）、进度聚合与用户意图编排；
- **Services（协议 + `actor` / `Sendable` 实现）**：封装网络请求、HTML/JS 提取、清洗打分、并发限流、OAuth 与目标平台读写；
- **AppContainer**：统一装配 `QQPlaylistParser`、`MatchingCoordinator`、`AppleMusicService`、`YouTubeMusicService` 与 `MigrationStore`，支持无侵入切换 **Live 模式**、**Apple Music 无付费开发者账号测试模式（iTunes Public API）** 与 **Mock 演示模式**。

### 1.3 持久化架构决策（`MigrationStore`）

`MigrationStore` 抽象为 `MigrationStoring` 协议，一期实现采用 **Actor 隔离的本地原子 JSON 文件持久化**（目录：`Application Support/PlaylistBridge/sessions/<sessionID>.json`，写入使用 `Data.write(to:options: .atomic)`），而非直接绑定 SwiftData `@Model`：

1. **严格并发安全（Swift 5.9/Swift 6 Sendable）**：领域模型（`MigrationSession`、`TrackMatchResult`、`ResumeCheckpoint`）全部为纯值类型 `Codable & Sendable`，在 `TaskGroup`、`RateLimitedExecutor` 与后台写入任务间传递零数据竞争；
2. **避免 iOS 17 SwiftData 嵌套集合与上下文绑定陷阱**：每个会话包含数百条嵌套候选与失败详情，iOS 17 初代 SwiftData 在非主线程写入嵌套值数组及 `@Model` 上下文切换时容易出现变更漏追踪或崩溃；
3. **每首落盘的断点续传可靠性**：YouTube Data API 串行写入每成功 1 首即触发一次原子写入 Checkpoint，即便遭遇 `403 quotaExceeded`、断网或 App 被系统回收，进度也精确到单曲零丢失；
4. **测试友好性**：XCTest 可直接注入临时目录 URL（`FileManager.default.temporaryDirectory`），无需启动 CoreData/SwiftData 栈即可进行高并发与断点恢复测试；未来如有复杂多维查询需求，可在不改动上层代码的前提下通过 `MigrationStoring` 协议平滑切换实现。

### 1.4 端到端业务流程

```mermaid
flowchart TD
    A["用户输入: QQ分享口令 / URL / 纯文本"] --> B{"QQPlaylistParser 三级兜底"}
    B -->|"方式A: 正则提链 + 302提disstid + 直连"| C["SourcePlaylist 标准化源歌单"]
    B -->|"方式B: 失败回退 WKWebView + qq_extract.js"| C
    B -->|"方式C: 纯文本 / CSV 自定义分隔与列序"| C

    C --> D["TrackNormalizer: 清洗后缀 + 繁简转换 + 拆分多歌手"]
    D --> E["用户勾选目标平台: Apple Music / YouTube Music / 双平台"]

    E --> F1["Apple Music 通道 (并发3 / 间隔200ms / 429退避)"]
    E --> F2["YouTube Music 通道 (并发3 / 间隔200ms / 429退避)"]

    F1 -->|"MusicCatalogSearchRequest 或 iTunes 测试模式"| G1["TrackMatchScorer: 0~100 打分与降权"]
    F2 -->|"InnerTube WEB_REMIX Songs 优先; 失败回退 Data API v3"| G2["TrackMatchScorer: 0~100 打分与降权"]

    G1 --> H["双平台人工复核 UI: 绿 >=85 / 黄 50~84 / 红 <50"]
    G2 --> H

    H --> I1["Apple Music 写入: 权限与订阅校验 -> <=100首分批写入"]
    H --> I2["YouTube 写入: PKCE授权 -> playlists.insert -> 串行写入"]

    I2 -->|"HTTP 403 quotaExceeded"| J["保存 ResumeCheckpoint 与 playlistID; 次日一键续传"]
    I1 --> K["MigrationStore 原子持久化 + 导出报告 / 复制未匹配清单"]
    I2 -->|"全部完成或部分失败"| K
```

### 1.5 中英双语国际化架构（Localization）

App 内置完整 **简体中文 (`zh-Hans`) / English (`en`)** 双语支持，遵循以下规则：

1. **语言选项（`AppLanguage`）**：支持 `.system`（默认跟随系统语言 `Locale.preferredLanguages`）、`.zhHans`（简体中文）、`.en`（English），选择结果持久化于 `UserDefaults`。
2. **运行时无感切换（`LocalizationManager`）**：使用 `@Observable @MainActor` 驱动，基于当前有效语言动态加载 `zh-Hans.lproj` / `en.lproj` Bundle，通过 `t(_ key: String, _ replacements: [String: String])` 进行命名占位符插值（避免 `CVarArg` 跨语言语序错误），同时向根视图注入 `.environment(\.locale, localization.effectiveLocale)`。
3. **无重启不丢路由**：设置页切换语言后立即重绘界面文字，不调用 `.id(...)` 销毁 `NavigationStack` 栈状态；`InfoPlist.strings` 同步提供双语 `NSAppleMusicUsageDescription` 系统授权提示。

---

## 2. 工程目录结构与模块职责

```text
urmusic/
├── ARCHITECTURE.md                              # Step 1: 系统架构设计文档（本文件）
├── README.md                                    # 仓库简介
├── DEPLOYMENT_GUIDE.md                          # Step 6: Apple Developer Portal & Google Cloud Console 真机部署指南
├── project.yml                                  # Step 2: XcodeGen 工程配置文件 (iOS 17.0+, Swift 5.9+)
├── Config.base.xcconfig                         # Step 2: 默认构建变量并可选引入本地 Config.xcconfig
├── Config.xcconfig.example                      # Step 2: 敏感凭据与 Team ID 模板 (仅示例，不含真实 Secret)
├── .gitignore                                   # Step 2: 忽略 Config.xcconfig, *.xcodeproj, DerivedData 等
├── PlaylistBridge/
│   ├── App/
│   │   ├── PlaylistBridgeApp.swift              # @main 入口、AppContainer 生命周期管理
│   │   ├── AppContainer.swift                   # DI 容器: 组装 Parser / Matcher / Dual Services / Store，切换 Mock 与测试模式
│   │   └── AppConfig.swift                      # 读取 Info.plist 中由 xcconfig 注入的配置并校验格式
│   ├── Localization/
│   │   ├── AppLanguage.swift                    # AppLanguage (.system / .zhHans / .en)
│   │   └── LocalizationManager.swift            # 运行时中英双语切换管理器与命名占位符插值
│   ├── Models/
│   │   ├── Platform.swift                       # MusicPlatform, PlaylistPrivacy, DestinationCapabilities
│   │   ├── SourcePlaylist.swift                 # SourcePlaylist, SourceTrack, ParseMethod, PlainTextParseOptions
│   │   ├── MatchModels.swift                    # NormalizedTrack, TrackIntentFlags, PlatformCandidate, MatchScoreBreakdown, MatchBucket, TrackMatchResult
│   │   └── MigrationSession.swift               # MigrationSession, PlatformExportState, ExportMode, ResumeCheckpoint, TrackExportFailure, ExportReport
│   ├── Services/
│   │   ├── Protocols/
│   │   │   ├── MusicDestinationService.swift    # 统一目标平台协议、查询/创建/批量写入类型
│   │   │   ├── PlaylistParserProtocol.swift     # QQ 音乐歌单解析协议
│   │   │   ├── MigrationStoring.swift           # 会话持久化与断点续传存储协议
│   │   │   └── TokenStoring.swift               # Keychain Token 存储协议（支持测试替身）
│   │   ├── QQMusic/
│   │   │   ├── QQPlaylistParser.swift           # 三级兜底策略编排 (A -> B -> C)
│   │   │   ├── QQLinkResolver.swift             # URL 正则提取、302 跟踪拿 disstid、公开详情直连请求
│   │   │   ├── QQWebViewExtractor.swift         # 内置 WKWebView 容器、自动滚动触发懒加载、JS 通信桥
│   │   │   └── PlainTextPlaylistParser.swift    # 纯文本 / CSV 行解析（分隔符与列序切换）
│   │   ├── Matching/
│   │   │   ├── TrackNormalizer.swift            # 干扰后缀清洗、繁简转换(applyingTransform)、多歌手拆分
│   │   │   ├── TrackMatchScorer.swift           # 0~100 综合打分引擎与非原版降权
│   │   │   ├── RateLimitedExecutor.swift        # 独立平台 actor 限流调度器（并发 3, 200ms, 429 指数退避）
│   │   │   └── MatchingCoordinator.swift        # 双平台 TaskGroup 并发编排与进度 AsyncStream 推送
│   │   ├── AppleMusic/
│   │   │   ├── AppleMusicService.swift          # MusicKit 授权/订阅校验/检索/可编辑歌单拉取/100首分批写入
│   │   │   └── ITunesSearchClient.swift         # 无付费账号测试模式：公开 iTunes Search API 检索客户端
│   │   ├── YouTubeMusic/
│   │   │   ├── YouTubeMusicService.swift        # InnerTube 搜索优先 + Data API v3 兜底与写入 + 配额守卫
│   │   │   ├── YouTubeInnerTubeClient.swift     # music.youtube.com/youtubei/v1/search (WEB_REMIX + Songs 过滤)
│   │   │   ├── YouTubeDataAPIClient.swift       # Data API v3 search.list / playlists.insert / playlistItems.insert
│   │   │   ├── GoogleOAuthPKCEService.swift     # ASWebAuthenticationSession + PKCE S256 + Actor 单飞刷新 Token
│   │   │   └── KeychainTokenStore.swift         # Security.framework Keychain 安全存储
│   │   ├── Persistence/
│   │   │   └── MigrationStore.swift             # Actor 原子 JSON 存储与 ResumeCheckpoint 管理
│   │   └── Mock/
│   │       ├── MockPlaylistParser.swift         # Step 2 M1 阶段 QQ 音乐解析与纯文本解析 Mock
│   │       └── MockMusicDestinationService.swift # Step 2 M1 阶段与 SwiftUI Preview 使用的可控 Mock 服务
│   ├── ViewModels/
│   │   ├── MigrationFlowState.swift             # 导航路径与当前会话全局状态
│   │   ├── ImportViewModel.swift                # 分享链接/文本粘贴导入与 WebView 触发状态
│   │   ├── MatchingViewModel.swift              # 平台勾选、双通道实时进度条与配额统计
│   │   ├── ReviewViewModel.swift                # 双平台分段切换、三色分组过滤、候选替换与手动重搜
│   │   ├── ExportViewModel.swift                # 授权检查、隐私设置、写入进度、断点续传与报告导出
│   │   └── SettingsViewModel.swift              # iTunes 测试模式开关、Google/Apple 账号状态与清理
│   ├── Views/
│   │   ├── RootTabView.swift                    # 主导航（迁移向导 / 历史与断点 / 设置）
│   │   ├── Import/
│   │   │   ├── ImportView.swift                 # 链接粘贴、文本分隔符切换、示例导入
│   │   │   └── QQWebViewSheet.swift             # WKWebView 兜底抓取承载页与实时状态指示
│   │   ├── Matching/
│   │   │   ├── PlatformSelectionView.swift      # [x] Apple Music / [x] YouTube Music 多选与预检
│   │   │   └── MatchingProgressView.swift       # 分平台进度、InnerTube vs Data API 计数
│   │   ├── Review/
│   │   │   ├── DualPlatformReviewView.swift     # 顶部分段控件 + 绿/黄/红三组交互列表
│   │   │   ├── CandidatePickerSheet.swift       # 疑似匹配前 5 候选展开对比与切换
│   │   │   └── ManualSearchSheet.swift          # 未找到曲目手动修改关键词重搜弹窗
│   │   ├── Export/
│   │   │   ├── ExportConfigView.swift           # 歌单名、创建/追加模式、YouTube 隐私级别选择
│   │   │   ├── ExportProgressView.swift         # 实时写入状态、quotaExceeded 暂停提示面板
│   │   │   └── ExportReportView.swift           # 双平台成功/失败统计、一键复制未匹配清单
│   │   ├── History/
│   │   │   └── MigrationHistoryView.swift       # 历史会话列表与次日配额重置「一键继续写入」入口
│   │   └── Settings/
│   │       └── SettingsView.swift               # 中英双语切换、账号绑定、测试模式开关、配额监控说明
│   └── Resources/
│       ├── Info.plist                           # NSAppleMusicUsageDescription, CFBundleURLTypes, xcconfig 变量绑定
│       ├── Assets.xcassets/                     # AppIcon 与主题色资源
│       ├── en.lproj/                            # 英文 Localizable.strings 与 InfoPlist.strings
│       ├── zh-Hans.lproj/                       # 简体中文 Localizable.strings 与 InfoPlist.strings
│       └── qq_extract.js                        # 独立维护的 QQ 音乐 H5 初始状态与 DOM 曲目抓取脚本
└── PlaylistBridgeTests/
    ├── QQPlaylistParserTests.swift              # Step 3: URL 提取、302 解析、文本导入与 JS 结构解析单测
    ├── TrackNormalizerTests.swift               # Step 4: 后缀清洗、繁简转换、多歌手拆分单测
    ├── TrackMatchScorerTests.swift              # Step 4: 0~100 打分规则、翻唱/伴奏/DJ/饭拍降权单测
    ├── RateLimitedExecutorTests.swift           # Step 4: 并发上限 3、200ms 间隔、429 指数退避单测
    ├── YouTubeMusicServiceTests.swift           # Step 5: InnerTube 解析、Data API 兜底、quotaExceeded 断点续传单测
    └── AppleMusicServiceTests.swift             # Step 6: iTunes 客户端解析、100首分批写入与断点恢复单测
```

---

## 3. 统一协议层设计

### 3.1 `MusicDestinationService` 协议及伴随类型

所有目标平台实现（`AppleMusicService`、`YouTubeMusicService`、`MockMusicDestinationService`）均遵循统一的 `MusicDestinationService` 协议：

```swift
import Foundation

/// 目标平台当前授权与可用状态
public enum DestinationAuthState: Equatable, Sendable {
    case authorized(accountDisplayName: String?)
    case notDetermined
    case denied
    case subscriptionRequired          // Apple Music: 尚未订阅会员
    case cloudLibraryDisabled          // Apple Music: 未开启「同步资料库」
    case testModeReadOnly              // Apple Music: iTunes Public Search 测试模式（仅匹配不写入）
    case tokenExpired                  // YouTube: Refresh Token 失效需重新登录
}

/// 平台写入与检索能力声明，供 UI 动态调整交互
public struct DestinationCapabilities: Codable, Hashable, Sendable {
    public let supportsAppendingToExistingPlaylist: Bool
    public let supportsPrivacySelection: Bool
    public let maxBatchWriteSize: Int
    public let hasDailyWriteQuota: Bool
    public let isReadOnlyTestMode: Bool
}

/// 目标平台检索入参
public struct DestinationSearchQuery: Hashable, Sendable {
    public let sourceTrack: SourceTrack
    public let normalizedTrack: NormalizedTrack
    public let customKeyword: String?       // Review UI 手动重搜时覆盖默认构造词
    public let allowFallbackAPI: Bool       // YouTube: InnerTube 失败时允许降级到 Data API v3
}

/// 目标平台单次检索返回（包含消耗配额与来源元数据）
public struct DestinationSearchResponse: Sendable {
    public let candidates: [PlatformCandidate]
    public let searchSource: SearchSource
    public let consumedOfficialQuotaUnits: Int
}

/// 目标平台已有可编辑歌单摘要
public struct DestinationPlaylistSummary: Identifiable, Codable, Hashable, Sendable {
    public let id: String                   // Apple Music playlist ID / YouTube playlistId
    public let title: String
    public let trackCount: Int?
    public let privacy: PlaylistPrivacy?
    public let canEdit: Bool
}

/// 创建目标歌单请求（Apple Music 首个批次可随建单直接传入，减少一次请求）
public struct CreatePlaylistRequest: Sendable {
    public let name: String
    public let description: String
    public let privacy: PlaylistPrivacy
    public let initialItems: [ExportTrackItem]
}

/// 建单结果
public struct CreatePlaylistOutcome: Sendable {
    public let playlist: DestinationPlaylistSummary
    public let initialBatchOutcome: BatchWriteOutcome?
}

/// 待写入单曲条目（平台无关抽象，跨进程断点续传无需持有 MusicKit.Song 实例）
public struct ExportTrackItem: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID                     // 对应 SourceTrack.id
    public let sourceTitle: String
    public let sourceArtist: String
    public let platformItemID: String       // Apple Music catalog Song ID / YouTube videoId
    public let candidateTitle: String
    public let candidateArtist: String
}

/// 写入过程中的单曲或单批进度事件（用于实时 UI 刷新与 Checkpoint 原子落盘）
public enum TrackWriteEvent: Sendable {
    case trackSucceeded(item: ExportTrackItem, index: Int)
    case trackFailed(item: ExportTrackItem, index: Int, reason: String)
}

/// 写入批次结束原因
public enum BatchWriteOutcome: Equatable, Sendable {
    case completed(writtenCount: Int, failures: [TrackExportFailure])
    case pausedForQuota(lastProcessedIndex: Int, failures: [TrackExportFailure])
    case pausedForAuthorization(lastProcessedIndex: Int, message: String)
}

/// 统一目标平台服务协议
public protocol MusicDestinationService: Sendable {
    var platform: MusicPlatform { get }
    var capabilities: DestinationCapabilities { get }

    /// 检查当前授权、订阅及同步库状态
    func authorizationState() async -> DestinationAuthState

    /// 触发交互式授权（MusicAuthorization.request 或 ASWebAuthenticationSession）
    func authorize() async throws -> DestinationAuthState

    /// 清除本地会话（YouTube 清除 Keychain Token；Apple Music 提示在系统设置管理）
    func signOut() async throws

    /// 执行单曲检索（返回未经打分或已初步去重的候选，交由 TrackMatchScorer 统一打分）
    func searchTrack(query: DestinationSearchQuery, limit: Int) async throws -> DestinationSearchResponse

    /// 拉取当前账号下可编辑的目标歌单列表
    func fetchEditablePlaylists() async throws -> [DestinationPlaylistSummary]

    /// 创建新歌单（Apple Music 支持携带不超过 100 首 initialItems 一次建单）
    func createPlaylist(request: CreatePlaylistRequest) async throws -> CreatePlaylistOutcome

    /// 向已有歌单按顺序追加曲目，并通过 onProgress 实时回调用于 Checkpoint 持久化
    func appendTracks(
        _ items: [ExportTrackItem],
        to playlistID: String,
        onProgress: @escaping @Sendable (TrackWriteEvent) async -> Void
    ) async throws -> BatchWriteOutcome
}
```

#### 双平台协议适配说明

1. **Apple Music (`AppleMusicService`)**：
   - `createPlaylist(request:)`：当 `initialItems` 数量 `<= 100` 时直接调用 `MusicLibrary.shared.createPlaylist(name:description:items:)`；当 `> 100` 首时，先截取前 100 首建单，其余条目交给 `appendTracks(_:to:onProgress:)` 分批执行。
   - **关键约束（Hydration）**：`MusicKit.Song` 无法直接通过字符串初始化。在 `createPlaylist` 或 `appendTracks`（特别是跨日或崩溃恢复断点续传时），必须先将每批最多 100 个 `platformItemID` 组装为 `MusicItemID`，通过 `MusicCatalogResourceRequest<Song>(matching: \.id, memberOf: ids)` 从 Apple Catalog 批量还原出 `Song` 实例，再按原队列顺序调用 `MusicLibrary.shared.add(_:to:)`，逐批触发 `onProgress`。
   - **测试模式开关**：开启「无付费开发者账号测试模式」后，`capabilities.isReadOnlyTestMode == true`，`searchTrack` 自动切换至 `ITunesSearchClient`（无需开发者签名授权即可验证中文/英文曲目匹配准确率），并在导出阶段提示只读模式限制。

2. **YouTube Music (`YouTubeMusicService`)**：
   - `searchTrack(query:limit:)`：优先请求 `YouTubeInnerTubeClient`（`WEB_REMIX` + Songs filter，`consumedOfficialQuotaUnits = 0`）；仅当 InnerTube 失败、超时或命中结构变更返回空且 `allowFallbackAPI == true` 时，自动回退至 `YouTubeDataAPIClient.searchVideos(...)`（`consumedOfficialQuotaUnits = 100`）。
   - `createPlaylist(request:)`：无视 `initialItems`（由上层统一步进或建单后立即调用 `appendTracks`），调用 `POST /youtube/v3/playlists` 创建空歌单（消耗 50 units），第一时间持久化 `remotePlaylistID`。
   - `appendTracks(_:to:onProgress:)`：严格串行逐首调用 `POST /youtube/v3/playlistItems`（每首 50 units），保证歌单曲目顺序且规避 YouTube API 并发写入同一歌单导致的 `409 ABORTED`；每写完 1 首触发 `onProgress(.trackSucceeded(...))` 落盘；若捕获 HTTP `403` 且响应体 `errors[].reason == "quotaExceeded"`，立即返回 `.pausedForQuota(lastProcessedIndex:failures:)`，完整保留 `remotePlaylistID` 与剩余队列。

### 3.2 其余核心服务协议

```swift
/// QQ 音乐歌单解析协议
public protocol PlaylistParserProtocol: Sendable {
    func parseFromShareText(_ text: String) async throws -> SourcePlaylist
    func parseWithWebViewFallback(url: URL) async throws -> SourcePlaylist
    func parsePlainText(_ text: String, options: PlainTextParseOptions) throws -> SourcePlaylist
}

/// 迁移会话与断点续传存储协议
public protocol MigrationStoring: Sendable {
    func save(_ session: MigrationSession) async throws
    func load(id: UUID) async throws -> MigrationSession?
    func loadAll() async throws -> [MigrationSession]
    func delete(id: UUID) async throws
}

/// Keychain Token 安全存储协议（便于单元测试替换内存实现）
public protocol TokenStoring: Sendable {
    func saveTokens(_ tokens: OAuthTokenPair, for accountKey: String) async throws
    func loadTokens(for accountKey: String) async throws -> OAuthTokenPair?
    func deleteTokens(for accountKey: String) async throws
}
```

---

## 4. 核心数据模型（Core Data Models）

所有模型均为不可变/值语义 `struct` 与 `enum`，遵循 `Codable, Hashable, Sendable`，确保可在 SwiftUI 视图、ViewModel、并发 `TaskGroup` 与 JSON 持久化层之间自由共享。

### 4.1 平台与基础枚举 (`Models/Platform.swift`)

```swift
public enum MusicPlatform: String, CaseIterable, Codable, CodingKeyRepresentable, Hashable, Identifiable, Sendable {
    case appleMusic
    case youtubeMusic

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .appleMusic: return "Apple Music"
        case .youtubeMusic: return "YouTube Music"
        }
    }
}

public enum PlaylistPrivacy: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case `private`
    case unlisted
    case `public`

    public var id: String { rawValue }
}
```

### 4.2 源歌单模型 (`Models/SourcePlaylist.swift`)

```swift
public enum ParseMethod: String, Codable, Hashable, Sendable {
    case directAPI
    case webViewJS
    case plainText
}

public enum PlainTextColumnOrder: String, CaseIterable, Codable, Hashable, Sendable {
    case titleThenArtist    // 歌名 - 歌手
    case artistThenTitle    // 歌手 - 歌名
}

public struct PlainTextParseOptions: Codable, Hashable, Sendable {
    public var delimiter: String                // 默认 "-"，可切换 "—", ",", "\t", "|"
    public var columnOrder: PlainTextColumnOrder
    public var stripLeadingTrackNumbers: Bool   // 自动剥离 "1. "、"01、" 等前缀
}

public struct SourceTrack: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let index: Int
    public let title: String
    public let artist: String
    public let album: String?
    public let durationSeconds: Int?
    public let sourceTrackID: String?           // QQ 音乐 songmid / songid（如有）
}

public struct SourcePlaylist: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let sourceURL: URL?
    public let playlistID: String?              // 提取出的 disstid
    public let title: String
    public let description: String?
    public let coverURL: URL?
    public let parseMethod: ParseMethod
    public let tracks: [SourceTrack]
    public let importedAt: Date
}
```

### 4.3 清洗与匹配模型 (`Models/MatchModels.swift`)

```swift
/// 从原始曲名提取的版本意图，决定是否对候选词执行降权惩罚
public struct TrackIntentFlags: Codable, Hashable, Sendable {
    public let wantsLive: Bool
    public let wantsInstrumental: Bool          // 伴奏 / 纯音乐 / Karaoke
    public let wantsRemix: Bool
    public let wantsCover: Bool                 // 翻唱
    public let wantsDJ: Bool
}

public struct NormalizedTrack: Codable, Hashable, Sendable {
    public let sourceTrackID: UUID
    public let originalTitle: String
    public let cleanTitle: String               // 去除干扰后缀后的主标题
    public let simplifiedTitle: String          // 简体检索词
    public let traditionalTitle: String         // 繁体检索词
    public let artists: [String]                // 拆分后的歌手列表（主唱 + 合作者）
    public let primaryArtist: String
    public let simplifiedArtists: [String]
    public let traditionalArtists: [String]
    public let intentFlags: TrackIntentFlags

    /// 按优先级生成的平台检索词列表（去重）
    public var searchQueries: [String] {
        // 例: ["\(cleanTitle) \(primaryArtist)", "\(traditionalTitle) \(primaryArtist)", "\(simplifiedTitle) \(primaryArtist)"]
        ...
    }
}

public enum CandidateTrackKind: String, Codable, Hashable, Sendable {
    case officialAudio      // Apple Catalog Song / YouTube ATV (Music) / Topic 频道
    case officialVideo      // YouTube OMV 官方 MV
    case userGenerated      // UGC / 饭拍 / 翻唱等
    case unknown
}

public enum SearchSource: String, Codable, Hashable, Sendable {
    case musicKit
    case iTunesPublicAPI
    case youtubeInnerTube
    case youtubeDataAPI
    case mock
}

public struct PlatformCandidate: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(platform.rawValue):\(platformItemID)" }
    public let platform: MusicPlatform
    public let platformItemID: String           // Apple Song ID 或 YouTube videoId
    public let title: String
    public let artist: String
    public let albumOrChannel: String?          // Apple 显示专辑名，YouTube 显示频道名
    public let durationSeconds: Int?
    public let artworkURL: URL?
    public let trackKind: CandidateTrackKind
    public let searchSource: SearchSource
    public let scoreBreakdown: MatchScoreBreakdown
}

public struct MatchScoreBreakdown: Codable, Hashable, Sendable {
    public let titleScore: Int                  // 0 ~ 45
    public let artistScore: Int                 // 0 ~ 35
    public let durationScore: Int               // 0 ~ 20
    public let penalty: Int                     // 0 ~ 45 (非意图翻唱/伴奏/DJ/Remix/饭拍降权)
    public let bonus: Int                       // 0 ~ 5  (Official Audio / Topic 频道加分)
    public let totalScore: Int                  // clamped 0 ~ 100
}

public enum MatchBucket: String, CaseIterable, Codable, Hashable, Sendable {
    case exact      // >= 85 (绿色，默认勾选)
    case probable   // 50 ~ 84 (黄色，可展开前 5 候选切换)
    case unmatched  // < 50 (红色，支持手动重搜或跳过)

    public static func from(score: Int) -> MatchBucket {
        if score >= 85 { return .exact }
        if score >= 50 { return .probable }
        return .unmatched
    }
}

public struct TrackMatchResult: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID                         // 对应 SourceTrack.id
    public let platform: MusicPlatform
    public let sourceTrack: SourceTrack
    public let normalizedTrack: NormalizedTrack
    public var candidates: [PlatformCandidate]  // 最多保留前 5 个高分候选
    public var selectedCandidateID: String?     // 当前选中的 PlatformCandidate.id
    public var isEnabledForExport: Bool         // >= 85 默认 true，其余可由用户手动勾选
    public var manualSearchQuery: String?       // 用户在 Review UI 手动输入的关键词
    public var errorMessage: String?            // 网络或搜索失败信息

    public var selectedCandidate: PlatformCandidate? {
        guard let selectedCandidateID else { return nil }
        return candidates.first { $0.id == selectedCandidateID }
    }

    public var bestScore: Int {
        selectedCandidate?.scoreBreakdown.totalScore ?? candidates.first?.scoreBreakdown.totalScore ?? 0
    }

    public var bucket: MatchBucket {
        MatchBucket.from(score: bestScore)
    }
}
```

### 4.4 迁移会话与断点续传模型 (`Models/MigrationSession.swift`)

```swift
public enum ExportMode: Codable, Hashable, Sendable {
    case createNew
    case appendExisting(playlistID: String, title: String)
}

public enum ExportStatus: String, Codable, Hashable, Sendable {
    case idle
    case matching
    case readyForReview
    case exporting
    case pausedQuotaExceeded    // YouTube 命中 403 quotaExceeded，等待次日续传
    case pausedWithError
    case completed
}

public struct TrackExportFailure: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID                         // SourceTrack.id
    public let trackTitle: String
    public let trackArtist: String
    public let platformItemID: String?
    public let reason: String
}

/// 断点续传核心 Checkpoint：仅保留有序待写列表与已成功进度指针
public struct ResumeCheckpoint: Codable, Hashable, Sendable {
    public var remotePlaylistID: String?
    public var remotePlaylistTitle: String
    public var queuedItems: [ExportTrackItem]   // 按歌单顺序排列的完整待导出列表
    public var nextPendingIndex: Int            // 下一个待写入下标 (0 ..< queuedItems.count)
    public var succeededItemIDs: [UUID]
    public var failures: [TrackExportFailure]
    public var quotaPausedAt: Date?
}

public struct PlatformExportState: Codable, Hashable, Sendable {
    public let platform: MusicPlatform
    public var exportMode: ExportMode
    public var targetPrivacy: PlaylistPrivacy
    public var status: ExportStatus
    public var matchResults: [TrackMatchResult]
    public var checkpoint: ResumeCheckpoint?
    public var officialSearchQuotaUsedCount: Int // 统计 YouTube Data API search.list 兜底次数
}

public struct MigrationSession: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var sourcePlaylist: SourcePlaylist
    public var targetPlatforms: [MusicPlatform]
    public var platformStates: [MusicPlatform: PlatformExportState]
    public let createdAt: Date
    public var updatedAt: Date
}

public struct ExportReport: Sendable {
    public let sessionID: UUID
    public let sourceTitle: String
    public let generatedAt: Date
    public let platformSummaries: [PlatformExportSummary]
}

public struct PlatformExportSummary: Identifiable, Sendable {
    public var id: MusicPlatform { platform }
    public let platform: MusicPlatform
    public let playlistTitle: String?
    public let remotePlaylistID: String?
    public let totalSelected: Int
    public let succeededCount: Int
    public let failedTracks: [TrackExportFailure]
    public let unmatchedOrSkippedTracks: [SourceTrack]
    public let isPausedForQuota: Bool
}
```

---

## 5. 关键子系统与算法设计

### 5.1 QQ 音乐三级兜底解析 (`Services/QQMusic/`)

1. **方式 A（分享链接解析 — `QQLinkResolver`）**：
   - 使用正则匹配粘贴文本中的 URL，兼容 `https://c6.y.qq.com/...`、`https://i.y.qq.com/...`、`https://y.qq.com/n/ryqq/playlist/<id>`、`https://y.qq.com/w/taoge.html?id=<id>`。
   - 自定义 `URLSessionTaskDelegate` 拦截 HTTP 301/302 `willPerformHTTPRedirection`，沿重定向链路提取最终 URL 中的 `disstid` / `id` / 路径尾部纯数字歌单 ID。
   - 携带标准移动端 Referer（`https://y.qq.com/`）尝试直连 QQ 音乐公开歌单详情接口；若遇反爬（403/500）、加密校验参数缺失或解析曲目数为 0，**不报错终止，自动降级进入方式 B**。

2. **方式 B（内置 `WKWebView` 抓取 — `QQWebViewExtractor` + `Resources/qq_extract.js` — 核心兜底）**：
   - 将方式 A 解析出的规范化 H5 URL 传入 `QQWebViewSheet` 内置 `WKWebView`（配置 iPhone Safari `customUserAgent` 与 `WKUserContentController`）。
   - 页面加载完成后，注入独立维护的 `Resources/qq_extract.js`：
     - **阶段 1（初始状态优先）**：优先尝试读取页面挂载的初始状态 JSON（如 `window.__INITIAL_DATA__`、`window.__NEXT_DATA__` 或包含歌单数据的内联 `<script>`），一次获得完整歌单标题、简介、封面及全量曲目；
     - **阶段 2（自动滚动 + DOM 兜底）**：若初始 JSON 未包含全量列表或仅渲染了部分首屏项，JS 脚本以分段平滑滚动（每次间隔约 350ms）驱动页面至底部以触发懒加载，监听列表节点数量收敛后，提取每首曲目的 `title`、`artist`、`album`、`duration`（支持 `mm:ss` 转秒数），通过 `window.webkit.messageHandlers.qqPlaylistBridge.postMessage(...)` 回传至 Swift 层。

3. **方式 C（纯文本 / CSV 兜底 — `PlainTextPlaylistParser`）**：
   - 用户可直接粘贴多行文本（如从其他工具导出的清单），默认支持 `-`，可一键切换 `—`、`,`、`\t`、`|` 分隔符及列序（`歌名 - 歌手` vs `歌手 - 歌名`）。
   - 自动清洗行首序号（如 `1. `、`01、`、`[12]`）、多余空白及空行，并支持首行 CSV 表头识别（`title,artist,album`）。

### 5.2 跨区统一清洗与打分引擎 (`Services/Matching/`)

#### 5.2.1 `TrackNormalizer`
- **意图标志提取（在清洗之前执行）**：扫描原始歌名及括号内容，生成 `TrackIntentFlags`（例如原歌名自带 `(Live)` 标记 `wantsLive = true`，自带 `伴奏` 标记 `wantsInstrumental = true`）。
- **干扰后缀清洗**：通过有序正则规则剥离：
  - 版本/现场括号：`(Live)`、`（Live版）`、`[Live at ...]`、`(伴奏)`、`（纯音乐）`、`(Instrumental)`、`(Remastered ...)`、`(Acoustic)`、`[Explicit]`、`（完整版）`、`(Radio Edit)` 等；
  - 合作标注后缀：`[feat. ...]`、`(ft. ...)`、`feat. ...`（同时把括号内的合作歌手提取合并入 `artists` 列表）；
  - 影视/综艺宣传后缀：`《xxx》主题曲`、`《xxx》片尾曲`、`（电视剧《xxx》插曲）`、`- 影视原声带`。
  - 保留 `originalTitle` 与 `cleanTitle`（若清洗后为空则回退原名）。
- **繁简体双向转换**：使用 `CFStringTransform` / `String.applyingTransform(StringTransform("Hans-Hant"), reverse: false/true)` 为清洗后歌名与歌手分别生成简体与繁体候选，解决 QQ 音乐简体库与 Apple Music 港台区/YouTube 繁体标题（如「周杰倫」「髮如雪」「愛情轉移」）的检索盲区。
- **多歌手拆分**：按 `/`、`、`、`&`、`×`、`,`（注意避开 `"Tyler, The Creator"` 等常见整体艺名或先保留完整串再按高置信分隔符拆分）、`feat.`、`ft.`、`with` 拆分并去重，首项记为 `primaryArtist`。

#### 5.2.2 `TrackMatchScorer`（0~100 分）

| 维度 | 满分 | 评分规则 |
| --- | --- | --- |
| **歌名相似度 (`titleScore`)** | 45 | 对归一化后的 `cleanTitle`（含繁简等价折叠、去标点大小写）计算：完全匹配 45 分；规范化包含/核心词重合按 Jaccard + 归一化 Levenshtein 编辑距离加权映射 0~45 分 |
| **歌手匹配度 (`artistScore`)** | 35 | 源曲拆分的任一歌手与候选歌手/频道名完全命中 35 分；主唱命中 30 分；繁简等价或子串部分命中按比例给 15~28 分；完全不命中 0 分 |
| **时长差值 (`durationScore`)** | 20 | `Δt = |source - candidate|`：`Δt <= 3s` 给 20 分；`<= 7s` 给 16 分；`<= 15s` 给 10 分；`<= 30s` 给 4 分；`> 30s` 给 0 分；任一方缺失时长给 12 分中性分 |
| **意图违背降权 (`penalty`)** | -45 | 若候选标题/频道出现 `Cover/翻唱`、`Instrumental/伴奏/Karaoke/纯音乐`、`DJ`、`Remix`、`Fancam/饭拍/直拍/现场`、`Speed Up/Nightcore/8D`，而源曲 `TrackIntentFlags` 对应位为 `false`，按类别扣除 25~40 分（多项叠加封顶 45 分） |
| **官方源加权 (`bonus`)** | +5 | Apple Catalog 正式曲目或 YouTube Music `officialAudio`（`MUSIC_VIDEO_TYPE_ATV` / `- Topic` 频道）额外加 5 分 |

总分 `totalScore = max(0, min(100, titleScore + artistScore + durationScore + bonus - penalty))`，按 `>= 85`（绿色精准）、`50...84`（黄色疑似）、`< 50`（红色未找到）自动归桶。

#### 5.2.3 `RateLimitedExecutor`（独立平台并发与限流）

- 每个平台拥有**独立**的 `actor RateLimitedExecutor` 实例，Apple Music 与 YouTube Music 互不阻塞；
- **最大并发 3 + 最小间隔 200ms**：内部维护 `runningCount <= 3` 与 `lastLaunchTime`，每次派发任务前等待槽位且距上次发起至少间隔 200ms；
- **429 / 瞬态故障指数退避**：遇到 HTTP `429` 或 `502/503/504`，优先解析 `Retry-After` 响应头，否则按 `1s -> 2s -> 4s` + `0~300ms` 随机抖动退避重试（最多 3 次）。

### 5.3 双平台差异化检索、写入与配额策略

#### 5.3.1 Apple Music (`Services/AppleMusic/`)

- **双模式检索**：
  - **正式模式（默认）**：使用 `MusicCatalogSearchRequest(term: query, types: [Song.self])`（`limit = 10`），自动随用户当前 App Store 店面检索，精准返回 `Song.id`、`duration`、`artwork`、`albumTitle`。
  - **无付费开发者账号测试模式**：在「设置」开启开关后，使用 `ITunesSearchClient` 请求 `https://itunes.apple.com/search?term=...&media=music&entity=song&country=CN&limit=10`（可切换国家/地区店面），无需 Apple 付费开发者账号签发 MusicKit Capability 即可在真机或模拟器完整测试 QQ 解析 → 清洗 → 匹配打分 → Review UI 流程。
- **写入前置校验与分批策略**：
  1. 调用 `MusicAuthorization.request()` 确认 `.authorized`；
  2. 读取 `MusicSubscription.current`，校验 `canPlayCatalogContent` 与 `hasCloudLibraryEnabled`（若未开启「同步资料库」则明确引导用户到「系统设置 → 音乐 → 同步资料库」开启）；
  3. 拉取已有歌单时，因 `MusicLibraryRequest<Playlist>` 无法直接区分 Apple 编辑歌单与用户自建可编辑歌单，使用 `MusicDataRequest` 请求 `https://api.music.apple.com/v1/me/library/playlists` 过滤 `attributes.canEdit == true`；
  4. 写入上限按 **100 首/批**切分，单批还原 `Song` 对象后写入，每完成一批立即更新 Checkpoint。

#### 5.3.2 YouTube Music (`Services/YouTubeMusic/`)

- **搜索策略（配额零消耗优先）**：
  - **主通道（InnerTube `WEB_REMIX`）**：`POST https://music.youtube.com/youtubei/v1/search?prettyPrint=false`（无需官方 OAuth API 配额），请求体设置 `context.client.clientName = "WEB_REMIX"`、`clientVersion` 与 Songs 分类过滤 `params`，从 `musicResponsiveListItemRenderer` 中提取 `videoId`、歌名、歌手、频道、`musicVideoType`（识别 `MUSIC_VIDEO_TYPE_ATV` 官方纯音频）、时长（`mm:ss` 转秒）与缩略图。
  - **兜底通道（YouTube Data API v3 `search.list`）**：仅当 InnerTube 请求失败、解析结果为空或用户手动强制使用官方检索时自动降级调用 `GET https://www.googleapis.com/youtube/v3/search?part=snippet&type=video&videoCategoryId=10&maxResults=5`（携带 OAuth Bearer Token）。每次兜底搜索消耗 **100 units**，并同步累加 `officialSearchQuotaUsedCount` 在 UI 中透明展示。
- **每日 10,000 配额单位预算与写入保护**：

| 操作 | API 接口 | 消耗配额 |
| --- | --- | --- |
| 搜索（InnerTube 主通道） | `music.youtube.com/youtubei/v1/search` | **0 units** |
| 搜索（Data API v3 兜底） | `youtube/v3/search` | **100 units / 次** |
| 创建歌单 | `youtube/v3/playlists` (`insert`) | **50 units / 次** |
| 写入单曲 | `youtube/v3/playlistItems` (`insert`) | **50 units / 首** |

- **配额计算示例**：纯使用 InnerTube 搜索时，单日 10,000 units 最多可建 1 个歌单并写入 `(10000 - 50) / 50 = 199` 首曲目；每触发 1 次兜底 `search.list`，当日可写入曲目减少 2 首。
- **HTTP 403 `quotaExceeded` 断点续传**：
  1. `YouTubeDataAPIClient` 解析 Google API 错误体 JSON，精准识别 `code == 403` 且 `errors[].reason == "quotaExceeded"`（区分权限不足 `insufficientPermissions` 或鉴权失败 `401`）；
  2. 立即中止后续写入循环，保留 `checkpoint.remotePlaylistID`、`checkpoint.nextPendingIndex` 与 `quotaPausedAt = Date()` 并原子落盘；
  3. UI 展示清晰的「今日配额已达上限（约每日太平洋时间 00:00 重置）」提示及已写入进度；次日用户从「历史记录」或当前会话点击 **「继续写入同一歌单」**，直接跳过 `playlists.insert`，从 `nextPendingIndex` 继续调用 `playlistItems.insert`。

### 5.4 双平台 Review UI 与导出报告

- **DualPlatformReviewView**：
  - 顶部 `Picker(.segmented)` 切换 `Apple Music` | `YouTube Music`（若只选了单平台则自动锁定或隐藏切换）；
  - 各自独立展示三个可折叠分组：**精准匹配（≥85，绿色，默认勾选）**、**疑似匹配（50~84，黄色）**、**未找到（<50，红色）**；
  - 点击黄色/任意曲目可展开或弹出 `CandidatePickerSheet`，展示前 5 名候选的封面图、歌名、歌手、专辑/频道名、时长、匹配源标识（如 `InnerTube` / `MusicKit`）与分项得分，一键切换并自动勾选导出；
  - 红色未找到项支持打开 `ManualSearchSheet` 修改搜索词（自动保留或清空歌手）即时重搜，或直接跳过。
- **ExportReportView**：
  - 分平台展示「已创建/追加的歌单名」、「成功写入数」、「失败数（附带原因）」、「未匹配/跳过数」；
  - 提供 **「一键复制未匹配清单（Markdown / 纯文本）」**，支持按平台单独复制或合并去重复制。

---

## 6. OAuth 2.0 PKCE 与 MusicKit 双端配置清单

### 6.1 Google OAuth 2.0 PKCE 认证时序

原生 iOS App 属于公开客户端（Public Client），不携带 `client_secret`，严格遵循 RFC 7636（PKCE）与 Google 原生 iOS 客户端规范：

```mermaid
sequenceDiagram
    participant App as "PlaylistBridge (GoogleOAuthPKCEService)"
    participant AuthSession as "ASWebAuthenticationSession"
    participant GoogleAuth as "accounts.google.com/o/oauth2/v2/auth"
    participant GoogleToken as "oauth2.googleapis.com/token"
    participant Keychain as "KeychainTokenStore"

    App->>App: "生成 32B 随机 code_verifier 与 SHA256 Base64URL code_challenge"
    App->>AuthSession: "启动会话 (callbackURLScheme = REVERSED_CLIENT_ID, prefersEphemeral = false)"
    AuthSession->>GoogleAuth: "GET 授权页 (client_id, redirect_uri, scope=youtube, code_challenge, S256, state)"
    GoogleAuth-->>AuthSession: "用户登录同意后 302 重定向至 com.googleusercontent.apps.<PREFIX>:/oauth2redirect?code=...&state=..."
    AuthSession-->>App: "回传 callbackURL"
    App->>App: "校验 state 一致性并提取 authorization code"
    App->>GoogleToken: "POST code + code_verifier + client_id + redirect_uri (无 client_secret)"
    GoogleToken-->>App: "返回 access_token, refresh_token, expires_in"
    App->>Keychain: "以 kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly 安全存储 Token"
    Note over App,Keychain: "后续 API 调用前检查过期时间(提前 5 分钟)或遇 401 时，使用 Actor 单飞锁并发安全刷新 access_token"
```

### 6.2 `Config.xcconfig` 注入清单（严禁硬编码凭据）

在工程根目录提供 `Config.base.xcconfig`（含安全占位默认值，通过 `#include? "Config.xcconfig"` 覆盖，保证仓库克隆后可直接 `xcodegen generate` 编译 M1/测试模式）与 `Config.xcconfig.example`（纳入 Git）。开发者本地复制后者为 `Config.xcconfig`（加入 `.gitignore`，严禁提交真实凭据）：

| 配置键 | 说明 | 示例值 |
| --- | --- | --- |
| `DEVELOPMENT_TEAM` | Apple 开发者 Team ID | `ABCDE12345` |
| `PRODUCT_BUNDLE_IDENTIFIER` | App Bundle ID（需与 Apple App ID 及 Google iOS OAuth 客户端一致） | `com.yourname.playlistbridge` |
| `GOOGLE_OAUTH_CLIENT_ID` | Google Cloud Console 创建的 **iOS 类型** OAuth Client ID | `1234567890-xxxx.apps.googleusercontent.com` |
| `GOOGLE_OAUTH_REVERSED_CLIENT_ID` | 上述 Client ID 反转域名前缀（用于 URL Scheme） | `com.googleusercontent.apps.1234567890-xxxx` |
| `GOOGLE_OAUTH_REDIRECT_URI` | 完整回调 URI（注意 `.xcconfig` 中必须写单斜杠 `:/`，避免 `//` 被 Xcode 解析为行注释！） | `$(GOOGLE_OAUTH_REVERSED_CLIENT_ID):/oauth2redirect` |

> **说明**：YouTube Data API v3 的 `search.list`、`playlists.insert` 与 `playlistItems.insert` 均使用 OAuth 2.0 `Authorization: Bearer <access_token>` 鉴权，因此**无需**额外配置公开 `YOUTUBE_DATA_API_KEY`。

**`Info.plist` 关键映射项**：
- `NSAppleMusicUsageDescription`：向用户解释访问媒体库与创建歌单的原因（缺失该键在真机调用 MusicKit 会直接崩溃）；
- `CFBundleURLTypes` -> `CFBundleURLSchemes`：`[ "$(GOOGLE_OAUTH_REVERSED_CLIENT_ID)" ]`；
- 自定义键 `GOOGLE_OAUTH_CLIENT_ID` = `$(GOOGLE_OAUTH_CLIENT_ID)`、`GOOGLE_OAUTH_REDIRECT_URI` = `$(GOOGLE_OAUTH_REDIRECT_URI)`，供 `AppConfig.swift` 运行时读取并校非空。

### 6.3 Google Cloud Console 配置检查清单

1. 登录 [Google Cloud Console](https://console.cloud.google.com/)，新建项目（如 `PlaylistBridge`）；
2. 在 **APIs & Services → Library** 中启用 **YouTube Data API v3**；
3. 配置 **OAuth consent screen**：
   - 选择 **External**（个人使用保持 **Testing** 状态即可，无需提交 Google 敏感 Scope 审核，但 `refresh_token` 有效期通常为 7 天，过期后重新走一次登录即可；已由 App 内 `tokenExpired` 状态平滑引导）；
   - 添加 Scope：`https://www.googleapis.com/auth/youtube`；
   - 在 **Test users** 中添加个人 Google/YouTube 账号邮箱；
4. 在 **Credentials → Create Credentials → OAuth client ID** 选择应用类型为 **iOS**：
   - 填写与 `PRODUCT_BUNDLE_IDENTIFIER` 完全一致的 Bundle ID；
   - 复制生成的 Client ID 与 iOS URL Scheme（`com.googleusercontent.apps.xxx`）填入 `Config.xcconfig`。

### 6.4 Apple Developer Portal & MusicKit 配置检查清单

1. **App ID 与 Service 启用（付费开发者账号，$99/年）**：
   - 在 Apple Developer Portal 注册显式 App ID（匹配 `PRODUCT_BUNDLE_IDENTIFIER`）；
   - 在 **App Services** 选项卡中勾选 **MusicKit**（iOS 15+ 原生 `MusicKit` 会自动为启用该服务的 App ID 签发 Developer Token 与 User Token，无需在客户端硬编码 `.p8` 私钥或手动生成 JWT）；
   - Xcode 中开启 `Automatically manage signing` 关联对应 Team，或下载包含 MusicKit 服务的最新 Provisioning Profile。
2. **真机测试前提条件**：
   - 必须使用 **iPhone 真机**（iOS 模拟器不支持部分 MusicKit 用户库写入与订阅态完整验证）；
   - 真机登录的 Apple ID 须拥有有效 **Apple Music 订阅**，且在「系统设置 → 音乐」中打开 **「同步资料库（Sync Library）」**。
3. **无付费 Apple Developer 账号用户的免费测试方案**：
   - 可先使用个人免费 Apple ID 签名装机，在 App「设置」中开启 **「Apple Music 测试模式（iTunes Search API）」** 来验证 QQ 歌单导入、文本清洗、繁简转换与 Apple Music 匹配打分；
   - **YouTube Music** 全流程（PKCE 登录、InnerTube 检索、Data API v3 创建与写入歌单、断点续传）不依赖 Apple MusicKit 服务，使用免费个人签名即可在真机完整运行测试。

---

## 7. 六步实施路线图与验收标准

| 步骤 | 阶段目标 | 核心交付物 | 验收标准 |
| --- | --- | --- | --- |
| **Step 1** | **架构设计**（当前） | `ARCHITECTURE.md` | 架构分层、统一协议、模型定义、配额策略、OAuth 与 MusicKit 清单完整无歧义 |
| **Step 2** | **M1 工程骨架与 UI** | `project.yml`、`Config.xcconfig.example`、`Info.plist`、全套 Models / Protocols、`AppContainer`、`MockMusicDestinationService`、SwiftUI 全流程页面 | XcodeGen 可生成 `.xcodeproj`，内置 Mock 数据可完整走通「导入 → 选平台 → 匹配进度 → 双平台 Review → 导出报告」 |
| **Step 3** | **M2 QQ 音乐解析器 + 单测** | `QQPlaylistParser`、`QQLinkResolver`、`QQWebViewExtractor`、`Resources/qq_extract.js`、`PlainTextPlaylistParser`、`QQPlaylistParserTests` | 正则提取与 302 `disstid` 解析通过单测；WKWebView 支持懒加载滚动提取；纯文本分隔符与列序切换正确 |
| **Step 4** | **M3 清洗与匹配引擎 + 单测** | `TrackNormalizer`、`TrackMatchScorer`、`RateLimitedExecutor`、`MatchingCoordinator` 及对应 XCTest | 繁简互转、后缀剥离、多歌手拆分、非意图降权打分边界清晰；限流器并发 `<=3`、间隔 `>=200ms`、429 退避通过单测 |
| **Step 5** | **M4 YouTube Music 模块** | `GoogleOAuthPKCEService`、`KeychainTokenStore`、`YouTubeInnerTubeClient`、`YouTubeDataAPIClient`、`YouTubeMusicService`、`MigrationStore`、`YouTubeMusicServiceTests` | 真机完成 PKCE 授权与 Keychain 持久化；InnerTube Songs 检索零配额可用；Data API v3 写入与 `403 quotaExceeded` 断点续传通过单测与集成验证 |
| **Step 6** | **M5 Apple Music 与部署指南** | `AppleMusicService`、`ITunesSearchClient`、`AppleMusicServiceTests`、`DEPLOYMENT_GUIDE.md` | iTunes 测试模式与 `MusicKit` 100 首分批写入、断点恢复逻辑就绪；输出完整的双端控制台配置与真机部署指南 |
