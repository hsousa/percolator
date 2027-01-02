/// The tools `percolator-mcp` serves, by the name it serves them under. Not on the wire: the apps name them in the
/// transcript and on approval cards (#950); Core's tests pin this list to the server's registry.
public enum PercolatorTool: String, CaseIterable, Sendable {
    case browserOpen = "browser_open", browserList = "browser_list", browserSnapshot = "browser_snapshot"
    case browserClick = "browser_click", browserType = "browser_type", browserPressKey = "browser_press_key"
    case browserScroll = "browser_scroll", browserWaitFor = "browser_wait_for", browserNavigate = "browser_navigate"
    case browserBack = "browser_back", browserForward = "browser_forward", browserReload = "browser_reload"
    case browserScreenshot = "browser_screenshot"

    case simulatorList = "simulator_list", simulatorOpen = "simulator_open", simulatorClose = "simulator_close"
    case simulatorScreenshot = "simulator_screenshot", simulatorTap = "simulator_tap", simulatorSwipe = "simulator_swipe"
    case simulatorType = "simulator_type", simulatorButton = "simulator_button", simulatorUITree = "simulator_ui_tree"
    case simulatorRun = "simulator_run"
    case simulatorSettings = "simulator_settings", simulatorApp = "simulator_app", simulatorFold = "simulator_fold"
    case simulatorRotate = "simulator_rotate", simulatorRecover = "simulator_recover", simulatorErase = "simulator_erase"
    case simulatorKeep = "simulator_keep", simulatorServices = "simulator_services"

    case workspaceLayout = "workspace_layout", workspaceOpen = "workspace_open", workspaceClose = "workspace_close"
    case workspaceMove = "workspace_move", workspaceReveal = "workspace_reveal", workspaceRegion = "workspace_region"

    case sessionRename = "session_rename", sessionCompact = "session_compact", sessionReport = "session_report"
    case sessionPlan = "session_plan", sessionCreate = "session_create", sessionList = "session_list"
    case sessionSend = "session_send", sessionStop = "session_stop", sessionArchive = "session_archive"
    case agentCreate = "agent_create", agentClose = "agent_close"

    case diskUsage = "disk_usage", diskPrune = "disk_prune"

    case historySearch = "history_search", historyRead = "history_read"

    case editorSelection = "editor_selection", editorSelect = "editor_select"

    case projectSettings = "project_settings", projectSetupTest = "project_setup_test"
    case projectSetupFiles = "project_setup_files", projectRequest = "project_request"

    case mergeQueueSubmit = "merge_queue_submit", mergeQueueStatus = "merge_queue_status", mergeQueueRemove = "merge_queue_remove"

    case panelList = "panel_list", panelOpen = "panel_open", panelCheck = "panel_check", panelRead = "panel_read"
}
