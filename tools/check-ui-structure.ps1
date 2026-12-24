$ErrorActionPreference = "Stop"

$root = Split-Path -Parent $PSScriptRoot
$failures = New-Object System.Collections.Generic.List[string]
$powerShellCommand = Get-Command powershell -ErrorAction SilentlyContinue
if (-not $powerShellCommand) {
  $powerShellCommand = Get-Command pwsh -ErrorAction SilentlyContinue
}
if (-not $powerShellCommand) {
  throw "PowerShell is required to run the proxy structure checks"
}

function Require-File {
  param([string]$Path)
  $full = Join-Path $root $Path
  if (-not (Test-Path -LiteralPath $full)) {
    $failures.Add("Missing file: $Path")
  }
}

function Require-Text {
  param(
    [string]$Path,
    [string]$Pattern,
    [string]$Message
  )
  $full = Join-Path $root $Path
  if (-not (Test-Path -LiteralPath $full)) {
    $failures.Add("Missing file for text check: $Path")
    return
  }
  $content = Get-Content -LiteralPath $full -Raw
  if ($content -notmatch $Pattern) {
    $failures.Add($Message)
  }
}

function Require-AnyText {
  param(
    [string]$Path,
    [string[]]$Patterns,
    [string]$Message
  )
  $full = Join-Path $root $Path
  if (-not (Test-Path -LiteralPath $full)) {
    $failures.Add("Missing file for text check: $Path")
    return
  }
  $content = Get-Content -LiteralPath $full -Raw
  foreach ($pattern in $Patterns) {
    if ($content -match $pattern) {
      return
    }
  }
  $failures.Add($Message)
}

function Require-MethodText {
  param(
    [string]$Path,
    [string]$Method,
    [string]$Pattern,
    [string]$Message
  )
  $full = Join-Path $root $Path
  if (-not (Test-Path -LiteralPath $full)) {
    $failures.Add("Missing file for method check: $Path")
    return
  }
  $content = Get-Content -LiteralPath $full -Raw
  # ArkTS component methods use two-space indentation. Keep each assertion
  # inside its owning method so an unrelated helper cannot satisfy the rule.
  $methodPattern = '(?ms)^  (?:@(?:Local)?Builder\s+)?(?:private\s+)?' + [regex]::Escape($Method) + '\([^\r\n]*\)\s*(?::\s*[^\{\r\n]+)?\{.*?^  \}'
  $body = [regex]::Match($content, $methodPattern)
  if (-not $body.Success -or $body.Value -notmatch $Pattern) {
    $failures.Add($Message)
  }
}

function Require-OrderedText {
  param(
    [string]$Path,
    [string[]]$Patterns,
    [string]$Message
  )
  $full = Join-Path $root $Path
  if (-not (Test-Path -LiteralPath $full)) {
    $failures.Add("Missing file for ordered text check: $Path")
    return
  }
  $content = Get-Content -LiteralPath $full -Raw
  $offset = 0
  foreach ($pattern in $Patterns) {
    $match = [regex]::Match($content.Substring($offset), $pattern)
    if (-not $match.Success) {
      $failures.Add($Message)
      return
    }
    $offset += $match.Index + $match.Length
  }
}

function Reject-Text {
  param(
    [string]$Path,
    [string]$Pattern,
    [string]$Message
  )
  $full = Join-Path $root $Path
  if (-not (Test-Path -LiteralPath $full)) {
    return
  }
  $content = Get-Content -LiteralPath $full -Raw
  if ($content -match $Pattern) {
    $failures.Add($Message)
  }
}

Require-File "entry/src/main/ets/common/DesignTokens.ets"
Require-File "entry/src/main/ets/components/WpPage.ets"
Require-File "entry/src/main/ets/components/WpButton.ets"
Require-File "entry/src/main/ets/components/WpIconButton.ets"
Require-File "entry/src/main/ets/components/WpStateView.ets"
Require-File "entry/src/main/ets/components/WallpaperGrid.ets"
Require-File "entry/src/main/ets/components/ToastSheet.ets"
Require-File "entry/src/main/ets/components/ErrorSheet.ets"
Require-File "entry/src/main/ets/components/ColorPickerSheet.ets"
Require-File "entry/src/main/ets/pages/LocalWallpaperPreviewPage.ets"
Require-File "entry/src/main/ets/pages/RecentWallpapersPage.ets"
Require-File "entry/src/main/ets/pages/PurchasedPage.ets"
Require-File "entry/src/main/ets/services/WorkshopHistoryService.ets"
Require-File "entry/src/main/ets/services/WindowChromeService.ets"

Require-Text "entry/src/main/ets/pages/SearchPage.ets" "WallpaperGrid" "SearchPage must use WallpaperGrid"
Require-Text "entry/src/main/ets/pages/SearchPage.ets" "WpPage" "SearchPage must use WpPage safe-area shell"
Require-Text "entry/src/main/ets/pages/Index.ets" "@StorageProp\('topRectHeight'\)\s+topRectHeight:\s*number\s*=\s*0" "Settings safe-area height must be a reactive storage binding"
Require-Text "entry/src/main/ets/pages/Index.ets" "@StorageProp\('currentBreakpoint'\)\s+currentBreakpoint:\s*string\s*=\s*'sm'" "Settings layout must observe breakpoint changes"
Require-Text "entry/src/main/ets/pages/Index.ets" "private bp\(\): string \{\s*return this\.currentBreakpoint;\s*\}" "Settings layout decisions must read the reactive breakpoint"
Require-MethodText "entry/src/main/ets/pages/Index.ets" "settingsTab" "if \(this\.bp\(\) !== 'sm'\)\s*\{\s*HdsNavigation\(\)\s*\{\s*this\.settingsWideLayout\(\)[\s\S]*bottomBuilder: \{ builder: settingsWideSearchBar[\s\S]*\}\s*else\s*\{[\s\S]*HdsNavigation\(\)\s*\{\s*this\.settingsList\(\)[\s\S]*stackBuilder: this\.settingsHeaderTitle[\s\S]*bottomBuilder: \{ builder: settingsSearchBar[\s\S]*avoidLayoutSafeArea: true[\s\S]*\.expandSafeArea\(\[SafeAreaType\.SYSTEM\], \[SafeAreaEdge\.TOP\]\)" "Settings must float title and search in the HDS title bar on phone and Pad"
Require-MethodText "entry/src/main/ets/pages/Index.ets" "settingsList" "List\(\{ scroller: this\.settingsListScroller \}\)\s*\{\s*(?://[^\r\n]*\s*)*ListItem\(\)\s*\{\s*Column\(\)\.height\(this\.topRectHeight \+ SETTINGS_HEADER_INSET \+ SETTINGS_SEARCH_BAR_HEIGHT\)\s*\}" "Phone settings content must begin below the reactive safe area and HDS header"
Require-MethodText "entry/src/main/ets/pages/Index.ets" "settingsWideLayout" "Scroll\(this\.settingsWideNavScroller\)[\s\S]*\.padding\(\{ top: this\.settingsWideTopInset\(\)" "Pad settings content must start below the floating title and search bar"
Require-Text "entry/src/main/ets/pages/MyWallpapersPage.ets" "@StorageProp\('currentBreakpoint'\)\s+currentBreakpoint:\s*string\s*=\s*'sm'" "Local library must observe breakpoint changes"
Require-MethodText "entry/src/main/ets/pages/MyWallpapersPage.ets" "libraryColumnCount" "!this\.isPadLibrary\(\)[\s\S]*return 2;[\s\S]*this\.libraryWidth" "Local library must keep two readable phone columns and measure the Pad window"
Require-MethodText "entry/src/main/ets/pages/MyWallpapersPage.ets" "libraryColumns" "this\.libraryColumnCount\(\)" "Local library column template and full-width spans must share the same column count"
Require-MethodText "entry/src/main/ets/pages/MyWallpapersPage.ets" "gridView" "\.columnStart\(0\)\s*\.columnEnd\(this\.libraryColumnCount\(\) - 1\)[\s\S]*\.columnsTemplate\(this\.libraryColumns\(\)\)" "Local library grid must use its responsive template and matching full-width spans"
Require-Text "entry/src/main/ets/pages/ProfilePage.ets" "router\.pushUrl" "ProfilePage menu rows must navigate"
Require-Text "entry/src/main/ets/pages/SearchPage.ets" "ToastSheet" "SearchPage must use ToastSheet instead of promptAction.showToast"
Require-Text "entry/src/main/ets/pages/MyWallpapersPage.ets" "ToastSheet" "MyWallpapersPage must use ToastSheet instead of promptAction.showToast"
Require-Text "entry/src/main/ets/pages/DetailPage.ets" "ToastSheet" "DetailPage must use ToastSheet instead of promptAction.showToast"
Require-AnyText "entry/src/main/ets/pages/DetailPage.ets" @("WpTopBar", "immersiveLoadedView", "previewScrim") "DetailPage must use a top-level navigation shell"
Require-Text "entry/src/main/ets/pages/DetailPage.ets" "detailDirect" "DetailPage must fall back to direct Steam detail"
Require-Text "entry/src/main/ets/pages/DetailPage.ets" "setImmersivePageChrome" "DetailPage must switch system bar content for immersive preview"
Require-Text "entry/src/main/ets/pages/DetailPage.ets" "restoreThemedChrome" "DetailPage must restore themed system bars when leaving immersive preview"
Require-Text "entry/src/main/ets/services/WindowChromeService.ets" "getLastWindow" "Window chrome service must update the current main window"
Require-Text "entry/src/main/ets/services/ApiClient.ets" "fetchDetailAndParse" "ApiClient must parse direct Steam detail pages"
Require-Text "entry/src/main/ets/services/ApiClient.ets" "detailDirect" "ApiClient must expose direct Steam detail fallback"
Require-Text "entry/src/main/ets/pages/MyWallpapersPage.ets" "LocalWallpaperPreviewPage" "Local wallpapers must open the native preview page"
Require-Text "entry/src/main/ets/services/WallpaperApplyService.ets" "applyLocalWallpaper" "Local preview must expose the real system wallpaper API"
Require-Text "entry/src/main/ets/entryability/EntryAbility.ets" "setColorMode" "EntryAbility must set app color mode"
Require-Text "entry/src/main/ets/common/DesignTokens.ets" "wpTopSafePadding" "DesignTokens must expose top safe-area padding"
Require-Text "entry/src/main/ets/components/WpPage.ets" "@StorageProp\('currentBreakpoint'\)\s+currentBreakpoint" "WpPage must observe responsive breakpoint changes"
Require-Text "entry/src/main/ets/components/WpPage.ets" "@StorageProp\('topRectHeight'\)\s+topRectHeight" "WpPage must observe top safe-area changes"
Require-Text "entry/src/main/ets/components/WpPage.ets" "@StorageProp\('bottomRectHeight'\)\s+bottomRectHeight" "WpPage must observe bottom safe-area changes"
Require-Text "entry/src/main/ets/components/WpPage.ets" "top: this\.reserveTop \? this\.topRectHeight : 0" "WpPage must apply its reactive top safe-area inset"
Require-Text "entry/src/main/ets/components/WpPage.ets" "bottom: this\.reserveBottom \? WpLayout\.bottomSafe \+ this\.bottomRectHeight : 0" "WpPage must combine its reactive bottom safe area with the shared tab clearance"
Require-Text "entry/src/main/ets/components/WpTopBar.ets" "@StorageProp\('topRectHeight'\)\s+topRectHeight:\s*number\s*=\s*0" "WpTopBar must observe top safe-area changes"
Require-MethodText "entry/src/main/ets/components/WpTopBar.ets" "build" "\.height\(WpLayout\.navHeight \+ this\.topRectHeight\)\s*\.padding\(\{ left: WpSpacing\.md, right: WpSpacing\.md, top: this\.topRectHeight \}\)" "WpTopBar must use reactive top safe area for both height and content inset"
Require-Text "entry/src/main/ets/entryability/EntryAbility.ets" "syncEffectiveTheme" "EntryAbility must restore manual theme on foreground"
Require-Text "entry/src/main/ets/pages/Index.ets" "haloPresetsLight" "Index must include light-mode halo presets"
Require-Text "entry/src/main/ets/pages/Index.ets" "haloPresetsDark" "Index must include dark-mode halo presets"
Require-Text "entry/src/main/ets/pages/Index.ets" "onThemeChange" "Index must update halo presets when the theme changes"
Require-Text "entry/src/main/ets/pages/Index.ets" "ColorPickerSheet" "Index must use the migrated ColorPickerSheet"
Require-Text "entry/src/main/ets/pages/Index.ets" "steamAccountCard" "Index settings tab must include the Steam account card"
Require-Text "entry/src/main/ets/pages/Index.ets" "refreshSteamAccountState" "Index must load Steam account display state"
Require-Text "entry/src/main/ets/pages/Index.ets" "guideCenterSheetContent" "Settings tutorials must open the RD-style operation guide center"
Require-Text "entry/src/main/ets/pages/Index.ets" "syncFollowSystemFromStorage" "Index must sync follow-system theme from system storage"
Require-Text "entry/src/main/ets/components/WallpaperGrid.ets" "homeBottomImmersive" "WallpaperGrid must keep the home bottom immersive instead of drawing a solid block"
Require-Text "entry/src/main/ets/pages/Index.ets" "settingsHeaderTitle" "Settings tab must include a safe-area title header before account cards"
Require-OrderedText "entry/src/main/ets/pages/Index.ets" @("settingsHeaderTitle", "steamAccountCard") "Settings header must appear before the account card"
Require-Text "entry/src/main/ets/pages/Index.ets" "settingsSheetDismissGuardMs" "Settings bindSheet must guard quick reopen after dismiss"
Require-Text "entry/src/main/ets/pages/Index.ets" "handleSettingsSheetDisappear" "Settings bindSheet must not reset a newly opened sheet from stale onDisappear"
Require-Text "entry/src/main/ets/pages/Index.ets" "pendingSettingsSheetMode" "Settings bindSheet must queue a pending mode during dismiss guard"
Require-Text "entry/src/main/ets/pages/SearchPage.ets" "WpPage\(\{ padded: true, reserveBottom: false(, reserveTop: false)? \}\)" "SearchPage results must extend under the HDS bottom bar instead of reserving a white block"
Require-Text "entry/src/main/ets/components/WallpaperGrid.ets" "homeBottomImmersiveSpacerHeight" "WallpaperGrid must use a real content spacer for bottom immersion"
Require-Text "entry/src/main/ets/components/WallpaperGrid.ets" "columnStart\(0\)" "WallpaperGrid bottom spacer must span grid columns"
Require-Text "entry/src/main/ets/components/ProxyNodeSheet.ets" "@Prop showTitle" "ProxyNodeSheet must allow the outer bindSheet title to be the only title"
Require-Text "entry/src/main/ets/pages/Index.ets" "ProxyNodeSheet\(\{[\s\S]*showTitle: false" "Settings proxy node sheet must disable its inner title"
Require-Text "entry/src/main/ets/pages/Index.ets" "SteamLoginSheet" "Settings Steam login must use SteamLoginSheet directly"
Require-Text "entry/src/main/ets/pages/Index.ets" "showSteamLoginSheet" "Settings page must own a Steam login bindSheet state"
Require-Text "entry/src/main/ets/pages/Index.ets" "openSteamLoginSheetFromSettings" "Settings Steam entries must open the Steam login sheet instead of routing away"
Require-Text "entry/src/main/ets/pages/Index.ets" "openSteamAccountEntry" "Settings Steam card and row must share the Steam account entry behavior"
Require-Text "entry/src/main/ets/pages/Index.ets" "reopenSettingsSheet" "Settings bindSheet must close and reopen when switching modes from an already visible sheet"
Require-Text "entry/src/main/ets/pages/Index.ets" "if \(this\.showSettingsPanel\)[\s\S]*reopenSettingsSheet" "openSettingsSheet must not only mutate settingsSheetMode while the sheet is already visible"
Require-Text "entry/src/main/ets/pages/Index.ets" "Stack\(\) \{[\s\S]*hitTestBehavior\(HitTestMode\.None\)[\s\S]*showSettingsPanel" "Settings bindSheet must use an independent non-hit-test host like RemoteDesktop"
Require-Text "entry/src/main/ets/pages/Index.ets" "hitTestBehavior\(HitTestMode\.None\)[\s\S]*showSteamLoginSheet" "Steam login bindSheet must use an independent non-hit-test host to avoid bindSheet chain conflicts"
Require-Text "entry/src/main/ets/pages/Index.ets" "private persistPref\(key: string, value: string \| boolean\): void \{[\s\S]*getPreferencesSync[\s\S]*putSync[\s\S]*flushSync" "Settings preference writes must synchronously flush before the app can be killed"
Require-Text "entry/src/main/ets/pages/Index.ets" "loadProxySettings" "Settings proxy state must be restored from persistent services on page appear"
Require-Text "entry/src/main/ets/pages/Index.ets" "proxyRuntimeService\.(startSelectedNode|stop)" "Settings proxy enabled toggle must use runtime service"
Require-Text "entry/src/main/ets/pages/Index.ets" "proxyConfigStore\.setSelectedNodeId" "Settings selected proxy node must persist through ProxyConfigStore"
Require-Text "entry/src/main/ets/pages/Index.ets" "proxySubscriptionCount" "Settings subscription count must be loaded from persistent public subscriptions"
Require-Text "entry/src/main/ets/components/SteamLoginSheet.ets" "saveLoginStateSync" "Steam login sheet must synchronously persist account display state before closing"
Require-Text "entry/src/main/ets/services/SteamAuthService.ets" "saveLoginStateSync" "Steam auth service must expose a synchronous local account-state save path"
Require-Text "entry/src/main/ets/components/ProxySubscriptionSheet.ets" "proxySubscriptionService\.importSubscription" "Proxy subscription sheet must import through the safe proxy subscription service"
Require-Text "entry/src/main/ets/pages/Index.ets" "proxyConnectionStatusCard" "Settings proxy area must show a clear runtime status card"
Require-Text "entry/src/main/ets/pages/Index.ets" "proxyRuntimeDetailText" "Settings proxy card must explain current host/port and last error"
Require-Text "entry/src/main/ets/components/ProxySubscriptionSheet.ets" "sanitizeSubscriptionUrl" "Proxy subscription sheet must trim and sanitize pasted URLs before import"
Require-Text "entry/src/main/ets/components/ProxySubscriptionSheet.ets" "subscriptionHostPreview" "Proxy subscription sheet must preview only the masked/host part, not full URL secrets"
Require-Text "entry/src/main/ets/components/ProxySubscriptionSheet.ets" "导入并解析" "Proxy subscription primary action must describe import/parse, not generic save"
Require-Text "entry/src/main/ets/components/ProxySubscriptionSheet.ets" "refreshIntervalMinutes" "Proxy subscription add sheet must let users choose a refresh interval"
Require-Text "entry/src/main/ets/components/ProxySubscriptionSheet.ets" "refreshIntervalChip" "Proxy subscription add sheet must expose compact refresh interval choices"
Require-Text "entry/src/main/ets/model/ProxyModels.ets" "refreshIntervalMinutes" "Proxy subscription public summary must persist refresh interval minutes"
Require-Text "entry/src/main/ets/services/proxy/ProxySubscriptionService.ets" "refreshDueSubscriptions" "Proxy subscription service must refresh only due subscriptions on foreground restore"
Require-Text "entry/src/main/ets/components/ProxySubscriptionSheet.ets" "export struct ProxySubscriptionAddSheet" "Proxy subscription add sheet must be its own component"
Require-Text "entry/src/main/ets/components/ProxySubscriptionSheet.ets" "export struct ProxySubscriptionManageSheet" "Proxy subscription manage sheet must be its own component"
Require-Text "entry/src/main/ets/pages/Index.ets" "openProxySubscriptionAddSheet\(\)" "Settings proxy area must expose a separate add subscription entry"
Require-Text "entry/src/main/ets/pages/Index.ets" "openProxySubscriptionManageSheet\(\)" "Settings proxy area must expose a separate manage subscription entry"
Require-Text "entry/src/main/ets/pages/Index.ets" "ProxySubscriptionAddSheet\(\{" "Settings add subscription bindSheet must render the add-only component"
Require-Text "entry/src/main/ets/pages/Index.ets" "ProxySubscriptionManageSheet\(\{" "Settings manage subscription bindSheet must render the manage-only component"
Require-Text "entry/src/main/ets/components/ProxySubscriptionSheet.ets" "isImporting" "Proxy subscription import must keep the sheet open and show loading state"
Require-Text "entry/src/main/ets/components/ProxySubscriptionSheet.ets" "importMessage" "Proxy subscription import must show success/failure feedback"
Require-Text "entry/src/main/ets/components/ProxySubscriptionSheet.ets" "getSubscriptions" "Proxy subscription manage tab must render persisted public subscriptions"
Require-Text "entry/src/main/ets/components/ProxyNodeSheet.ets" "全部测速" "Proxy node sheet must expose a one-click all-node latency action label"
Require-Text "entry/src/main/ets/components/ProxyNodeSheet.ets" "本地缓存" "Proxy node sheet refresh copy must not pretend to re-fetch subscription"
Require-Text "entry/src/main/ets/services/proxy/ProxySubscriptionService.ets" "expectDataType:\s*http\.HttpDataType\.STRING" "Proxy subscription fetch must request STRING response data"
Require-Text "entry/src/main/ets/services/proxy/ProxySubscriptionService.ets" "responseResultToString" "Proxy subscription service must safely convert NetworkKit response bodies to text"
Require-Text "entry/src/main/ets/services/proxy/ProxySubscriptionService.ets" "parseSubscriptionContent" "Proxy subscription service must have a format-dispatch parser"
Require-Text "entry/src/main/ets/services/proxy/ProxySubscriptionService.ets" "decodeBase64Text" "Proxy subscription service must support common base64 subscriptions"
Require-Text "entry/src/main/ets/services/proxy/ProxySubscriptionService.ets" "parseUriRawNodes" "Proxy subscription service must parse URI-list subscription nodes"
Require-Text "entry/src/main/ets/services/proxy/ProxyConfigStore.ets" "nodes\.some" "Proxy config store must not preserve a stale selected node id after importing a new subscription"
Require-File "entry/src/main/ets/services/proxy/ProxySubscriptionSecretStore.ets"
Require-Text "entry/src/main/ets/services/proxy/ProxySubscriptionSecretStore.ets" "@kit\.AssetStoreKit" "Proxy subscription full URL must be stored in Asset Store Kit, not Preferences"
Require-Text "entry/src/main/ets/services/proxy/ProxySubscriptionSecretStore.ets" "saveSubscriptionUrl" "Proxy subscription secret store must save subscription URL securely"
Require-Text "entry/src/main/ets/services/proxy/ProxySubscriptionSecretStore.ets" "getSubscriptionUrl" "Proxy subscription secret store must read subscription URL for refresh"
Require-Text "entry/src/main/ets/services/proxy/ProxySubscriptionSecretStore.ets" "deleteSubscriptionUrl" "Proxy subscription secret store must delete subscription URL with subscription removal"
Require-Text "entry/src/main/ets/services/proxy/ProxySubscriptionService.ets" "refreshSubscriptionById" "Proxy subscription service must refresh one subscription from securely saved URL"
Require-Text "entry/src/main/ets/services/proxy/ProxySubscriptionService.ets" "refreshAllSubscriptions" "Proxy subscription service must refresh all subscriptions"
Require-Text "entry/src/main/ets/services/proxy/ProxySubscriptionService.ets" "renameSubscription" "Proxy subscription service must rename persisted subscription summaries"
Require-Text "entry/src/main/ets/services/proxy/ProxySubscriptionService.ets" "deleteSubscriptions" "Proxy subscription service must delete subscriptions, their nodes, runtime configs, and secrets"
Require-Text "entry/src/main/ets/components/ProxySubscriptionSheet.ets" "编辑名称" "Proxy subscription manage tab must expose rename action"
Require-Text "entry/src/main/ets/components/ProxySubscriptionSheet.ets" "刷新订阅" "Proxy subscription manage tab must expose per-subscription refresh action"
Require-Text "entry/src/main/ets/components/ProxySubscriptionSheet.ets" "刷新全部" "Proxy subscription manage tab must expose refresh-all action"
Require-Text "entry/src/main/ets/components/ProxySubscriptionSheet.ets" "删除所选" "Proxy subscription manage tab must expose batch delete action"
Require-Text "entry/src/main/ets/components/ProxySubscriptionSheet.ets" "selectedSubscriptionIds" "Proxy subscription manage tab must support multi-select state"
Require-Text "entry/src/main/ets/components/ProxySubscriptionSheet.ets" "secureUrlStatus" "Proxy subscription manage tab must show whether secure URL is available for refresh"
Require-Text "entry/src/main/ets/components/ProxySubscriptionSheet.ets" "safeSubscriptionStatus" "Proxy subscription manage tab must guard old persisted subscription records without lastStatus"
Require-Text "entry/src/main/ets/services/proxy/ProxySubscriptionService.ets" "lastStatus: String\(sub\.lastStatus \?\? ''\)" "Proxy subscription service must migrate old public subscription summaries safely"
Require-Text "entry/src/main/ets/components/ProxySubscriptionSheet.ets" "compactMetaLine" "Proxy subscription manage tab must keep metadata compact instead of dense stacked small text"
Require-Text "entry/src/main/ets/components/ProxyNodeSheet.ets" "delaySummaryText" "Proxy node sheet must show unified delay summary information"
Require-Text "entry/src/main/ets/components/ProxyNodeSheet.ets" "averageDelayMs" "Proxy node sheet must compute average measured delay"
Require-Text "entry/src/main/ets/components/ProxySubscriptionSheet.ets" "clashAddConfigHeader" "Proxy add subscription sheet must use a Clash-like add config header"
Require-Text "entry/src/main/ets/components/ProxySubscriptionSheet.ets" "disableUpdate" "Proxy add subscription sheet must expose disable update state"
Require-Text "entry/src/main/ets/components/ProxySubscriptionSheet.ets" "autoUpdate" "Proxy add subscription sheet must expose auto update state"
Require-Text "entry/src/main/ets/components/ProxySubscriptionSheet.ets" "clashUpdateSettingsCard" "Proxy add subscription sheet must group update controls in a Clash-like settings card"
Require-Text "entry/src/main/ets/components/ProxySubscriptionSheet.ets" "clashConfigCard" "Proxy manage subscription sheet must render Clash-like config object cards"
Require-Text "entry/src/main/ets/components/ProxySubscriptionSheet.ets" "configRefreshProgress" "Proxy manage subscription cards must include a lightweight refresh/status progress bar"
Require-Text "entry/src/main/ets/pages/Index.ets" "currentProxyNodeCard" "Settings proxy area must render current node as a Clash-like object card"
Require-Text "entry/src/main/ets/pages/Index.ets" "proxySubscriptionActionGrid" "Settings proxy area must separate add/manage subscription actions cleanly"
Require-Text "entry/src/main/ets/components/ProxyNodeSheet.ets" "nodeFilterChips" "Proxy node sheet must expose lightweight Clash-like node filter chips"
Require-Text "entry/src/main/ets/components/ProxyNodeSheet.ets" "nodeGridCard" "Proxy node sheet must render nodes as Clash-like grid cards"
Require-Text "entry/src/main/ets/components/ProxyNodeSheet.ets" "List\(\{ space: 8 \}\)" "Proxy node sheet must use a single-column list so full node names stay readable"
Require-Text "entry/src/main/ets/components/ProxyNodeSheet.ets" "unifiedDelayPill" "Proxy node sheet must show unified delay information as a distinct pill/card"
Require-Text "entry/src/main/ets/services/proxy/ProxyLifecycleService.ets" "proxyUserEnabledIntent" "Proxy lifecycle service must persist user enable intent"
Require-Text "entry/src/main/ets/services/proxy/ProxyLifecycleService.ets" "restoreOnForeground" "Proxy lifecycle service must refresh subscriptions and start proxy on foreground when user intent is enabled"
Require-Text "entry/src/main/ets/services/proxy/ProxyLifecycleService.ets" "stopForBackground" "Proxy lifecycle service must stop runtime on background without clearing user intent"
Require-Text "entry/src/main/ets/entryability/EntryAbility.ets" "restoreOnForeground" "EntryAbility must restore app-local proxy on foreground according to persisted user intent"
Require-Text "entry/src/main/ets/entryability/EntryAbility.ets" "stopForBackground" "EntryAbility must stop app-local proxy on background/window destroy"
Require-Text "entry/src/main/ets/pages/Index.ets" "setUserEnabledIntent" "Settings proxy toggle must persist the user's desired proxy state"

Require-Text "entry/src/main/ets/pages/Index.ets" "compactCurrentProxyNodeCard" "Current proxy node card must stay compact, not oversized"
Require-Text "entry/src/main/ets/pages/Index.ets" "proxyToggleHintText" "Proxy enable row must use concise hint copy"
Require-Text "entry/src/main/ets/pages/Index.ets" "proxyStatusAnimatedStyle" "Proxy status card must have animated running/disabled visual state"
Require-Text "entry/src/main/ets/pages/Index.ets" "proxyStatusTransitionScale" "Proxy status card must animate scale when toggling"
Require-Text "entry/src/main/ets/components/ProxySubscriptionSheet.ets" "compactClashConfigCard" "Proxy manage subscription cards must stay compact"
Require-Text "entry/src/main/ets/components/ProxyNodeSheet.ets" "compactNodeGridCard" "Proxy node grid cards must stay compact"
Require-Text "entry/src/main/ets/pages/Index.ets" "expandedSettingsSection" "Settings proxy group must keep an accordion state"
Require-Text "entry/src/main/ets/pages/Index.ets" "toggleSettingsSection" "Settings sections must expand/collapse with a click animation"
Require-Text "entry/src/main/ets/pages/Index.ets" "scrollSettingsSectionIntoView" "Settings sections must scroll expanded content above the floating navigation"
Require-Text "entry/src/main/ets/pages/Index.ets" "settingsListScroller" "Settings list must expose a scroller for accordion visibility"
Require-Text "entry/src/main/ets/pages/Index.ets" "settingsAccordionHeader" "Settings sections must render compact accordion headers"
Require-Text "entry/src/main/ets/pages/Index.ets" "settingsAccordionBody" "Settings sections must render animated accordion bodies"
Require-Text "entry/src/main/ets/pages/Index.ets" "settingsGroupCard" "Settings sections must render as grouped inset cards"
Require-Text "entry/src/main/ets/pages/Index.ets" "expandedSettingsSection" "Settings groups must track their own expansion state"
Require-Text "entry/src/main/ets/pages/Index.ets" "settingsCollapsibleGroup\(SETTINGS_SECTION_PERSONALIZATION" "Personalization settings must be a collapsible card"
Require-Text "entry/src/main/ets/pages/Index.ets" "settingsCollapsibleGroup\(SETTINGS_SECTION_SOURCE" "Content source settings must be a collapsible card"
Require-Text "entry/src/main/ets/pages/Index.ets" "settingsCollapsibleGroup\(SETTINGS_SECTION_PROXY" "Network acceleration settings must be a collapsible card"
Require-Text "entry/src/main/ets/pages/Index.ets" "settingsCollapsibleGroup\(SETTINGS_SECTION_STORAGE" "Storage settings must be a collapsible card"
Require-Text "entry/src/main/ets/pages/Index.ets" "settingsCollapsibleGroup\(SETTINGS_SECTION_TUTORIAL" "Tutorial settings must be a collapsible card"
Require-Text "entry/src/main/ets/pages/Index.ets" "settingsCollapsibleGroup\(SETTINGS_SECTION_ABOUT" "About settings must be a collapsible card"
Require-Text "entry/src/main/ets/components/WallpaperGrid.ets" "homeBottomImmersiveSpacerHeight: number = 220" "Workshop grid must reserve space above the floating bottom navigation"
Require-Text "entry/src/main/ets/pages/Index.ets" "steamAccountCard\(\)" "Settings must expose the Steam account card as the account entry"
Require-Text "entry/src/main/ets/pages/Index.ets" "private openSteamAccountEntry\(\): void" "Steam account card must route to the account entry handler"
Reject-Text "entry/src/main/ets/pages/Index.ets" "SETTINGS_SECTION_ACCOUNT|accountSettingsContent" "Settings must not expose a duplicate lower account accordion"
Require-Text "entry/src/main/ets/pages/Index.ets" "\.height\(this\.settingsSectionBodyHeight\(section\)\)" "Settings accordion body must animate between 0 and its measured height"
Require-Text "entry/src/main/ets/pages/Index.ets" "translate\(\{ y: this\.settingsSectionExpanded\(section\) \? 0 : -8 \}\)" "Settings accordion body must use RemoteDesktop-style upward collapsed translation"
Require-Text "entry/src/main/ets/pages/Index.ets" "proxyConnectionInlineStatusCard" "Proxy status must be an inline card within the core container, not a double-framed nested card"
Require-Text "entry/src/main/ets/pages/Index.ets" "narrowCurrentProxyNodeCard" "Current proxy node card must be visually inset and narrower than the outer settings card"
Require-Text "entry/src/main/ets/services/proxy/ProxyLatencyService.ets" "measureAllNodes" "Proxy node sheet must support one-click latency testing for all nodes"
Require-Text "entry/src/main/ets/services/proxy/ProxyRuntimeConfigBuilder.ets" "external-controller: \$\{safeControllerHost\}:\$\{safeControllerPort\}" "Runtime config must expose a localhost clash-rs controller for fast per-node delay checks"
Require-Text "entry/src/main/ets/services/proxy/ProxyLatencyService.ets" "/proxies/\$\{encodeURIComponent\(runtimeName\)\}/delay" "Proxy latency service must use clash-rs controller per-node delay API"
Require-Text "entry/src/main/ets/services/proxy/ProxyLatencyService.ets" "LATENCY_CONCURRENCY" "Proxy latency service must batch node delay requests instead of serial runtime restarts"
Require-Text "entry/src/main/ets/components/ProxyNodeSheet.ets" "异常" "Proxy node sheet must clearly indicate abnormal nodes after delay testing"
Require-Text "entry/src/main/ets/components/ProxyNodeSheet.ets" "超时" "Proxy node sheet must distinguish timeout nodes after delay testing"
Require-Text "entry/src/main/ets/services/ApiClient.ets" "ProxyHttpPolicy\.proxyForUrl\(url\)" "Direct Workshop requests must use an explicit app-local HttpProxy object when proxy is enabled"
Require-Text "entry/src/main/ets/services/proxy/ProxyConnectivityProbe.ets" "probeWorkshopBrowse" "Proxy runtime must have a Workshop connectivity probe for post-start diagnostics"
Require-Text "entry/src/main/ets/services/proxy/ProxyLatencyService.ets" "proxyConfigStore\.updateNodeDelays" "Proxy latency service must persist measured delayMs values"
Require-Text "entry/src/main/ets/services/proxy/ProxyConfigStore.ets" "updateNodeDelays" "Proxy config store must expose delayMs persistence updates"
Require-Text "entry/src/main/ets/components/ProxyNodeSheet.ets" "measureAllNodeDelays" "Proxy node sheet must wire the one-click all-node latency action"
Require-Text "entry/src/main/ets/components/ProxyNodeSheet.ets" "全部测速" "Proxy node sheet action label must clearly test all nodes"
Require-File "entry/src/main/ets/services/proxy/ProxyRealtimeSync.ets"
Require-Text "entry/src/main/ets/services/proxy/ProxyRealtimeSync.ets" "proxyDataVersion" "Proxy realtime sync must use a public AppStorage version signal"
Require-Text "entry/src/main/ets/services/proxy/ProxyConfigStore.ets" "proxyRealtimeSync\.notifyChanged" "Proxy public node store changes must broadcast realtime updates"
Require-Text "entry/src/main/ets/services/proxy/ProxySubscriptionService.ets" "restartRuntimeIfRunning" "Proxy subscription changes must refresh the running app-local core immediately"
Require-Text "entry/src/main/ets/services/proxy/ProxySubscriptionService.ets" "proxyRealtimeSync\.notifyChanged" "Proxy subscription changes must broadcast realtime updates"
Require-Text "entry/src/main/ets/pages/Index.ets" "@StorageLink\('proxyDataVersion'\).*@Watch\('onProxyDataVersionChange'\)" "Settings page must observe proxy data version changes"
Require-Text "entry/src/main/ets/components/ProxySubscriptionSheet.ets" "@StorageLink\('proxyDataVersion'\).*@Watch\('onProxyDataVersionChange'\)" "Proxy subscription manage sheet must observe proxy data version changes"
Require-Text "entry/src/main/ets/components/ProxyNodeSheet.ets" "@StorageLink\('proxyDataVersion'\).*@Watch\('onProxyDataVersionChange'\)" "Proxy node sheet must observe proxy data version changes"
Reject-Text "entry/src/main/ets/pages/SearchPage.ets" "showToast" "SearchPage still calls showToast"
Reject-Text "entry/src/main/ets/pages/MyWallpapersPage.ets" "showToast" "MyWallpapersPage still calls showToast"
Reject-Text "entry/src/main/ets/pages/DetailPage.ets" "showToast" "DetailPage still calls showToast"
Reject-Text "entry/src/main/ets/pages/Index.ets" "onDisappear: \(\): void => \{ this\.closeSettingsSheet\(\); \}" "Settings sheet onDisappear still clears sheet state unconditionally"
Reject-Text "entry/src/main/ets/pages/Index.ets" "ListItem\(\) \{ Column\(\)\.height\(24\) \}" "Settings tab still uses a too-short top spacer before account cards"
Reject-Text "entry/src/main/ets/pages/Index.ets" "router\.pushUrl\(\{ url: 'pages/ProfilePage' \}\)" "Settings Steam login still routes to embedded ProfilePage instead of opening SteamLoginSheet"
Reject-Text "entry/src/main/ets/components/ProxySubscriptionSheet.ets" "updateInterval" "Proxy subscription sheet still exposes unimplemented auto update interval UI"
Reject-Text "entry/src/main/ets/pages/Index.ets" "proxySetupStepper" "Settings proxy area still shows redundant 1/2/3 stepper despite proxy tutorial entry"
Reject-Text "entry/src/main/ets/pages/Index.ets" "proxyStepPill" "Settings proxy area still contains redundant numbered proxy step pills"
Reject-Text "entry/src/main/ets/pages/Index.ets" "closeSettingsSheet\(\);[\s\S]{0,120}handleAddSubscription" "Proxy subscription import still closes the sheet before showing import result"
Reject-Text "entry/src/main/ets/pages/Index.ets" "Text\('订阅管理'\)" "Settings proxy area still uses a single subscription management entry instead of separate add/manage entries"
Reject-Text "entry/src/main/ets/pages/Index.ets" "openProxySubscriptionSheet" "Settings proxy area still calls the old shared subscription sheet opener"
Reject-Text "entry/src/main/ets/pages/Index.ets" "PROXY_SUB_TAB" "Settings proxy area still uses old subscription tab constants"
Reject-Text "entry/src/main/ets/pages/Index.ets" "先导入订阅，再选择节点，最后开启加速" "Proxy disabled small text is too verbose"
Reject-Text "entry/src/main/ets/components/ProxySubscriptionSheet.ets" "@Prop initialTab" "Proxy subscription UI still uses an internal initialTab instead of separate bindSheets"
Reject-Text "entry/src/main/ets/components/ProxySubscriptionSheet.ets" "tabSwitcher" "Proxy subscription UI still contains an internal tab switcher"

$legacyColorPattern = "#E6E6E6|#6366F1|#818CF8"
Reject-Text "entry/src/main/ets/pages/ProfilePage.ets" $legacyColorPattern "ProfilePage still uses legacy hardcoded UI colors"
Reject-Text "entry/src/main/ets/pages/MyWallpapersPage.ets" $legacyColorPattern "MyWallpapersPage still uses legacy hardcoded UI colors"
Reject-Text "entry/src/main/ets/components/SteamLoginSheet.ets" $legacyColorPattern "SteamLoginSheet still uses legacy hardcoded UI colors"

$emojiPattern = "Text\('[^']*[🔑⭐📌📦🕐👤✅🔒📂⚠️📅📄🛒📥🌐🌍🎵🎬🖼✕][^']*'\)"
Reject-Text "entry/src/main/ets/pages/ProfilePage.ets" $emojiPattern "ProfilePage still uses emoji text as UI icons"
Reject-Text "entry/src/main/ets/pages/MyWallpapersPage.ets" $emojiPattern "MyWallpapersPage still uses emoji text as UI icons"
Reject-Text "entry/src/main/ets/components/SteamLoginSheet.ets" $emojiPattern "SteamLoginSheet still uses emoji text as UI icons"

if ($failures.Count -gt 0) {
  foreach ($failure in $failures) {
    Write-Host "UI structure check failed: $failure"
  }
  exit 1
}

Write-Host "UI structure check passed"

$proxyCheck = Join-Path $PSScriptRoot 'check-proxy-security.ps1'
if (Test-Path $proxyCheck) {
  & $powerShellCommand.Source -ExecutionPolicy Bypass -File $proxyCheck
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

$proxyTruthCheck = Join-Path $PSScriptRoot 'check-proxy-runtime-truth.ps1'
if (Test-Path $proxyTruthCheck) {
  & $powerShellCommand.Source -ExecutionPolicy Bypass -File $proxyTruthCheck
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}


$clashBuildCheck = Join-Path $PSScriptRoot 'check-clash-rs-ohos-build.ps1'
if (Test-Path $clashBuildCheck) {
  & $powerShellCommand.Source -ExecutionPolicy Bypass -File $clashBuildCheck
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}
$proxyConfigCheck = Join-Path $PSScriptRoot 'check-proxy-runtime-config.ps1'
if (Test-Path $proxyConfigCheck) {
  & $powerShellCommand.Source -ExecutionPolicy Bypass -File $proxyConfigCheck
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

$proxyLatencyRegressionCheck = Join-Path $PSScriptRoot 'check-proxy-latency-regression.ps1'
if (Test-Path $proxyLatencyRegressionCheck) {
  & $powerShellCommand.Source -ExecutionPolicy Bypass -File $proxyLatencyRegressionCheck
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

$proxyRealtimeRegressionCheck = Join-Path $PSScriptRoot 'check-proxy-realtime-regression.ps1'
if (Test-Path $proxyRealtimeRegressionCheck) {
  & $powerShellCommand.Source -ExecutionPolicy Bypass -File $proxyRealtimeRegressionCheck
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

$proxyRuntimeDiagnosticsCheck = Join-Path $PSScriptRoot 'check-proxy-runtime-diagnostics.ps1'
if (Test-Path $proxyRuntimeDiagnosticsCheck) {
  & $powerShellCommand.Source -ExecutionPolicy Bypass -File $proxyRuntimeDiagnosticsCheck
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

$proxySubscriptionRuntimeConsistencyCheck = Join-Path $PSScriptRoot 'check-proxy-subscription-runtime-consistency.ps1'
if (Test-Path $proxySubscriptionRuntimeConsistencyCheck) {
  & $powerShellCommand.Source -ExecutionPolicy Bypass -File $proxySubscriptionRuntimeConsistencyCheck
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

$proxyOrphanNodeRegressionCheck = Join-Path $PSScriptRoot 'check-proxy-orphan-node-regression.ps1'
if (Test-Path $proxyOrphanNodeRegressionCheck) {
  & $powerShellCommand.Source -ExecutionPolicy Bypass -File $proxyOrphanNodeRegressionCheck
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

$proxyOhosDnsRegressionCheck = Join-Path $PSScriptRoot 'check-proxy-ohos-dns-regression.ps1'
if (Test-Path $proxyOhosDnsRegressionCheck) {
  & $powerShellCommand.Source -ExecutionPolicy Bypass -File $proxyOhosDnsRegressionCheck
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

$proxyPreserveSniRegressionCheck = Join-Path $PSScriptRoot 'check-proxy-preserve-sni-regression.ps1'
if (Test-Path $proxyPreserveSniRegressionCheck) {
  & $powerShellCommand.Source -ExecutionPolicy Bypass -File $proxyPreserveSniRegressionCheck
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}
