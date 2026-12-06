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
  String get cmdThemeDark => '主题：深色（Deep Field）';

  @override
  String get cmdThemeLight => '主题：浅色（Flight Manual）';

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
  String get settingsThemeAccentHeading => '主题与航天强调色';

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
}
