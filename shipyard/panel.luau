--!nonstrict
-- Docker & Podman Shipyard Panel
-- Native declarative UI matching Noctalia v5 theming and design tokens.

local KEY_SNAPSHOT   = "shipyard_snapshot"
local KEY_COMMAND    = "shipyard_command"
local KEY_PANEL_OPEN = "shipyard_panel_open"

-- Panel-local state
local PREVIEW_ONLY          = false -- Full integration; only this fork owns Shipyard daemon
local currentTab            = "workspaces"
local showCloseButton       = true
local stackSearch           = ""
local containerSearch       = ""
local imageSearch           = ""
local imageSubView          = "local"
local onlineSearchInput     = ""
local launchModalImage      = nil
local launchNameInput       = ""
local launchPortInput       = ""
local launchPublishAll      = false
local launchEnvInput        = ""
local launchCommandInput    = ""
local confirmPending        = nil
local cmdNonce              = 0
local render
local workspaceRows = {}
local workspaceDocker = nil
local workspaceLoading = false
local workspaceMetricLoading = false
local workspaceMetricError = false
local KEY_WORKSPACE_CACHE = "workspace_status_cache"
local workspaceError = nil
local workspaceCompatible = false
local workspaceDefaultOpen = false
local workspaceSearch = ""
local workspaceSample = false
local workspaceGeneration = 0
local startWorkspaceNative
local pollWorkspaceNative
local workspaceOperationUnknown = true
local workspacePromptAnswering = nil
local workspaceNotice = nil
local workspaceNative = nil
local workspaceNativePolling = false
local workspacePanelOpen = false
local workspaceNativeStarting = false
local workspaceScan = nil
local workspaceScanGeneration = 0

local function tr(key, params)
  return noctalia.tr(key, params)
end

local function openPluginSettings()
  if type(noctalia.openSettings) == "function" then
    local ok = pcall(noctalia.openSettings, "hayyaun/shipyard")
    if ok then return end
    local ok2 = pcall(noctalia.openSettings)
    if ok2 then return end
  end
  noctalia.runAsync("noctalia msg settings-open-plugin hayyaun/shipyard")
end

local function sendCommand(action, payload)
  if (workspaceNativeStarting or (workspaceNative and workspaceNative.running)) and action ~= "refresh" then return end
  cmdNonce += 1
  local cmd = { action = action, _n = cmdNonce }
  if type(payload) == "table" then
    for k, v in pairs(payload) do cmd[k] = v end
  end
  noctalia.state.set(KEY_COMMAND, cmd)
end

local function requestDestructiveAction(action, payload)
  local confirmConfig = noctalia.getConfig("confirm_destructive") ~= false
  if confirmConfig then
    local p = { action = action }
    if type(payload) == "table" then
      for k, v in pairs(payload) do p[k] = v end
    end
    confirmPending = p
    render()
  else
    local p = { confirmed = true }
    if type(payload) == "table" then
      for k, v in pairs(payload) do p[k] = v end
    end
    sendCommand(action, p)
  end
end

local function getSnapshot()
  return noctalia.state.get(KEY_SNAPSHOT) or {
    daemon             = "docker",
    available          = true,
    active             = true,
    busy               = false,
    activeTask         = nil,
    error              = "",
    globalStats        = { cpu = "0%", ram = "0B" },
    stacks             = {},
    containers         = {},
    images             = {},
    volumes            = {},
    networks           = {},
    pods               = {},
    confirmDestructive = true,
    isScanning         = false,
    scanningStacks     = false,
    scanMessage        = nil,
    scanError          = nil,
    scanDirsList       = {},
  }
end

-- ---------------------------------------------------------------------------
-- UI Helpers
-- ---------------------------------------------------------------------------

local function statusDot(color, tooltip)
  return ui.box({ width = 10, height = 10, radius = 5, fill = color, tooltip = tooltip })
end

local function pill(text, fillColor, textColor, tooltip)
  return ui.row({
    fill     = fillColor,
    radius   = 6,
    paddingH = 8,
    paddingV = 4,
    align    = "center",
    justify  = "center",
    tooltip  = tooltip,
  }, {
    ui.label({ text = text, fontSize = 10, fontWeight = "medium", color = textColor }),
  })
end

local function defaultContainerName(imgName)
  local withoutTag = imgName:gsub(":[^:]*$", "")
  local base = withoutTag:match("[^/]+$") or withoutTag
  base = base:gsub("[^a-zA-Z0-9_%-]", "-")
  return base
end

local function openLaunchModal(imgName)
  launchModalImage   = imgName
  launchNameInput    = defaultContainerName(imgName)
  launchPortInput    = ""
  launchPublishAll   = false
  launchEnvInput     = ""
  launchCommandInput = ""
  render()
end

-- ---------------------------------------------------------------------------
-- Daemon Error / Missing Banner
-- ---------------------------------------------------------------------------

local function renderDaemonBanner(snapshot)
  if snapshot.available == false or snapshot.active == false then
    local msg = snapshot.error
    if msg == nil or msg == "" then
      msg = tr("header.daemon_inactive")
    end
    local daemonName = snapshot.daemon or "docker"
    if not noctalia.commandExists(daemonName) then
      msg = tr("header.daemon_missing", { daemon = daemonName })
    end
    return ui.row({
      key      = "panel-daemon-banner",
      fill     = "error/0.15",
      radius   = 10,
      paddingH = 12,
      paddingV = 8,
      align    = "center",
      gap      = 8,
      flexGrow = 0,
    }, {
      ui.glyph({ name = "alert-triangle", size = 16, color = "error" }),
      ui.label({ text = msg, color = "error", fontSize = 12, flexGrow = 1 }),
      ui.button({
        text        = tr("common.retry"),
        glyph       = "refresh",
        variant     = "outline",
        controlSize = "sm",
        tooltip     = tr("tooltips.retry_daemon"),
        onClick     = function() sendCommand("refresh") end,
      }),
    })
  end
  return nil
end

-- ---------------------------------------------------------------------------
-- Active Task & Progress Card (Streaming download/operation feedback)
-- ---------------------------------------------------------------------------

local function renderActiveTaskCard(task)
  if not task then
    return nil
  end

  local elapsedSec  = math.max(0, os.time() - (task.startTime or os.time()))
  local elapsedStr  = elapsedSec < 60 and `{elapsedSec}s` or string.format("%dm %02ds", math.floor(elapsedSec / 60), elapsedSec % 60)
  local progressVal = math.max(0.05, math.min(1.0, task.progress or 0.15))
  local pctStr      = task.progress and string.format("%d%%", math.floor(progressVal * 100)) or ""

  local recentLogs = task.recentLogs or {}
  local logItems   = {}
  local maxShown   = 3
  local startIdx   = math.max(1, #recentLogs - maxShown + 1)
  for i = startIdx, #recentLogs do
    table.insert(logItems, ui.label({
      text       = `› {recentLogs[i]}`,
      fontFamily = "monospace",
      fontSize   = 10,
      color      = "on_surface_variant",
      maxLines   = 1,
    }))
  end
  if #logItems == 0 and task.lastLog and task.lastLog ~= "" then
    table.insert(logItems, ui.label({
      text       = `› {task.lastLog}`,
      fontFamily = "monospace",
      fontSize   = 10,
      color      = "on_surface_variant",
      maxLines   = 1,
    }))
  end

  local isCancelling = task.cancelling == true
  local stagePillText = isCancelling and tr("tasks.cancelling") or (task.stage or tr("tasks.working"))
  if not isCancelling and pctStr ~= "" then
    stagePillText = `{pctStr} · {stagePillText}`
  end
  local pillBg = isCancelling and "error/0.2" or "primary/0.2"
  local pillFg = isCancelling and "error" or "primary"

  local headerControls = {
    pill(stagePillText, pillBg, pillFg),
    ui.label({ text = elapsedStr, fontSize = 11, color = "on_surface_variant" }),
  }
  if isCancelling then
    table.insert(headerControls, ui.label({ text = tr("common.terminating"), fontSize = 11, color = "error" }))
  else
    table.insert(headerControls, ui.button({
      text        = tr("common.cancel"),
      fontSize    = 11,
      paddingH    = 6,
      paddingV    = 2,
      radius      = 4,
      fill        = "error/0.15",
      color       = "error",
      tooltip     = tr("tooltips.cancel_operation"),
      onClick     = function()
        sendCommand("cancel_task")
      end,
    }))
  end

  local cardChildren = {
    ui.row({ align = "center", justify = "space_between", gap = 8 }, {
      ui.row({ align = "center", gap = 8, flexGrow = 1 }, {
        ui.glyph({ name = "loader", size = 16, color = isCancelling and "error" or "primary" }),
        ui.label({
          text       = task.title or tr("tasks.in_progress"),
          fontWeight = "bold",
          fontSize   = 13,
          color      = "on_surface",
          maxLines   = 1,
        }),
      }),
      ui.row({ align = "center", gap = 6 }, headerControls),
    }),
    ui.progress({
      progress = progressVal,
      height   = 4,
      radius   = 2,
      fill     = isCancelling and "error" or "primary",
      track    = "on_surface/0.10",
    }),
  }

  if #logItems > 0 then
    table.insert(cardChildren, ui.column({
      fill     = "surface_container_lowest/0.7",
      radius   = 6,
      paddingH = 8,
      paddingV = 6,
      gap      = 2,
    }, logItems))
  end

  return ui.column({
    key         = "panel-active-task",
    fill        = "surface_container_high",
    radius      = 10,
    paddingH    = 12,
    paddingV    = 10,
    gap         = 6,
    borderWidth = 1,
    border      = "primary/0.35",
    flexGrow    = 0,
    justify     = "start",
    align       = "stretch",
  }, cardChildren)
end

-- ---------------------------------------------------------------------------
-- Confirmation Modal
-- ---------------------------------------------------------------------------

local function renderConfirmModal(cmd, snapshot)
  if cmd == nil then return nil end

  local action = cmd.action or ""
  local name   = cmd.name or cmd.id or ""

  local msgKey = "confirm." .. action
  local msg    = tr(msgKey, { name = name })
  if msg == msgKey then
    msg = `Are you sure you want to perform "{action}" on "{name}"?`
  end

  return ui.column({
    key      = "modal-confirm",
    fill     = "surface_container_highest",
    radius   = 16,
    padding  = 20,
    gap      = 14,
    flexGrow = 0,
    justify  = "start",
    align    = "stretch",
  }, {
    ui.label({ text = tr("confirm.title"), fontWeight = "bold", fontSize = 15, color = "on_surface" }),
    ui.label({ text = msg, color = "on_surface_variant", fontSize = 13 }),
    ui.row({ justify = "end", gap = 8 }, {
      ui.button({
        text    = tr("confirm.no"),
        variant = "outline",
        tooltip = tr("tooltips.cancel_action"),
        onClick = function()
          confirmPending = nil
          render()
        end,
      }),
      ui.button({
        text    = tr("confirm.yes"),
        variant = "destructive",
        tooltip = tr("tooltips.confirm_delete"),
        onClick = function()
          local action = cmd.action
          local confirmedCmd = { confirmed = true }
          for k, v in pairs(cmd) do confirmedCmd[k] = v end
          confirmPending = nil
          sendCommand(action, confirmedCmd)
          render()
        end,
      }),
    }),
  })
end

-- ---------------------------------------------------------------------------
-- Logs Viewer Modal
-- ---------------------------------------------------------------------------

local function renderLogsModal(snapshot)
  local text   = snapshot.logsOutput
  local target = snapshot.logsTarget or ""
  if text == nil then return nil end

  local displayText = (text == "") and tr("logs.empty") or text

  return ui.column({ key = "modal-logs", flexGrow = 1, gap = 8, justify = "start", align = "stretch" }, {
    ui.row({ align = "center", justify = "space_between", gap = 8, flexGrow = 0 }, {
      ui.label({ text = tr("logs.title", { name = target }), fontWeight = "bold", fontSize = 14, color = "on_surface", flexGrow = 1 }),
      ui.button({
        text        = tr("logs.close"),
        glyph       = "close",
        variant     = "outline",
        controlSize = "sm",
        tooltip     = tr("tooltips.close_logs"),
        onClick     = function()
          sendCommand("clear_logs")
        end,
      }),
    }),
    ui.scroll({ key = "modal-logs-scroll", flexGrow = 1, align = "stretch" }, {
      ui.label({
        text       = displayText,
        fontSize   = 11,
        color      = "on_surface",
        fontFamily = "monospace",
        selectable = true,
      }),
    }),
  })
end

-- ---------------------------------------------------------------------------
-- Generate Output Modal (Podman)
-- ---------------------------------------------------------------------------

local function renderGenerateModal(snapshot)
  local text  = snapshot.generateOutput
  local title = snapshot.generateTitle or ""
  if text == nil then return nil end

  return ui.column({ key = "modal-generate", flexGrow = 1, gap = 8, justify = "start", align = "stretch" }, {
    ui.row({ align = "center", justify = "space_between", gap = 8, flexGrow = 0 }, {
      ui.label({ text = title, fontWeight = "bold", fontSize = 13, color = "on_surface", flexGrow = 1 }),
      ui.row({ align = "center", gap = 6 }, {
        ui.button({
          text        = tr("pods.generate_copy"),
          glyph       = "copy",
          variant     = "outline",
          controlSize = "sm",
          tooltip     = tr("common.copy"),
          onClick     = function()
            noctalia.copyToClipboard(text, "text/plain")
          end,
        }),
        ui.button({
          glyph       = "close",
          variant     = "outline",
          controlSize = "sm",
          tooltip     = tr("tooltips.close_generated"),
          onClick     = function()
            sendCommand("clear_generate")
          end,
        }),
      }),
    }),
    ui.scroll({ key = "modal-generate-scroll", flexGrow = 1, align = "stretch" }, {
      ui.label({ text = text, fontSize = 11, color = "on_surface", fontFamily = "monospace", selectable = true }),
    }),
  })
end

-- ---------------------------------------------------------------------------
-- Sub-view: Stacks Tab
-- ---------------------------------------------------------------------------

local function renderStacksTab(snapshot)
  local stacks = snapshot.stacks or {}
  local daemon = snapshot.daemon or "docker"

  local busyTooltip = snapshot.busy and (snapshot.activeTask and snapshot.activeTask.title or tr("tasks.in_progress")) or nil

  local visible = {}
  local q = stackSearch:lower()
  for _, s in ipairs(stacks) do
    local match = q == ""
      or s.name:lower():find(q, 1, true)
      or (s.path and s.path:lower():find(q, 1, true))
    if match then table.insert(visible, s) end
  end

  local toolbar = ui.row({ key = "stacks-toolbar", align = "center", gap = 8, paddingV = 4, flexGrow = 0 }, {
    ui.input({
      key         = "stack_search",
      placeholder = tr("stacks.search_placeholder"),
      value       = stackSearch,
      glyph       = "search",
      flexGrow    = 1,
      onChange    = "onStackSearch",
    }),
    ui.label({ text = tr("stacks.count", { count = #stacks }), color = "on_surface_variant", fontSize = 11 }),
    ui.button({
      text        = snapshot.scanningStacks and tr("stacks.scanning") or tr("stacks.scan_directories"),
      glyph       = snapshot.scanningStacks and "loader" or "refresh",
      variant     = "outline",
      controlSize = "sm",
      enabled     = not snapshot.scanningStacks and not snapshot.busy,
      tooltip     = snapshot.scanningStacks and tr("stacks.scanning_dirs") or (busyTooltip or tr("stacks.scan_idle")),
      onClick     = function() sendCommand("scan_stacks") end,
    }),
  })

  local scanFeedback = nil
  if snapshot.scanningStacks then
    scanFeedback = ui.row({
      fill     = "primary/0.12",
      radius   = 8,
      paddingH = 10,
      paddingV = 6,
      align    = "center",
      gap      = 8,
    }, {
      ui.glyph({ name = "loader", size = 15, color = "primary" }),
      ui.label({ text = tr("stacks.scanning_dirs"), color = "primary", fontSize = 11, flexGrow = 1 }),
    })
  elseif snapshot.scanError ~= nil and snapshot.scanError ~= "" then
    scanFeedback = ui.row({
      fill     = "error/0.15",
      radius   = 8,
      paddingH = 10,
      paddingV = 6,
      align    = "center",
      gap      = 8,
    }, {
      ui.glyph({ name = "alert-triangle", size = 15, color = "error" }),
      ui.label({ text = snapshot.scanError, color = "error", fontSize = 11, flexGrow = 1 }),
      ui.button({
        text        = tr("common.settings"),
        glyph       = "settings",
        variant     = "ghost",
        controlSize = "sm",
        tooltip     = tr("tooltips.open_plugin_settings"),
        onClick     = openPluginSettings,
      }),
    })
  elseif snapshot.scanMessage ~= nil and snapshot.scanMessage ~= "" and not snapshot.scanningStacks then
    scanFeedback = ui.row({
      align    = "center",
      gap      = 6,
      paddingH = 4,
      paddingV = 2,
    }, {
      ui.glyph({ name = "info-circle", size = 13, color = "on_surface_variant" }),
      ui.label({ text = snapshot.scanMessage, color = "on_surface_variant", fontSize = 11, flexGrow = 1 }),
    })
  end

  if #stacks == 0 then
    local dirsList = snapshot.scanDirsList or {}
    local dirsStr  = (#dirsList > 0) and table.concat(dirsList, ", ") or "~/docker, ~/Projects, ~/compose"

    if snapshot.scanningStacks then
      local scanningChildren = { toolbar }
      if scanFeedback then table.insert(scanningChildren, scanFeedback) end
      table.insert(scanningChildren, ui.column({ align = "center", justify = "center", gap = 12, padding = 32 }, {
        ui.glyph({ name = "loader", size = 40, color = "primary" }),
        ui.label({ text = tr("stacks.scanning_dirs"), color = "primary", fontWeight = "bold" }),
        ui.label({ text = tr("stacks.configured_dirs", { dirs = dirsStr }), color = "on_surface_variant", fontSize = 11, textAlign = "center" }),
      }))
      return ui.column({ key = "tab-stacks-scanning", flexGrow = 1, gap = 8, justify = "start", align = "stretch" }, scanningChildren)
    end

    local emptyTitle = (snapshot.scanError ~= nil and snapshot.scanError ~= "")
      and snapshot.scanError
      or  (snapshot.scanMessage or tr("stacks.empty", { daemon = daemon }))

    local emptyChildren = { toolbar }
    if scanFeedback then table.insert(emptyChildren, scanFeedback) end
    table.insert(emptyChildren, ui.column({ align = "center", justify = "center", gap = 12, padding = 32 }, {
      ui.glyph({ name = snapshot.scanError and "alert-triangle" or "folder-code", size = 40, color = snapshot.scanError and "error" or "on_surface_variant" }),
      ui.label({ text = emptyTitle, color = snapshot.scanError and "error" or "on_surface_variant", textAlign = "center", fontWeight = "medium" }),
      ui.label({ text = tr("stacks.configured_dirs", { dirs = dirsStr }), color = "on_surface_variant", fontSize = 11, textAlign = "center" }),
      ui.row({ align = "center", gap = 8 }, {
        ui.button({
          text        = tr("stacks.scan_again"),
          glyph       = "refresh",
          variant     = "primary",
          controlSize = "sm",
          enabled     = not snapshot.scanningStacks and not snapshot.busy,
          onClick     = function() sendCommand("scan_stacks") end,
        }),
        ui.button({
          text        = tr("stacks.configure_dirs"),
          glyph       = "settings",
          variant     = "secondary",
          controlSize = "sm",
          tooltip     = tr("tooltips.configure_dirs"),
          onClick     = openPluginSettings,
        }),
      }),
    }))
    return ui.column({ key = "tab-stacks-empty", flexGrow = 1, gap = 8, justify = "start", align = "stretch" }, emptyChildren)
  end

  if #visible == 0 then
    local emptySearchChildren = { toolbar }
    if scanFeedback then table.insert(emptySearchChildren, scanFeedback) end
    table.insert(emptySearchChildren, ui.column({ align = "center", justify = "center", gap = 12, padding = 32 }, {
      ui.glyph({ name = "search", size = 40, color = "on_surface_variant" }),
      ui.label({ text = tr("stacks.no_search_results", { query = stackSearch }), color = "on_surface_variant", textAlign = "center" }),
      ui.button({
        text        = tr("common.clear_search"),
        glyph       = "x",
        variant     = "ghost",
        controlSize = "sm",
        onClick     = function()
          stackSearch = ""
          render()
        end,
      }),
    }))
    return ui.column({ key = "tab-stacks-search-empty", flexGrow = 1, gap = 8, justify = "start", align = "stretch" }, emptySearchChildren)
  end

  local rows = {}
  for _, s in ipairs(visible) do
    local isThisStackActive = snapshot.activeTask ~= nil
      and (snapshot.activeTask.id == s.path or snapshot.activeTask.name == s.name)

    table.insert(rows, ui.row({
      key     = "stk-" .. s.name,
      fill    = "surface_container",
      radius  = 12,
      padding = 12,
      align   = "center",
      justify = "space_between",
      gap     = 12,
    }, {
      ui.column({ gap = 4, flexGrow = 1 }, {
        ui.row({ align = "center", gap = 8 }, {
          ui.label({ text = s.name, fontWeight = "bold", color = "on_surface", fontSize = 14 }),
          isThisStackActive
            and pill(snapshot.activeTask.stage or tr("stacks.deploying"), "primary/0.2", "primary", tr("stacks.running_operation"))
            or  pill(
                  s.running and tr("stacks.active") or tr("stacks.inactive"),
                  s.running and "primary/0.2" or "surface_container_highest",
                  s.running and "primary"     or "on_surface_variant",
                  s.running and tr("stacks.containers_running") or tr("stacks.containers_stopped")
                ),
        }),
        ui.label({ text = s.path, color = "on_surface_variant", fontSize = 11, maxLines = 1 }),
      }),
      ui.row({ align = "center", gap = 6 }, {
        isThisStackActive
          and ui.button({
                text        = tr("stacks.deploying"),
                glyph       = "loader",
                variant     = "primary",
                controlSize = "sm",
                tooltip     = tr("tooltips.deploying"),
                enabled     = false,
              })
          or  ui.button({
                text        = tr("stacks.up"),
                variant     = "primary",
                controlSize = "sm",
                enabled     = not snapshot.busy,
                tooltip     = busyTooltip or tr("stacks.up_tooltip"),
                onClick     = function() sendCommand("compose_up", { path = s.path, name = s.name }) end,
              }),
        ui.button({
          text        = tr("stacks.down"),
          variant     = "outline",
          controlSize = "sm",
          enabled     = not snapshot.busy and not isThisStackActive,
          tooltip     = busyTooltip or tr("stacks.down_tooltip"),
          onClick     = function() requestDestructiveAction("compose_down", { path = s.path, name = s.name }) end,
        }),
        ui.button({
          text        = tr("stacks.deploy_eject"),
          variant     = "outline",
          controlSize = "sm",
          tooltip     = busyTooltip or tr("stacks.deploy_eject_tooltip"),
          enabled     = not snapshot.busy and not isThisStackActive,
          onClick     = function()
            sendCommand("compose_deploy_eject", { path = s.path, name = s.name })
            currentTab = "containers"
            render()
          end,
        }),
      }),
    }))
  end

  local stackChildren = { toolbar }
  if scanFeedback then table.insert(stackChildren, scanFeedback) end
  table.insert(stackChildren, ui.scroll({ key = "stacks-scroll", flexGrow = 1, gap = 8, align = "stretch" }, rows))

  return ui.column({ key = "tab-stacks", flexGrow = 1, gap = 8, justify = "start", align = "stretch" }, stackChildren)
end

-- ---------------------------------------------------------------------------
-- Sub-view: Containers Tab
-- ---------------------------------------------------------------------------

local function renderContainersTab(snapshot)
  local all      = snapshot.containers or {}
  local daemon   = snapshot.daemon or "docker"
  local isPodman = (daemon == "podman")

  local visible = {}
  local q = containerSearch:lower()
  for _, c in ipairs(all) do
    local match = q == ""
      or c.name:lower():find(q, 1, true)
      or c.image:lower():find(q, 1, true)
      or c.ports:lower():find(q, 1, true)
    if match then table.insert(visible, c) end
  end

  local toolbar = ui.row({ key = "containers-toolbar", align = "center", gap = 8, paddingV = 4, flexGrow = 0 }, {
    ui.input({
      key         = "container_search",
      placeholder = tr("containers.search_placeholder"),
      value       = containerSearch,
      glyph       = "search",
      flexGrow    = 1,
      onChange    = "onContainerSearch",
    }),
    ui.label({ text = tr("containers.count", { count = #all }), color = "on_surface_variant", fontSize = 11 }),
    ui.button({
      text        = tr("stacks.run_image"),
      glyph       = "plus",
      variant     = "primary",
      controlSize = "sm",
      tooltip     = tr("tooltips.run_image"),
      onClick     = function()
        currentTab   = "images"
        imageSubView = "online"
        render()
      end,
    }),
    ui.button({
      text        = snapshot.isScanning and tr("containers.scanning") or tr("containers.scan"),
      glyph       = snapshot.isScanning and "loader" or "refresh",
      variant     = "outline",
      controlSize = "sm",
      enabled     = not snapshot.isScanning and not snapshot.busy,
      tooltip     = snapshot.isScanning and tr("containers.rescan_busy") or tr("containers.rescan"),
      onClick     = function() sendCommand("refresh_containers") end,
    }),
  })

  if #visible == 0 then
    return ui.column({ key = "tab-containers-empty", flexGrow = 1, gap = 8, justify = "start", align = "stretch" }, {
      toolbar,
      ui.column({ align = "center", justify = "center", gap = 12, padding = 32 }, {
        ui.glyph({ name = "box", size = 40, color = "on_surface_variant" }),
        ui.label({ text = tr("containers.empty", { daemon = daemon }), color = "on_surface_variant", textAlign = "center" }),
        ui.button({
          text        = tr("containers.browse_online_cta"),
          glyph       = "world",
          variant     = "primary",
          controlSize = "sm",
          tooltip     = tr("tooltips.browse_online_run"),
          onClick     = function()
            currentTab   = "images"
            imageSubView = "online"
            render()
          end,
        }),
      }),
    })
  end

  local rows = {}
  for _, c in ipairs(visible) do
    local isRunning = c.state == "running"
    local busyTooltip = snapshot.busy and (snapshot.activeTask and snapshot.activeTask.title or tr("tasks.in_progress")) or nil

    local podmanExtras = {}
    if isPodman and c.rootless ~= nil then
      table.insert(podmanExtras, pill(
        c.rootless and tr("containers.rootless") or tr("containers.rootful"),
        c.rootless and "primary/0.15" or "tertiary/0.15",
        c.rootless and "primary"      or "tertiary",
        c.rootless and tr("containers.rootless_tooltip") or tr("containers.rootful_tooltip")
      ))
    end

    local portsList = c.portsList or {}

    local portButtons = {}
    if isRunning and portsList and #portsList > 0 then
      for _, p in ipairs(portsList) do
        table.insert(portButtons, ui.button({
          text        = p.text,
          glyph       = "external-link",
          variant     = "secondary",
          controlSize = "sm",
          tooltip     = tr("containers.open_port_tooltip", { url = p.url }),
          onClick     = function()
            if type(p.url) == "string" and (p.url:match("^https?://localhost:") or p.url:match("^https?://127%.0%.0%.1:")) then
              sendCommand("open_url", { url = p.url })
            end
          end,
        }))
      end
    end

    local portSummary = (c.ports and c.ports ~= "") and `  ·  {c.ports}` or ""

    local nameChildren = {
      ui.label({ text = c.name, fontWeight = "bold", color = "on_surface", fontSize = 13 }),
    }
    if c.stack then
      table.insert(nameChildren, pill(c.stack, "surface_container_highest", "on_surface_variant", `Compose stack: {c.stack}`))
    end
    for _, extra in ipairs(podmanExtras) do
      table.insert(nameChildren, extra)
    end

    local actionButtons = {
      isRunning
        and ui.button({ glyph = "player-stop", variant = "outline",     controlSize = "sm", tooltip = busyTooltip or tr("containers.stop"),    enabled = not snapshot.busy, onClick = function() sendCommand("container_stop",    { id = c.id, name = c.name }) end })
        or  ui.button({ glyph = "player-play", variant = "primary",     controlSize = "sm", tooltip = busyTooltip or tr("containers.start"),   enabled = not snapshot.busy, onClick = function() sendCommand("container_start",   { id = c.id, name = c.name }) end }),
      ui.button({ glyph = "refresh",   variant = "outline",             controlSize = "sm", tooltip = busyTooltip or tr("containers.restart"), enabled = isRunning and not snapshot.busy, onClick = function() sendCommand("container_restart", { id = c.id, name = c.name }) end }),
      ui.button({ glyph = "file-text", variant = "outline",             controlSize = "sm", tooltip = tr("containers.logs"),                  enabled = true,                             onClick = function() sendCommand("container_logs", { id = c.id, name = c.name }) end }),
    }
    if isPodman then
      table.insert(actionButtons, ui.button({ text = tr("pods.generate_systemd"), variant = "ghost", controlSize = "sm", tooltip = busyTooltip or tr("pods.generate_systemd_tooltip"), enabled = not snapshot.busy, onClick = function() sendCommand("podman_generate_systemd", { id = c.id, name = c.name }) end }))
      table.insert(actionButtons, ui.button({ text = tr("pods.generate_kube"),    variant = "ghost", controlSize = "sm", tooltip = busyTooltip or tr("pods.generate_kube_tooltip"),    enabled = not snapshot.busy, onClick = function() sendCommand("podman_generate_kube",    { id = c.id, name = c.name }) end }))
    end
    for _, pb in ipairs(portButtons) do
      table.insert(actionButtons, pb)
    end
    table.insert(actionButtons, ui.spacer({}))
    table.insert(actionButtons, ui.button({ glyph = "trash", variant = "destructive", controlSize = "sm", tooltip = busyTooltip or tr("containers.remove"), enabled = not snapshot.busy, onClick = function()
      requestDestructiveAction("container_remove", { id = c.id, name = c.name })
    end }))

    table.insert(rows, ui.column({
      key     = "cnt-" .. c.id,
      fill    = "surface_container",
      radius  = 12,
      padding = 10,
      gap     = 8,
    }, {
      ui.row({ align = "center", justify = "space_between", gap = 10 }, {
        ui.row({ align = "center", gap = 10, flexGrow = 1 }, {
          statusDot(isRunning and "primary" or "error", isRunning and tr("containers.running_tip") or tr("containers.stopped_tip")),
          ui.column({ gap = 2, flexGrow = 1 }, {
            ui.row({ align = "center", gap = 6 }, nameChildren),
            ui.label({ text = `{c.image}  ·  {c.status}{portSummary}`, color = "on_surface_variant", fontSize = 11, maxLines = 1 }),
          }),
        }),
        ui.row({ align = "center", gap = 6 }, {
          pill(`CPU {c.cpu or "0%"}`, "surface_container_highest", "on_surface_variant", tr("containers.cpu_tip")),
          pill(`RAM {c.ram or "0B"}`, "surface_container_highest", "on_surface_variant", tr("containers.ram_tip")),
        }),
      }),

      ui.row({ align = "center", gap = 4 }, actionButtons),
    }))
  end

  return ui.column({ key = "tab-containers", flexGrow = 1, gap = 6, justify = "start", align = "stretch" }, {
    toolbar,
    ui.scroll({ key = "containers-scroll", flexGrow = 1, gap = 6, align = "stretch" }, rows),
  })
end

-- ---------------------------------------------------------------------------
-- Sub-view: Online Images (Registry Browser)
-- ---------------------------------------------------------------------------

local function renderOnlineImagesView(snapshot)
  local isSearching = snapshot.onlineSearching == true
  local searchErr   = snapshot.onlineSearchError
  local results     = snapshot.onlineSearchResults

  local searchBar = ui.row({ align = "center", gap = 8, paddingV = 4 }, {
    ui.input({
      key         = "online_search_input",
      placeholder = tr("images.online_search_placeholder"),
      value       = onlineSearchInput,
      glyph       = "search",
      flexGrow    = 1,
      onChange    = "onOnlineSearchInputChange",
      onSubmit    = "onOnlineSearchSubmit",
    }),
    ui.button({
      text        = tr("images.online_search_button"),
      glyph       = "search",
      variant     = "primary",
      controlSize = "sm",
      enabled     = not isSearching and not snapshot.busy,
      tooltip     = tr("tooltips.search_dockerhub"),
      onClick     = "onOnlineSearchSubmit",
    }),
  })

  local popularTags = { "nginx", "redis", "postgres", "mysql", "alpine", "node", "python", "ubuntu" }
  local tagButtons = {
    ui.label({ text = tr("images.popular_label"), color = "on_surface_variant", fontSize = 11 }),
  }
  for _, tag in ipairs(popularTags) do
    local tagName = tag
    table.insert(tagButtons, ui.button({
      text        = tagName,
      variant     = "ghost",
      controlSize = "sm",
      tooltip     = `Search registry for "{tagName}"`,
      onClick     = function()
        onlineSearchInput = tagName
        sendCommand("image_search_online", { query = tagName })
        render()
      end,
    }))
  end
  local popularRow = ui.row({ align = "center", gap = 4 }, tagButtons)

  local content
  if isSearching then
    content = ui.column({ align = "center", justify = "center", gap = 10, padding = 36 }, {
      ui.glyph({ name = "loader", size = 32, color = "primary" }),
      ui.label({
        text     = tr("images.searching", { query = snapshot.onlineSearchQuery or onlineSearchInput }),
        color    = "on_surface_variant",
        fontSize = 12,
      }),
    })
  elseif searchErr ~= nil and searchErr ~= "" then
    content = ui.column({ align = "center", justify = "center", gap = 10, padding = 24 }, {
      ui.row({
        fill     = "error/0.15",
        radius   = 10,
        paddingH = 14,
        paddingV = 10,
        align    = "center",
        gap      = 8,
      }, {
        ui.glyph({ name = "alert-triangle", size = 18, color = "error" }),
        ui.label({ text = searchErr, color = "error", fontSize = 12 }),
        ui.button({
          text        = tr("common.retry"),
          glyph       = "refresh",
          variant     = "outline",
          controlSize = "sm",
          onClick     = function()
            sendCommand("image_search_online", { query = snapshot.onlineSearchQuery or onlineSearchInput })
          end,
        }),
      }),
    })
  elseif results == nil then
    content = ui.column({ align = "center", justify = "center", gap = 8, padding = 36 }, {
      ui.glyph({ name = "world", size = 42, color = "on_surface_variant" }),
      ui.label({ text = tr("images.online_intro_title"), fontWeight = "bold", fontSize = 14, color = "on_surface" }),
      ui.label({ text = tr("images.online_intro_subtitle"), color = "on_surface_variant", fontSize = 11, textAlign = "center" }),
    })
  elseif #results == 0 then
    content = ui.column({ align = "center", justify = "center", gap = 8, padding = 36 }, {
      ui.glyph({ name = "search", size = 36, color = "on_surface_variant" }),
      ui.label({
        text  = tr("images.no_online_results", { query = snapshot.onlineSearchQuery or onlineSearchInput }),
        color = "on_surface_variant",
      }),
    })
  else
    local rows = {}
    for _, item in ipairs(results) do
      local it = item
      local badges = {
        ui.label({ text = it.displayName or it.name, fontWeight = "bold", color = "on_surface", fontSize = 13 }),
      }
      if it.official then
        table.insert(badges, pill(tr("images.official_badge"), "primary/0.2", "primary", tr("images.official_tip")))
      end
      table.insert(badges, pill(`★ {it.stars}`, "surface_container_highest", "on_surface_variant", tr("images.stars_count", { count = it.stars })))
      if it.sizeStr and it.sizeStr ~= "" then
        table.insert(badges, pill(it.sizeStr, "secondary_container", "on_secondary_container", `Approximate download size: {it.sizeStr}`))
      end

      local colChildren = {
        ui.row({ align = "center", gap = 6 }, badges),
      }
      if it.name ~= (it.displayName or it.name) then
        table.insert(colChildren, ui.label({
          text     = it.name,
          color    = "on_surface_variant",
          fontSize = 10,
        }))
      end
      table.insert(colChildren, ui.label({
        text     = (it.description and it.description ~= "") and it.description or tr("images.no_desc"),
        color    = "on_surface_variant",
        fontSize = 11,
        maxLines = 2,
      }))

      table.insert(rows, ui.row({
        key     = "onl-" .. it.name,
        fill    = "surface_container",
        radius  = 12,
        padding = 10,
        align   = "center",
        justify = "space_between",
        gap     = 10,
      }, {
        ui.column({ gap = 3, flexGrow = 1 }, colChildren),
        ui.row({ align = "center", gap = 6 }, {
          ui.button({
            text        = tr("images.run"),
            glyph       = "player-play",
            variant     = "primary",
            controlSize = "sm",
            enabled     = not snapshot.busy,
            tooltip     = tr("images.run_tooltip"),
            onClick     = function()
              openLaunchModal(it.name)
            end,
          }),
          ui.button({
            text        = tr("images.pull"),
            glyph       = "download",
            variant     = "outline",
            controlSize = "sm",
            enabled     = not snapshot.busy,
            tooltip     = tr("images.pull_tooltip"),
            onClick     = function()
              sendCommand("image_pull", { image = it.name })
            end,
          }),
        }),
      }))
    end
    content = ui.scroll({ key = "online-scroll", flexGrow = 1, gap = 6 }, rows)
  end

  return ui.column({ key = "online-images-view", flexGrow = 1, gap = 8, justify = "start", align = "stretch" }, {
    searchBar,
    popularRow,
    content,
  })
end

-- ---------------------------------------------------------------------------
-- Sub-view: Launch Container Modal
-- ---------------------------------------------------------------------------

local function renderLaunchModal(imageName, snapshot)
  local foundSize = nil
  if snapshot.onlineSearchResults then
    for _, item in ipairs(snapshot.onlineSearchResults) do
      if item.name == imageName or item.displayName == imageName then
        if item.sizeStr and item.sizeStr ~= "" then
          foundSize = item.sizeStr
          break
        end
      end
    end
  end
  if not foundSize and snapshot.images then
    for _, img in ipairs(snapshot.images) do
      if img.repo == imageName or img.name == imageName or img.id == imageName then
        foundSize = img.size
        break
      end
    end
  end

  local headerTitleRow = {
    ui.glyph({ name = "player-play", size = 20, color = "primary" }),
    ui.label({
      text       = tr("images.launch_modal_title", { image = imageName }),
      fontWeight = "bold",
      fontSize   = 14,
      color      = "on_surface",
    }),
  }
  if foundSize then
    table.insert(headerTitleRow, pill(foundSize, "secondary_container", "on_secondary_container", tr("images.size_tip")))
  end

  return ui.column({
    key      = "modal-launch",
    fill     = "surface_container_high",
    radius   = 14,
    padding  = 16,
    gap      = 12,
  }, {
    ui.row({ align = "center", justify = "space_between" }, {
      ui.row({ align = "center", gap = 8 }, headerTitleRow),
      ui.button({
        glyph       = "close",
        variant     = "ghost",
        controlSize = "sm",
        tooltip     = tr("tooltips.cancel_close"),
        onClick     = function()
          launchModalImage = nil
          render()
        end,
      }),
    }),
    ui.label({
      text     = foundSize
        and `Configure and run a container from "{imageName}" (~{foundSize}). If not downloaded locally, image layers will stream automatically with live download progress.`
        or `Configure and run a container from "{imageName}". If not downloaded locally, image layers will stream automatically with live download progress.`,
      color    = "on_surface_variant",
      fontSize = 11,
    }),
    ui.column({ gap = 4 }, {
      ui.label({ text = tr("images.launch_name_label"), fontSize = 12, fontWeight = "medium", color = "on_surface" }),
      ui.input({
        key         = "launch_name",
        placeholder = tr("images.launch_name_placeholder"),
        value       = launchNameInput,
        onChange    = "onLaunchNameChange",
      }),
    }),
    ui.column({ gap = 4 }, {
      ui.row({ align = "center", justify = "space_between" }, {
        ui.label({ text = tr("images.launch_port_label"), fontSize = 12, fontWeight = "medium", color = "on_surface" }),
        ui.row({ align = "center", gap = 6 }, {
          ui.label({ text = tr("images.publish_all_label"), fontSize = 11, color = "on_surface_variant" }),
          ui.toggle({
            key = "launch_publish_all",
            checked = launchPublishAll == true,
            onChange = "onLaunchPublishAllToggle",
          }),
        }),
      }),
      ui.input({
        key         = "launch_port",
        placeholder = tr("images.launch_port_placeholder"),
        value       = launchPortInput,
        onChange    = "onLaunchPortChange",
      }),
    }),
    ui.column({ gap = 4 }, {
      ui.label({ text = tr("images.launch_env_label"), fontSize = 12, fontWeight = "medium", color = "on_surface" }),
      ui.input({
        key         = "launch_env",
        placeholder = tr("images.launch_env_placeholder"),
        value       = launchEnvInput,
        onChange    = "onLaunchEnvChange",
      }),
    }),
    ui.column({ gap = 4 }, {
      ui.label({ text = tr("images.launch_cmd_label"), fontSize = 12, fontWeight = "medium", color = "on_surface" }),
      ui.input({
        key         = "launch_cmd",
        placeholder = tr("images.launch_cmd_placeholder"),
        value       = launchCommandInput,
        onChange    = "onLaunchCommandChange",
      }),
    }),
    ui.row({ align = "center", justify = "flex_end", gap = 8, paddingV = 4 }, {
      ui.button({
        text        = tr("images.cancel_button"),
        variant     = "outline",
        controlSize = "sm",
        onClick     = function()
          launchModalImage = nil
          render()
        end,
      }),
      ui.button({
        text        = tr("images.launch_button"),
        glyph       = "player-play",
        variant     = "primary",
        controlSize = "sm",
        enabled     = not snapshot.busy,
        onClick     = function()
          local img = launchModalImage
          local name = noctalia.string.trim(launchNameInput)
          local ports = noctalia.string.trim(launchPortInput)
          local env = noctalia.string.trim(launchEnvInput)
          local cmd = noctalia.string.trim(launchCommandInput)
          local isP = (ports:upper() == "-P")
          local publishAll = launchPublishAll or isP
          if isP then
            ports = ""
          end
          launchModalImage = nil
          local payload = {
            image      = img,
            publishAll = publishAll,
          }
          if name ~= "" then payload.name = name end
          if ports ~= "" then payload.ports = ports end
          if env ~= "" then payload.env = env end
          if cmd ~= "" then payload.command = cmd end
          sendCommand("container_run_image", payload)
          currentTab = "containers"
          render()
        end,
      }),
    }),
  })
end

-- ---------------------------------------------------------------------------
-- Sub-view: Images Tab
-- ---------------------------------------------------------------------------

local function renderImagesTab(snapshot)
  local all = snapshot.images or {}
  local busyTooltip = snapshot.busy and (snapshot.activeTask and snapshot.activeTask.title or tr("tasks.in_progress")) or nil

  local modeSelector = ui.row({ key = "images-mode-selector", align = "center", justify = "center", paddingV = 4, flexGrow = 0 }, {
    ui.row({
      fill     = "surface_container",
      radius   = 10,
      padding  = 4,
      align    = "center",
      gap      = 4,
    }, {
      ui.button({
        text        = tr("images.subview_local", { count = tostring(#all) }),
        glyph       = "box",
        variant     = imageSubView == "local" and "primary" or "ghost",
        controlSize = "sm",
        tooltip     = tr("tooltips.view_local_images"),
        onClick     = function()
          imageSubView = "local"
          render()
        end,
      }),
      ui.button({
        text        = tr("images.subview_online"),
        glyph       = "world",
        variant     = imageSubView == "online" and "primary" or "ghost",
        controlSize = "sm",
        tooltip     = tr("tooltips.search_run_images"),
        onClick     = function()
          imageSubView = "online"
          render()
        end,
      }),
    }),
  })

  if imageSubView == "online" then
    return ui.column({ key = "tab-images-online", flexGrow = 1, gap = 8, justify = "start", align = "stretch" }, {
      modeSelector,
      renderOnlineImagesView(snapshot),
    })
  end

  local visible = {}
  local q = imageSearch:lower()
  for _, img in ipairs(all) do
    local match = q == ""
      or (`{img.repository}:{img.tag}`):lower():find(q, 1, true)
    if match then table.insert(visible, img) end
  end

  local headerRow = ui.row({ key = "images-header-row", align = "center", justify = "space_between", gap = 8, paddingV = 4, flexGrow = 0 }, {
    ui.row({ align = "center", gap = 8, flexGrow = 1 }, {
      ui.input({
        key         = "image_search",
        placeholder = tr("images.search_placeholder"),
        value       = imageSearch,
        glyph       = "search",
        flexGrow    = 1,
        onChange    = "onImageSearch",
      }),
      ui.label({ text = tr("images.count", { count = #all }), color = "on_surface_variant", fontSize = 11 }),
    }),
    ui.row({ align = "center", gap = 6 }, {
      ui.button({
        text        = snapshot.isScanning and tr("images.scanning") or tr("images.scan"),
        glyph       = snapshot.isScanning and "loader" or "refresh",
        variant     = "outline",
        controlSize = "sm",
        enabled     = not snapshot.isScanning and not snapshot.busy,
        tooltip     = snapshot.isScanning and tr("images.rescan_busy") or (busyTooltip or tr("images.rescan")),
        onClick     = function() sendCommand("refresh_images") end,
      }),
      ui.button({
        text        = tr("images.prune_unused"),
        glyph       = "trash",
        variant     = "destructive",
        controlSize = "sm",
        enabled     = not snapshot.busy,
        tooltip     = busyTooltip or tr("images.remove_unused_tip"),
        onClick     = function() requestDestructiveAction("images_prune", { name = "all unused images" }) end,
      }),
    }),
  })

  if #visible == 0 then
    return ui.column({ key = "tab-images-empty", flexGrow = 1, gap = 8, justify = "start", align = "stretch" }, {
      modeSelector,
      headerRow,
      ui.column({ align = "center", justify = "center", gap = 12, padding = 32 }, {
        ui.glyph({ name = "photo", size = 40, color = "on_surface_variant" }),
        ui.label({ text = tr("images.empty"), color = "on_surface_variant" }),
        ui.button({
          text        = tr("images.browse_online_cta"),
          glyph       = "world",
          variant     = "primary",
          controlSize = "sm",
          tooltip     = tr("tooltips.browse_run_online"),
          onClick     = function()
            imageSubView = "online"
            render()
          end,
        }),
      }),
    })
  end

  local rows = {}
  for _, img in ipairs(visible) do
    local isUnused = (img.inUseCount or 0) == 0
    local imgKey = "img-" .. ((img.id and img.id ~= "") and img.id or (`{img.repository}:{img.tag}`))
    table.insert(rows, ui.row({
      key     = imgKey,
      fill    = "surface_container",
      radius  = 12,
      padding = 10,
      align   = "center",
      justify = "space_between",
      gap     = 12,
    }, {
      ui.column({ gap = 2, flexGrow = 1 }, {
        ui.row({ align = "center", gap = 8 }, {
          ui.label({ text = `{img.repository}:{img.tag}`, fontWeight = "bold", color = "on_surface", fontSize = 13 }),
          pill(
            isUnused and tr("images.unused") or tr("images.in_use", { count = tostring(img.inUseCount) }),
            isUnused and "error/0.15" or "primary/0.15",
            isUnused and "error"      or "primary",
            isUnused and tr("images.no_users") or tr("images.referenced_by", { count = tostring(img.inUseCount) })
          ),
        }),
        ui.label({ text = `Size: {img.size}  ·  Created: {img.created}`, color = "on_surface_variant", fontSize = 11 }),
      }),
      ui.row({ align = "center", gap = 6 }, {
        ui.button({
          text        = tr("images.run"),
          glyph       = "player-play",
          variant     = "secondary",
          controlSize = "sm",
          tooltip     = `Configure and run container from {img.repository}:{img.tag}`,
          enabled     = not snapshot.busy,
          onClick     = function()
            openLaunchModal(`{img.repository}:{img.tag}`)
          end,
        }),
        ui.button({
          glyph       = "trash",
          variant     = "destructive",
          controlSize = "sm",
          enabled     = isUnused and not snapshot.busy,
          tooltip     = isUnused and (busyTooltip or tr("images.remove")) or tr("images.in_use_tip"),
          onClick     = function()
            requestDestructiveAction("image_remove", { id = img.id, name = `{img.repository}:{img.tag}` })
          end,
        }),
      }),
    }))
  end

  return ui.column({ key = "tab-images", flexGrow = 1, gap = 6, justify = "start", align = "stretch" }, {
    modeSelector,
    headerRow,
    ui.scroll({ key = "images-scroll", flexGrow = 1, gap = 6, align = "stretch" }, rows),
  })
end

-- ---------------------------------------------------------------------------
-- Sub-view: Infrastructure Tab
-- ---------------------------------------------------------------------------

local function renderInfraTab(snapshot)
  local volumes  = snapshot.volumes  or {}
  local networks = snapshot.networks or {}
  local busyTooltip = snapshot.busy and (snapshot.activeTask and snapshot.activeTask.title or tr("tasks.in_progress")) or nil

  local toolbar = ui.row({ key = "infra-toolbar", align = "center", justify = "space_between", paddingV = 4, flexGrow = 0 }, {
    ui.label({ text = tr("infrastructure.count", { volumes = #volumes, networks = #networks }), color = "on_surface_variant", fontSize = 12 }),
    ui.button({
      text        = snapshot.isScanning and tr("infrastructure.scanning") or tr("infrastructure.scan"),
      glyph       = snapshot.isScanning and "loader" or "refresh",
      variant     = "outline",
      controlSize = "sm",
      enabled     = not snapshot.isScanning and not snapshot.busy,
      tooltip     = snapshot.isScanning and tr("infrastructure.rescan_busy") or (busyTooltip or tr("infrastructure.rescan")),
      onClick     = function() sendCommand("refresh_infra") end,
    }),
  })

  local items = {}

  -- Volumes section header
  table.insert(items, ui.row({ key = "infra-vols-hdr", align = "center", justify = "space_between", paddingV = 4 }, {
    ui.row({ align = "center", gap = 8 }, {
      ui.glyph({ name = "database", size = 15, color = "primary" }),
      ui.label({ text = tr("infrastructure.volumes_title"), fontWeight = "bold", color = "on_surface", fontSize = 13 }),
    }),
    pill(`{#volumes}`, "surface_container_highest", "on_surface_variant"),
  }))

  if #volumes == 0 then
    table.insert(items, ui.row({
      key      = "infra-vols-empty",
      fill     = "surface_container_lowest",
      radius   = 8,
      padding  = 12,
      justify  = "center",
      align    = "center",
    }, {
      ui.label({ text = tr("infrastructure.empty_volumes"), color = "on_surface_variant", fontSize = 12 }),
    }))
  else
    for _, v in ipairs(volumes) do
      table.insert(items, ui.row({
        key     = "vol-" .. v.name,
        fill    = "surface_container",
        radius  = 8,
        padding = 8,
        align   = "center",
        justify = "space_between",
        gap     = 8,
      }, {
        ui.column({ gap = 2, flexGrow = 1 }, {
          ui.row({ align = "center", gap = 6 }, {
            ui.label({ text = v.name, fontWeight = "bold", color = "on_surface", fontSize = 12, maxLines = 1 }),
            pill(
              v.inUse and tr("infrastructure.in_use") or tr("infrastructure.orphan"),
              v.inUse and "primary/0.15" or "error/0.15",
              v.inUse and "primary"      or "error",
              v.inUse and tr("infrastructure.volume_mounted") or tr("infrastructure.volume_unattached")
            ),
          }),
          ui.label({ text = `{v.driver} · {v.mountpoint}`, color = "on_surface_variant", fontSize = 10, maxLines = 1 }),
        }),
        (not v.inUse) and ui.button({
          glyph       = "trash",
          variant     = "destructive",
          controlSize = "sm",
          enabled     = not snapshot.busy,
          tooltip     = busyTooltip or tr("infrastructure.delete_unattached_volume"),
          onClick     = function() requestDestructiveAction("volume_remove", { name = v.name }) end,
        }) or ui.button({
          glyph       = "trash",
          variant     = "ghost",
          controlSize = "sm",
          enabled     = false,
          tooltip     = tr("infrastructure.volume_in_use_tooltip"),
        }),
      }))
    end
  end

  -- Spacing separator between volumes and networks
  table.insert(items, ui.row({ key = "infra-sep", paddingV = 4 }, {}))

  -- Networks section header
  table.insert(items, ui.row({ key = "infra-nets-hdr", align = "center", justify = "space_between", paddingV = 4 }, {
    ui.row({ align = "center", gap = 8 }, {
      ui.glyph({ name = "network", size = 15, color = "primary" }),
      ui.label({ text = tr("infrastructure.networks_title"), fontWeight = "bold", color = "on_surface", fontSize = 13 }),
    }),
    pill(`{#networks}`, "surface_container_highest", "on_surface_variant"),
  }))

  if #networks == 0 then
    table.insert(items, ui.row({
      key      = "infra-nets-empty",
      fill     = "surface_container_lowest",
      radius   = 8,
      padding  = 12,
      justify  = "center",
      align    = "center",
    }, {
      ui.label({ text = tr("infrastructure.empty_networks"), color = "on_surface_variant", fontSize = 12 }),
    }))
  else
    for _, n in ipairs(networks) do
      local deleteBtn = nil
      if not n.isSystem then
        if n.isOrphan then
          deleteBtn = ui.button({
            glyph       = "trash",
            variant     = "destructive",
            controlSize = "sm",
            enabled     = not snapshot.busy,
            tooltip     = busyTooltip or tr("infrastructure.delete_unattached_network"),
            onClick     = function() requestDestructiveAction("network_remove", { id = n.id, name = n.name }) end,
          })
        else
          deleteBtn = ui.button({
            glyph       = "trash",
            variant     = "ghost",
            controlSize = "sm",
            enabled     = false,
            tooltip     = tr("infrastructure.network_in_use_tooltip"),
          })
        end
      else
        deleteBtn = ui.button({
          glyph       = "trash",
          variant     = "ghost",
          controlSize = "sm",
          enabled     = false,
          tooltip     = tr("infrastructure.network_system_tooltip"),
        })
      end

      table.insert(items, ui.row({
        key      = "net-" .. (n.id ~= "" and n.id or n.name),
        fill     = "surface_container",
        radius   = 8,
        paddingH = 8,
        paddingV = 8,
        align    = "center",
        justify  = "space_between",
        gap      = 8,
      }, {
        ui.column({ gap = 2, flexGrow = 1 }, {
          ui.row({ align = "center", gap = 6 }, {
            ui.label({ text = n.name, fontWeight = "bold", color = "on_surface", fontSize = 12, maxLines = 1 }),
            pill(
              n.isOrphan and tr("infrastructure.orphan") or tr("infrastructure.in_use"),
              n.isOrphan and "error/0.15" or "primary/0.15",
              n.isOrphan and "error"      or "primary",
              n.isOrphan and tr("infrastructure.network_no_containers") or tr("infrastructure.network_has_containers")
            ),
          }),
          ui.label({ text = `{n.driver} · {n.scope}`, color = "on_surface_variant", fontSize = 10 }),
        }),
        deleteBtn,
      }))
    end
  end

  return ui.column({ key = "tab-infra", flexGrow = 1, gap = 8, justify = "start", align = "stretch" }, {
    toolbar,
    ui.scroll({ key = "infra-scroll", flexGrow = 1, gap = 6, align = "stretch" }, items),
  })
end

-- ---------------------------------------------------------------------------
-- Sub-view: Pods Tab (Podman only)
-- ---------------------------------------------------------------------------

local function renderPodsTab(snapshot)
  local pods = snapshot.pods or {}
  local busyTooltip = snapshot.busy and (snapshot.activeTask and snapshot.activeTask.title or tr("tasks.in_progress")) or nil

  local toolbar = ui.row({ key = "pods-toolbar", align = "center", justify = "space_between", paddingV = 4, flexGrow = 0 }, {
    ui.label({ text = tr("pods.count", { count = #pods }), color = "on_surface_variant", fontSize = 12 }),
    ui.button({
      text        = snapshot.isScanning and tr("pods.scanning") or tr("pods.scan"),
      glyph       = snapshot.isScanning and "loader" or "refresh",
      variant     = "outline",
      controlSize = "sm",
      enabled     = not snapshot.isScanning and not snapshot.busy,
      tooltip     = snapshot.isScanning and tr("pods.rescan_busy") or (busyTooltip or tr("pods.rescan")),
      onClick     = function() sendCommand("refresh_pods") end,
    }),
  })

  if #pods == 0 then
    return ui.column({ key = "tab-pods-empty", flexGrow = 1, gap = 8, justify = "start", align = "stretch" }, {
      toolbar,
      ui.column({ align = "center", justify = "center", gap = 12, padding = 32 }, {
        ui.glyph({ name = "box-multiple", size = 40, color = "on_surface_variant" }),
        ui.label({ text = tr("pods.empty"), color = "on_surface_variant", textAlign = "center" }),
      }),
    })
  end

  local rows = {}
  for _, p in ipairs(pods) do
    local isRunning = p.status == "running"
    table.insert(rows, ui.row({
      key     = "pod-" .. p.id,
      fill    = "surface_container",
      radius  = 12,
      padding = 10,
      align   = "center",
      justify = "space_between",
      gap     = 12,
    }, {
      ui.row({ align = "center", gap = 10, flexGrow = 1 }, {
        statusDot(isRunning and "primary" or "error", isRunning and tr("pods.running_tip") or tr("pods.stopped_tip")),
        ui.column({ gap = 2, flexGrow = 1 }, {
          ui.row({ align = "center", gap = 6 }, {
            ui.label({ text = p.name, fontWeight = "bold", color = "on_surface", fontSize = 13 }),
            pill(
              isRunning and tr("pods.running") or tr("pods.exited"),
              isRunning and "primary/0.2" or "surface_container_highest",
              isRunning and "primary" or "on_surface_variant",
              isRunning and tr("pods.active_tip") or tr("pods.exited_tip")
            ),
          }),
          ui.label({ text = tr("pods.containers", { count = tostring(p.containerCount) }), color = "on_surface_variant", fontSize = 11 }),
        }),
      }),
      ui.row({ align = "center", gap = 4 }, {
        isRunning
          and ui.button({ text = tr("pods.stop"),              variant = "outline",     controlSize = "sm", enabled = not snapshot.busy, tooltip = busyTooltip or tr("pods.stop"),    onClick = function() sendCommand("pod_stop",  { id = p.id, name = p.name }) end })
          or  ui.button({ text = tr("pods.start"),             variant = "primary",     controlSize = "sm", enabled = not snapshot.busy, tooltip = busyTooltip or tr("pods.start"),   onClick = function() sendCommand("pod_start", { id = p.id, name = p.name }) end }),
        ui.button({ text = tr("pods.generate_systemd"), glyph = "file-code", variant = "ghost", controlSize = "sm", tooltip = busyTooltip or tr("pods.generate_systemd_tooltip"), enabled = not snapshot.busy, onClick = function() sendCommand("podman_generate_systemd", { id = p.id, name = p.name }) end }),
        ui.button({ text = tr("pods.generate_kube"),    glyph = "cloud",     variant = "ghost", controlSize = "sm", tooltip = busyTooltip or tr("pods.generate_kube_tooltip"),    enabled = not snapshot.busy, onClick = function() sendCommand("podman_generate_kube",    { id = p.id, name = p.name }) end }),
        ui.button({ glyph = "trash",                             variant = "destructive", controlSize = "sm", tooltip = busyTooltip or tr("pods.remove"), enabled = not snapshot.busy, onClick = function() requestDestructiveAction("pod_remove", { id = p.id, name = p.name }) end }),
      }),
    }))
  end

  return ui.column({ key = "tab-pods", flexGrow = 1, gap = 8, justify = "start", align = "stretch" }, {
    toolbar,
    ui.scroll({ key = "pods-scroll", flexGrow = 1, gap = 8, align = "stretch" }, rows),
  })
end

-- ---------------------------------------------------------------------------
-- Master Render Routine
-- ---------------------------------------------------------------------------

-- Optional Dwork workspace browser. The standalone plugin owns its CLI,
-- operation state, confirmation protocol and all lifecycle policy.
local workspaceIpc = (function()
--!nonstrict
-- Reference client for other Noctalia plugins. No Python or Dwork invocation.
-- Call request(method, params, cb); drive tick() from your existing update().
-- Callbacks receive (result, error), where error is {code, message} or nil.
local client = {}
local pending = {}
local outstanding = 0
local limit = 8
local timeoutMs = 35000
local function errorValue(code, message) return {code=code,message=message} end
local function settle(id, result, err)
  local job = pending[id]
  if not job then return end
  pending[id] = nil
  outstanding = outstanding - 1
  job.callback(result, err)
end

function client.request(method, params, callback)
  local runtime = noctalia.getenv("XDG_RUNTIME_DIR")
  if type(runtime)~="string" or runtime:sub(1,1)~="/" then callback(nil,errorValue("runtime_unavailable","XDG_RUNTIME_DIR unavailable")); return false end
  if outstanding>=limit then callback(nil,errorValue("busy","Too many pending requests")); return false end
  outstanding = outstanding+1
  -- procfs reports size zero; use cat to read its kernel-generated UUID.
  local accepted = noctalia.runAsync({"cat", "/proc/sys/kernel/random/uuid"},function(res)
    local raw = res and res.exitCode == 0 and res.stdout
    local id = type(raw)=="string" and raw:gsub("[%s%-]","") or ""
    if #id~=32 or not id:match("^[a-f0-9]+$") or pending[id] then
      outstanding=outstanding-1; callback(nil,errorValue("request_id","Could not generate request ID")); return
    end
    local payload = noctalia.json.encode({version=1,id=id,method=method,params=params or {}})
    if type(payload)~="string" then outstanding=outstanding-1; callback(nil,errorValue("invalid_request","Could not encode request")); return end
    pending[id]={callback=callback,path=runtime.."/hayyaun-dwork-ipc-v1/"..id..".json",deadline=noctalia.nowMs()+timeoutMs,dispatched=false,reading=false}
    local launched = noctalia.runAsync({"noctalia","msg","plugin","hayyaun/dwork:service","all","v1",payload},function(res)
      local job=pending[id]; if not job then return end
      if not res or res.exitCode~=0 then settle(id,nil,errorValue("unavailable","Dwork plugin is not available")); return end
      job.dispatched=true
      client.tick()
    end,5000)
    if not launched then settle(id,nil,errorValue("busy","Could not dispatch Dwork request")) end
  end,5000)
  if not accepted then outstanding=outstanding-1; callback(nil,errorValue("busy","Could not read request ID")); return false end
  return true
end

function client.tick()
  local now=noctalia.nowMs()
  -- Iterate over a stable key list: a callback can queue another request.
  local keys={}
  for id in pairs(pending) do table.insert(keys,id) end
  for _,id in ipairs(keys) do
    local job=pending[id]
    if job then
      if now>=job.deadline then settle(id,nil,errorValue("timeout","Dwork response timed out; inspect status before retrying mutations"))
      elseif job.dispatched and not job.reading and noctalia.fileExists(job.path) then
        job.reading=true
        local accepted=noctalia.readFileAsync(job.path,function(raw,_err)
          local current=pending[id]; if not current then return end
          local ok, response=pcall(noctalia.json.decode,raw or "")
          if not ok or type(response)~="table" or response.version~=1 or response.id~=id or type(response.ok)~="boolean" then
            settle(id,nil,errorValue("invalid_response","Invalid Dwork IPC response")); return
          end
          noctalia.removeFile(current.path)
          if response.ok then settle(id,response.result,nil) else settle(id,nil,response.error or errorValue("operation_failed","Dwork request failed")) end
        end)
        if not accepted then job.reading=false end
      end
    end
  end
end
function client.busy() return outstanding > 0 end
return client
end)()
-- Noctalia panels require explicit tick opt-in; setUpdateInterval alone is
-- not a panel timer. Poll at most 8 Hz while a request is outstanding only.
local workspaceIpcTicking = false
local workspaceIpcLastTick = 0
local function syncIpcTicks()
  local enabled = workspacePanelOpen and workspaceIpc.busy()
  if enabled ~= workspaceIpcTicking then
    workspaceIpcTicking = enabled
    panel.setWantsSecondTicks(enabled)
    panel.setNeedsFrameTick(enabled)
  end
end

local function ipcRequest(method, params, callback)
  local accepted = workspaceIpc.request(method, params, function(result, err)
    callback(result, err)
    syncIpcTicks()
  end)
  syncIpcTicks()
  return accepted
end

function onFrameTick()
  if not workspaceIpcTicking then return end
  local now = noctalia.nowMs()
  if now - workspaceIpcLastTick >= 125 then
    workspaceIpcLastTick = now
    workspaceIpc.tick()
    syncIpcTicks()
  end
end

local function ipcError(err, fallback)
  if type(err) == "table" then
    if err.code == "disabled" then return tr("workspaces.ipc_disabled") end
    if err.code == "unavailable" then return tr("workspaces.ipc_missing") end
    if err.code == "timeout" then return tr("workspaces.ipc_timeout") end
    if type(err.message) == "string" then return err.message end
  end
  return tr(fallback)
end

local function validCount(value)
  return type(value) == "number" and value >= 0 and value % 1 == 0
end

local function validateWorkspaceSnapshot(doc)
  if type(doc) ~= "table" or doc.schema_version ~= 1 or doc.scope ~= "registered"
    or type(doc.workspaces) ~= "table" or type(doc.docker) ~= "table" then return false end
  for _, w in ipairs(doc.workspaces) do
    if type(w) ~= "table" or type(w.name) ~= "string" or type(w.path) ~= "string"
      or type(w.status) ~= "string" or type(w.directory_available) ~= "boolean"
      or type(w.temporary_locked) ~= "boolean" or type(w.members) ~= "table"
      or type(w.tasks) ~= "table" or not validCount(w.tasks.running)
      or not validCount(w.tasks.unresolved) then return false end
    if type(w.containers) == "table" and (not validCount(w.containers.running)
      or not validCount(w.containers.total) or w.containers.running > w.containers.total) then return false end
    if w.host_services ~= nil then
      if type(w.host_services) ~= "table" then return false end
      for _, host in ipairs(w.host_services) do
        if type(host) ~= "table" or type(host.name) ~= "string" or type(host.unit) ~= "string"
          or type(host.driver) ~= "string" or type(host.state) ~= "string" then return false end
      end
    end
    for _, member in ipairs(w.members) do
      if type(member) ~= "table" or type(member.project) ~= "string"
        or type(member.protected) ~= "boolean" or type(member.locked) ~= "boolean"
        or type(member.kept) ~= "boolean" then return false end
    end
  end
  return true
end

-- Capability discovery is read-only and works even when external IPC is off.
local function probeDwork(ready, unavailable)
  if getSnapshot().daemon == "podman" then unavailable(tr("workspaces.docker_only")); return end
  ipcRequest("capabilities", {}, function(doc, err)
    if getSnapshot().daemon == "podman" then unavailable(tr("workspaces.docker_only"))
    elseif err then unavailable(ipcError(err, "workspaces.ipc_missing"))
    elseif type(doc) ~= "table" or doc.plugin ~= "hayyaun/dwork" or doc.version ~= 1
        or type(doc.methods) ~= "table" or type(doc.actions) ~= "table" then unavailable(tr("workspaces.ipc_incompatible"))
    elseif doc.external_enabled ~= true then unavailable(tr("workspaces.ipc_disabled"))
    elseif doc.available ~= true then unavailable(tr("workspaces.minimum_version"))
    else
      local methods, actions = {}, {}
      for _, m in ipairs(doc.methods) do methods[m] = true end
      for _, a in ipairs(doc.actions) do actions[a] = true end
      for _, m in ipairs({"workspaces.list","workspaces.scan","workspaces.add","operation.start","operation.status","operation.answer"}) do
        if not methods[m] then unavailable(tr("workspaces.ipc_incompatible")); return end
      end
      for _, a in ipairs({"start","switch","stop","lock","unlock"}) do
        if not actions[a] then unavailable(tr("workspaces.ipc_incompatible")); return end
      end
      ready()
    end
  end)
end

local function sameWorkspace(a, b)
  if a.name ~= b.name or a.path ~= b.path or a.status ~= b.status then return false end
  local ta, tb = a.target, b.target
  if type(ta) ~= type(tb) then return false end
  if type(ta) == "table" and (ta.context ~= tb.context or ta.daemon ~= tb.daemon) then return false end
  local ca, cb = a.containers, b.containers
  if type(ca) ~= type(cb) then return false end
  if type(ca) == "table" and (ca.running ~= cb.running or ca.total ~= cb.total) then return false end
  if #a.members ~= #b.members then return false end
  for i, member in ipairs(a.members) do
    local other = b.members[i]
    if member.project ~= other.project or member.directory ~= other.directory or member.enabled ~= other.enabled then return false end
    if type(member.services) ~= type(other.services) then return false end
    if type(member.services) == "table" then
      if #member.services ~= #other.services then return false end
      for j, service in ipairs(member.services) do if service ~= other.services[j] then return false end end
    end
  end
  return true
end

local function cacheWorkspaces()
  noctalia.state.set(KEY_WORKSPACE_CACHE, {schema_version=1, scope="registered", workspaces=workspaceRows, docker=workspaceDocker})
end

local function restoreWorkspaceCache()
  if #workspaceRows > 0 then return end
  local cache = noctalia.state.get(KEY_WORKSPACE_CACHE)
  if validateWorkspaceSnapshot(cache) then workspaceRows = cache.workspaces; workspaceDocker = cache.docker end
end

local function refreshWorkspaceMetrics(generation)
  local needed = false
  for _, row in ipairs(workspaceRows) do
    if type(row.containers) == "table" and row.containers.running > 0 then needed = true; break end
  end
  if not needed then workspaceMetricLoading = false; return end
  workspaceMetricLoading = true
  ipcRequest("workspaces.list", {metrics=true}, function(doc, err)
    if generation ~= workspaceGeneration then return end
    if getSnapshot().daemon == "podman" then render(); return end
    workspaceMetricLoading = false
    if not err and validateWorkspaceSnapshot(doc) then
      for _, row in ipairs(workspaceRows) do
        row.container_metrics = nil
        for _, observed in ipairs(doc.workspaces) do
          if sameWorkspace(row, observed) then row.container_metrics = observed.container_metrics; break end
        end
      end
      cacheWorkspaces()
    else
      workspaceMetricError = true
      for _, row in ipairs(workspaceRows) do row.container_metrics = nil end
      cacheWorkspaces()
    end
    render()
  end)
end

local function refreshWorkspaces(force)
  if workspaceLoading or (workspaceMetricLoading and force ~= true) then return end
  restoreWorkspaceCache()
  workspaceGeneration += 1
  local generation = workspaceGeneration
  workspaceError = nil
  workspaceCompatible = false
  workspaceOperationUnknown = true
  workspaceMetricError = false
  workspaceMetricLoading = false
  workspaceLoading = true
  local function unavailable(reason)
    if generation ~= workspaceGeneration then return end
    workspaceLoading = false
    workspaceCompatible = false
    workspaceRows, workspaceDocker = {}, nil
    workspaceError = reason
    -- Preserve the upstream default for people who have not opted into Dwork.
    if workspaceDefaultOpen and currentTab == "workspaces" and not workspaceScan then currentTab = "stacks" end
    render()
  end
  probeDwork(function()
    if generation ~= workspaceGeneration then return end
    if workspacePanelOpen and not workspaceSample then pollWorkspaceNative() end
    -- Keep cached rows visible while retrieving the cheap inventory. No native
    -- action is enabled until version and status have both been validated.
    ipcRequest("workspaces.list", {metrics=false}, function(doc, err)
      if generation ~= workspaceGeneration then return end
      if getSnapshot().daemon == "podman" then render(); return end
      workspaceLoading = false
      if err then workspaceError = ipcError(err, "workspaces.command_failed")
      elseif not validateWorkspaceSnapshot(doc) then workspaceError = tr("workspaces.invalid_response")
      else
        for _, row in ipairs(doc.workspaces) do
          for _, old in ipairs(workspaceRows) do
            if sameWorkspace(row, old) then row.container_metrics = old.container_metrics; break end
          end
        end
        workspaceCompatible = true
        workspaceDefaultOpen = false
        workspaceRows = doc.workspaces
        workspaceDocker = doc.docker
        cacheWorkspaces()
        refreshWorkspaceMetrics(generation)
      end
      render()
    end)
    render()
  end, unavailable)
  render()
end

-- All actions operate on one explicitly selected current registration.
-- The plan shown here is a dry run. The real CLI recomputes policy and prompts
-- on the live plan; no "yes" is injected by the plugin.
local workspaceActions = { up = true, switch = true, down = true, lock = true, unlock = true }
local function beginWorkspaceOperation(action, name)
  if workspaceSample or not workspaceCompatible or workspaceLoading or workspaceError or workspaceNativeStarting or workspaceNativePolling or workspaceOperationUnknown
      or getSnapshot().daemon == "podman"
      or (workspaceNative and workspaceNative.running) or getSnapshot().busy or not workspaceActions[action]
      or type(name) ~= "string" or name == "" or name:sub(1,1) == "-" then return end
  local selected = nil
  for _, row in ipairs(workspaceRows) do if row.name == name then selected = row; break end end
  if not selected then return end
  if (action == "up" or action == "switch") and (not selected.directory_available
      or selected.status == "different_target" or selected.status == "docker_unavailable") then return end
  -- Dwork builds the current plan under its registry lock and presents the
  -- actual native confirmation. No redundant stale plan or automatic answer.
  startWorkspaceNative(action, name)
end

-- A single shared operation belongs to the standalone Dwork plugin.
-- Never retry a mutation automatically, even if its IPC reply is lost.
local ipcActions = {up="start", switch="switch", down="stop", lock="lock", unlock="unlock"}
local uiActions = {start="up", switch="switch", stop="down", lock="lock", unlock="unlock"}
local function validOperation(state)
  if type(state) ~= "table" or type(state.running) ~= "boolean" then return false end
  if state.id == nil then return not state.running and state.error == nil and state.exit_code == nil end
  if type(state.id) ~= "string" or type(state.name) ~= "string" or not uiActions[state.action] then return false end
  if state.output ~= nil and type(state.output) ~= "string" then return false end
  if state.error ~= nil and type(state.error) ~= "string" then return false end
  if state.prompt ~= nil and (type(state.prompt) ~= "table" or type(state.prompt.id) ~= "string"
    or type(state.prompt.prompt) ~= "string" or type(state.prompt.pending) ~= "boolean") then return false end
  return state.running or type(state.exit_code) == "number"
end

local function localOperation(state)
  state.action = uiActions[state.action]
  if state.prompt and not state.prompt.pending then state.prompt = nil end
  if state.prompt and workspacePromptAnswering == state.prompt.id then state.prompt.responding = true end
  return state
end

pollWorkspaceNative = function(delayed)
  if workspaceNativePolling or not workspacePanelOpen or workspaceSample or getSnapshot().daemon == "podman" then return end
  workspaceNativePolling = true
  ipcRequest("operation.status", {wait=delayed == true}, function(state, err)
    workspaceNativePolling = false
    if not workspacePanelOpen or workspaceSample or getSnapshot().daemon == "podman" then return end
    if err or not validOperation(state) then
      workspaceOperationUnknown = true
      workspaceNotice = ipcError(err, "workspaces.runner_unavailable")
      if workspaceNative and workspaceNative.running then
        workspaceNative.running = false
        workspaceNative.exit_code = nil
        workspaceNative.error = tr("workspaces.op_unknown")
        workspaceNative.prompt = nil
      end
      render()
      return
    end
    workspaceOperationUnknown = false
    if workspaceNotice == tr("workspaces.ipc_timeout") or workspaceNotice == tr("workspaces.runner_unavailable") then workspaceNotice = nil end
    local wasRunning = workspaceNative and workspaceNative.running
    if state.running or (workspaceNative and workspaceNative.id == state.id and state.id ~= nil) then
      workspaceNative = localOperation(state)
      if not state.prompt or state.prompt.id ~= workspacePromptAnswering then workspacePromptAnswering = nil end
    elseif wasRunning then
      workspaceNative.running = false
      workspaceNative.exit_code = nil
      workspaceNative.error = tr("workspaces.op_unknown")
      workspaceNative.prompt = nil
    end
    render()
    if not state.running and wasRunning then
      refreshWorkspaces(true)
      if not PREVIEW_ONLY then sendCommand("refresh") end
    end
    if state.running then pollWorkspaceNative(true) end
  end)
end

startWorkspaceNative = function(action, name)
  if workspaceSample or not workspaceCompatible or workspaceOperationUnknown or getSnapshot().daemon == "podman"
      or workspaceNativeStarting or workspaceNativePolling or (workspaceNative and workspaceNative.running)
      or getSnapshot().busy or not ipcActions[action] then return end
  workspaceNativeStarting = true
  workspacePanelOpen = true
  workspaceNotice = nil
  ipcRequest("operation.start", {action=ipcActions[action],workspace=name,confirmed=true}, function(state, err)
    workspaceNativeStarting = false
    if err or not validOperation(state) or not state.id then
      workspaceOperationUnknown = true
      workspaceNotice = ipcError(err, "workspaces.runner_unavailable")
      -- Query status to recover a possibly accepted operation, never resend Start.
      pollWorkspaceNative()
      render(); return
    end
    workspaceNative = localOperation(state)
    render()
    if state.running then pollWorkspaceNative() else refreshWorkspaces(true) end
  end)
  render()
end

local function answerWorkspacePrompt(approve)
  local state = workspaceNative
  local prompt = state and state.prompt
  if not state or not state.running or type(prompt) ~= "table" or prompt.responding or workspacePromptAnswering then return end
  workspacePromptAnswering = prompt.id
  prompt.responding = true
  render()
  ipcRequest("operation.answer", {operation_id=state.id,prompt_id=prompt.id,approve=approve == true}, function(result, err)
    if err or type(result) ~= "table" or result.answered ~= true then
      workspaceNotice = ipcError(err, "workspaces.stale_prompt")
    end
    workspacePromptAnswering = nil
    if workspaceNative and workspaceNative.prompt and workspaceNative.prompt.id == prompt.id then workspaceNative.prompt.responding = false end
    pollWorkspaceNative()
    render()
  end)
end

local function renderNativeOperation()
  local state = workspaceNative or {running = true, name = "", action = "up", output = ""}
  local heading = tr("workspaces.action_" .. (state.action or "up")) .. " — " .. (state.name or "")
  local cancelled = type(state.output) == "string" and state.output:find("Cancelled; nothing changed.", 1, true) ~= nil
  local statusText = state.running and tr("workspaces.working") or (state.exit_code == nil and tr("workspaces.unknown") or (cancelled and tr("workspaces.cancelled") or (state.exit_code == 0 and tr("workspaces.finished") or tr("workspaces.exit_code", {code = state.exit_code or "?"}))))
  local failure = nil
  if not state.running and state.exit_code ~= 0 then
    failure = state.error or (state.output or ""):match("dwork: ([^\n]+)%s*$")
  end
  local children = {
    ui.row({align = "center", justify = "space_between", gap = 8}, {
      ui.label({text = heading, fontSize = 17, fontWeight = "bold", color = "on_surface", flexGrow = 1}),
      pill(statusText, failure and "error/0.18" or "primary/0.18", failure and "error" or "primary"),
    }),
    ui.scroll({key = "workspace-operation-log", flexGrow = 1, align = "stretch"}, {
      ui.column({fill = "surface_container", radius = 8, padding = 12, align = "stretch"}, {
        ui.label({text = state.output ~= "" and (state.output or "") or tr("workspaces.planning"), color = "on_surface", fontFamily = "monospace", fontSize = 11}),
      }),
    }),
  }
  if failure then table.insert(children, 2, ui.label({text = failure, color = "error", fontSize = 12, maxLines = 4})) end
  if state.running and workspaceNotice then table.insert(children, ui.label({text = workspaceNotice, color = "primary", fontSize = 11})) end
  if state.running and state.prompt then
    local prompt = state.prompt
    table.insert(children, ui.column({fill = "surface_container_high", radius = 10, padding = 10, gap = 8, align = "stretch"}, {
      ui.label({text = prompt.prompt, color = "on_surface", fontSize = 13, fontWeight = "bold", maxLines = 5}),
      ui.row({align = "center", justify = "end", gap = 8}, {
        ui.button({text = tr("common.cancel"), variant = "ghost", enabled = not prompt.responding, onClick = function() answerWorkspacePrompt(false) end}),
        ui.button({text = tr("workspaces.confirm_action"), variant = "primary", enabled = not prompt.responding, onClick = function() answerWorkspacePrompt(true) end}),
      }),
    }))
  elseif state.running then
    table.insert(children, ui.label({text = tr("workspaces.waiting_progress"), color = "on_surface_variant", fontSize = 11}))
  else
    table.insert(children, ui.row({align = "center", justify = "end"}, {
      ui.button({text = tr("workspaces.back_to_list"), variant = "primary", onClick = function() workspaceNative = nil; workspaceScan = nil; workspaceNotice = nil; render(); refreshWorkspaces(true) end}),
    }))
  end
  return ui.column({key = "workspace-native", flexGrow = 1, gap = 10, align = "stretch"}, children)
end

-- Scan is a read-only candidate list. Only a deliberate Add for one candidate
-- invokes registration; ordinary `dwork scan` is never run behind the preview.
local function scanCandidates()
  if not workspaceScan or workspaceScan.loading or workspaceScan.adding then return end
  local root = workspaceScan.root
  if type(root) ~= "string" then return end
  local roots = {}
  if root ~= "" then table.insert(roots, root)
  else
    local configured = noctalia.getConfig("compose_scan_dirs")
    if type(configured) == "table" then
      for _, path in ipairs(configured) do if type(path) == "string" and path ~= "" then table.insert(roots,path) end end
    end
    if #roots == 0 then table.insert(roots,"~/projects") end
  end
  if #roots > 8 then workspaceScan.error = tr("workspaces.scan_roots_limit"); render(); return end
  workspaceScanGeneration += 1
  local generation = workspaceScanGeneration
  workspaceScan.loading = true; workspaceScan.rows = {}; workspaceScan.error = nil
  probeDwork(function()
    if generation ~= workspaceScanGeneration or not workspaceScan then return end
    ipcRequest("workspaces.scan", {roots=roots}, function(doc, err)
      if generation ~= workspaceScanGeneration or not workspaceScan then return end
      workspaceScan.loading = false
      if err or type(doc) ~= "table" or doc.schema_version ~= 1 or type(doc.candidates) ~= "table" then
        workspaceScan.error = ipcError(err, "workspaces.scan_failed")
      else
        local valid = true
        for _, candidate in ipairs(doc.candidates) do
          if type(candidate) ~= "table" or type(candidate.path) ~= "string" or candidate.path:sub(1,1) ~= "/"
              or (candidate.kind ~= "configured" and candidate.kind ~= "compose") then valid = false; break end
        end
        if not valid then workspaceScan.error = tr("workspaces.scan_failed"); render(); return end
        workspaceScan.rows = doc.candidates
        if type(doc.errors) == "table" and #doc.errors > 0 then workspaceScan.error = tr("workspaces.scan_partial") end
      end
      render()
    end)
    render()
  end, function(reason)
    if generation ~= workspaceScanGeneration or not workspaceScan then return end
    workspaceScan.loading = false; workspaceScan.error = reason; render()
  end)
  render()
end

local function addScanCandidate(path)
  local scan = workspaceScan
  if not scan or scan.loading or scan.adding or workspaceSample or getSnapshot().daemon == "podman" or workspaceNativeStarting or workspaceNativePolling or workspaceOperationUnknown or not workspaceCompatible
      or (workspaceNative and workspaceNative.running) or getSnapshot().busy then return end
  local found = false
  for _, candidate in ipairs(scan.rows) do if candidate.path == path then found = true; break end end
  if not found then return end
  scan.adding = path
  scan.error = nil
  local generation = workspaceScanGeneration
  ipcRequest("workspaces.add", {path=path,confirmed=true}, function(doc, err)
    if generation ~= workspaceScanGeneration or workspaceScan ~= scan then return end
    scan.adding = nil
    if not err and type(doc) == "table" and doc.registered == true then
      local remaining = {}
      for _, row in ipairs(scan.rows) do if row.path ~= path then table.insert(remaining, row) end end
      scan.rows = remaining
      if #remaining == 0 then
        -- The last successful Add completes this scan. Return to the live list
        -- and clear any old search so the newly registered workspace is visible.
        workspaceScan = nil
        workspaceScanGeneration = workspaceScanGeneration + 1
        workspaceSearch = ""
        workspaceNotice = tr("workspaces.added")
      else
        -- Keep the scan open when more candidates can still be selected.
        scan.notice = tr("workspaces.added")
      end
      refreshWorkspaces(true)
    else
      scan.error = ipcError(err, "workspaces.add_failed")
      if type(err) == "table" and err.code == "timeout" then scan.rows = {}; refreshWorkspaces(true) end
    end
    render()
  end)
  render()
end

function onWorkspaceScanRoot(value)
  if workspaceScan and not workspaceScan.loading and not workspaceScan.adding then workspaceScan.root = value or ""; render() end
end

local function renderWorkspaceScan()
  local scan = workspaceScan
  local cards = {}
  for i, candidate in ipairs(scan.rows) do
    if type(candidate) == "table" and type(candidate.path) == "string" and (candidate.kind == "configured" or candidate.kind == "compose") then
      local path = candidate.path
      table.insert(cards, ui.row({key = "candidate-" .. i, fill = "surface_container", radius = 10, padding = 10, gap = 8, align = "center"}, {
        ui.column({flexGrow = 1, gap = 2}, {
          ui.label({text = path:match("[^/]+$") or path, fontWeight = "bold", fontSize = 13, color = "on_surface"}),
          ui.label({text = path, maxLines = 1, color = "on_surface_variant", fontSize = 11}),
        }),
        pill(candidate.kind == "configured" and "dwork.yml" or "Compose", "surface_container_highest", "on_surface_variant"),
        ui.button({text = scan.adding == path and tr("workspaces.adding") or tr("workspaces.add"), variant = "outline", controlSize = "sm", enabled = not scan.adding and not scan.loading and workspaceCompatible and not workspaceNativePolling and not workspaceOperationUnknown and not workspaceNativeStarting and not (workspaceNative and workspaceNative.running), onClick = function() addScanCandidate(path) end}),
      }))
    end
  end
  local children = {
    ui.row({gap = 8, align = "center"}, {
      ui.input({key = "workspace-scan-root", value = scan.root, placeholder = tr("workspaces.scan_root"), flexGrow = 1, enabled = not scan.loading and not scan.adding, onChange = "onWorkspaceScanRoot"}),
      ui.button({text = tr("workspaces.scan"), glyph = "refresh", variant = "primary", enabled = not scan.loading and not scan.adding, onClick = scanCandidates}),
      ui.button({text = tr("common.cancel"), variant = "ghost", onClick = function() workspaceScanGeneration += 1; workspaceScan = nil; render() end}),
    }),
    ui.label({text = tr("workspaces.scan_hint"), color = "on_surface_variant", fontSize = 12, maxLines = 2}),
  }
  if scan.error then table.insert(children, ui.label({text = scan.error, color = "primary", fontSize = 11})) end
  if scan.notice then table.insert(children, ui.label({text = scan.notice, color = "primary", fontSize = 11})) end
  if scan.loading then table.insert(children, ui.label({text = tr("workspaces.scanning"), color = "on_surface_variant"}))
  elseif #cards > 0 then table.insert(children, ui.scroll({key = "scan-candidates", flexGrow = 1, gap = 6, align = "stretch"}, cards))
  else table.insert(children, ui.label({text = tr("workspaces.no_candidates"), color = "on_surface_variant"})) end
  return ui.column({key = "workspace-scan", align = "stretch", flexGrow = 1, gap = 10}, children)
end

-- Synthetic examples are clearly labeled and never written to Dwork's registry.
local function sampleWorkspaces()
  local function row(name, status, counts, running, unresolved, locks, available)
    local members = {}
    for i, protected in ipairs(locks) do
      table.insert(members, { project = name .. "-" .. i, locked = protected,
        protected = protected, kept = false })
    end
    return { name = name, path = "~/example/" .. name, status = status,
      directory_available = available, temporary_locked = false, members = members,
      containers = counts, tasks = { running = running, unresolved = unresolved } }
  end
  local frontend = row("frontend", "containers", { running = 3, total = 3 }, 0, 0, {false}, true)
  frontend.host_services = {{name="api", driver="systemd-user", unit="sample-api.service", state="active"}, {name="web", driver="systemd-user", unit="sample-web.service", state="active"}}
  return {
    frontend,
    row("backend", "containers", { running = 0, total = 4 }, 0, 0, {false}, true),
    row("shared-infra", "containers", { running = 2, total = 2 }, 0, 0, {true,false}, true),
    row("design-tools", "host_only", nil, 1, 0, {false}, true),
    row("remote-dev", "different_target", nil, 0, 1, {false}, true),
    row("archived-project", "directory_unavailable", nil, 0, 0, {}, false),
  }
end

local function hostServiceCounts(w)
  local running, total, unavailable = 0, 0, 0
  local rows = {}
  for _, host in ipairs(w.host_services or {}) do
    total += 1
    if host.state == "active" or host.state == "reloading" then running += 1 end
    if host.state == "unavailable" then unavailable += 1 end
    table.insert(rows, host.name .. ": " .. host.state)
  end
  return running, total, unavailable, table.concat(rows, "\n")
end

local function workspaceStatus(w)
  local hostRunning, hostTotal, hostUnavailable = hostServiceCounts(w)
  local hasActive = hostRunning > 0 or w.tasks.running > 0
  if w.status == "containers" then
    if type(w.containers) ~= "table" then return tr("workspaces.unknown"), false end
    if w.containers.running > 0 or hasActive then return tr("workspaces.running"), true end
    if hostUnavailable > 0 then return tr("workspaces.unknown"), false end
    if w.containers.total == 0 then return tr("workspaces.no_containers"), false end
    return tr("workspaces.stopped"), false
  end
  local keys = { host_only = "host_only", directory_unavailable = "missing_dir",
    docker_unavailable = "docker_unavailable", different_target = "different_target" }
  if w.status == "host_only" and hostTotal > 0 then
    if hasActive then return tr("workspaces.running"), true end
    if hostUnavailable > 0 then return tr("workspaces.unknown"), false end
    return tr("workspaces.stopped"), false
  end
  if keys[w.status] then return tr("workspaces." .. keys[w.status]), hasActive end
  return w.status, false -- Preserve additive/unknown status values without guessing.
end

-- Dwork resolves and validates the icon. Old CLI snapshots lack display metadata;
-- keep the same compact fallback for missing, stale or malformed values.
local function workspaceIcon(w)
  local icon = type(w.display) == "table" and w.display.icon or nil
  local root = type(w.path) == "string" and w.path:gsub("/+$", "") or ""
  if type(icon) == "string" and root ~= "" and icon:sub(1, #root + 1) == root .. "/"
      and not icon:find("/../", 1, true) and noctalia.fileExists(icon) then
    return ui.image({path = icon, width = 28, height = 28, fit = "contain", radius = 4})
  end
  return ui.glyph({name = "folder-code", size = 25, color = "on_surface_variant"})
end

local function workspaceCard(w, index)
  local label, active = workspaceStatus(w)
  local protected, configLocked, kept = 0, 0, 0
  for _, member in ipairs(w.members) do
    if member.protected then protected += 1 end
    if member.locked then configLocked += 1 end
    if member.kept then kept += 1 end
  end
  local nameChildren = {
    ui.label({ text = w.name, color = "on_surface", fontWeight = "bold", fontSize = 13, maxLines = 1 }),
  }
  if w.temporary_locked then
    table.insert(nameChildren, pill(tr("workspaces.temporary_lock"), "primary/0.2", "primary"))
  elseif #w.members > 0 and protected == #w.members then
    table.insert(nameChildren, pill(tr("workspaces.protected"), "primary/0.2", "primary"))
  elseif protected > 0 then
    table.insert(nameChildren, pill(tr("workspaces.partial_protection", {count = protected}), "primary/0.12", "primary"))
  end
  local detail = {w.path}
  if #w.members > 1 then table.insert(detail, tr("workspaces.member_count", {count = #w.members})) end
  if configLocked > 0 then table.insert(detail, tr("workspaces.config_lock_count", {count = configLocked})) end
  if kept > 0 then table.insert(detail, tr("workspaces.kept_count", {count = kept})) end
  local secondary = table.concat(detail, "  ·  ")
  local statusColor = active and "primary" or "on_surface_variant"
  if not active and w.status == "containers" and type(w.containers) == "table" and w.containers.total > 0 and w.containers.running == 0 then statusColor = "error" end
  local metrics = {
    pill(label, active and "primary/0.2" or "surface_container_highest", active and "primary" or "on_surface_variant"),
  }
  -- Empty counts repeat the status label; keep only meaningful per-workload badges.
  if type(w.containers) == "table" and w.containers.total > 0 then
    table.insert(metrics, pill(tr("workspaces.container_count", {running = w.containers.running, total = w.containers.total}), "surface_container_highest", "on_surface_variant"))
  end
  if w.tasks.running > 0 then
    table.insert(metrics, pill(tr("workspaces.task_count", {count = w.tasks.running}), "surface_container_highest", "on_surface_variant", tr("workspaces.tracked_tasks_tip")))
  end
  local hostRunning, hostTotal, hostUnavailable, hostDetail = hostServiceCounts(w)
  if hostTotal > 0 then
    local hostLabel = tr("workspaces.host_services_count", {running = hostRunning, total = hostTotal})
    if hostUnavailable > 0 then hostLabel = hostLabel .. " · ?" end
    table.insert(metrics, pill(hostLabel, "surface_container_highest", "on_surface_variant", hostDetail))
  end
  if w.tasks.unresolved > 0 then
    table.insert(metrics, pill(tr("workspaces.unresolved", {count = w.tasks.unresolved}), "primary/0.12", "primary"))
  end
  local usage = w.container_metrics
  if type(usage) == "table" and type(usage.sampled_containers) == "number" and usage.sampled_containers > 0
      and type(usage.cpu_percent) == "number" and type(usage.memory_bytes) == "number" then
    table.insert(metrics, pill(tr("workspaces.container_usage", {cpu = string.format("%.1f%%", usage.cpu_percent), ram = string.format("%.1f MiB", usage.memory_bytes / 1048576)}), "surface_container_highest", "on_surface_variant", tr("workspaces.container_usage_tip")))
  end
  local controls = {}
  local canPlan = not workspaceSample and workspaceCompatible and getSnapshot().daemon ~= "podman" and not workspaceLoading and not workspaceError and not workspaceNativeStarting and not workspaceNativePolling and not workspaceOperationUnknown and not (workspaceNative and workspaceNative.running) and not getSnapshot().busy
  local canStart = canPlan and w.directory_available and w.status ~= "different_target" and w.status ~= "docker_unavailable"
  for _, action in ipairs({{"up", "player-play", canStart}, {"switch", "arrows-exchange", canStart}, {"down", "player-stop", canPlan}, {w.temporary_locked and "unlock" or "lock", w.temporary_locked and "lock-open" or "lock", canPlan}}) do
    local key = action[1]
    table.insert(controls, ui.button({glyph = action[2], variant = key == "up" and not active and "primary" or "outline", controlSize = "sm", enabled = action[3], tooltip = tr("workspaces.action_" .. key), onClick = function() beginWorkspaceOperation(key, w.name) end}))
  end
  return ui.column({ key = "workspace-" .. index, fill = "surface_container", radius = 12, paddingH = 10, paddingV = 8, gap = 5, align = "stretch" }, {
    ui.row({ gap = 10, align = "center", justify = "space_between" }, {
    ui.row({ align = "center", gap = 10, flexGrow = 1 }, {
      statusDot(statusColor, label),
      workspaceIcon(w),
      ui.column({ gap = 2, flexGrow = 1 }, {
        ui.row({ gap = 6, align = "center" }, nameChildren),
        ui.label({ text = secondary, color = "on_surface_variant", fontSize = 11, maxLines = 1, tooltip = secondary }),
      }),
    }),
      ui.row({ align = "center", gap = 6 }, metrics),
    }),
    ui.row({ align = "center", gap = 4, justify = "start" }, controls),
  })
end

local function renderWorkspacesTab()
  if workspaceNativeStarting or workspaceNative then return renderNativeOperation() end
  if workspaceScan then return renderWorkspaceScan() end
  local rows = workspaceSample and sampleWorkspaces() or workspaceRows
  local toolbar = ui.row({ key = "workspace-toolbar", align = "center", gap = 8, flexGrow = 0 }, {
    ui.input({ key = "workspace_search", placeholder = tr("workspaces.search"), value = workspaceSearch, flexGrow = 1, onChange = "onWorkspaceSearch" }),
    ui.label({ text = tr("workspaces.count", {count = #rows}), color = "on_surface_variant", fontSize = 11 }),
    workspaceSample and ui.button({ text = tr("workspaces.live_data"), variant = "ghost", controlSize = "sm", onClick = function() workspaceSample = false; workspaceSearch = ""; refreshWorkspaces() end }) or ui.box({width=0,height=0}),
    ui.button({ glyph = "folder-code", text = tr("workspaces.scan"), variant = "outline", controlSize = "sm", enabled = not workspaceSample and workspaceCompatible and not workspaceLoading and not workspaceError, onClick = function() workspaceScan = { root = "", rows = {}, loading = false }; scanCandidates() end }),
    ui.button({ glyph = "refresh", text = tr("workspaces.refresh"), variant = "outline", controlSize = "sm", enabled = not workspaceSample and not workspaceLoading, onClick = function() refreshWorkspaces(true) end }),
  })
  local children = {toolbar}
  if workspaceNotice then table.insert(children, ui.label({text = workspaceNotice, color = "primary", fontSize = 11, maxLines = 2})) end
  if workspaceSample then
    table.insert(children, ui.label({text = tr("workspaces.sample_notice"), color = "primary", fontSize = 12}))
  elseif workspaceLoading then
    table.insert(children, ui.label({text = tr("workspaces.loading"), color = "on_surface_variant"}))
  elseif workspaceError then
    table.insert(children, ui.label({text = workspaceError, color = "on_surface_variant", maxLines = 3}))
  elseif workspaceMetricLoading then
    table.insert(children, ui.label({text = tr("workspaces.metrics_loading"), color = "on_surface_variant", fontSize = 11}))
  elseif workspaceMetricError then
    table.insert(children, ui.label({text = tr("workspaces.metrics_unavailable"), color = "on_surface_variant", fontSize = 11}))
  elseif workspaceDocker and workspaceDocker.available == false then
    table.insert(children, ui.label({text = tr("workspaces.docker_warning"), color = "primary", maxLines = 2}))
  end
  local cards, q = {}, workspaceSearch:lower()
  for i, w in ipairs(rows) do
    if q == "" or w.name:lower():find(q,1,true) or w.path:lower():find(q,1,true) then table.insert(cards, workspaceCard(w,i)) end
  end
  if #cards > 0 then
    table.insert(children, ui.scroll({key = "workspaces-scroll", flexGrow = 1, gap = 6, align = "stretch"}, cards))
  elseif not workspaceLoading and not workspaceError then
    table.insert(children, ui.column({align = "center", justify = "center", gap = 10, padding = 32, flexGrow = 1}, {
      ui.glyph({name = "folder-code", size = 40, color = "on_surface_variant"}),
      ui.label({text = #rows == 0 and tr("workspaces.empty") or tr("workspaces.no_match"), fontSize = 16, fontWeight = "bold", color = "on_surface"}),
      ui.label({text = #rows == 0 and tr("workspaces.empty_hint") or tr("workspaces.search_hint"), maxLines = 3, color = "on_surface_variant", fontSize = 12}),
    }))
  end
  return ui.column({key = "tab-workspaces", flexGrow = 1, gap = 10, align = "stretch"}, children)
end

local function renderReadOnlyPreview()
  local buttons = { ui.button({text = tr("tabs.workspaces"), glyph = "folder-code", variant = "primary", controlSize = "sm"}) }
  for _, tab in ipairs({{"tabs.stacks", "folder-code"}, {"tabs.containers", "box"}, {"tabs.images", "photo"}, {"tabs.infrastructure", "network"}}) do
    table.insert(buttons, ui.button({text = tr(tab[1]), glyph = tab[2], variant = "ghost", controlSize = "sm", enabled = false, tooltip = tr("workspaces.preview_only")}))
  end
  panel.render(ui.column({key = "shipyard-preview", flexGrow = 1, gap = 10, align = "stretch"}, {
    ui.row({align = "center", gap = 8, justify = "space_between"}, {
      ui.label({text = "Shipyard", fontSize = 16, fontWeight = "bold", color = "on_surface", flexGrow = 1}),
      pill(tr("workspaces.read_only"), "primary/0.18", "primary"),
      ui.button({glyph = "settings", variant = "ghost", controlSize = "sm", onClick = openPluginSettings}),
      ui.button({glyph = "close", variant = "ghost", controlSize = "sm", onClick = function() panel.close() end}),
    }),
    ui.row({key = "preview-tabs", align = "center", gap = 4}, buttons),
    renderWorkspacesTab(),
  }))
end

function onWorkspaceSearch(value)
  workspaceSearch = value or ""
  render()
end

function render()
  if PREVIEW_ONLY then renderReadOnlyPreview(); return end
  local snapshot   = getSnapshot()
  if workspaceNativeStarting or (workspaceNative and workspaceNative.running) then
    snapshot = table.clone(snapshot); snapshot.busy = true
  end
  local daemonName = snapshot.daemon or "docker"
  local isPodman   = (daemonName == "podman")
  if isPodman and not workspaceNativeStarting and not (workspaceNative and workspaceNative.running) then
    if currentTab == "workspaces" then currentTab = "stacks" end
    if workspaceScan or workspaceLoading or workspaceMetricLoading or workspaceCompatible then
      workspaceScanGeneration += 1; workspaceScan = nil
      workspaceGeneration += 1; workspaceLoading = false; workspaceMetricLoading = false
      workspaceCompatible = false; workspaceDefaultOpen = false
    end
  end
  local stats      = snapshot.globalStats or { cpu = "0%", ram = "0B" }

  -- Header
  local headerControls = {
    ui.row({ align = "center", gap = 8, flexGrow = 1 }, {
      ui.row({
        fill     = "surface_container",
        radius   = 8,
        padding  = 3,
        align    = "center",
        gap      = 3,
      }, {
        ui.button({
          text        = "Docker",
          variant     = (not isPodman) and "primary" or "ghost",
          controlSize = "sm",
          tooltip     = (not isPodman) and tr("header.docker_active") or (snapshot.busy and tr("header.op_in_progress") or tr("header.switch_docker")),
          enabled     = not snapshot.busy and not workspaceNativeStarting and not (workspaceNative and workspaceNative.running),
          onClick     = function()
            if isPodman then
              sendCommand("toggle_daemon", { target = "docker" })
            end
          end,
        }),
        ui.button({
          text        = "Podman",
          variant     = isPodman and "primary" or "ghost",
          controlSize = "sm",
          tooltip     = isPodman and tr("header.podman_active") or (snapshot.busy and tr("header.op_in_progress") or tr("header.switch_podman")),
          enabled     = not snapshot.busy and not workspaceNativeStarting and not (workspaceNative and workspaceNative.running),
          onClick     = function()
            if not isPodman then
              sendCommand("toggle_daemon", { target = "podman" })
            end
          end,
        }),
      }),
      ui.label({ text = tr("header.title"), fontSize = 15, fontWeight = "bold", color = "on_surface" }),
    }),
    -- Stats Pill
    ui.row({
      fill     = "surface_container",
      radius   = 8,
      paddingH = 10,
      paddingV = 4,
      align    = "center",
      tooltip  = tr("header.stats_tooltip"),
    }, {
      ui.label({
        text       = tr("header.stats", { cpu = stats.cpu or "0%", ram = stats.ram or "0B" }),
        color      = "on_surface_variant",
        fontSize   = 11,
        fontWeight = "medium",
      }),
    }),
    -- Manual Scan & Refresh Button
    ui.button({
      text        = snapshot.isScanning and tr("header.scanning") or tr("header.scan_all"),
      glyph       = snapshot.isScanning and "loader" or "refresh",
      variant     = "outline",
      controlSize = "sm",
      tooltip     = snapshot.isScanning and tr("header.scan_all_busy") or (snapshot.busy and (snapshot.activeTask and snapshot.activeTask.title or tr("tasks.in_progress")) or tr("header.scan_all")),
      enabled     = not snapshot.isScanning and not snapshot.busy,
      onClick     = function()
        if currentTab == "workspaces" then
          if workspaceNative and workspaceNative.running then pollWorkspaceNative() else refreshWorkspaces(true) end
        end
        sendCommand("refresh")
      end,
    }),
    -- Settings Gear Button
    ui.button({
      glyph       = "settings",
      variant     = "ghost",
      controlSize = "sm",
      tooltip     = tr("tooltips.open_plugin_settings"),
      onClick     = openPluginSettings,
    }),
  }

  if showCloseButton then
    table.insert(headerControls, ui.button({
      glyph       = "close",
      variant     = "ghost",
      controlSize = "sm",
      tooltip     = tr("header.close_tooltip"),
      onClick     = function() panel.close() end,
    }))
  end

  -- Tabs
  local tabs = {
    { id = "workspaces", label = tr("tabs.workspaces"), glyph = "folder-code" },
    { id = "stacks",         label = tr("tabs.stacks"),         glyph = "folder-code" },
    { id = "containers",     label = tr("tabs.containers"),     glyph = "box" },
    { id = "images",         label = tr("tabs.images"),         glyph = "photo" },
    { id = "infrastructure", label = tr("tabs.infrastructure"), glyph = "network" },
  }
  if isPodman then
    table.insert(tabs, { id = "pods", label = tr("tabs.pods"), glyph = "box-multiple" })
  else
    if currentTab == "pods" then currentTab = "containers" end
  end

  local tabButtons = {}
  for _, t in ipairs(tabs) do
    local isSelected = currentTab == t.id
    table.insert(tabButtons, ui.button({
      text        = t.label,
      glyph       = t.glyph,
      variant     = isSelected and "primary" or "ghost",
      controlSize = "sm",
      tooltip     = t.id == "workspaces" and isPodman and tr("workspaces.docker_only") or `View {t.label}`,
      enabled = t.id ~= "workspaces" or not isPodman,
      onClick     = function()
        currentTab       = t.id
        launchModalImage = nil
        workspaceDefaultOpen = false
        if t.id == "workspaces" then
          render()
          if workspaceNative and workspaceNative.running then pollWorkspaceNative() else refreshWorkspaces() end
        else render() end
      end,
    }))
  end

  -- Body
  local body
  if snapshot.generateOutput ~= nil then
    body = renderGenerateModal(snapshot)
  elseif snapshot.logsOutput ~= nil then
    body = renderLogsModal(snapshot)
  elseif confirmPending ~= nil then
    body = renderConfirmModal(confirmPending, snapshot)
  elseif launchModalImage ~= nil then
    body = renderLaunchModal(launchModalImage, snapshot)
  elseif currentTab == "workspaces" then
    body = renderWorkspacesTab()
  elseif currentTab == "stacks" then
    body = renderStacksTab(snapshot)
  elseif currentTab == "containers" then
    body = renderContainersTab(snapshot)
  elseif currentTab == "images" then
    body = renderImagesTab(snapshot)
  elseif currentTab == "pods" then
    body = renderPodsTab(snapshot)
  else
    body = renderInfraTab(snapshot)
  end

  local mainChildren = {
    ui.row({ key = "panel-header", align = "center", justify = "space_between", gap = 8, flexGrow = 0 }, headerControls),
  }
  local banner = renderDaemonBanner(snapshot)
  if banner then
    table.insert(mainChildren, banner)
  end
  table.insert(mainChildren, ui.row({ key = "panel-tabs", align = "center", gap = 4, flexGrow = 0 }, tabButtons))
  local taskCard = renderActiveTaskCard(snapshot.activeTask)
  if taskCard then
    table.insert(mainChildren, taskCard)
  end
  table.insert(mainChildren, body)

  panel.render(ui.column({ key = "panel-root", flexGrow = 1, gap = 10, justify = "start", align = "stretch" }, mainChildren))
end

-- ---------------------------------------------------------------------------
-- Callbacks
-- ---------------------------------------------------------------------------

function onStackSearch(value)
  stackSearch = tostring(value or "")
  render()
end

function onContainerSearch(value)
  containerSearch = tostring(value or "")
  render()
end

function onImageSearch(value)
  imageSearch = tostring(value or "")
  render()
end

function onOnlineSearchInputChange(value)
  onlineSearchInput = tostring(value or "")
  render()
end

function onOnlineSearchSubmit()
  local q = noctalia.string.trim(onlineSearchInput)
  if q ~= "" then
    sendCommand("image_search_online", { query = q })
    render()
  end
end

function onLaunchNameChange(value)
  launchNameInput = tostring(value or "")
  render()
end

function onLaunchPortChange(value)
  launchPortInput = tostring(value or "")
  local trimmed = noctalia.string.trim(launchPortInput):upper()
  if trimmed == "-P" then
    launchPublishAll = true
  end
  render()
end

function onLaunchPublishAllToggle(value)
  launchPublishAll = (value == "true" or value == true)
  render()
end

function onLaunchEnvChange(value)
  launchEnvInput = tostring(value or "")
  render()
end

function onLaunchCommandChange(value)
  launchCommandInput = tostring(value or "")
  render()
end



-- ---------------------------------------------------------------------------
-- Lifecycle Hooks
-- ---------------------------------------------------------------------------

function onOpen(context)
  workspacePanelOpen = true
  syncIpcTicks()
  -- A completed result is not a sticky modal after closing and reopening.
  if workspaceNative and not workspaceNative.running then workspaceNative = nil end
  if PREVIEW_ONLY then
    workspaceSample = tostring(context or "") == "sample"
    workspaceSearch = ""
    refreshWorkspaces()
    return
  end
  showCloseButton = noctalia.getSetting("shell.show_close_buttons") ~= false
  noctalia.state.set(KEY_PANEL_OPEN, true)
  confirmPending   = nil
  launchModalImage = nil

  local ctx = tostring(context or "")
  workspaceSample = ctx == "sample"
  workspaceDefaultOpen = ctx == ""
  workspaceCompatible = false
  workspaceOperationUnknown = true
  if ctx == "" then
    currentTab = getSnapshot().daemon ~= "podman" and "workspaces" or "stacks"
  elseif ctx == "sample" or ctx == "workspaces" or ctx == "scan" then
    currentTab = "workspaces"
  elseif ctx == "images" then
    currentTab   = "images"
    imageSubView = "local"
  elseif ctx == "containers" or ctx == "stacks" or ctx == "infrastructure" or ctx == "pods" then
    currentTab = ctx
  elseif ctx == "online" then
    currentTab   = "images"
    imageSubView = "online"
  elseif ctx:sub(1, 7) == "launch:" then
    local imgName = ctx:sub(8)
    currentTab   = "images"
    imageSubView = "online"
    openLaunchModal(imgName)
  end

  if currentTab == "workspaces" and not workspaceSample then refreshWorkspaces() end
  if ctx == "scan" and getSnapshot().daemon ~= "podman" then workspaceScan = {root = "", rows = {}, loading = false}; scanCandidates() end
  sendCommand("refresh")
  render()
end

function onClose()
  workspacePanelOpen = false
  syncIpcTicks()
  workspaceScanGeneration += 1
  workspaceScan = nil
  workspaceGeneration += 1
  workspaceLoading = false
  workspaceCompatible = false
  workspaceDefaultOpen = false
  workspaceMetricLoading = false
  workspaceNotice = nil
  if PREVIEW_ONLY then return end
  noctalia.state.set(KEY_PANEL_OPEN, false)
end

function update()
  workspaceIpc.tick()
  syncIpcTicks()
  if workspacePanelOpen and not workspaceSample and workspaceNative and workspaceNative.running then pollWorkspaceNative() end
  if PREVIEW_ONLY then return end
  local snap = noctalia.state.get(KEY_SNAPSHOT)
  if snap and snap.activeTask ~= nil then
    render()
  end
end

if not PREVIEW_ONLY then
  noctalia.state.watch(KEY_SNAPSHOT, function(val)
    render()
  end)
end

render()
