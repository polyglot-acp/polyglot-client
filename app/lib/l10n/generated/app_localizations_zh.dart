// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Chinese (`zh`).
class AppLocalizationsZh extends AppLocalizations {
  AppLocalizationsZh([String locale = 'zh']) : super(locale);

  @override
  String get appTitle => 'Polyglot';

  @override
  String get commonCancel => '取消';

  @override
  String get commonClose => '关闭';

  @override
  String get commonSave => '保存';

  @override
  String get commonReset => '重置';

  @override
  String get commonDelete => '删除';

  @override
  String get commonClear => '清空';

  @override
  String get commonRefresh => '刷新';

  @override
  String get commonRefreshAll => '全部刷新';

  @override
  String get commonChecking => '检查中…';

  @override
  String get commonDone => '完成';

  @override
  String get commonApply => '应用';

  @override
  String get commonOn => '开启';

  @override
  String get commonOff => '关闭';

  @override
  String get commonDefault => '默认';

  @override
  String get commonCustom => '自定义';

  @override
  String get commonSystem => '跟随系统';

  @override
  String get commonBrowse => '浏览…';

  @override
  String get commonOpen => '打开';

  @override
  String get commonCopy => '复制';

  @override
  String get commonCopied => '已复制';

  @override
  String get commonSubmit => '提交';

  @override
  String get commonDecline => '拒绝';

  @override
  String get commonNext => '下一步';

  @override
  String get commonSend => '发送';

  @override
  String get commonStop => '停止';

  @override
  String toggleSidebarTooltip(String shortcut) {
    return '切换侧边栏 ($shortcut)';
  }

  @override
  String toggleContextPanelTooltip(String shortcut) {
    return '切换右侧面板 ($shortcut)';
  }

  @override
  String commandPaletteTooltip(String shortcut) {
    return '命令面板 ($shortcut)';
  }

  @override
  String quickPromptButtonTooltip(String shortcut) {
    return '快速提问悬浮窗 ($shortcut)';
  }

  @override
  String get reviewWithButton => '切换模型审查…';

  @override
  String get reviewWithTooltip => '分叉并使用其他模型审查当前会话';

  @override
  String planProgressTooltip(int completed, int total) {
    return '计划：已完成 $completed / $total — 点击打开计划面板';
  }

  @override
  String planPillLabel(int completed, int total) {
    return '计划 $completed/$total';
  }

  @override
  String get newSession => '新建会话';

  @override
  String get heroTitlePrefix => '今天想一起';

  @override
  String get heroTitleAccent => '探索';

  @override
  String get heroTitleSuffix => '什么？';

  @override
  String get manageAgentsLink => '管理 Agent →';

  @override
  String modelsCount(int count) {
    return '$count 个模型';
  }

  @override
  String get sidebarNewThread => '新建会话';

  @override
  String get sidebarNoSessions => '暂无会话。';

  @override
  String get sidebarPinned => '已置顶';

  @override
  String get sidebarToday => '今天';

  @override
  String get sidebarEarlier => '更早';

  @override
  String get sidebarSettings => '设置';

  @override
  String get sidebarPinThread => '置顶会话';

  @override
  String get sidebarUnpinThread => '取消置顶';

  @override
  String get sidebarCloseThread => '关闭会话';

  @override
  String get sidebarGeneralThread => '通用对话';

  @override
  String get dragResizeSidebarTooltip => '拖动调整侧边栏宽度（双击重置）';

  @override
  String get dragResizePanelTooltip => '拖动调整右侧面板宽度（双击重置）';

  @override
  String get tabReview => '审查';

  @override
  String get tabPlan => '计划';

  @override
  String get tabSubagents => '子代理';

  @override
  String get subagentsEmptyTitle => '当前会话暂无子代理';

  @override
  String get subagentsEmptySubtitle => '由当前 Agent 派生的子代理执行轨迹会隔离展示在此，不打断主时间线。';

  @override
  String get subagentsReadOnlyNotice => '只读轨迹 · 由父代理统一调度';

  @override
  String subagentsStepCount(int count) {
    return '$count 步';
  }

  @override
  String get subagentStatusRunning => '运行中';

  @override
  String get subagentStatusIdle => '空闲';

  @override
  String get subagentStatusCompleted => '已完成';

  @override
  String get subagentStatusFailed => '失败';

  @override
  String get subagentStatusCancelled => '已取消';

  @override
  String get tabChanges => '变更';

  @override
  String get tabUsage => '用量';

  @override
  String get tabLog => '日志';

  @override
  String get planEmptyTitle => '暂无活动计划。';

  @override
  String get planEmptySubtitle => '当 Agent 发布分步计划更新时，进度将实时显示在此处。';

  @override
  String get planMissionTrajectory => '任务轨迹';

  @override
  String get planMissionComplete => '任务完成';

  @override
  String get planActiveBurn => '推进中';

  @override
  String get planStandby => '待命';

  @override
  String get changesEmptyTitle => '暂无文件变更。';

  @override
  String get changesEmptySubtitle => '本次会话中修改或创建的文件将显示在此处。';

  @override
  String get changesDeletedBadge => '已删除';

  @override
  String get logEmptySubtitle => '连接后，ACP 协议帧与 Agent stderr 输出将实时显示在此处。';

  @override
  String get logFilterAll => '全部';

  @override
  String get logCopyDiagnostics => '复制脱敏诊断信息';

  @override
  String get logCopiedDiagnostics => '已复制脱敏诊断信息';

  @override
  String get logClearLogs => '清空日志';

  @override
  String get composerPlaceholderHero => '输入任何问题，/ 唤起命令，@ 引用文件…';

  @override
  String composerPlaceholderActive(String agentName) {
    return '回复 $agentName…';
  }

  @override
  String get composerAttachTooltip => '添加图片或工作区文件 (@)';

  @override
  String get composerAttachImage => '添加图片…';

  @override
  String get composerAttachFile => '添加文件…';

  @override
  String get composerAttachFolder => '添加文件夹…';

  @override
  String get composerWriteTab => '编辑';

  @override
  String get composerSplitTab => '分栏';

  @override
  String get composerPreviewTab => '预览';

  @override
  String composerFocusModeTooltip(String shortcut) {
    return '打开专注编辑模式 ($shortcut)';
  }

  @override
  String get composerDropOverlayTitle => '拖放文件或图片以添加附件';

  @override
  String get composerDropOverlaySubtitle => '图片、代码文件与文件夹将直接添加到当前提示词';

  @override
  String get composerPastedImageName => '剪贴板图片';

  @override
  String get composerNoFolder => '无文件夹';

  @override
  String get composerOpenFolder => '打开文件夹…';

  @override
  String get composerRecentWorkspaces => '最近工作区';

  @override
  String get approvalNeededTitle => '需要确认';

  @override
  String get approvalFullDiff => '完整 Diff';

  @override
  String get approvalCancelEsc => '取消 (Esc)';

  @override
  String get approvalNotificationTitle => 'Polyglot — 需要确认';

  @override
  String get approvalNotificationFallback => 'Agent 需要你的授权才能继续执行';

  @override
  String get questionTitle => '提问';

  @override
  String questionStepTitle(int current, int total) {
    return '问题 $current / $total';
  }

  @override
  String get questionActionRequired => '需要操作';

  @override
  String get questionOtherHint => '其他 — 输入你的自定义回答…';

  @override
  String get paletteSearchHint => '搜索命令、会话或消息…';

  @override
  String get paletteNoMatchingCommands => '没有匹配的命令或会话。';

  @override
  String get paletteSessionsSection => '会话与消息';

  @override
  String get cmdFindInThread => '在当前会话中查找';

  @override
  String get cmdExportMarkdown => '导出会话为 Markdown…';

  @override
  String get cmdCopyMarkdown => '复制会话为 Markdown';

  @override
  String get cmdCopyDiagnostics => '复制脱敏诊断信息';

  @override
  String get transcriptFindPlaceholder => '在当前会话中查找…';

  @override
  String get transcriptNoMatches => '无匹配项';

  @override
  String get cmdCatSession => '会话';

  @override
  String get cmdCatView => '视图';

  @override
  String get cmdCatAgent => 'Agent';

  @override
  String get cmdCatAppearance => '外观';

  @override
  String get cmdCatWorkspace => '工作区';

  @override
  String get cmdCatSkills => '技能';

  @override
  String get cmdCatApp => '应用';

  @override
  String get cmdToggleCommandPalette => '打开/关闭命令面板';

  @override
  String get cmdNewSession => '新建会话';

  @override
  String get cmdForkReview => '使用其他 Agent 审查…';

  @override
  String get cmdToggleSidebar => '切换侧边栏';

  @override
  String get cmdToggleContextPanel => '切换右侧面板';

  @override
  String get cmdOpenReview => '打开审查与预览';

  @override
  String get cmdOpenPlan => '打开计划面板';

  @override
  String get cmdOpenChanges => '打开变更面板';

  @override
  String get cmdOpenUsage => '打开用量面板';

  @override
  String get cmdOpenLog => '打开 ACP 日志面板';

  @override
  String get cmdApproveOnce => '批准待确认操作（仅本次）';

  @override
  String get cmdApproveAlways => '始终批准待确认操作';

  @override
  String get cmdRejectPermission => '拒绝待确认操作';

  @override
  String get cmdAddCustomAgent => '添加自定义 ACP Agent…';

  @override
  String get cmdRecheckAgents => '重新检测本地 Agent';

  @override
  String get cmdStopAgent => '停止当前回复';

  @override
  String get cmdToggleGlow => '切换辉光层（可选）';

  @override
  String get cmdFocusComposer => '聚焦输入框';

  @override
  String get cmdOpenWorkspace => '打开工作区文件夹…';

  @override
  String get cmdOpenSettings => '打开设置…';

  @override
  String get cmdManageAgents => '管理 ACP Agent…';

  @override
  String get cmdOpenUsageSettings => '打开账号用量与限额…';

  @override
  String get cmdOpenSkillsSettings => 'Skills Hub：管理跨 Provider 技能';

  @override
  String get cmdOpenShortcutsSettings => '自定义快捷键…';

  @override
  String get cmdToggleQuickPrompt => '切换快速提问悬浮窗';

  @override
  String get cmdThemeSystem => '主题：跟随系统';

  @override
  String get cmdThemeDark => '主题：深色';

  @override
  String get cmdThemeLight => '主题：浅色';

  @override
  String get cmdLanguageSystem => '语言：跟随系统';

  @override
  String get cmdLanguageEnglish => '语言：English';

  @override
  String get cmdLanguageZhHans => '语言：简体中文';

  @override
  String get settingsTitle => '设置';

  @override
  String get settingsTabAppearance => '外观';

  @override
  String get settingsTabAgents => 'Agent';

  @override
  String get settingsTabSkills => '技能';

  @override
  String get settingsTabShortcuts => '快捷键';

  @override
  String get settingsTabUsage => '用量';

  @override
  String get settingsTabWorkspace => '工作区';

  @override
  String get settingsThemeAccentHeading => '主题与强调色';

  @override
  String get settingsThemeSystem => '跟随系统';

  @override
  String get settingsThemeLight => '浅色';

  @override
  String get settingsThemeDark => '深色';

  @override
  String get settingsLanguageHeading => '界面语言';

  @override
  String get settingsLanguageSubtitle => '在 English 与简体中文之间切换界面文案';

  @override
  String get settingsLanguageSystem => '跟随系统';

  @override
  String get settingsLanguageEnglish => 'English';

  @override
  String get settingsLanguageZhHans => '简体中文';

  @override
  String get settingsGlowTitle => '可选辉光层';

  @override
  String get settingsGlowSubtitle => '为活动状态图标增加柔和光晕';

  @override
  String get settingsFileIconsTitle => '文件图标包';

  @override
  String get settingsFileIconsSubtitle => '用于 @引用、Diff 与变更列表的内置 SVG 图标';

  @override
  String get settingsAtmosphereTitle => '动态背景';

  @override
  String get settingsAtmosphereSubtitle => '主界面空状态背后的动态视觉背景插件，可随时关闭';

  @override
  String get settingsAcpProvidersHeading => 'ACP 提供商';

  @override
  String get settingsDeveloperDiagnosticsTitle => '开发者诊断';

  @override
  String get settingsDeveloperDiagnosticsSubtitle => '显示 ACP 日志面板、原始协议帧与本地存储指标';

  @override
  String get settingsSubscriptionLimitsHeading => '订阅限额';

  @override
  String get settingsSubscriptionLimitsSubtitle =>
      '跨已连接提供商的 5 小时滚动与每周限额，可按需刷新。';

  @override
  String get settingsDefaultWorkspaceLabel => '默认工作区';

  @override
  String get settingsDefaultWorkspaceHint => '选择默认项目文件夹…';

  @override
  String get settingsDefaultWorkspaceFooter => '新建会话时自动选中该工作区';

  @override
  String get settingsFilePreviewsHeading => '文件预览与外部编辑器';

  @override
  String get settingsOpenFileLinksTitle => '点击 file:// 链接时打开方式';

  @override
  String get settingsOpenFileLinksSubtitle =>
      '代码、Markdown 与 SVG 在侧栏预览；图片在灯箱中打开';

  @override
  String get settingsBuiltInPreview => '内置预览';

  @override
  String get settingsExternalEditor => '外部编辑器';

  @override
  String get settingsDefaultMarkdownViewTitle => 'Markdown 默认视图';

  @override
  String get settingsDefaultMarkdownViewSubtitle => '随时可在预览标题栏切换渲染视图、代码或 Diff';

  @override
  String get settingsRendered => '渲染视图';

  @override
  String get settingsCodeAndDiff => '代码与 Diff';

  @override
  String get settingsExecutableOverridesHeading => '可执行文件路径覆盖';

  @override
  String get shortcutsSearchHint => '按操作名称或快捷键筛选…';

  @override
  String get shortcutsResetAll => '全部重置';

  @override
  String get shortcutsResetOne => '恢复默认';

  @override
  String get shortcutsRecordPrompt => '请按下快捷键…';

  @override
  String get shortcutsClickToRecord => '点击录制快捷键';

  @override
  String get shortcutsNotBound => '未绑定';

  @override
  String shortcutsConflictWarning(String commandTitle) {
    return '与「$commandTitle」快捷键冲突。';
  }

  @override
  String get shortcutsConflictReassign => '强制替换';

  @override
  String get shortcutsInAppHeading => '应用内快捷键';

  @override
  String get shortcutsGlobalHeading => '快速提问全局热键';

  @override
  String get shortcutsQuickPromptEnableTitle => '启用快速提问悬浮窗';

  @override
  String get shortcutsQuickPromptEnableSubtitle => '在桌面任意位置按下热键即可呼出紧凑置顶输入框';

  @override
  String get shortcutsQuickPromptHotkeyLabel => '全局呼出热键';

  @override
  String get shortcutsQuickPromptTargetLabel => '默认目标会话';

  @override
  String get shortcutsQuickPromptTargetRecent => '最近会话';

  @override
  String get shortcutsQuickPromptTargetGeneral => '新建通用对话';

  @override
  String get shortcutsQuickPromptStatusActive => '已生效';

  @override
  String get shortcutsQuickPromptStatusDisabled => '已停用';

  @override
  String get shortcutsQuickPromptStatusUnsupported => '当前环境不可用';

  @override
  String get shortcutsQuickPromptStatusConflict => '注册失败 — 可能与其他应用热键冲突';

  @override
  String get shortcutsQuickPromptTestOpen => '立即打开';

  @override
  String get shortcutsCustomizedBadge => '已修改';

  @override
  String get shortcutsNoResults => '没有匹配的快捷键。';

  @override
  String get shortcutsRecorderHint => '需包含 Ctrl/⌘/Alt · 按 Esc 取消';

  @override
  String get quickPromptTitle => '快速提问';

  @override
  String get quickPromptPlaceholder => '输入任何问题，或直接粘贴截图…';

  @override
  String get quickPromptTargetRecent => '最近会话';

  @override
  String get quickPromptTargetNewGeneral => '新建通用对话';

  @override
  String get quickPromptExpandMain => '展开到主窗口';

  @override
  String get quickPromptDismissTooltip => '关闭快速提问 (Esc)';

  @override
  String get quickPromptApprovalNotice => '有待确认操作 — 展开主窗口查看';

  @override
  String get quickPromptQuestionNotice => 'Agent 发起了提问 — 展开主窗口回复';

  @override
  String quickPromptFooterHint(String expandShortcut) {
    return 'Enter 发送 · Shift+Enter 换行 · $expandShortcut 展开 · Esc 关闭';
  }

  @override
  String get quickPromptThinking => '思考中…';

  @override
  String get quickPromptWorking => '执行中…';

  @override
  String get quickPromptNoActiveSession => '将创建新的通用对话';

  @override
  String get quickPromptSwitchTargetTooltip => '选择最近会话或新建通用对话';

  @override
  String usagePercentLeft(int percent) {
    return '剩余 $percent%';
  }

  @override
  String get commonAdd => '添加';

  @override
  String get commonEdit => '编辑';

  @override
  String get commonConfigure => '配置';

  @override
  String get commonPause => '暂停';

  @override
  String get commonDiscard => '放弃';

  @override
  String get commonSignIn => '登录';

  @override
  String get commonSignOut => '退出登录';

  @override
  String get commonSigningOut => '正在退出…';

  @override
  String get commonWaiting => '等待中…';

  @override
  String get commonTesting => '测试中…';

  @override
  String get commonScanning => '扫描中…';

  @override
  String get commonSearching => '搜索中…';

  @override
  String get commonImporting => '导入中…';

  @override
  String get commonImport => '导入';

  @override
  String get commonRecheck => '重新检测';

  @override
  String get commonCheckAgain => '重新检查';

  @override
  String get commonDisconnect => '断开连接';

  @override
  String get commonAskAgent => '交由 Agent 处理';

  @override
  String get commonRemove => '移除';

  @override
  String get commonPin => '置顶';

  @override
  String get commonUnpin => '取消置顶';

  @override
  String get commonRetry => '重试';

  @override
  String get commonReconnect => '重新连接';

  @override
  String get commonPreview => '预览';

  @override
  String get commonSaveChanges => '保存更改';

  @override
  String get commonSelectWorkspace => '选择工作区';

  @override
  String get commonSelectFolder => '选择文件夹';

  @override
  String get commonSelectExecutable => '选择可执行文件';

  @override
  String get commonSelectDefaultWorkspace => '选择默认工作区';

  @override
  String get cmdCatPlugins => '插件';

  @override
  String get cmdCatSafety => '安全';

  @override
  String get cmdOpenBrowser => '打开内置浏览器';

  @override
  String get cmdOpenWebChipsSettings => '网页卡片：管理网站卡片插件与规则';

  @override
  String get cmdOpenBrowserSettings => '浏览器：内置浏览器、Edge/Chrome 导入与 CDP 登录共享';

  @override
  String get cmdOpenBuiltInBrowser => '打开 Polyglot 内置浏览器';

  @override
  String get cmdOpenComputerUseSettings => '桌面操控：系统权限引导与管理员访问配置';

  @override
  String get cmdComputerUseEmergencyStop => '桌面操控：触发紧急急停开关';

  @override
  String get cmdResumePromptQueue => '恢复已暂停的提示词队列';

  @override
  String get cmdClearPromptQueue => '清空排队中的提示词';

  @override
  String get tabBrowser => '浏览器';

  @override
  String get contextPanelViewHeading => '右侧面板视图';

  @override
  String get contextPanelDismissSwitcher => '关闭面板视图切换器';

  @override
  String contextPanelReviewCountOne(int count) {
    return '审查（$count 个文件）';
  }

  @override
  String contextPanelReviewCountMany(int count) {
    return '审查（$count 个文件）';
  }

  @override
  String get contextPanelReviewAndPreview => '审查与预览';

  @override
  String contextPanelPlanProgress(int completed, int total) {
    return '计划（$completed/$total）';
  }

  @override
  String contextPanelChangesCount(int count) {
    return '变更（$count 个文件）';
  }

  @override
  String get contextPanelBuiltInBrowser => '内置浏览器';

  @override
  String contextPanelUsageBadge(String badge) {
    return '用量（$badge）';
  }

  @override
  String get contextPanelUsageTooltip => '用量与订阅限额';

  @override
  String get sidebarSearchHint => '搜索会话…';

  @override
  String sidebarNoSearchMatches(String query) {
    return '没有找到匹配“$query”的会话。';
  }

  @override
  String sidebarMatchesHeading(int count) {
    return '匹配结果（$count）';
  }

  @override
  String get sidebarProjectsHeading => '项目';

  @override
  String get sidebarAddProjectTooltip => '添加或新建项目文件夹';

  @override
  String get sidebarNoProjectsHint => '暂无项目文件夹 — 点击 + 添加或新建';

  @override
  String sidebarNewInWorkspace(String label) {
    return '在 $label 中新建会话';
  }

  @override
  String sidebarAllWorktreesCount(int count) {
    return '所有 Worktree（$count）…';
  }

  @override
  String get sidebarRefreshWorktrees => '刷新 Worktree';

  @override
  String get sidebarEditProject => '编辑项目…';

  @override
  String get sidebarRemoveFromProjects => '从项目列表移除';

  @override
  String sidebarWorktreeCountBadge(int count) {
    return '$count 个分支';
  }

  @override
  String sidebarNewSessionInFolder(String name) {
    return '在 $name 中新建会话';
  }

  @override
  String get sidebarFolderActionsTooltip => '文件夹操作';

  @override
  String get sidebarReferenceInActiveSession => '在当前会话中引用';

  @override
  String get sidebarDeleteThread => '删除会话';

  @override
  String get sidebarDeleteThreadTitle => '删除此会话？';

  @override
  String sidebarDeleteThreadBody(String title) {
    return '确定要永久删除“$title”及其本地对话记录吗？此操作无法撤销。';
  }

  @override
  String get sidebarStatusApproval => '待确认';

  @override
  String get sidebarStatusWorking => '运行中';

  @override
  String get sidebarTimeNow => '刚刚';

  @override
  String sidebarTimeMinutes(int minutes) {
    return '$minutes分钟前';
  }

  @override
  String sidebarTimeHours(int hours) {
    return '$hours小时前';
  }

  @override
  String get sidebarTimeYesterday => '昨天';

  @override
  String sidebarTimeDays(int days) {
    return '$days天前';
  }

  @override
  String get projectFolderEditTitle => '编辑项目文件夹';

  @override
  String get projectFolderAddTitle => '添加项目文件夹';

  @override
  String get projectFolderEditSubtitle => '修改显示名称或将此项目重新绑定到其他目录';

  @override
  String get projectFolderAddSubtitle => '绑定现有工作区或在磁盘上新建目录';

  @override
  String get projectFolderPathLabel => '文件夹路径';

  @override
  String get projectFolderDisplayNameLabel => '显示名称';

  @override
  String get projectFolderDisplayNameOptional => '显示名称（可选）';

  @override
  String get projectFolderDefaultNameHint => '默认使用文件夹名称';

  @override
  String get projectFolderCreateIfMissingTitle => '若目录不存在则自动创建';

  @override
  String get projectFolderCreateIfMissingSubtitle => '保存时自动创建目标目录及缺失的父级目录。';

  @override
  String get projectFolderPinTitle => '置顶到项目列表顶部';

  @override
  String get projectFolderPinSubtitle => '在侧边栏中将此文件夹固定在其他项目上方。';

  @override
  String get projectFolderRemoveSafeNote => '日后移除项目不会删除磁盘上的实际文件';

  @override
  String get projectFolderBadgeGitRepo => 'GIT 仓库';

  @override
  String get projectFolderBadgeExists => '已存在';

  @override
  String get projectFolderBadgeUsedByOther => '已被其他项目使用';

  @override
  String get projectFolderBadgeInProjects => '已在项目中';

  @override
  String projectFolderBadgeWorktreeOf(String projectName) {
    return 'WORKTREE · $projectName';
  }

  @override
  String get projectFolderBadgeWillCreate => '将新建目录';

  @override
  String get projectFolderBadgeNotFound => '未找到';

  @override
  String get projectFolderBadgeNotAFolder => '不是文件夹';

  @override
  String get projectFolderBadgeUseAbsolute => '请使用绝对路径';

  @override
  String get projectFolderRelocateAndSave => '更改路径并保存';

  @override
  String get projectFolderCreateAndAdd => '创建并添加';

  @override
  String get projectFolderLinkWorktree => '关联 Worktree';

  @override
  String get projectFolderUpdateProject => '更新项目';

  @override
  String get projectFolderAddProject => '添加项目';

  @override
  String worktreesDialogTitle(String projectName) {
    return '$projectName · Worktrees';
  }

  @override
  String worktreesCountOne(int count) {
    return '$count 个 Worktree';
  }

  @override
  String worktreesCountMany(int count) {
    return '$count 个 Worktree';
  }

  @override
  String worktreesCountMatching(int filtered, int total) {
    return '匹配 $filtered / $total';
  }

  @override
  String worktreesDialogSubtitle(String countLabel) {
    return '选择一个 Worktree 以新建会话 · $countLabel';
  }

  @override
  String get worktreesSearchHint => '按分支、文件夹或路径筛选…';

  @override
  String get worktreesEmptyNone => '未在此项目中发现 Worktree。';

  @override
  String worktreesEmptyNoMatch(String query) {
    return '没有匹配“$query”的 Worktree。';
  }

  @override
  String get worktreesFooterHint => '↑↓ 切换 · Enter 新建会话 · Esc 关闭';

  @override
  String get worktreesBadgeMain => '主分支';

  @override
  String get worktreesBadgeRoot => '根目录';

  @override
  String get worktreesBadgeDetached => '游离 HEAD';

  @override
  String get settingsNavGroupGeneral => '常规';

  @override
  String get settingsNavGroupAgentsTools => 'AGENT 与工具';

  @override
  String get settingsNavGroupIntegrations => '集成与扩展';

  @override
  String get settingsTabNetwork => '网络';

  @override
  String get settingsTabNetworkTitle => '网络与代理';

  @override
  String get settingsTabWebChips => '网页卡片';

  @override
  String get settingsTabBrowser => '浏览器';

  @override
  String get settingsTabComputerUse => '桌面操控';

  @override
  String get settingsSubtitleAppearance => '主题、强调色、界面语言、辉光效果与文件图标';

  @override
  String get settingsSubtitleAgents => '内置 ACP 提供商、自定义 Agent 服务器与默认偏好设置';

  @override
  String get settingsSubtitleSkills => '集中式跨提供商斜杠技能与联合发现源';

  @override
  String get settingsSubtitleShortcuts => '全局快速提问热键与可自定义应用内快捷键';

  @override
  String get settingsSubtitleWebChips => '内联渐进展开网页卡片、图标来源、YAML 插件与自定义 URL 规则';

  @override
  String get settingsSubtitleBrowser => '内置侧边栏浏览器登录、Edge/Chrome 书签导入与 CDP 会话复用';

  @override
  String get settingsSubtitleComputerUse => '桌面自动化权限层级、安全急停开关、系统权限与受保护应用';

  @override
  String get settingsSubtitleUsage => '各已连接提供商的实时订阅限额窗口';

  @override
  String get settingsSubtitleWorkspace => '默认工作区路径、文件预览、提示词队列与可执行文件路径';

  @override
  String get settingsSubtitleNetwork =>
      'ACP Agent 的 SOCKS5 / HTTP 代理、内置浏览器代理开关与直连白名单';

  @override
  String settingsSessionDefaultsEyebrow(String agentName) {
    return '会话默认偏好 · $agentName';
  }

  @override
  String get settingsSessionDefaultsTitle => '默认审批与思考级别';

  @override
  String get settingsSessionDefaultsDesc =>
      '按 Agent 独立记忆，自动应用于新对话、快速提问以及切换提供商时。';

  @override
  String get settingsDefaultApprovalLabel => '默认审批级别';

  @override
  String get settingsDefaultThinkingLabel => '默认思考级别';

  @override
  String get settingsAgentDefaultOption => '跟随 Agent 默认';

  @override
  String get settingsThinkingClampHint => '若所选模型支持较少的思考档位，将自动向下匹配至最接近的可用级别。';

  @override
  String get settingsModePlan => '规划模式';

  @override
  String get settingsModeAskBeforeEdits => '编辑前询问';

  @override
  String get settingsModeAcceptEdits => '自动接受编辑';

  @override
  String get settingsModeAuto => '自动模式';

  @override
  String get settingsModeBypassPermissions => '跳过权限确认';

  @override
  String get settingsThinkingLow => '低';

  @override
  String get settingsThinkingMedium => '中';

  @override
  String get settingsThinkingHigh => '高';

  @override
  String get settingsThinkingExtra => '极高';

  @override
  String get settingsPromptQueueHeading => '提示词队列与即时发送';

  @override
  String get settingsBusyEnterTitle => 'Agent 运行时，按 Enter 键';

  @override
  String get settingsBusyEnterSubtitle => '按 Ctrl/⌘+Enter 自动执行另一操作';

  @override
  String get settingsBusyQueuesPrompt => '加入队列';

  @override
  String get settingsBusyInterruptsSends => '打断并立即发送';

  @override
  String get settingsPersistQueueTitle => '重启后保留排队中的提示词';

  @override
  String get settingsPersistQueueSubtitle =>
      '关闭时队列仅保存在内存中；开启时重启后会从 SQLite 恢复并保持暂停状态';

  @override
  String get settingsQueueEphemeral => '仅内存';

  @override
  String get settingsQueuePersist => '持久化';

  @override
  String get settingsExternalEditorTitle => '外部编辑器';

  @override
  String settingsExternalEditorSubtitle(String editorLabel) {
    return '用于预览、审查和变更面板中的「在 $editorLabel 中打开」按钮';
  }

  @override
  String get settingsExternalEditorTooltip => '选择外部编辑器预设';

  @override
  String get settingsCommandBadge => '命令';

  @override
  String get settingsExternalEditorOsDefault => '使用系统默认应用打开';

  @override
  String get settingsExternalEditorPresetsHint =>
      '预设：VS Code · Cursor · Zed · 系统默认';

  @override
  String get settingsImageThumbnailsTitle => '图片附件缩略图与灯箱预览';

  @override
  String get settingsImageThumbnailsSubtitle =>
      '在输入框和对话记录中显示紧凑缩略图，点击后在居中灯箱中查看大图';

  @override
  String settingsExecLabel(String agentName, String command) {
    return '$agentName 可执行文件 ($command)';
  }

  @override
  String settingsExecAutoDetectHint(String command) {
    return '从 PATH 自动检测 $command';
  }

  @override
  String get settingsExecLeaveBlank => '留空以自动检测';

  @override
  String get settingsExecAccount => '账号…';

  @override
  String get settingsAgentNotFound => '未在 PATH 中找到';

  @override
  String get settingsAgentSignInRequired => '需要登录';

  @override
  String get settingsAgentDefaultBadge => '默认';

  @override
  String get settingsAgentSetDefault => '设为默认';

  @override
  String get settingsAgentRemoveCustomTooltip => '移除自定义 Agent';

  @override
  String settingsDiagnosticsStorageSummary(
    String size,
    int sessions,
    int agents,
    int models,
  ) {
    return 'polyglot.db ($size) · $sessions 个会话 · $agents 个 Agent · $models 个缓存模型';
  }

  @override
  String get settingsDiagnosticsInMemory => '内存模式';

  @override
  String get settingsDiagnosticsOpenLogsFolder => '打开日志文件夹';

  @override
  String get settingsDiagnosticsCopied => '已复制诊断信息';

  @override
  String get settingsDiagnosticsCopy => '复制诊断信息';

  @override
  String get networkProxyEyebrow => '代理';

  @override
  String get networkProxyTitle => '应用代理';

  @override
  String get networkProxyDesc =>
      '配置 SOCKS5 或 HTTP 代理（等效于设置 HTTPS_PROXY / ALL_PROXY 启动）。应用于 ACP Agent 进程，并可选应用于内置浏览器。';

  @override
  String get networkEnableProxyTitle => '启用自定义代理';

  @override
  String get networkEnableProxySubtitle =>
      '向启动的 ACP Agent 注入 HTTP_PROXY、HTTPS_PROXY 与 ALL_PROXY 环境变量';

  @override
  String get networkProxyHint =>
      'socks5h://127.0.0.1:17890 或 http://127.0.0.1:7890';

  @override
  String get networkShellEnvDetected => '检测到终端环境变量：';

  @override
  String networkUseShellProxy(String url) {
    return '使用 $url';
  }

  @override
  String get networkBrowserEyebrow => '内置浏览器';

  @override
  String get networkBrowserTitle => '浏览器代理与直连白名单';

  @override
  String get networkBrowserDesc =>
      '选择 Polyglot 侧边栏浏览器是否使用上述代理，并配置始终跳过代理直连的内网主机或域名。';

  @override
  String get networkApplyBrowserProxyTitle => '对内置浏览器应用代理';

  @override
  String networkApplyBrowserProxyUsingUrl(String url) {
    return 'Chromium 将附带 --proxy-server=$url 启动';
  }

  @override
  String get networkApplyBrowserProxyWhenEnabled => '启用代理后将使用上方配置的代理地址';

  @override
  String get networkApplyBrowserProxyDirect => '内置浏览器直连网络（--no-proxy-server）';

  @override
  String get networkBypassTitle => '直连 / 不走代理白名单（内置浏览器）';

  @override
  String get networkBypassDesc =>
      '跳过代理直连的主机、IP 或通配符域名（例如 192.0.2.10、*.internal.example）。本地回环地址（localhost、127.0.0.1、::1）始终自动直连。';

  @override
  String get networkBrowserNeedsRestart => '内置浏览器当前仍使用旧代理参数运行，重启后即可立即生效。';

  @override
  String get networkBrowserRunningNote => '内置浏览器正在运行，可随时重启以重新加载代理参数。';

  @override
  String get networkRestartingBrowser => '正在重启…';

  @override
  String get networkRestartBrowser => '重启浏览器';

  @override
  String get networkNoticeCleared => '已清除自定义代理地址，Polyglot 将继承当前终端环境变量。';

  @override
  String networkNoticeSaved(String url) {
    return '已保存代理 $url，新建 ACP Agent 会话将自动使用。';
  }

  @override
  String get networkNoticeEnabledEmpty =>
      '已启用自定义代理 — 请在下方输入代理地址（例如 socks5h://127.0.0.1:17890）。';

  @override
  String networkNoticeEnabled(String url) {
    return '已启用自定义代理（$url）。';
  }

  @override
  String get networkNoticeDisabled => '已停用自定义代理，Polyglot 将继承当前终端环境变量。';

  @override
  String get networkNoticeBrowserProxyOn => '内置浏览器将通过代理访问网络（直连白名单除外）。';

  @override
  String get networkNoticeBrowserProxyOff =>
      '内置浏览器将直接连接网络（--no-proxy-server），跳过应用和系统代理。';

  @override
  String networkNoticeBypassAdded(String domains) {
    return '已将 $domains 添加到内置浏览器直连白名单。';
  }

  @override
  String get networkNoticeBrowserRestarted => '已使用最新代理配置重启内置浏览器。';

  @override
  String get networkNoticeBrowserRestartFailed => '无法重启内置浏览器。';

  @override
  String get networkProxyModeTitle => '代理路由模式';

  @override
  String get networkProxyModeInherit => '跟随环境';

  @override
  String get networkProxyModeCustom => '自定义代理';

  @override
  String get networkProxyModeDirect => '强制直连';

  @override
  String get networkProxyModeInheritDesc =>
      '继承当前终端与系统环境中的 HTTP_PROXY / HTTPS_PROXY / ALL_PROXY 变量。';

  @override
  String get networkProxyModeCustomDesc =>
      '将下方自定义代理覆写到启动的 ACP Agent、Relay Hub 及（可选）内置浏览器。';

  @override
  String get networkProxyModeDirectDesc =>
      '主动清空启动的 ACP Agent、Relay Hub 与内置浏览器的代理环境变量，忽略终端代理强制直连。';

  @override
  String get networkNoticeDirect =>
      '已切换为强制直连模式，新建 ACP Agent、Relay Hub 与内置浏览器将忽略终端代理变量。';

  @override
  String get networkTestProxy => '检测连通';

  @override
  String get networkTestingProxy => '检测中…';

  @override
  String networkProxyReachable(String url, int ms) {
    return '代理 $url 连通正常（$ms ms）。';
  }

  @override
  String networkProxyUnreachable(String url, String reason) {
    return '自定义代理 $url 检测失败：$reason';
  }

  @override
  String get networkProxyExternalBrowserNote =>
      'OAuth 登录弹出的外部系统浏览器遵循操作系统代理设置。若浏览器登录成功但回调换取 Token 失败，请确认上方自定义代理可用，或切换为“跟随环境”/“强制直连”。';

  @override
  String get networkApplyBrowserProxyForcedDirect =>
      '当前应用代理模式为“强制直连”，内置浏览器将直连网络（--no-proxy-server）。';

  @override
  String get browserSettingsEyebrow => '内置浏览器';

  @override
  String get browserSettingsTitle => 'Polyglot 桌面浏览器';

  @override
  String get browserSettingsDescOn =>
      '直接在 Polyglot 侧边栏中浏览网页并登录账号。登录状态将自动解锁私有链接预览与 AI 网页任务。';

  @override
  String get browserSettingsDescOff =>
      '侧边栏浏览器已关闭。开启后即可在 Polyglot 内浏览网页并解锁私有链接预览。';

  @override
  String get browserOpenLinksTitle => '在 Polyglot 内打开网页链接';

  @override
  String get browserOpenLinksSubtitleOn => '点击网页链接或预览卡片时，在 Polyglot 侧边栏中打开。';

  @override
  String get browserOpenLinksSubtitleOff => '点击网页链接或预览卡片时，使用系统默认浏览器打开。';

  @override
  String get browserSignInPrivateSites => '登录私有站点';

  @override
  String get browserOpenSideBrowser => '打开侧边栏浏览器';

  @override
  String get browserOpenSideBrowserTooltip => '在 Polyglot 侧边栏浏览器标签页中打开此页面';

  @override
  String get browserNoChromiumWarning =>
      '未检测到可供侧边栏浏览器使用的 Chromium 浏览器（Chrome 或 Edge）。请先安装 Chrome 或 Edge 以解锁内置浏览器。';

  @override
  String get browserAskAgentInstall => '让 Agent 安装';

  @override
  String get browserAskAgentInstallChromeTooltip =>
      '预填对话指令，按一次 Enter 即可让 Agent 安装 Chrome';

  @override
  String get browserCopyInstallCommand => '复制安装命令';

  @override
  String get browserChromeInstallDesc => 'Chrome 安装命令';

  @override
  String browserSignedInSitesCount(int count) {
    return '已登录站点（$count）';
  }

  @override
  String get browserNoSignedInSitesYet => '暂无已登录站点';

  @override
  String get browserAutoSavedBadge => '自动保存';

  @override
  String get browserSignedInSitesHint =>
      '在上方打开 GitHub、Linear 或 Notion 并登录一次 — Polyglot 会自动记住登录态，私有链接预览即可直接在对话中加载。';

  @override
  String browserMoreDomainsBadge(int count) {
    return '+$count 更多';
  }

  @override
  String get browserRefreshLogins => '刷新登录态';

  @override
  String get browserRefreshLoginsTooltip => '立即扫描已打开的浏览器，同步最新登录状态';

  @override
  String get browserSignOutClear => '退出并清空数据';

  @override
  String get browserSignOutClearTooltip => '清除 Polyglot 侧边栏浏览器中保存的所有登录态和浏览数据';

  @override
  String get browserAiEyebrow => 'AI 网页浏览';

  @override
  String get browserAiTitle => '允许 AI 浏览网页';

  @override
  String get browserAiDescOn => '允许对话中的 AI 助手打开网页、读取实时内容、填写表单并截取页面画面。';

  @override
  String get browserAiDescOff => 'AI 助手目前无法打开或操作网页。开启后即可在对话中执行网页任务。';

  @override
  String get browserModeHeading => '浏览引擎模式';

  @override
  String get browserModeEffectNote => '新建对话会话时生效。';

  @override
  String get browserModeBuiltIn => '内置引擎';

  @override
  String get browserModePlaywright => 'Playwright';

  @override
  String get browserModeDevTools => 'DevTools';

  @override
  String get browserOutcomeBuiltIn =>
      'AI 直接打开并操控 Polyglot 侧边栏浏览器，零配置开箱即用，适合读取页面、点击和输入。';

  @override
  String get browserOutcomePlaywrightExternal =>
      'AI 通过 Playwright 跨标签页操控你关联的 Edge 或 Chrome 窗口，完整保留已有网站登录态。';

  @override
  String get browserOutcomePlaywrightSide =>
      'AI 自动打开 Polyglot 多标签侧边栏浏览器，使用 Playwright 可靠完成表单填写、多标签操作与截图。';

  @override
  String get browserOutcomeDevToolsAutoChrome =>
      'AI 直连你已打开的 Chrome 窗口以检查控制台日志、网络请求与截图，并保留当前登录态。';

  @override
  String get browserOutcomeDevToolsExternal =>
      'AI 使用完整开发者工具检查你关联的 Edge 或 Chrome 窗口，获取控制台日志与网络详情。';

  @override
  String get browserOutcomeDevToolsSide =>
      'AI 自动打开 Polyglot 多标签侧边栏浏览器并启用完整开发者工具，支持控制台日志、网络请求与截图。';

  @override
  String browserNodeMissingWarning(String modeLabel) {
    return '$modeLabel 模式需要 Node.js。你可以按一次 Enter 让 Agent 自动安装、复制安装命令，或切回内置引擎。';
  }

  @override
  String get browserAskAgentSetup => '让 Agent 配置';

  @override
  String browserAskAgentSetupNodeTooltip(String modeLabel) {
    return '预填对话指令，按一次 Enter 让 Agent 安装 Node.js 与 $modeLabel';
  }

  @override
  String get browserNodeInstallDesc => 'Node.js 安装命令';

  @override
  String browserAskAgentSetupMode(String modeLabel) {
    return '让 Agent 配置 $modeLabel';
  }

  @override
  String browserAskAgentSetupModeTooltip(String modeLabel) {
    return '预填对话指令，按一次 Enter 预安装并验证 $modeLabel';
  }

  @override
  String get browserCopySetupCommand => '复制配置命令';

  @override
  String browserModeSetupDesc(String modeLabel) {
    return '$modeLabel 配置命令';
  }

  @override
  String get browserConnectOpenChromeTitle => '直接连接我已打开的 Chrome';

  @override
  String get browserConnectOpenChromeSubtitleOn =>
      'AI 直接使用已打开的 Chrome 标签页和登录态，无需重复登录（需 Chrome 144+ 并启用远程调试）。';

  @override
  String get browserConnectOpenChromeSubtitleOff =>
      'AI 将改用 Polyglot 侧边栏浏览器（或下方关联的外部浏览器）。';

  @override
  String get browserDesktopEyebrow => '桌面浏览器联动';

  @override
  String get browserDesktopTitle => 'Edge 与 Chrome 集成';

  @override
  String get browserDesktopDesc =>
      '可选将书签导入 Polyglot 地址栏自动补全，或从已登录的 Edge / Chrome 窗口共享网站登录态。';

  @override
  String get browserSuggestBookmarksTitle => '在地址栏推荐 Edge 或 Chrome 书签';

  @override
  String get browserSuggestBookmarksSubtitleOn =>
      '已导入的书签和最近访问将显示为地址栏补全建议；关闭后立即清除。';

  @override
  String get browserSuggestBookmarksSubtitleOff =>
      '未开启此选项前，Polyglot 绝不会读取你的 Edge 或 Chrome 配置文件。';

  @override
  String browserBookmarksReadySummary(
    int bookmarkCount,
    String bookmarkWord,
    int historyCount,
    String historyWord,
    String browserName,
    String profileName,
  ) {
    return '已就绪：来自 $browserName（$profileName）的 $bookmarkCount$bookmarkWord与 $historyCount$historyWord。';
  }

  @override
  String get browserBookmarkWordOne => '条书签';

  @override
  String get browserBookmarkWordMany => '条书签';

  @override
  String get browserHistoryWordOne => '条最近页面';

  @override
  String get browserHistoryWordMany => '条最近页面';

  @override
  String get browserBookmarksPrivacyNote =>
      '仅导入书签与最近访问标题 — 你的浏览器密码与登录凭据始终保持私密。';

  @override
  String get browserNoProfilesFound =>
      '未在此电脑上找到 Microsoft Edge 或 Google Chrome 配置文件。';

  @override
  String get browserReuseLoginsTitle => '复用已打开的 Edge 或 Chrome 窗口登录态';

  @override
  String get browserReuseLoginsSubtitleOn =>
      '私有链接预览与 AI 网页浏览将直接使用该 Edge 或 Chrome 窗口中已登录的网站会话。';

  @override
  String get browserReuseLoginsSubtitleOff => 'Polyglot 仅使用内置侧边栏浏览器，不连接外部浏览器。';

  @override
  String get browserCdpStep1 => '1. 打开可连接的浏览器窗口（或在 Chrome 中开启远程调试）：';

  @override
  String get browserOpenConnectableEdge => '启动可连接 Edge';

  @override
  String get browserOpenConnectableEdgeTooltip =>
      '启动一个专用的 Edge 窗口，供 Polyglot 安全共享登录态';

  @override
  String get browserOpenConnectableChrome => '启动可连接 Chrome';

  @override
  String get browserOpenConnectableChromeTooltip =>
      '启动一个专用的 Chrome 窗口，供 Polyglot 安全共享登录态';

  @override
  String get browserCopyChromeSetupLink => '复制 Chrome 配置链接';

  @override
  String get browserCopyChromeSetupLinkTooltip =>
      '复制 chrome://inspect/#remote-debugging 以便粘贴到 Chrome 地址栏';

  @override
  String get browserCopiedChromeSetupLinkNotice =>
      '已复制配置链接 — 请粘贴到 Chrome 地址栏并开启 Remote Debugging。';

  @override
  String get browserCdpStep2 => '2. 验证连接状态：';

  @override
  String get browserCheckConnection => '检测连接';

  @override
  String browserConnectedNoticeOne(String browserName, int tabCount) {
    return '已连接到 $browserName（$tabCount 个已打开标签页）。';
  }

  @override
  String browserConnectedNoticeMany(String browserName, int tabCount) {
    return '已连接到 $browserName（$tabCount 个已打开标签页）。';
  }

  @override
  String get browserNotConnectedNotice =>
      '尚未检测到可连接的浏览器。请先点击上方“启动可连接 Edge/Chrome”，然后重试检测连接。';

  @override
  String get browserYourBrowserFallback => '你的浏览器';

  @override
  String browserMacAccessDenied(String browserName) {
    return 'macOS 阻止了读取 $browserName 配置文件（Operation not permitted）。请在「系统设置 → 隐私与安全性 → 完全磁盘访问权限」中添加 /Applications/polyglot.app（若未列出请点击“+”），重启 Polyglot 后点击刷新。';
  }

  @override
  String browserGenericAccessDenied(String browserName) {
    return '读取 $browserName 配置文件时权限被拒绝。';
  }

  @override
  String get browserOpenFullDiskAccess => '打开完全磁盘访问权限';

  @override
  String get browserInstalledNoProfiles => '已检测到浏览器，但未找到用户配置文件。';

  @override
  String get browserBookmarksReady => '书签就绪';

  @override
  String get browserNoBookmarks => '无书签';

  @override
  String get browserRecentSitesReady => '历史记录就绪';

  @override
  String get browserNoHistory => '无历史记录';

  @override
  String browserImportProfileTooltip(String profileName) {
    return '将 $profileName 的书签与最近访问添加到 Polyglot 地址栏';
  }

  @override
  String browserNoticeOpenedUrl(String url) {
    return '已在 Polyglot 侧边栏浏览器中打开 $url。登录后私有链接预览将自动解锁。';
  }

  @override
  String get browserNoticeOpenFailed => '无法打开侧边栏浏览器。';

  @override
  String browserNoticeRefreshedLogins(int count) {
    return '已更新 $count 个已登录站点的会话状态。';
  }

  @override
  String get browserNoticeNoLoginsFound => '尚未发现已登录站点 — 请先在上方打开站点并完成登录。';

  @override
  String get browserNoticeSignedOutAll => '已退出所有站点并清除侧边栏浏览器保存的数据。';

  @override
  String browserNoticeCopiedCmd(String description, String cmd) {
    return '已将$description复制到剪贴板，请在终端粘贴运行：$cmd';
  }

  @override
  String browserNoticeImportedProfile(
    int bookmarkCount,
    int historyCount,
    String browserName,
    String profileName,
  ) {
    return '已将来自 $browserName（$profileName）的 $bookmarkCount 条书签与 $historyCount 条最近页面加入地址栏建议。';
  }

  @override
  String get browserNoticeImportFailed => '无法导入配置文件数据。';

  @override
  String get browserTabNewTab => '新标签页';

  @override
  String get browserTabNewTabTooltip => '新建标签页';

  @override
  String get browserTabBackTooltip => '后退';

  @override
  String get browserTabForwardTooltip => '前进';

  @override
  String get browserTabStopLoadingTooltip => '停止加载';

  @override
  String get browserTabReloadTooltip => '重新加载';

  @override
  String get browserTabAddressHint => '输入网址或搜索内容…';

  @override
  String browserTabSignedInTooltip(int count, String domains) {
    return '已登录站点（$count）：$domains — 点击刷新登录态';
  }

  @override
  String get browserTabPopOutTooltip => '弹出到独立窗口';

  @override
  String get browserTabOpenSystemTooltip => '在系统浏览器中打开';

  @override
  String get browserTabUnavailableTitle => '侧边栏浏览器不可用';

  @override
  String get browserTabPopOutAction => '弹出独立窗口 ↗';

  @override
  String get browserTabBrowserSettings => '浏览器设置';

  @override
  String get browserTabStartTitle => 'Polyglot 侧边栏浏览器';

  @override
  String get browserTabStartDesc => '在此登录一次后，私有链接预览将自动加载，AI 助手也可跨标签页读取或操作实时网页。';

  @override
  String browserTabImportedBookmarks(int count) {
    return '已导入书签（$count）';
  }

  @override
  String get browserTabDisabledTitle => '内置浏览器已停用';

  @override
  String get browserTabDisabledDesc =>
      '请在「设置 → 浏览器」中启用 Polyglot 桌面浏览器，以便在侧边栏中直接浏览和登录。';

  @override
  String get browserTabOpenBrowserSettings => '打开浏览器设置';

  @override
  String get browserTabStartingStatus => '正在启动侧边栏浏览器…';

  @override
  String get browserTabLoadingPage => '正在加载页面…';

  @override
  String get cuEyebrowDesktopControl => '桌面操控';

  @override
  String get cuTitle => '桌面操控';

  @override
  String get cuDescOn => '已开启 — Agent 可按下方规则查看屏幕、点击按钮、输入文本与切换窗口。新建会话或重新连接后生效。';

  @override
  String get cuDescOff =>
      '已关闭 — Agent 无法查看你的屏幕，也无法控制鼠标和键盘。开启后即可让 Agent 代你完成桌面操作。';

  @override
  String get cuAllowAgentsTitle => '允许对话 Agent 操控桌面';

  @override
  String get cuAllowAgentsSubtitleOn =>
      '已开启 — 新会话中的 Agent 可使用截屏、点击、滚动与输入等桌面动作。';

  @override
  String get cuAllowAgentsSubtitleOff => '已关闭 — 对话 Agent 无法请求任何桌面操控动作。';

  @override
  String get cuScopeTitle => 'Agent 可操控的窗口范围';

  @override
  String get cuScopeSubtitle => '决定 Agent 仅可操作普通应用，还是同时可以操控管理员权限窗口。';

  @override
  String get cuScopeNormalApps => '仅普通应用';

  @override
  String get cuScopeAdminAppsToo => '包含管理员应用';

  @override
  String get cuScopeWinAdminReady =>
      '包含管理员应用 — Agent 可同时操控普通应用和管理员窗口（如任务管理器或管理员 PowerShell）。';

  @override
  String get cuScopeWinAdminMissing =>
      '包含管理员应用 — 完成下方一次性管理员配置后，Agent 即可在管理员窗口中点击与输入；普通应用目前已可立即使用。';

  @override
  String get cuScopeWinNormal =>
      '仅普通应用 — 开箱即用，支持浏览器、编辑器、记事本等日常应用；管理员窗口保持受保护状态，无法被点击。';

  @override
  String get cuScopeMacElevated =>
      '包含管理员应用 — 使用个人钥匙串证书为 Polyglot.app 签名，以便 macOS 在应用更新后持久保留屏幕录制与辅助功能授权。';

  @override
  String get cuScopeMacNormal => '仅普通应用 — 使用 macOS 系统设置中的标准辅助功能与屏幕录制权限。';

  @override
  String get cuAskAgentSetupTooltip => '将现成的配置提示词填入输入框 — 按 Enter 即可发送';

  @override
  String get cuCopyAdminSetupCmd => '复制管理员配置命令';

  @override
  String get cuHideSetupScript => '隐藏配置脚本';

  @override
  String get cuInspectSetupScript => '查看配置脚本';

  @override
  String get cuEyebrowMethod => '操控后端';

  @override
  String get cuMethodTitle => 'Agent 操控屏幕的方式';

  @override
  String get cuMethodDesc => '选择让 Agent 直接操控当前桌面，还是在独立的虚拟桌面中运行。';

  @override
  String cuMethodConnectedBadge(String method) {
    return '$method · 已连接';
  }

  @override
  String get cuBackendAutomatic => '自动选择';

  @override
  String get cuBackendBuiltIn => '内置引擎';

  @override
  String get cuInstalledToolsHeading => '本机已安装的操控工具';

  @override
  String get cuCustomToolTitle => '自定义桌面操控工具';

  @override
  String get cuCustomToolDesc => '当 Agent 需要操控屏幕时，Polyglot 会自动启动该程序，空闲时自动停止。';

  @override
  String get cuCustomToolCmdHint => '程序或命令（例如 npx、uvx）';

  @override
  String get cuCustomToolArgsHint => '参数（可选，例如 -y windows-mcp）';

  @override
  String get cuEyebrowSafety => '安全护栏';

  @override
  String get cuSafetyTitle => '始终由你掌控';

  @override
  String get cuSafetyDesc => 'Agent 正在操控时屏幕四周会显示发光边框，你可随时暂停或立即中止。';

  @override
  String get cuBadgeStopped => '已急停';

  @override
  String get cuBadgeReady => '就绪';

  @override
  String get cuBadgeActiveNow => '操控中';

  @override
  String get cuBadgePaused => '已暂停';

  @override
  String get cuInstantStopTitle => '即时急停快捷键';

  @override
  String get cuInstantStopDesc => '在任意应用中按下即可立即停止 Agent，并取消所有待执行的点击与输入。';

  @override
  String get cuAskBeforeActionTitle => '点击或输入前征求我同意';

  @override
  String get cuAskBeforeActionSubtitleOn =>
      '已开启 — 每次鼠标点击、拖拽、按键或滚动前，Polyglot 都会请求你确认。';

  @override
  String get cuAskBeforeActionSubtitleOff =>
      '已关闭 — Agent 可连续执行点击、滚动与输入，无需逐步暂停确认。';

  @override
  String get cuPauseOnMouseTitle => '移动鼠标时自动暂停';

  @override
  String get cuPauseOnMouseSubtitleOn => '已开启 — 一旦移动物理鼠标，立即暂停 Agent 并将控制权交还给你。';

  @override
  String get cuPauseOnMouseSubtitleOff => '已关闭 — 移动鼠标不会中断 Agent 正在执行的操作。';

  @override
  String get cuSafetyPausedText => '桌面操控已暂停。需要 Agent 继续操作时请点击“恢复控制”。';

  @override
  String get cuSafetyActiveText => '当前有 Agent 正在操控你的屏幕。';

  @override
  String get cuSafetyIdleText => '如遇任何异常情况，可立即切断所有桌面操控动作。';

  @override
  String get cuResumeControl => '恢复控制';

  @override
  String get cuReleaseControl => '释放控制';

  @override
  String get cuEmergencyStop => '紧急急停';

  @override
  String get cuEyebrowPrivacy => '隐私保护';

  @override
  String get cuPrivacyTitle => '禁止 Agent 接触的应用';

  @override
  String get cuPrivacyDesc => 'Agent 无法查看、点击或输入下方列表中的任何应用。若其处于前台，桌面操作将被自动拦截。';

  @override
  String get cuNoProtectedApps => '暂未添加受保护应用。';

  @override
  String get cuAddAppHint => '要保护的应用名（例如 1Password、微信）';

  @override
  String get cuAddAppButton => '添加应用';

  @override
  String get cuEyebrowSystemCheck => '系统检测';

  @override
  String get cuSystemCheckTitle => '系统权限与快速测试';

  @override
  String get cuSystemCheckDescInitial =>
      '运行快速测试以确认 Polyglot 能安全读取当前打开的窗口（不会执行任何点击）。';

  @override
  String get cuSystemCheckDescReady =>
      '你的电脑已具备桌面操控条件。运行快速测试可查看 Agent 能识别哪些已打开窗口。';

  @override
  String get cuSystemCheckDescMissing => '请授予下方缺失的系统权限，以便 Agent 查看并操控你的桌面。';

  @override
  String get cuQuickTestButton => '快速测试';

  @override
  String get cuQuickTestPassed => '快速测试通过';

  @override
  String cuOpenWindowsFound(int count) {
    return '发现 $count 个打开的窗口';
  }

  @override
  String get cuAdminWindowTag => ' [管理员]';

  @override
  String get cuRevealApp => '在访达中显示应用';

  @override
  String get cuMacGuidanceStale =>
      '系统设置中仍显示 polyglot.app 已开启？更新或重装后该开关仍绑定在旧版本签名上。请点击上方“重置并重新打开”（或在列表中用“-”移除后再用“+”重新添加）以绑定新版本。';

  @override
  String get cuMacGuidanceAdHoc =>
      '已在 macOS 系统设置中开启？本地临时构建每次重装都会生成新签名，导致旧开关失效。请点击上方对应行的“重置失效项”（或在系统设置中先点“-”再点“+”）重新绑定。';

  @override
  String get cuMacGuidanceDefault =>
      '在系统设置中看不到 polyglot.app？请点击辅助功能 / 屏幕录制列表底部的“+”，选择 /Applications/polyglot.app（或直接从访达拖入）并开启开关。屏幕录制权限需退出并重新打开 Polyglot 后生效。';

  @override
  String cuSummaryAuto(String activeName) {
    return '自动选择 — 优先使用已安装的最佳工具（$activeName），未安装时自动回退至内置引擎。';
  }

  @override
  String get cuSummaryBuiltIn => '内置引擎 — 无需额外安装、开箱即用，适合基础点击、输入与窗口切换。';

  @override
  String get cuSummaryCustom => '自定义 — 将点击、截屏与输入委托给下方配置的自定义桌面自动化工具。';

  @override
  String get cuSummaryTerminator =>
      'Terminator — 通过读取真实按钮、菜单与文本框，快速精准地操控 Windows 实时应用。';

  @override
  String get cuSummaryPeekaboo => 'Peekaboo — 借助原生截屏与按钮识别，快速精准地操控 macOS 实时应用。';

  @override
  String get cuSummaryCua =>
      'CUA — 在独立虚拟桌面中运行 Agent（不干扰你的鼠标），或直连本地 / 远程 CUA 桌面。';

  @override
  String get cuCuaWhereRuns => 'CUA 运行位置';

  @override
  String get cuCuaWhereRunsDesc => '选择隔离的虚拟桌面，或直接连接到真实电脑。';

  @override
  String get cuCuaSandbox => '沙盒虚拟桌面';

  @override
  String get cuCuaDirect => '直连主机';

  @override
  String get cuCuaSandboxDesc =>
      '沙盒模式 — Agent 在独立容器或虚拟机桌面内工作，不移动你的鼠标，也不打断你正在使用的应用。';

  @override
  String get cuCuaDirectDesc =>
      '直连模式 — 默认操控本机（目标留空）。请运行下方一次性本地配置命令，使 CUA 可在本机接收桌面指令。';

  @override
  String get cuCuaSandboxHint => '沙盒名称（例如 dev）';

  @override
  String get cuCuaFindSandboxes => '查找沙盒';

  @override
  String get cuCuaAskCreateSandboxTooltip =>
      '预填对话指令让 Agent 创建 CUA 沙盒 — 按 Enter 即可发送';

  @override
  String get cuCuaCopyCreateSandbox => '复制创建沙盒命令';

  @override
  String get cuCuaCreateSandboxDesc => '创建沙盒命令';

  @override
  String get cuCuaTargetLabel => '目标电脑（可选 — 留空表示本机）';

  @override
  String get cuCuaTargetHint => '留空以操控本机（127.0.0.1:3211），或输入另一台机器的 IP:端口';

  @override
  String get cuCuaTokenLabel => '访问令牌（可选 — 仅当 CUA 配置输出令牌时粘贴）';

  @override
  String get cuCuaTokenHint => '如有输出请粘贴到此处（仅本地保密保存）';

  @override
  String get cuCuaAskLocalSetupTooltip =>
      '预填对话指令让 Agent 执行 CUA 本地主机配置 — 按 Enter 即可发送';

  @override
  String get cuCuaCopyLocalSetup => '复制一次性本地配置命令';

  @override
  String get cuCuaLocalSetupDesc => '一次性本地 CUA 配置命令（如打印令牌请粘贴到上方）';

  @override
  String get cuCuaFindTargets => '查找目标';

  @override
  String get cuToolStatusReady => '已安装，需要时将自动启动。';

  @override
  String get cuToolBadgeOnDemand => '按需运行';

  @override
  String get cuToolStatusOnDemand => '需要时自动运行；本地安装可显著加快启动速度。';

  @override
  String get cuToolBadgeWrongOs => '不适用于当前系统';

  @override
  String get cuToolStatusWrongOs => '仅适用于其他操作系统。';

  @override
  String get cuToolBadgeNotInstalled => '未安装';

  @override
  String get cuToolStatusNotInstalled => '在终端安装一次后点击刷新即可。';

  @override
  String cuToolAskAgentTooltip(String presetName) {
    return '预填对话指令，按一次 Enter 让 Agent 安装 $presetName';
  }

  @override
  String get cuToolCopyInstall => '复制安装命令';

  @override
  String cuToolInstallDesc(String presetName) {
    return '$presetName 安装命令';
  }

  @override
  String get cuCheckWinUiaTitle => '读取按钮与菜单';

  @override
  String get cuCheckWinUiaGranted => '已就绪 — Agent 可无额外弹窗地识别日常桌面应用界面。';

  @override
  String get cuCheckWinUiaMissing =>
      '无法验证 Windows 应用识别能力，请检查 PowerShell 后点击重新检测。';

  @override
  String get cuCheckWinDpiTitle => '多显示器点击精度';

  @override
  String get cuCheckWinDpiDetail => '已就绪 — 不同缩放比例和多显示器下的点击坐标均保持精准。';

  @override
  String get cuCheckWinCaptureTitle => '屏幕查看、点击与输入';

  @override
  String get cuCheckWinCaptureDetail => '已就绪 — 可立即用于浏览器、编辑器、记事本等常规应用。';

  @override
  String get cuCheckWinUiAccessTitle => '管理员权限应用（可选）';

  @override
  String get cuCheckWinUiAccessGranted => '已就绪 — Agent 也可以在管理员窗口中点击与输入。';

  @override
  String get cuCheckWinUiAccessMissing =>
      '可选 — 仅当你需要 Agent 操控任务管理器等管理员窗口时才需要配置。';

  @override
  String get cuCheckMacSandboxTitle => '桌面自动化访问';

  @override
  String get cuCheckMacSandboxDetail =>
      '已就绪 — Polyglot 已配置好申请 macOS 屏幕与应用控制权限。';

  @override
  String get cuCheckMacAccTitleStale => '辅助功能权限 · 更新后已失效';

  @override
  String get cuCheckMacAccTitle => '辅助功能权限';

  @override
  String get cuCheckMacAccGranted => '已授权 — Agent 可读取应用按钮并发送点击或按键。';

  @override
  String get cuCheckMacAccStale =>
      '系统设置可能仍为旧版本签名显示已开启。请点击“重置并重新打开”清理旧记录，然后重新开启 Polyglot。';

  @override
  String get cuCheckMacAccMissing =>
      'Agent 需要此权限才能在 macOS 应用中点击与输入。请点击“打开辅助功能”注册 Polyglot，然后勾选 polyglot.app（或点“+”添加）。';

  @override
  String get cuCheckMacScreenTitleStale => '屏幕录制权限 · 更新后已失效';

  @override
  String get cuCheckMacScreenTitle => '屏幕录制权限';

  @override
  String get cuCheckMacScreenGranted => '已授权 — Agent 可查看已打开窗口的屏幕截图。';

  @override
  String get cuCheckMacScreenStale =>
      '系统设置可能仍为旧版本签名显示已开启。请点击“重置并重新打开”清理旧记录，开启后重启 Polyglot。';

  @override
  String get cuCheckMacScreenMissing =>
      'Agent 需要此权限才能看到你的屏幕与窗口。请点击“打开屏幕录制”，勾选 polyglot.app（或点“+”添加），然后重启 Polyglot。';

  @override
  String get cuCheckMacSigningTitle => '更新后持久保留权限（可选）';

  @override
  String get cuCheckMacSigningGranted => '已就绪 — 应用更新后你的 macOS 权限将保持有效。';

  @override
  String get cuCheckMacSigningMissing =>
      '可选 — 为本地构建签名一次，避免每次更新后 macOS 重复要求重新授权。';

  @override
  String get cuActionResetReopen => '重置并重新打开';

  @override
  String get cuActionOpenAccessibility => '打开辅助功能';

  @override
  String get cuActionOpenScreenRecording => '打开屏幕录制';

  @override
  String get cuActionCopySigningGuide => '复制签名指南';

  @override
  String get cuActionResetStale => '重置失效项';

  @override
  String get cuCheckAskAgentTooltip => '在输入框中预填配置提示词 — 按 Enter 即可发送';

  @override
  String get cuNoticeCuaDirectLocal => '已保存 — CUA 直连将作用于本机（127.0.0.1:3211）。';

  @override
  String cuNoticeCuaDirectTarget(String target) {
    return '已保存 — CUA 直连将作用于 $target。';
  }

  @override
  String get cuNoticeCuaSandboxSaved => '已保存 CUA 沙盒设置，Agent 将在下次操作时使用该虚拟桌面。';

  @override
  String get cuNoticeCustomSaved => '已保存自定义桌面操控工具。';

  @override
  String get cuNoticeAdminCmdCopied =>
      '已复制一次性管理员配置命令。请粘贴到管理员 PowerShell 窗口中运行以启用管理员应用操控。';

  @override
  String get cuNoticeMacSigningCopied => '已将 macOS 个人签名指南复制到剪贴板。';

  @override
  String get cuPermScreenRecording => '屏幕录制';

  @override
  String get cuPermAccessibility => '辅助功能';

  @override
  String cuNoticeTccClearedReopen(String label) {
    return '已通过 tccutil 清理失效的$label记录并打开系统设置。请开启 polyglot.app，然后退出并重新打开 Polyglot。';
  }

  @override
  String cuNoticeTccClearedRecheck(String label) {
    return '已通过 tccutil 清理失效的$label记录并打开系统设置。请开启 polyglot.app 后点击重新检测。';
  }

  @override
  String get webChipsBehaviorEyebrow => '卡片行为';

  @override
  String get webChipsBehaviorTitle => '结构化网页卡片';

  @override
  String get webChipsBehaviorDesc =>
      '零网络延迟将受支持的链接渲染为紧凑的内联网页标签。点击标签即可在消息内展开完整卡片；按住 Ctrl/⌘ 点击则直接打开链接。';

  @override
  String get webChipsIconSourceTitle => '卡片图标来源';

  @override
  String get webChipsIconSourceDesc => '选择使用内置品牌 SVG、在线站点图标，或零网络单色图标。';

  @override
  String get webChipsIconPrefLive => '在线 + 内置';

  @override
  String get webChipsIconPrefBundled => '优先内置 SVG';

  @override
  String get webChipsIconPrefMono => '极简单色';

  @override
  String get webChipsInlineCardsTitle => '内联可展开预览卡片';

  @override
  String get webChipsInlineCardsSubtitle => '点击任意网页标签后，无需离开对话即可在消息内平滑展开站点原生卡片。';

  @override
  String get webChipsLiveEnrichTitle => '实时登录态元数据增强';

  @override
  String get webChipsLiveEnrichSubtitle =>
      '使用 Polyglot 内置浏览器 Cookie（及可选本地 gh CLI）加载实时 PR 状态、变更指标与丰富页面摘要。';

  @override
  String get webChipsSandboxEyebrow => '实时沙盒';

  @override
  String get webChipsSandboxTitle => '预览卡片匹配效果';

  @override
  String get webChipsSandboxDesc => '粘贴任意网址或选择下方示例，实时查看命中的插件与卡片渲染效果。';

  @override
  String get webChipsHideCard => '收起卡片';

  @override
  String get webChipsPreviewCard => '预览卡片';

  @override
  String webChipsPluginBadge(String pluginId) {
    return '插件：$pluginId';
  }

  @override
  String get webChipsFallbackFaviconBadge => '回退：站点图标';

  @override
  String webChipsCustomPluginsEyebrow(int count) {
    return '自定义插件（$count）';
  }

  @override
  String get webChipsCustomRulesTitle => '自定义 URL 规则';

  @override
  String get webChipsCustomRulesDesc =>
      '将自建 GitLab、GitHub 或 Jira 域名绑定至内置样式，或为内部链接添加自定义正则规则。';

  @override
  String get webChipsAddRule => '添加规则';

  @override
  String get webChipsCustomPattern => '自定义正则';

  @override
  String get webChipsSelfHostedPreset => '自建实例预设';

  @override
  String get webChipsBuiltInStyle => '内置样式';

  @override
  String get webChipsHostOrUrlLabel => '域名或 URL *';

  @override
  String webChipsSelfHostedApplyNote(String presetName) {
    return '完整应用 $presetName 的标签样式、卡片主题、快捷操作与实时 API 元数据。';
  }

  @override
  String get webChipsSaveCustomRule => '保存自定义规则';

  @override
  String get webChipsInternalDocsHint => '内部文档';

  @override
  String get webChipsHostPatternLabel => '域名匹配规则 *';

  @override
  String get webChipsPathRegexLabel => '路径正则（可选）';

  @override
  String get webChipsKindBadgeLabel => '类型徽章（可选）';

  @override
  String webChipsLabelTemplateLabel(String tokens) {
    return '标题模板（变量：$tokens）';
  }

  @override
  String get webChipsNoCustomRules => '暂无自定义规则。点击“添加规则”映射自建域名或自定义 URL 模式。';

  @override
  String webChipsBuiltInEyebrow(int count) {
    return '内置预设（$count）';
  }

  @override
  String get webChipsBuiltInTitle => '支持的网站插件';

  @override
  String get webChipsBuiltInDesc => '按分类筛选并单独启用或停用各个网站匹配器。';

  @override
  String webChipsAllCount(int count) {
    return '全部（$count）';
  }

  @override
  String get webChipsCatCodeHosting => '代码托管';

  @override
  String get webChipsCatRegistriesDocs => '包仓库与文档';

  @override
  String get webChipsCatResearchQa => '学术与问答';

  @override
  String get webChipsCatSocialMedia => '社交与影音';

  @override
  String get webChipsCatDesignPm => '设计与协作';

  @override
  String get webChipsCatNewsMedia => '资讯与媒体';

  @override
  String get webChipsCatCustom => '自定义规则';

  @override
  String webChipsYamlEyebrow(int activeCount, int totalCount) {
    return 'YAML 插件（已启用 $activeCount/$totalCount）';
  }

  @override
  String get webChipsYamlTitle => '热插拔样式插件';

  @override
  String get webChipsYamlDesc =>
      '编写或导入 .yaml 预设，无需重启即可自定义各站点纯色/渐变配色、链接卡片样式与快捷按钮。';

  @override
  String get webChipsNewYaml => '新建 YAML';

  @override
  String get webChipsStarterPresets => '入门示例预设';

  @override
  String get webChipsImportYaml => '导入 .yaml';

  @override
  String get webChipsImportYamlTooltip => '导入一个或多个 .yaml 插件文件';

  @override
  String get webChipsImportSuite => '导入插件套件';

  @override
  String get webChipsImportSuiteTooltip =>
      '批量导入插件套件文件夹（例如 polyglot-chips/suites/aliyun）';

  @override
  String get webChipsReloadDiskTooltip => '从磁盘重新加载 YAML 插件';

  @override
  String webChipsOpenFolderTooltip(String path) {
    return '打开插件目录（$path）';
  }

  @override
  String webChipsStarterPresetTooltip(String summary, String fileName) {
    return '$summary\n点击加载或重置 $fileName';
  }

  @override
  String get webChipsPluginFileNameLabel => '插件文件名 (.yaml)';

  @override
  String get webChipsValidYamlBadge => 'YAML 有效';

  @override
  String get webChipsCheckYamlBadge => '请检查 YAML';

  @override
  String get webChipsYamlDefinition => 'YAML 定义';

  @override
  String get webChipsYamlEditorHint => '在此编写或粘贴 YAML 网页卡片插件定义…';

  @override
  String webChipsDomainsButtonOne(String domains, int count) {
    return '$domains · $count 个按钮';
  }

  @override
  String webChipsDomainsButtonMany(String domains, int count) {
    return '$domains · $count 个按钮';
  }

  @override
  String get webChipsCopyYaml => '复制 YAML';

  @override
  String get webChipsSaveHotLoad => '保存并热加载';

  @override
  String get webChipsNoYamlInstalled =>
      '暂未安装 YAML 插件。可点击上方入门示例、新建 YAML 或导入插件套件文件夹。';

  @override
  String webChipsSuiteSummaryOne(int suiteCount, int pluginCount) {
    return '$suiteCount 个套件 · $pluginCount 个插件';
  }

  @override
  String webChipsSuiteSummaryMany(int suiteCount, int pluginCount) {
    return '$suiteCount 个套件 · $pluginCount 个插件';
  }

  @override
  String webChipsPluginsInstalled(int pluginCount) {
    return '已安装 $pluginCount 个插件';
  }

  @override
  String get webChipsDisableAll => '全部停用';

  @override
  String get webChipsEnableAll => '全部启用';

  @override
  String webChipsActiveCountBadge(int activeCount, int totalCount) {
    return '已启用 $activeCount/$totalCount';
  }

  @override
  String get webChipsCheckSuiteBadge => '检查套件';

  @override
  String webChipsDeleteSuiteTooltip(String suiteName, int totalCount) {
    return '删除整个“$suiteName”套件（共 $totalCount 个插件）';
  }

  @override
  String get webChipsNoMatcher => '无匹配规则';

  @override
  String get webChipsInvalidYamlBadge => 'YAML 无效';

  @override
  String webChipsButtonBadgeOne(int count) {
    return '$count 个按钮';
  }

  @override
  String webChipsButtonBadgeMany(int count) {
    return '$count 个按钮';
  }

  @override
  String get webChipsEditYamlTooltip => '编辑 YAML 插件';

  @override
  String get webChipsDeleteYamlTooltip => '删除 YAML 插件';

  @override
  String webChipsPresetStyleBadge(String presetName) {
    return '$presetName 样式';
  }

  @override
  String get webChipsDeleteCustomRuleTooltip => '删除自定义规则';

  @override
  String webChipsHostBadgeOne(int count) {
    return '$count 个域名';
  }

  @override
  String webChipsHostBadgeMany(int count) {
    return '$count 个域名';
  }

  @override
  String get webChipsCloseDomainInputTooltip => '收起自建域名输入';

  @override
  String webChipsAddSelfHostedTooltip(String pluginName) {
    return '添加自建 $pluginName 域名';
  }

  @override
  String get webChipsInvalidUrl => '无效网址';

  @override
  String get webChipsWebsiteFallback => '网页';

  @override
  String webChipsCardPreviewTitle(String siteName) {
    return '$siteName · 卡片与按钮预览';
  }

  @override
  String webChipsThemeBadge(String themeId) {
    return '主题：$themeId';
  }

  @override
  String webChipsNoticeHotLoaded(String name, String fileName) {
    return '已热加载“$name”（$fileName）。';
  }

  @override
  String webChipsNoticeSavedWarnings(String fileName) {
    return '已保存“$fileName”，但存在解析警告。';
  }

  @override
  String webChipsNoticeStarterLoaded(String name) {
    return '已加载入门示例预设“$name”。';
  }

  @override
  String get webChipsPickerYamlLabel => 'YAML 网页卡片插件';

  @override
  String webChipsNoticeImportedOne(String name) {
    return '已导入并热加载“$name”。';
  }

  @override
  String webChipsNoticeImportedMany(int count) {
    return '已导入并热加载 $count 个 YAML 插件。';
  }

  @override
  String get webChipsPickerSuiteConfirm => '导入插件套件';

  @override
  String get webChipsNoticeNoYamlInFolder => '该文件夹中未找到 .yaml 或 .yml 插件文件。';

  @override
  String webChipsNoticeImportedSuite(String suite, int count) {
    return '已导入套件“$suite”（热加载 $count 个插件）。';
  }

  @override
  String webChipsNoticeImportedMultiSuite(int pluginCount, int suiteCount) {
    return '已从 $suiteCount 个套件导入 $pluginCount 个 YAML 插件。';
  }

  @override
  String get skillsHubHeading => '集中式技能中心';

  @override
  String get skillsHubRescan => '重新扫描';

  @override
  String get skillsHubNewSkill => '新建技能';

  @override
  String get skillsHubDesc =>
      '来自 ~/.polyglot/skills、工作区 .agents/skills 及已启用提供商目录的技能将统一汇总至斜杠选择器，并通过 Polyglot 三层兼容层跨提供商运行。';

  @override
  String get skillsHubSourcesHeading => '联合发现来源';

  @override
  String get skillsHubNativeSyncHeading => '原生自动发现同步';

  @override
  String get skillsHubNativeSyncTitle => '将中心技能同步至原生提供商目录';

  @override
  String get skillsHubNativeSyncDesc =>
      '通过符号链接（或受管副本）将 ~/.polyglot/skills 映射至 ~/.agents/skills 及已安装的提供商技能目录，使各 Agent 原生自动发现中心技能，且绝不覆盖已有技能。';

  @override
  String get skillsHubSyncNow => '立即同步';

  @override
  String skillsHubNoticeSynced(int syncedCount, int dirCount) {
    return '已在 $dirCount 个原生目录中同步 $syncedCount 项技能映射。';
  }

  @override
  String skillsHubNoticeSyncedWithSkips(
    int syncedCount,
    int dirCount,
    int skippedCount,
  ) {
    return '已在 $dirCount 个原生目录中同步 $syncedCount 项技能映射（保留 $skippedCount 项已有原生技能未改动）。';
  }

  @override
  String skillsHubNoticeSyncRemoved(int removedCount) {
    return '已关闭原生同步并清理 $removedCount 项 Polyglot 受管映射。';
  }

  @override
  String get skillsHubFilterHint => '按名称、来源或描述筛选技能…';

  @override
  String get skillsHubClearFilterTooltip => '清空筛选';

  @override
  String get skillsHubEmptyNone => '暂未发现任何技能。';

  @override
  String skillsHubEmptyNoMatch(String query) {
    return '没有匹配“$query”的技能。';
  }

  @override
  String get skillsHubEmptySubtitle =>
      '在 ~/.polyglot/skills 中创建新技能，或启用上方的联合提供商来源。';

  @override
  String get skillsHubCreateHeading => '新建技能 (SKILL.MD)';

  @override
  String get skillsHubScopeGlobal => '全局中心';

  @override
  String get skillsHubScopeWorkspace => '当前工作区';

  @override
  String get skillsHubSlugHint => '标识名（例如 flutter-perf-audit）';

  @override
  String get skillsHubShortDescHint => '显示在 / 选择器中的简短说明';

  @override
  String get skillsHubInstructionsHint => '面向 Agent 的 Markdown 技能指令…';

  @override
  String get skillsHubCreateButton => '创建 SKILL.md';

  @override
  String get skillsHubInspect => '查看详情';

  @override
  String get skillsHubPromote => '提升至全局中心';

  @override
  String skillsHubRemoveTooltip(String sourceLabel) {
    return '从 $sourceLabel 移除';
  }

  @override
  String skillsHubUsesMcp(String mcpHints) {
    return '依赖 MCP：$mcpHints';
  }

  @override
  String get skillsHubErrEmptySlug => '请输入技能标识名（例如 code-audit）。';

  @override
  String get skillsHubDefaultDesc => '可复用的跨提供商技能';

  @override
  String get skillsHubDefaultInstructions => '在此描述供 Agent 执行的分步指令。';

  @override
  String skillsHubNoticeCreated(String slug, String sourceLabel) {
    return '已在 $sourceLabel 创建 /$slug。';
  }

  @override
  String skillsHubNoticeCreateFailed(String error) {
    return '创建技能失败：$error';
  }

  @override
  String skillsHubNoticePromoted(String slug) {
    return '已将 /$slug 提升至 ~/.polyglot/skills 与 ~/.agents/skills。';
  }

  @override
  String skillsHubNoticeRemoved(String slug, String sourceLabel) {
    return '已从 $sourceLabel 移除 /$slug。';
  }

  @override
  String get agyConfigTitle => '配置 Antigravity (agy)';

  @override
  String get agyConfigSubtitle => '身份验证方式、自定义 Gemini API 端点与 CLI 路径';

  @override
  String get agyConfigAuthModeLabel => '认证与 API 模式';

  @override
  String get agyConfigGoogleAccount => 'Google 账号';

  @override
  String get agyConfigCustomApi => '自定义 API Key 与端点';

  @override
  String get agyConfigApiKeyLabel => 'Gemini API Key (GEMINI_API_KEY)';

  @override
  String get agyConfigApiKeyHint => 'AIza... 或自定义网关 API Key';

  @override
  String get agyConfigEndpointLabel => '自定义端点地址（GOOGLE_GEMINI_BASE_URL，可选）';

  @override
  String agyConfigCustomApiNotice(String appDataDir) {
    return 'Polyglot 将使用 --app-data-dir $appDataDir（modelProvider: \"gemini\"）启动 agy acp，不会影响你终端中原有的 agy Google 账号登录。';
  }

  @override
  String get agyConfigGoogleAccountNotice =>
      '使用本地 Antigravity CLI 的 Google 账号 / 密钥链登录态与订阅配额。';

  @override
  String get agyConfigCliOverrideLabel => 'CLI 可执行路径覆盖（可选）';

  @override
  String get agyConfigCliOverrideHint => 'agy（自动从 PATH 检测）';

  @override
  String get agyConfigErrMissingKey => '使用自定义 API 模式前请输入 Gemini API Key。';

  @override
  String get agyConfigErrInvalidUrl => '端点地址必须为有效的 http:// 或 https:// URL。';

  @override
  String agyConfigConnectedStatus(String agentName, String protocolVersion) {
    return '已连接至 $agentName（ACP v$protocolVersion）';
  }

  @override
  String get agyConfigHandshakeFailed => 'ACP 握手失败。';

  @override
  String get agyConfigTestConnection => '测试连接';

  @override
  String get customAgentAddTitle => '添加自定义 ACP Agent';

  @override
  String customAgentConfigureTitle(String agentName) {
    return '配置 $agentName';
  }

  @override
  String get customAgentSubtitle => '连接任意基于 stdio JSON-RPC 2.0 的 ACP 服务器';

  @override
  String get customAgentNameHint => '例如 Claude Code (ACP)';

  @override
  String get customAgentExecutableLabel => '可执行文件';

  @override
  String get customAgentArgumentsLabel => '启动参数';

  @override
  String get customAgentEnvLabel => '环境变量（可选）';

  @override
  String get customAgentEnvHint => 'KEY=VALUE（每行一个）';

  @override
  String customAgentHandshakeOk(String protocolVersion) {
    return '握手成功 · ACP v$protocolVersion';
  }

  @override
  String customAgentHandshakeConfigOptions(int count) {
    return ' · $count 个配置项';
  }

  @override
  String get customAgentHandshakeFailed => '握手失败';

  @override
  String get customAgentTestHandshake => '测试握手';

  @override
  String get customAgentSave => '保存 Agent';

  @override
  String agentAuthTitle(String adapterName) {
    return '登录 $adapterName';
  }

  @override
  String get agentAuthSubtitle => '请选择身份验证方式';

  @override
  String agentAuthSignedInWithTier(String tier) {
    return '当前已登录（$tier）';
  }

  @override
  String get agentAuthSignedIn => '当前已登录';

  @override
  String get agentAuthApiKeyHint => '粘贴 API Key（或留空以使用环境变量）';

  @override
  String get agentAuthVerifyingKey => '正在验证 API Key…';

  @override
  String get agentAuthOpeningBrowser => '正在打开默认浏览器以完成登录…';

  @override
  String agentAuthFallbackDeviceCode(String methodName) {
    return '浏览器未弹出？切换为 $methodName →';
  }

  @override
  String get agentAuthContinue => '继续 →';

  @override
  String get agentAuthCompleteInBrowser => '请在浏览器中完成登录';

  @override
  String get agentAuthCopyCode => '复制验证码';

  @override
  String get agentAuthOpenInBrowser => '在浏览器中打开';

  @override
  String get agentAuthLinkCopied => '已复制链接';

  @override
  String get agentAuthCopyLink => '复制链接';

  @override
  String get agentAuthMethodChatGptDeviceName => 'ChatGPT（设备码登录）';

  @override
  String get agentAuthMethodChatGptDeviceDesc => '打开验证页面并输入一次性验证码以登录 ChatGPT。';

  @override
  String get agentAuthMethodGrokBrowserName => 'Grok 订阅（浏览器登录）';

  @override
  String get agentAuthMethodGrokBrowserDesc => '在浏览器中使用你的 Grok / X 账号登录。';

  @override
  String get agentAuthMethodGrokDeviceName => 'Grok（设备码登录）';

  @override
  String get agentAuthMethodGrokDeviceDesc => '打开验证页面并输入一次性验证码以登录 Grok。';

  @override
  String get agentAuthMethodChatGptOAuthName => 'ChatGPT 订阅（OAuth）';

  @override
  String get agentAuthMethodChatGptOAuthDesc =>
      '在浏览器中使用你的 ChatGPT Plus / Pro 账号登录。';

  @override
  String get agentAuthMethodOpenAiKeyName => 'OpenAI API Key';

  @override
  String get agentAuthMethodOpenAiKeyDesc => '使用环境变量或手动输入的按量计费 OPENAI_API_KEY。';

  @override
  String agentAuthMethodGenericName(String adapterName) {
    return '使用 $adapterName 登录';
  }

  @override
  String get agentAuthMethodGenericDesc => '通过 ACP 完成身份验证。';

  @override
  String promptQueueCount(int count) {
    return '队列中（$count）';
  }

  @override
  String promptQueuePausedWithReason(String reason) {
    return '已暂停 · $reason';
  }

  @override
  String get promptQueuePaused => '已暂停';

  @override
  String get promptQueueAutoSendsHint => '当前回复完成后自动发送';

  @override
  String get promptQueueResume => '恢复队列';

  @override
  String promptQueueAttachedOne(String name) {
    return '附件：$name';
  }

  @override
  String promptQueueAttachedMany(int count) {
    return '附加内容（$count 项）';
  }

  @override
  String promptQueueFileCountOne(int count) {
    return '$count 个文件';
  }

  @override
  String promptQueueFileCountMany(int count) {
    return '$count 个文件';
  }

  @override
  String get promptQueueEditTooltip => '在输入框中编辑';

  @override
  String get promptQueueRemoveTooltip => '从队列移除';

  @override
  String get promptQueueReasonCancelled => '当前轮已取消';

  @override
  String get promptQueueReasonError => '当前轮出错';

  @override
  String get promptQueueReasonPermission => '等待审批';

  @override
  String get promptQueueReasonQuestion => '等待回答';

  @override
  String get promptQueueReasonRestored => '已从上次恢复';

  @override
  String get composerAddContextHeading => '添加上下文';

  @override
  String get composerRefFileOrFolder => '引用文件或文件夹';

  @override
  String get composerImagesPickerLabel => '图片';

  @override
  String get composerAttachImageConfirm => '添加图片';

  @override
  String get composerAttachFileConfirm => '添加文件';

  @override
  String get composerAttachFolderConfirm => '添加文件夹';

  @override
  String get composerNoFolderSubtitle => '不绑定项目文件夹，直接开始通用会话';

  @override
  String get composerOpenAnotherFolder => '打开其他文件夹…';

  @override
  String get composerDefaultModelDesc => '默认模型';

  @override
  String get composerNextPromptTag => '下次提问生效';

  @override
  String composerModelMenuHeading(String agentName) {
    return '模型 · $agentName';
  }

  @override
  String composerModelsAvailable(int count) {
    return '$count 个可用';
  }

  @override
  String composerEffortMenuHeading(String agentName) {
    return '思考深度 · $agentName';
  }

  @override
  String composerEffortLevelsCount(int count) {
    return '$count 个档位';
  }

  @override
  String get composerFastModeTitle => '极速模式';

  @override
  String get composerFastModeSubtitle => '更低延迟 · 优先通道';

  @override
  String get composerBypassPermissionsDesc => '自动批准所有文件编辑、终端命令与桌面操控动作，不再逐项询问。';

  @override
  String get composerApprovalLevelHeading => '审批级别';

  @override
  String get composerWorkflowHeading => '工作流';

  @override
  String get composerPlanWorkflowTitle => '规划工作流';

  @override
  String get composerPlanWorkflowSubtitle => '在应用代码修改前先制定结构化执行计划。';

  @override
  String get composerHintPrivateShell => '运行本地私密命令（对 Agent 不可见）…';

  @override
  String get composerHintSharedShell => '运行终端命令（输出将在下次提问时共享给 Agent）…';

  @override
  String get composerHintAwaitingPermission => 'Agent 正在等待审批…（可先草拟下一条并加入队列）';

  @override
  String get composerHintHero => '描述一个功能、检查代码仓库，或开始一段对话…';

  @override
  String composerHintDocked(String agentName) {
    return '继续向 $agentName 提问…（/ 命令，@ 文件，! 终端）';
  }

  @override
  String get composerHintResponding => 'Agent 正在回复…';

  @override
  String get composerSteerActionWord => '插话引导';

  @override
  String get composerInterruptActionWord => '打断发送';

  @override
  String composerBusyHintSteer(String steerWord, String modEnter) {
    return '输入后续指令…（Enter $steerWord · $modEnter 加入队列）';
  }

  @override
  String composerBusyHintQueue(String modEnter, String steerWord) {
    return '将后续指令加入队列…（Enter 加入队列 · $modEnter $steerWord）';
  }

  @override
  String composerFocusModeExpandTooltip(String shortcut) {
    return '专注编辑模式 — 展开与实时预览 ($shortcut)';
  }

  @override
  String get composerFocusModeLabel => '专注编辑模式';

  @override
  String get composerReturnToEditorTooltip => '返回 Markdown 编辑器';

  @override
  String get composerPreviewMarkdownTooltip =>
      '预览 Markdown 渲染效果（LaTeX、Mermaid、代码块）';

  @override
  String get composerNothingToPreview => '暂无可预览内容。';

  @override
  String get composerLocalShellPill => '!! 本地终端';

  @override
  String get composerSharedShellPill => '! 终端';

  @override
  String get composerLocalShellSubtitle => '私密 · 对 Agent 不可见';

  @override
  String get composerSharedShellSubtitle => '下次提问时共享给 Agent';

  @override
  String get composerSwitchToSharedShellTooltip => '点击切换至 !（输出共享给 Agent）';

  @override
  String get composerSwitchToLocalShellTooltip => '点击切换至 !!（仅本地执行、对 Agent 隐藏）';

  @override
  String get composerExitShellTooltip => '退出终端模式 (Esc)';

  @override
  String composerExitModeTooltip(String modeLabel) {
    return '退出 $modeLabel (Esc)';
  }

  @override
  String composerModelBusyTooltip(String agentName, String display) {
    return '$agentName · $display（更改将在下次提问生效）';
  }

  @override
  String composerEffortFastTooltip(String optName, String currentLabel) {
    return '$optName：$currentLabel · 极速模式已开启';
  }

  @override
  String composerWorkflowPlanTooltip(String label) {
    return '工作流：规划（$label）';
  }

  @override
  String composerApprovalLevelTooltip(String label) {
    return '审批级别：$label';
  }

  @override
  String composerModeWithPlan(String label) {
    return '$label · 规划';
  }

  @override
  String composerContextTooltipClickable(
    String usedText,
    String totalText,
    String pct,
  ) {
    return '上下文：$usedText / $totalText ($pct%) · 点击查看用量详情';
  }

  @override
  String composerContextTooltip(String usedText, String totalText, String pct) {
    return '上下文：$usedText / $totalText ($pct%)';
  }

  @override
  String get composerNoFolderAttachedTooltip => '未关联文件夹 — 点击选择工作区';

  @override
  String get composerRunLocalShellTooltip => '运行本地命令（对 Agent 隐藏）';

  @override
  String get composerRunSharedShellTooltip => '运行终端命令（结果共享给 Agent）';

  @override
  String get composerSteerButton => '引导';

  @override
  String get composerSendNowButton => '立即发送';

  @override
  String composerSteerTooltip(String shortcut) {
    return '引导当前回复 ($shortcut)';
  }

  @override
  String composerInterruptSendTooltip(String shortcut) {
    return '打断当前回复并立即发送 ($shortcut)';
  }

  @override
  String get composerQueueButton => '排队';

  @override
  String composerQueueTooltip(String shortcut) {
    return '将后续指令加入队列 ($shortcut)';
  }

  @override
  String get composerStopTurnTooltip => '停止当前回复';

  @override
  String get webChipCopiedUrlTooltip => '已复制链接';

  @override
  String get webChipCopyUrlTooltip => '复制链接';

  @override
  String get webChipRefreshLiveTooltip => '刷新实时信息';

  @override
  String get webChipCollapseCardTooltip => '收起卡片';

  @override
  String get webChipFetchingWithBrowser => '正在通过内置浏览器会话获取实时详情…';

  @override
  String get webChipFetchingPreview => '正在获取实时预览…';

  @override
  String get webChipVerifyInBrowser => '请在内置浏览器中完成安全验证。';

  @override
  String get webChipSignInForDetails => '在内置浏览器中登录一次即可加载实时详情。';

  @override
  String get webChipProvenancePublic => '公开页面';

  @override
  String get webChipOpenInBuiltInTooltip => '在 Polyglot 内置浏览器中打开';

  @override
  String webChipPipelineStatus(String status) {
    return '流水线：$status';
  }

  @override
  String toolSourceCountOne(int count) {
    return '$count 个来源';
  }

  @override
  String toolSourceCountMany(int count) {
    return '$count 个来源';
  }

  @override
  String get toolReviewAction => '审查 ↗';

  @override
  String get toolCopyOutputTooltip => '复制输出';

  @override
  String get toolErrorOutputBadge => '错误输出';

  @override
  String get toolOutputBadge => '输出';

  @override
  String toolScheduleRecurringCron(String timingLabel) {
    return '周期任务 · $timingLabel';
  }

  @override
  String toolScheduleOneShotTimer(String timingLabel) {
    return '一次性计时器 · $timingLabel';
  }

  @override
  String get toolCopyWakeupPromptTooltip => '复制唤醒提示词';

  @override
  String get toolWakeupPromptBadge => '唤醒提示词';

  @override
  String get toolSearchTitleFallback => '搜索';

  @override
  String get toolCopyQueryTooltip => '复制查询词';

  @override
  String toolSourcesHeading(int count) {
    return '参考来源（$count）';
  }

  @override
  String get toolKindRead => '读取';

  @override
  String get toolKindEdit => '编辑';

  @override
  String get toolKindDelete => '删除';

  @override
  String get toolKindRun => '运行';

  @override
  String get toolKindSearch => '搜索';

  @override
  String get toolKindFetch => '抓取';

  @override
  String get toolKindThink => '思考';

  @override
  String toolSearchMetaMode(String mode) {
    return '模式：$mode';
  }

  @override
  String toolSearchMetaDomain(String domain) {
    return '域名：$domain';
  }

  @override
  String toolSearchMetaFrom(String fromDate) {
    return '自 $fromDate';
  }

  @override
  String toolSearchMetaTo(String toDate) {
    return '至 $toDate';
  }

  @override
  String toolSearchMetaLimit(int limit) {
    return '上限：$limit';
  }

  @override
  String get toolScheduleBadgeCron => '定时';

  @override
  String get toolScheduleBadgeTimer => '计时';

  @override
  String get toolScheduleFallbackTiming => '已计划';

  @override
  String get toolSchedulePillDaemon => '常驻后台';

  @override
  String get toolSchedulePillCancelOnReply => '收到回复即取消';

  @override
  String toolSchedulePillMax(int maxIterations) {
    return '最多 $maxIterations 次';
  }

  @override
  String toolScheduleSummaryCron(String timingLabel) {
    return '定时 $timingLabel';
  }

  @override
  String toolScheduleSummaryWait(String timingLabel) {
    return '等待 $timingLabel';
  }

  @override
  String get toolScheduleChipCancelMsg => '收到消息时取消';

  @override
  String toolScheduleChipCancelCond(String cond) {
    return '触发 $cond 时取消';
  }

  @override
  String get toolScheduleChipDaemon => '常驻后台';

  @override
  String get toolScheduleChipExactTiming => '精确触发';

  @override
  String toolScheduleChipMaxRunsOne(int count) {
    return '最多执行 $count 次';
  }

  @override
  String toolScheduleChipMaxRunsMany(int count) {
    return '最多执行 $count 次';
  }

  @override
  String transcriptStatIn(String count) {
    return '↑ $count 输入';
  }

  @override
  String transcriptStatOut(String count) {
    return '↓ $count 输出';
  }

  @override
  String transcriptStatCached(String count) {
    return '$count 缓存';
  }

  @override
  String transcriptStatThought(String count) {
    return '$count 思考';
  }

  @override
  String transcriptStatTok(String count) {
    return '$count tok';
  }

  @override
  String get transcriptQuoteTurnTooltip => '引用并评论本轮回复';

  @override
  String get transcriptCopyTurnTooltip => '复制本轮回复';

  @override
  String get transcriptSourceSessionDeleted => '（原会话已删除）';

  @override
  String transcriptRefSessionDeleted(String displayName) {
    return '引用的会话已删除：$displayName';
  }

  @override
  String transcriptOpenRefSession(String displayName) {
    return '打开引用会话：$displayName';
  }

  @override
  String get transcriptImageLightbox => '灯箱';

  @override
  String get transcriptSenderYou => '你';

  @override
  String get transcriptSteeredBadge => '插话引导';

  @override
  String transcriptSkillBadge(String label) {
    return '技能 · $label';
  }

  @override
  String get transcriptCompatBadge => '兼容层';

  @override
  String get transcriptGoalBadge => '目标模式';

  @override
  String get transcriptCopiedPromptTooltip => '已复制提示词';

  @override
  String get transcriptCopyPromptTooltip => '复制提示词';

  @override
  String get transcriptShellRunning => '运行中…';

  @override
  String transcriptShellExitCode(String code) {
    return '退出码 $code';
  }

  @override
  String get transcriptShellLocalOnly => '!! 仅本地';

  @override
  String get transcriptShellShared => '! 已共享给 Agent';

  @override
  String get transcriptShellQueued => '! 待共享给 Agent';

  @override
  String get transcriptShellStopTooltip => '停止正在运行的命令';

  @override
  String get transcriptShellQuoteTooltip => '将命令输出引用到输入框';

  @override
  String get transcriptSwitchedProvider => '已切换提供商';

  @override
  String transcriptThoughtFor(int seconds) {
    return '已思考 $seconds 秒';
  }

  @override
  String transcriptThinkingSeconds(int seconds) {
    return '思考中… ($seconds 秒)';
  }

  @override
  String get transcriptGoalCompleted => '目标已完成';

  @override
  String get transcriptGoalCancelled => '目标已取消';

  @override
  String get transcriptConnectingAgent => '正在连接 Agent…';

  @override
  String transcriptPlanningGoal(String subSuffix, String stop) {
    return '正在规划目标$subSuffix…（按 $stop 停止）';
  }

  @override
  String transcriptVerifyingGoal(String subSuffix, String stop) {
    return '正在校验目标完成情况$subSuffix…（按 $stop 停止）';
  }

  @override
  String transcriptRunningGoalStep(String sub, String stop) {
    return '正在执行目标（$sub）…（按 $stop 停止）';
  }

  @override
  String transcriptRunningGoalAuto(String stop) {
    return '正在自主执行目标…（按 $stop 停止）';
  }

  @override
  String transcriptStreamingResponse(String stop) {
    return '正在生成回复…（按 $stop 停止）';
  }

  @override
  String get transcriptErrAuthRequired => '需要身份验证';

  @override
  String get transcriptErrAgentExited => 'Agent 意外退出';

  @override
  String get transcriptErrConnection => 'Agent 连接错误';

  @override
  String get transcriptErrSignIn => '登录…';

  @override
  String get transcriptErrOpenLog => '打开日志';

  @override
  String get transcriptErrNetworkSettings => '网络设置';

  @override
  String transcriptErrProxyUnreachable(String url, String reason) {
    return '当前应用内自定义代理（$url）不可用：$reason 外部浏览器走系统代理，而 Agent 子进程走此处覆写，请前往「网络设置」更新或关闭后重试。';
  }

  @override
  String transcriptErrProxyMismatch(String url, String shellUrl) {
    return '当前应用内自定义代理（$url）与终端代理（$shellUrl）不一致。外部浏览器走系统代理，而 Agent 子进程走此处覆写，若登录回调或连网失败请检查「网络设置」。';
  }

  @override
  String transcriptErrProxyActiveNote(String url) {
    return '当前 Agent 子进程使用应用内代理覆写（$url），外部浏览器 OAuth 登录遵循操作系统代理。';
  }

  @override
  String get settingsTabDesktopPet => '桌面宠物';

  @override
  String get settingsSubtitleDesktopPet =>
      '3D 桌面伴侣运行时、自定义 .pet.zip 资源包、状态气泡定位与自动休眠';

  @override
  String get petCardRuntimeTitle => '伴侣运行时';

  @override
  String get petCardRuntimeDesc =>
      '启动透明的 Godot 4.7+ 桌面伴侣，实时响应各 Agent 状态，并可在伴侣身旁呼出快捷提问浮窗。';

  @override
  String get petStatusConnected => '已连接';

  @override
  String get petStatusStarting => '启动中…';

  @override
  String get petStatusRunning => '运行中';

  @override
  String get petStatusOff => '已关闭';

  @override
  String get petToggleEnableTitle => '启用桌面宠物';

  @override
  String get petToggleEnableSubtitle =>
      '随 Polyglot 自动启动桌面伴侣，并通过本地 IPC 实时同步 Agent 状态';

  @override
  String get petBtnLaunch => '启动宠物';

  @override
  String get petBtnStop => '停止';

  @override
  String get petBtnRestart => '重启';

  @override
  String get petBtnResetPosition => '重置位置';

  @override
  String get petCardPackTitle => '角色资源包';

  @override
  String get petCardPackDesc =>
      '选择 .pet.zip 压缩包、已解压的资源包文件夹，或独立 .glb / .vrm 模型；留空则使用内置示例狐狸。';

  @override
  String get petPackBuiltInName => '内置示例狐狸';

  @override
  String get petPackBuiltInSub => '零外部依赖的内置 3D 伴侣模型';

  @override
  String get petBtnChoosePack => '选择资源包…';

  @override
  String get petBtnChooseFolder => '选择文件夹…';

  @override
  String get petBtnUseBuiltIn => '使用内置狐狸';

  @override
  String get petCardBehaviorTitle => '显示与节律';

  @override
  String get petCardBehaviorDesc => '调整渲染性能、状态气泡停靠位置与空闲休眠时间；对运行中的宠物即时生效。';

  @override
  String get petLabelPreset => '性能预设';

  @override
  String get petPresetEco => '节能';

  @override
  String get petPresetBalanced => '均衡';

  @override
  String get petPresetHigh => '高画质';

  @override
  String get petLabelHudAnchor => '状态气泡位置';

  @override
  String get petAnchorAuto => '自动（跟随资源包）';

  @override
  String get petAnchorHeadLeft => '头顶左侧';

  @override
  String get petAnchorHeadRight => '头顶右侧';

  @override
  String get petAnchorShoulderLeft => '左肩旁';

  @override
  String get petAnchorBottomCenter => '底部居中';

  @override
  String get petAnchorHidden => '隐藏';

  @override
  String get petLabelAutoSleep => '全部会话空闲后自动休眠';

  @override
  String get petSleepOff => '关闭';

  @override
  String petSleepMinutes(int minutes) {
    return '$minutes 分钟';
  }

  @override
  String get petTipSpatialWorkflow =>
      '提示：可随意拖拽宠物（会自动记住桌面位置），点击状态气泡可在宠物身旁呼出快捷提问，直接拖入文件到宠物身上即可附加到对话。';

  @override
  String get petCardAdvancedTitle => '运行时路径与高级覆写';

  @override
  String get petCardAdvancedDesc =>
      '默认自动探测（支持 WinGet、Scoop、Homebrew 与 /Applications），仅在需要自定义时填写。';

  @override
  String get petLabelGodotPath => 'Godot 4.7+ 可执行文件';

  @override
  String get petHintGodotAuto => '自动探测 Godot 可执行文件';

  @override
  String get petLabelRuntimePath => 'pet_runtime/ 项目目录';

  @override
  String get petHintRuntimeAuto => '自动探测 pet_runtime/ 目录';

  @override
  String get petLabelHudScriptPath => '自定义状态 HUD 脚本 (.gd)';

  @override
  String get petHintHudScriptAuto => '默认继承资源包 pet.json 或内置 HUD';

  @override
  String get petBadgeDetected => '已检测到';

  @override
  String get petBadgeMissing => '未检测到';

  @override
  String get petGodotMissingBanner =>
      '未能自动找到 Godot 4.7+，请先安装 Godot 或在下方手动选择路径。';

  @override
  String get petBtnCopyInstallCmd => '复制安装命令';

  @override
  String get petBtnBrowse => '浏览…';

  @override
  String petNoticeCopiedCmd(String cmd) {
    return '已复制安装命令：$cmd';
  }

  @override
  String get petNoticePackUpdated => '角色资源包已更新。';

  @override
  String get petNoticePositionReset => '窗口位置已重置到默认角落。';

  @override
  String get petNoticeRestarted => '桌面宠物已重启。';

  @override
  String get petNoticeLaunchFailed => '无法启动桌面宠物。';

  @override
  String get permissionAllowOnce => '允许';

  @override
  String get permissionAllowAlways => '始终允许';

  @override
  String get permissionDeny => '拒绝';

  @override
  String get petDropzoneHint => '可将 .pet.zip、.vrm、.glb 或资源包文件夹直接拖入窗口实时切换';

  @override
  String get petLabelRecentPacks => '已保存与最近使用的资源包';

  @override
  String get petLabelEmotePreview => '实时预览表情动作';

  @override
  String get petLabelScale => '伴侣显示尺寸';

  @override
  String get petAlwaysOnTopTitle => '窗口置顶';

  @override
  String get petAlwaysOnTopSubtitle => '让桌面伴侣始终悬浮在其它应用窗口之上';

  @override
  String get petCardAudioTitle => '提示音与角色语音';

  @override
  String get petCardAudioDesc => '在需要权限审批、长任务完成或唤醒时播放轻柔提示音，默认关闭。';

  @override
  String get petAudioEnableTitle => '启用提示音';

  @override
  String get petAudioEnableSubtitle => '优先播放资源包内置语音/音效，未配置时使用轻柔内置铃声';

  @override
  String get petAudioMuteFocusedTitle => 'Polyglot 处于前台时静音';

  @override
  String get petAudioMuteFocusedSubtitle => '仅在你在其它应用中工作时发出提示音';

  @override
  String get petLabelAudioVolume => '音量';

  @override
  String get petBtnTestChime => '试听提示音';

  @override
  String get petBadgePackAudio => '资源包音效';

  @override
  String get petBadgeSoftChime => '内置轻铃';

  @override
  String get petNoticeSwitchedLive => '已实时热切换角色，无需重启。';

  @override
  String transcriptFromSessionBadge(String title) {
    return '来自会话：$title';
  }

  @override
  String transcriptFromSessionTooltip(int depth) {
    return '跳转到来源会话 · 深度 $depth';
  }

  @override
  String get transcriptFromSessionDeletedTooltip => '来源会话已删除';

  @override
  String get settingsCrossSessionHeading => '跨会话协作';

  @override
  String get settingsCrossSessionEnableTitle => '允许智能体向其他会话发送指令';

  @override
  String get settingsCrossSessionEnableSubtitle =>
      '通过本地控制 API 启用 polyglot_send_to_session，并强制执行循环与递归深度保护。';

  @override
  String get settingsCrossSessionPolicyTitle => '审批策略';

  @override
  String get settingsCrossSessionPolicySubtitle => '控制智能体触发其他会话回合前是否需要你的确认。';

  @override
  String get settingsCrossSessionPolicyAlwaysAsk => '始终询问';

  @override
  String get settingsCrossSessionPolicySameProject => '同项目自动';

  @override
  String get settingsCrossSessionPolicyAllowAll => '全部允许';

  @override
  String get settingsCrossSessionMaxDepthTitle => '最大委托深度';

  @override
  String get settingsCrossSessionMaxDepthSubtitle =>
      '限制链式跨会话转发层数（如 A → B → C），防止无限循环消耗令牌。';

  @override
  String get crossSessionApprovalBadge => '跨会话转发';

  @override
  String crossSessionApprovalTitle(String target) {
    return '向「$target」发送提示';
  }

  @override
  String crossSessionApprovalCreateTitle(String target) {
    return '在「$target」中新建并启动会话';
  }

  @override
  String crossSessionApprovalFrom(String caller) {
    return '来源：$caller';
  }

  @override
  String crossSessionApprovalDepth(int depth, int max) {
    return '深度 $depth/$max';
  }

  @override
  String get crossSessionApprovalAllowOnce => '允许一次';

  @override
  String get crossSessionApprovalAllowProject => '同项目自动允许';

  @override
  String get crossSessionApprovalAllowAll => '始终允许';

  @override
  String get crossSessionApprovalDeny => '拒绝';

  @override
  String crossSessionApprovalMorePending(int count) {
    return '+$count 项待审批';
  }

  @override
  String get settingsTabRelay => '远程中继';

  @override
  String get settingsSubtitleRelay =>
      '连接自托管 polyglot-server Hub，实现跨设备 C2C 会话镜像、指令下发与远程审批';

  @override
  String get relayConnectionEyebrow => 'HUB 连接';

  @override
  String get relayConnectionTitle => '自托管中继服务器';

  @override
  String get relayConnectionDesc =>
      '通过出站 WebSocket 连接 polyglot-server Hub，无需开放家庭路由器入站端口。';

  @override
  String get relayStatusDisconnected => '未连接';

  @override
  String get relayStatusConnecting => '连接中';

  @override
  String get relayStatusConnected => '已连接';

  @override
  String get relayStatusError => '连接异常';

  @override
  String get relayServerUrlHint => 'http://127.0.0.1:8787';

  @override
  String get relayPairingCodeHint => '配对码（如 ABCD-1234）';

  @override
  String get relayDeviceNameHint => '设备名称（可选）';

  @override
  String get relayTestButton => '检测';

  @override
  String get relayPairAndConnectButton => '配对并连接';

  @override
  String get relayConnectButton => '连接';

  @override
  String get relayDisconnectButton => '断开';

  @override
  String get relayUnpairButton => '解除配对';

  @override
  String get relayShareNodeTitle => '将本机共享为节点';

  @override
  String get relayShareNodeSubtitle => '向同一 Hub 上其他已配对设备广播本机项目、会话与待审批请求。';

  @override
  String get relayIrohRelayUrlTitle => '直连 P2P 中继（iroh，可选）';

  @override
  String get relayIrohRelayUrlSubtitle =>
      '用于 QUIC UDP 打洞的自托管 https:// iroh-relay 地址；留空则关闭。';

  @override
  String get relayIrohRelayUrlHint => 'https://relay.example.com';

  @override
  String get relayIrohRelayUrlSaveButton => '保存';

  @override
  String get relayIrohRelayUrlSavedNotice => '直连 P2P iroh 中继地址已更新。';

  @override
  String get relayIrohRelayUrlInvalidError => '请输入包含有效主机的 https:// 地址，或留空以关闭。';

  @override
  String relayPairedAs(String deviceName, String deviceId) {
    return '已配对：$deviceName（$deviceId）';
  }

  @override
  String relayHealthOk(String version, int protocolVersion, int onlineNodes) {
    return 'Hub 可达（$version，协议 v$protocolVersion，$onlineNodes 个在线节点）';
  }

  @override
  String get relayNodesEyebrow => '在线节点';

  @override
  String get relayNodesTitle => '在线对端设备';

  @override
  String get relayNodesDesc => '当前已连入中继的在线设备。请在主工作区或新建对话中直接发起并操控远端会话。';

  @override
  String get relayRefreshNodesButton => '刷新';

  @override
  String get relayNoRemoteNodes => '当前 Hub 上暂无其他在线节点。';

  @override
  String relayNodeSessionsCount(int count) {
    return '$count 个会话';
  }

  @override
  String get relayInspectButton => '查看';

  @override
  String get relayUnsubscribeButton => '关闭';

  @override
  String get relayRemotePromptHint => '向该远端会话发送提示词…';

  @override
  String get relaySendPromptButton => '发送';

  @override
  String get relayCancelTurnButton => '停止';

  @override
  String get relayPendingApprovalTitle => '远端待审批请求';

  @override
  String get relayNoTranscriptEntries => '已订阅，等待远端会话消息…';

  @override
  String get relayGenerateCodeButton => '生成新设备配对码';

  @override
  String get relayCopyCodeButton => '复制';

  @override
  String get relayCodeCopiedNotice => '配对码已复制到剪贴板。';

  @override
  String get relayGeneratedCodeLabel => '供另一台设备使用的一次性配对码：';

  @override
  String get sidebarRemoteNodes => '远端节点';

  @override
  String get relayOpenInWorkspaceButton => '打开';

  @override
  String get relayNewRemoteSessionButton => '新建会话';

  @override
  String relayNewRemoteSessionTooltip(String nodeName) {
    return '在「$nodeName」上新建会话';
  }

  @override
  String relayRemoteOriginTooltip(String nodeName) {
    return '来自远端节点：$nodeName';
  }

  @override
  String get composerLocalDevice => '本机';

  @override
  String get composerTargetDeviceTooltip => '选择对话运行的设备（本机或远端节点）';

  @override
  String composerRemoteUplinkPill(String nodeName) {
    return '$nodeName';
  }

  @override
  String get composerRemoteUplinkSubtitle => '正在发起远程会话';

  @override
  String get composerExitRemoteTooltip => '切回本机创建对话';

  @override
  String composerHintRemoteHero(String nodeName) {
    return '向 $nodeName 发送消息，直接创建远程会话…';
  }

  @override
  String get composerSearchWorkspaceHint => '搜索设备、项目、文件夹或路径…';

  @override
  String get composerRemoteProjectsHeading => '远端项目';

  @override
  String get composerNoMatchingWorkspaces => '没有匹配的项目或文件夹';

  @override
  String get composerRemoteNoProjects => '该设备暂未添加项目文件夹';

  @override
  String composerMoreDevicesPill(int count) {
    return '+$count 台';
  }

  @override
  String composerAllDevicesButton(int count) {
    return '全部设备 ($count)';
  }

  @override
  String get composerMatchingDevicesHeading => '设备';

  @override
  String get remoteNodesDialogTitle => '远端设备';

  @override
  String remoteNodesDialogSubtitle(int onlineCount, int totalCount) {
    return '$onlineCount 台在线 · 共 $totalCount 台';
  }

  @override
  String remoteNodesDialogMatching(int matchCount, int totalCount) {
    return '匹配 $matchCount / $totalCount 台设备';
  }

  @override
  String get remoteNodesSearchHint => '搜索设备名、平台或项目…';

  @override
  String get remoteNodesNoMatches => '没有匹配的远端设备';

  @override
  String remoteNodesProjectsCount(int count) {
    return '$count 个项目';
  }

  @override
  String remoteNodesSessionsCount(int count) {
    return '$count 个会话';
  }

  @override
  String sidebarAllRemoteNodesCount(int count) {
    return '查看全部 $count 台设备…';
  }

  @override
  String sidebarMoreRemoteProjectsCount(int count) {
    return '还有 $count 个远端项目…';
  }

  @override
  String get settingsOpenSourceLicenses => '开源许可';

  @override
  String get settingsBranchingHeading => '多智能体与侧分支';

  @override
  String get settingsBranchingDesc => '配置并行派发回复默认去向，以及智能体自主派生与合并分支权限。';

  @override
  String get settingsBroadcastSingleRoundTitle => '默认仅派发一轮（自动退出群发）';

  @override
  String get settingsBroadcastSingleRoundDesc =>
      '发送一轮多智能体广播后，自动退出广播模式并回到单智能体主线对话。';

  @override
  String get settingsDefaultBranchReturnPolicyTitle => '默认派发去向';

  @override
  String get settingsDefaultBranchReturnPolicyDesc =>
      '决定并行派发或分叉回复的默认处理方式（每次派发后均自动退出并行输入）。';

  @override
  String get settingsAgentAutonomousBranchingTitle => '允许智能体自主派生与合并分支';

  @override
  String get settingsAgentAutonomousBranchingDesc =>
      '向智能体开放 polyglot_branch_fanout、polyglot_branch_peek 与 polyglot_branch_return MCP 工具及协作指引。';

  @override
  String get branchPolicyDirect => '自动合并';

  @override
  String get branchPolicyDirectDesc => '单轮完成后直接返回主线';

  @override
  String get branchPolicyManual => '手动对比';

  @override
  String get branchPolicyManualDesc => '保留在侧分支卡片中，支持多选合并';

  @override
  String get branchPolicyAgentDecided => '智能体自主';

  @override
  String get branchPolicyAgentDecidedDesc => '由侧分支智能体自行决定何时调用返回工具合并';

  @override
  String get composerBroadcastTitle => '并行派发';

  @override
  String get composerBroadcastTooltip => '向多个智能体并行派发提示词';

  @override
  String get composerBroadcastExitTooltip => '退出并行派发模式';

  @override
  String get composerBroadcastTargetsHint => '选择 1–4 个智能体';

  @override
  String get composerBroadcastOneRound => '仅一轮';

  @override
  String get composerBroadcastOneRoundTooltip => '发送本轮后自动退出并行派发模式';

  @override
  String get composerBroadcastSticky => '保持开启';

  @override
  String get composerBroadcastStickyTooltip => '后续对话继续保持并行派发模式';

  @override
  String composerBroadcastSendToCount(int count) {
    return '并行派发给 $count 个智能体';
  }

  @override
  String branchStripHeaderCount(int count) {
    return '$count 条侧分支';
  }

  @override
  String get branchStripCompare => '并排对比';

  @override
  String get branchStripSingleView => '单卡视图';

  @override
  String get branchStripAdopt => '采纳合并';

  @override
  String get branchStripAlsoLand => '一并合并';

  @override
  String branchStripLandSelected(int count) {
    return '合并已选 ($count)';
  }

  @override
  String branchStripLandAll(int count) {
    return '全部合并 ($count)';
  }

  @override
  String get branchStripReplaceAdopted => '替换已采纳';

  @override
  String get branchStripRelandUpdated => '更新至主线';

  @override
  String get branchStripAdopted => '已合并';

  @override
  String get branchStripAutoLanded => '已自动合并';

  @override
  String get branchStripReturnedByAgent => '智能体已返回';

  @override
  String get branchStripAgentManaged => '智能体自主';

  @override
  String get branchStripAwaitingAgentReturn => '等待智能体返回';

  @override
  String get branchStripStreaming => '生成中…';

  @override
  String get branchStripUpdated => '有新回复';

  @override
  String get branchStripPruned => '已裁剪';

  @override
  String get branchStripPruneTooltip => '裁剪该分支';

  @override
  String get branchStripRestoreTooltip => '恢复该分支';

  @override
  String get branchStripCancelTooltip => '停止该分支当前轮次';

  @override
  String get branchStripFollowUpHint => '在此侧分支中继续追问…';

  @override
  String get branchStripSendFollowUpTooltip => '发送分支追问';

  @override
  String get branchStripEmptyWaiting => '正在等待回复…';

  @override
  String get branchStripOpenGraphTooltip => '在对话图中查看';

  @override
  String branchProvenanceLandedFrom(String branchLabel) {
    return '合并自 $branchLabel';
  }

  @override
  String get branchProvenanceInspect => '查看分支';

  @override
  String get turnGraphTabTitle => '对话图';

  @override
  String get turnGraphOpenTooltip => '打开对话图';

  @override
  String get turnGraphHeading => '对话图';

  @override
  String turnGraphEpochLabel(int epoch) {
    return '纪元 $epoch';
  }

  @override
  String turnGraphActiveCount(int count) {
    return '$count 未合流';
  }

  @override
  String get turnGraphShowDetachedTooltip => '显示已回退与已裁剪分支';

  @override
  String get turnGraphHideDetachedTooltip => '隐藏已回退与已裁剪分支';

  @override
  String get turnGraphBroadcastToggleTooltip => '向多个智能体并行派发';

  @override
  String get turnGraphBroadcastPromptHint => '输入要并行派发给所选智能体的提示词…';

  @override
  String get turnGraphBroadcastButton => '并行派发';

  @override
  String get turnGraphSearchHint => '搜索轮次、分支或 #标签…';

  @override
  String get turnGraphFilterAll => '全部';

  @override
  String get turnGraphFilterActive => '未合流';

  @override
  String get turnGraphFilterLanded => '已合并';

  @override
  String get turnGraphFilterPinned => '已置顶';

  @override
  String get turnGraphFilterAllAgents => '全部智能体';

  @override
  String turnGraphSelectedCount(int count) {
    return '已选 $count 项';
  }

  @override
  String get turnGraphClearSelection => '清空';

  @override
  String get turnGraphUndoReset => '撤销回退';

  @override
  String get turnGraphActionPin => '置顶分支';

  @override
  String get turnGraphActionUnpin => '取消置顶';

  @override
  String get turnGraphActionRenameTag => '重命名与标签';

  @override
  String get turnGraphActionFork => '派生侧分支';

  @override
  String get turnGraphActionPeerPeek => '查看主线与兄弟分支';

  @override
  String get turnGraphActionResetMainline => '回退主线至此';

  @override
  String get turnGraphActionJumpToTurn => '跳转至该轮次';

  @override
  String get turnGraphActionMore => '更多操作';

  @override
  String get turnGraphEditTitleHint => '分支标题';

  @override
  String get turnGraphEditTagsHint => '标签（用逗号分隔）';

  @override
  String get turnGraphEditSave => '保存';

  @override
  String get turnGraphEditCancel => '取消';

  @override
  String get turnGraphInspectorTitle => '分支详情';

  @override
  String get turnGraphInspectorCloseTooltip => '关闭分支详情';

  @override
  String turnGraphInspectorStalePill(int count) {
    return '派生后主线新增 $count 轮';
  }

  @override
  String get turnGraphInspectorWorktreeBadge => '工作树';

  @override
  String turnGraphInspectorSuppressedQuestions(int count) {
    return '已跳过 $count 次交互提问';
  }

  @override
  String turnGraphInspectorPeerSummary(int deltaCount, int siblingCount) {
    return '主线新增 $deltaCount 条 · $siblingCount 个兄弟分支';
  }

  @override
  String get turnGraphResetConfirmTitle => '确认将主线回退至此轮次？';

  @override
  String get turnGraphResetConfirmBody =>
      '该轮次之后的主线消息及其派生分支将被软标记为已分离，随时可通过「撤销回退」恢复。';

  @override
  String get turnGraphResetConfirmAction => '确认回退';

  @override
  String get turnGraphEmptyTitle => '暂无对话节点';

  @override
  String get turnGraphEmptySubtitle => '发送提示词或向多个智能体并行派发即可生成对话图。';

  @override
  String get turnGraphNoMatchesTitle => '无匹配节点';

  @override
  String get turnGraphNoMatchesSubtitle => '调整筛选条件或搜索关键词以查看分支。';

  @override
  String get turnGraphEarlierTurnLabel => '更早轮次';

  @override
  String get turnGraphLoadEarlierAction => '加载更早历史';

  @override
  String get turnGraphFollowResume => '跟随主线';

  @override
  String get turnGraphCrossPageMarker => '↑ 更早分叉';

  @override
  String turnGraphBranchTurnsCount(int count) {
    return '$count 轮';
  }

  @override
  String get branchToolBadge => '分支';

  @override
  String get branchToolFanoutTitle => '并行派生侧分支';

  @override
  String get branchToolReturnTitle => '分支已返回主线';

  @override
  String get branchToolPeekTitle => '查看主线与兄弟分支';

  @override
  String get branchToolTargetsLabel => '目标智能体';

  @override
  String get branchToolReturnPolicyLabel => '合并模式';

  @override
  String get branchToolBranchIdLabel => '分支';

  @override
  String get branchToolSummaryLabel => '摘要';

  @override
  String get branchToolPromptLabel => '提示词';

  @override
  String get branchToolOpenGraphAction => '在对话图中查看';

  @override
  String get branchStripSideBranch => '侧分支';

  @override
  String get branchStripCollapseTooltip => '收起分支卡片';

  @override
  String get branchStripSelectForLandTooltip => '选择该分支以便合并';

  @override
  String get turnGraphForkTargetLabel => '目标智能体';

  @override
  String get turnGraphForkPromptHint => '为此分支输入可选初始提示词…';

  @override
  String get turnGraphForkSubmit => '派生分支';

  @override
  String get turnGraphBatchLand => '合并到主线';

  @override
  String get turnGraphBatchPrune => '裁剪';

  @override
  String turnGraphNoticeBroadcastLaunched(int count) {
    return '已并行派发至 $count 条侧分支。';
  }

  @override
  String turnGraphNoticeLandedBatch(int count) {
    return '已将 $count 条侧分支合并到主线。';
  }

  @override
  String get turnGraphNoticeLandedSingle => '已将该分支合并到主线。';

  @override
  String get turnGraphNoticeSwitchedAdopted => '已替换主线上的采纳回复。';

  @override
  String get turnGraphNoticeUpdatedMainline => '已更新主线上的合并回复。';

  @override
  String turnGraphNoticeResetMainline(int epoch) {
    return '已将主线回退至纪元 $epoch。';
  }

  @override
  String get turnGraphNoticeUndidReset => '已撤销回退并恢复主线状态。';

  @override
  String get turnGraphNoticePruned => '已裁剪侧分支。';

  @override
  String get turnGraphNoticeRestored => '已恢复侧分支。';

  @override
  String get turnGraphNoticeUpdatedMeta => '已更新分支信息。';

  @override
  String turnGraphNoticeForked(String agent) {
    return '已使用 $agent 派生侧分支。';
  }

  @override
  String get turnGraphNoticeNoSession => '打开会话以查看对话图。';

  @override
  String get turnGraphExpandInspectorTooltip => '展开详情面板';

  @override
  String get turnGraphCollapseInspectorTooltip => '收起详情面板';

  @override
  String turnGraphNodeLandedPrefix(String agent) {
    return '已合并 · $agent';
  }

  @override
  String get branchModeDirect => '直接入主线';

  @override
  String get branchModeDirectDesc => '各答一轮，自动合并到主对话';

  @override
  String get branchModeSideBranches => '开独立分支';

  @override
  String get branchModeSideBranchesDesc => '各自独立多轮追问，稍后手动或由智能体合并';

  @override
  String get broadcastAddSlot => '添加模型槽位';

  @override
  String get broadcastSlotCountHint => '选择 1–10 个模型槽位';

  @override
  String broadcastHighConcurrencyWarning(int count) {
    return '同时并行运行 $count 个模型可能会增加本机资源与接口额度消耗。';
  }

  @override
  String get broadcastSlotDefaultModel => '默认模型';

  @override
  String get broadcastSlotDefaultEffort => '默认档位';

  @override
  String get broadcastSlotRemoveTooltip => '移除模型槽位';

  @override
  String get broadcastNoAvailableProviders => '暂无可用已安装智能体';

  @override
  String composerForkFromTurn(int turn) {
    return '从第 $turn 轮分叉';
  }

  @override
  String get composerForkCreateIdle => '创建空分支';

  @override
  String get composerForkExitTooltip => '取消分叉';

  @override
  String composerForkSubmitCount(int count) {
    return '派生 $count 条侧分支';
  }

  @override
  String get branchBypassConsentTitle => '并行分支权限说明';

  @override
  String get branchBypassConsentBody =>
      '并行侧分支以非阻塞方式运行，不会弹出交互式审批窗口：\n• 只读分支将在宿主边界自动拦截文件写入与变更类命令。\n• 写入分支将严格隔离在独立 Git Worktree 中运行，不污染主工作区。';

  @override
  String get branchBypassConsentDontShowAgain => '不再提醒';

  @override
  String get branchBypassConsentConfirm => '继续派发';

  @override
  String get branchBypassConsentCancel => '取消';

  @override
  String branchMergedGroupTitle(String names) {
    return '已合并 · $names';
  }

  @override
  String get branchMergedViewSideBySide => '并排';

  @override
  String get branchMergedViewStacked => '纵向';

  @override
  String get branchMergedInspectSource => '查看原分支';

  @override
  String get branchArchivedReadOnlyBadge => '已合入主线 · 只读归档';

  @override
  String get branchActionReopen => '重新打开分支';

  @override
  String get branchLandSummarizing => '总结并合入中…';

  @override
  String turnGraphSkippedTurnsPill(int count) {
    return '省略 $count 轮';
  }

  @override
  String branchToolPeekTargetLabel(String target) {
    return '查看兄弟分支 · $target';
  }

  @override
  String get branchToolPeekSessionLabel => '目标会话';

  @override
  String get turnGraphResetUserConfirmBody =>
      '此条提问及其后的所有主线轮次与派生分支将被软标记为已分离，并将提问原文回填到输入框方便修改重发；随时可通过「撤销回退」恢复。';

  @override
  String get settingsTelemetryStatusBarTitle => '底部遥测状态栏';

  @override
  String get settingsTelemetryStatusBarSubtitle =>
      '在窗口底边显示工作区、上下文预算、缓存命中率、实时吞吐与一键压缩入口。';

  @override
  String get settingsShowChainOfThoughtTitle => '显示思维链（CoT）';

  @override
  String get settingsShowChainOfThoughtSubtitle =>
      '在对话与侧分支中展示模型思考过程；关闭仅隐藏展示，历史记录仍完整保留。';

  @override
  String get toggleChainOfThoughtHideTooltip => '隐藏思维链（CoT）';

  @override
  String get toggleChainOfThoughtShowTooltip => '显示思维链（CoT）';

  @override
  String get cmdToggleChainOfThought => '切换思维链（CoT）显示';

  @override
  String get statusBarNoWorkspace => '未选择工作区';

  @override
  String get statusBarSelectWorkspace => '选择工作区';

  @override
  String get statusBarCompacting => '压缩中…';

  @override
  String get statusBarCompactAction => '压缩';

  @override
  String get statusBarCompactTooltipRunning => '正在压缩上下文…';

  @override
  String get statusBarCompactTooltipReady => '立即压缩当前对话上下文';

  @override
  String get statusBarCompactTooltipBusy => '请等待当前轮次完成后再压缩';

  @override
  String statusBarCacheLabel(String value) {
    return '缓存 $value';
  }

  @override
  String get compactionStatusRunning => '正在压缩上下文…';

  @override
  String get compactionStatusCompleted => '已压缩上下文';

  @override
  String get compactionStatusFailed => '上下文压缩失败';

  @override
  String get compactionStatusCancelled => '已取消上下文压缩';

  @override
  String get compactionTriggerAuto => '自动';

  @override
  String get compactionTriggerManual => '手动';

  @override
  String get compactionTriggerIdle => '空闲';

  @override
  String get compactionShowSummary => '查看摘要';

  @override
  String get compactionHideSummary => '收起摘要';

  @override
  String get usageAutoCompactTitle => '自动压缩上限';

  @override
  String usageAutoCompactSubtitleModel(String model) {
    return '按模型独立保存（$model），达到上限时自动摘要较早轮次。';
  }

  @override
  String get usageAutoCompactPresetCustom => '自定义';

  @override
  String usageAutoCompactPresetCustomActive(String value) {
    return '自定义 · $value';
  }

  @override
  String get statusBarCompactedPendingRefresh => '已压缩，下一轮自动刷新占用';

  @override
  String get usageAutoCompactCustomHint => '如 180k、0.5m 或 35%';

  @override
  String get usageAutoCompactCustomApply => '应用';

  @override
  String get usageAutoCompactCustomInvalid =>
      '请输入 Token 数（≥ 4k，如 180k）或百分比（5%–99%）';

  @override
  String get usageAutoCompactNativeBadge => '原生支持';

  @override
  String usageAutoCompactNativeTooltip(String provider, String envVar) {
    return '$provider 在下次新建连接时通过 $envVar 原生生效该上限；回合末自动压缩立即生效。';
  }

  @override
  String statusBarTooltipBudget(String used, String limit, String pct) {
    return '自动压缩预算：$used / $limit（$pct%）';
  }

  @override
  String statusBarTooltipBudgetPending(String limit) {
    return '自动压缩预算：$limit';
  }

  @override
  String statusBarTooltipCapacity(String used, String capacity, String pct) {
    return '模型窗口容量：$used / $capacity（$pct%）';
  }

  @override
  String statusBarTooltipCapacityPending(String capacity) {
    return '模型窗口容量：$capacity';
  }

  @override
  String get statusBarTooltipAwaitingUsage => '上下文窗口：等待首轮用量上报';

  @override
  String statusBarTooltipCost(String currency, String amount) {
    return '本次会话费用：$currency $amount';
  }

  @override
  String get statusBarTooltipOpenUsage => '点击打开用量面板';

  @override
  String statusBarTooltipCacheLastTurn(String pct) {
    return '上一轮缓存命中：$pct%';
  }

  @override
  String statusBarTooltipCacheSession(
    String pct,
    String cached,
    String prompt,
  ) {
    return '会话累计缓存命中：$pct%（$cached / $prompt）';
  }

  @override
  String get statusBarTooltipCacheUnavailable => '缓存命中率：当前模型尚未上报';

  @override
  String get statusBarTooltipTpsLive => '实时流式生成估算（已剔除工具调用停顿）';

  @override
  String get statusBarTooltipTpsSettled => '上一轮生成吞吐（已剔除首字与工具等待）';

  @override
  String get statusBarTooltipTpsAwaiting => '生成吞吐：等待首轮生成';

  @override
  String statusBarTooltipTtft(String duration) {
    return '首字延迟：$duration';
  }

  @override
  String statusBarTooltipGenTime(String duration) {
    return '纯生成耗时：$duration';
  }

  @override
  String get compactPopoverTitle => '压缩当前对话上下文？';

  @override
  String get compactPopoverSubtitle => '将较早轮次摘要以释放上下文窗口，可选填写保留重点指导模型。';

  @override
  String get compactPopoverInstructionsHint => '可选保留重点（如：保留接口契约与未完成待办）';

  @override
  String get compactPopoverConfirm => '立即压缩';

  @override
  String get usageContextBudgetLabel => '上下文预算';

  @override
  String get usageContextWindowLabel => '上下文窗口';

  @override
  String usageAwaitingPrompt(String model) {
    return '$model · 等待提问';
  }

  @override
  String get usageNoTokensYet => '暂无 Token 记录';

  @override
  String get usageMetricCacheHit => '缓存命中';

  @override
  String get usageMetricLiveTps => '实时吞吐';

  @override
  String get usageMetricTps => '吞吐';

  @override
  String get usageMetricTtft => '首字';

  @override
  String get usageAutoCompactRemoteHint => '由远端节点托管';

  @override
  String get usageAutoCompactManageAction => '在设置中管理';

  @override
  String get usageAutoCompactModeNative => '厂商默认';

  @override
  String get usageAutoCompactModeCustom => '自定义预算';

  @override
  String get usageAutoCompactSettingsHeading => '自动压缩预算';

  @override
  String get usageAutoCompactSettingsSubtitle =>
      '按模型独立设置上下文上限。切回「厂商默认」会保留上次填写的自定义阈值；原生环境变量上限在下次新建连接时生效，回合末自动压缩立即生效。';

  @override
  String get usageAutoCompactSettingsEmpty => '尚未配置任何模型专属预算，所有模型均使用厂商默认策略。';

  @override
  String get usageAutoCompactSettingsAddModel => '添加模型预算';

  @override
  String get usageAutoCompactSettingsRemove => '移除';

  @override
  String get settingsTabHooks => '生命周期钩子';

  @override
  String get settingsSubtitleHooks =>
      '管理内置与自定义 hooks.json 生命周期钩子、工作区信任授权与脱敏执行诊断。';

  @override
  String get hooksSectionBuiltinEyebrow => '内置插件';

  @override
  String get hooksSectionBuiltinTitle => '宿主原生生命周期插件';

  @override
  String get hooksSectionBuiltinDescription => '进程内直连本地会话数据库，零子进程开销。';

  @override
  String get hooksBuiltinDigestTitle => '最近会话摘要注入';

  @override
  String get hooksBuiltinDigestSubtitle => '新建会话时自动注入同工作区最近主线会话摘要（8 KB 上限）。';

  @override
  String get hooksSectionCustomEyebrow => '声明式配置';

  @override
  String get hooksSectionCustomTitle => '用户自定义钩子（hooks.json）';

  @override
  String get hooksSectionCustomDescription =>
      '在会话启停、提问前、权限审批与工具完成边界触发本地命令或带签名的 HTTP Webhook。';

  @override
  String get hooksEmptyUserRules => '尚未配置自定义钩子，可点击「添加钩子」或直接打开 hooks.json 编辑。';

  @override
  String get hooksActionAdd => '添加钩子';

  @override
  String get hooksActionReload => '重新加载';

  @override
  String get hooksActionOpenFile => '打开 hooks.json';

  @override
  String get hooksActionTest => '测试';

  @override
  String get hooksActionEdit => '编辑钩子';

  @override
  String get hooksActionDelete => '删除钩子';

  @override
  String get hooksActionClearLogs => '清空';

  @override
  String get hooksWorkspaceEyebrow => '工作区钩子';

  @override
  String get hooksWorkspaceTrustedTitle => '工作区 .polyglot/hooks.json（已信任）';

  @override
  String get hooksWorkspaceUntrustedTitle => '工作区 .polyglot/hooks.json（需授权）';

  @override
  String get hooksWorkspaceUntrustedWarning =>
      '该仓库声明的所有工作区钩子（本地命令与 HTTP Webhook）在您审阅并信任当前 hooks.json 内容指纹前均不会自动执行。';

  @override
  String get hooksWorkspaceTrustAction => '信任此工作区钩子';

  @override
  String get hooksWorkspaceRevokeAction => '撤销信任';

  @override
  String get hooksBadgeUntrusted => '未信任';

  @override
  String get hooksSectionDiagnosticsEyebrow => '诊断记录';

  @override
  String get hooksSectionDiagnosticsTitle => '近期钩子执行日志';

  @override
  String get hooksSectionDiagnosticsDescription =>
      '所有敏感信息已自动脱敏（同步写入日志面板 [APP:hook]）。';

  @override
  String get hooksDiagnosticsEmpty => '当前会话尚无钩子执行记录。';

  @override
  String hooksRuleSaved(String name) {
    return '已保存钩子「$name」。';
  }

  @override
  String get hooksReloadedNotice => '已重新加载 hooks.json 配置。';

  @override
  String get hooksEditorCreateTitle => '新增生命周期钩子';

  @override
  String get hooksEditorEditTitle => '编辑生命周期钩子';

  @override
  String get hooksEditorTypeHttp => 'HTTP Webhook';

  @override
  String get hooksEditorTypeCommand => '本地命令';

  @override
  String get hooksEditorIdLabel => '钩子 ID';

  @override
  String get hooksEditorNameLabel => '显示名称';

  @override
  String get hooksEditorNameHint => '显示名称';

  @override
  String get hooksEditorEventsLabel => '触发事件';

  @override
  String get hooksEditorUrlLabel => 'Webhook 地址';

  @override
  String get hooksEditorSecretEnvLabel => 'HMAC 密钥环境变量（可选）';

  @override
  String get hooksEditorCommandLabel => '可执行命令';

  @override
  String get hooksEditorArgsLabel => '命令参数（空格分隔）';

  @override
  String get hooksEditorTimeoutLabel => '超时（毫秒，50–30000）';

  @override
  String get hooksEditorFailurePolicyLabel => '失败策略';

  @override
  String get hooksEditorAgentFilterLabel => 'Agent 过滤（可选）';

  @override
  String get hooksEditorAgentFilterHint => '例如 agy, codex';

  @override
  String get hooksEditorWorkspaceGlobsLabel => '工作区路径通配（可选）';

  @override
  String get hooksEditorWorkspaceGlobsHint => '例如 **/polyglot*';

  @override
  String get hooksEditorSaveAction => '保存钩子';

  @override
  String get childCompletionStatusCompleted => '子会话已完成';

  @override
  String get childCompletionStatusFailed => '子会话失败';

  @override
  String get childCompletionStatusCancelled => '子会话已取消';

  @override
  String get childCompletionShowSummary => '摘要';

  @override
  String get childCompletionHideSummary => '收起摘要';

  @override
  String get childCompletionShowError => '错误';

  @override
  String get childCompletionHideError => '收起错误';

  @override
  String get childCompletionOpenSessionTooltip => '打开子会话';

  @override
  String promptQueueChildWakeupLabel(String title) {
    return '子会话回传 · $title';
  }

  @override
  String get settingsTabExternalMcp => '外部 MCP';

  @override
  String get settingsSubtitleExternalMcp =>
      '由本地密钥环隔离的外部 MCP 连接器、OAuth 2.1 / API 密钥与工具策略';
}
