param(
  [ValidateSet("watch", "once", "doctor", "help")]
  [string]$Command = "watch",
  [string]$Config = (Join-Path $PSScriptRoot "..\config.json")
)

$ErrorActionPreference = "Stop"

function Show-Help {
  @"
Codex Notion Prompt Bridge

Usage:
  .\codex-notion.cmd -Doctor
  .\codex-notion.cmd -Once
  .\codex-notion.cmd

Behavior:
  - Polls the Notion child database for Status = pending.
  - Appends a short outline to the Notion row page.
  - Starts a fresh codex exec run for that page.
  - Treats uncategorized rows like ordinary chat, without Obsidian files.
  - Stores durable output in Obsidian only when explicitly routed.
  - Writes only a short result and path back to Notion.
"@
}

function Read-Config {
  param([string]$Path)

  $resolved = Resolve-Path -LiteralPath $Path
  $loaded = Get-Content -LiteralPath $resolved.Path -Raw | ConvertFrom-Json
  return $loaded
}

$BridgeConfig = Read-Config -Path $Config
$NotionToken = $env:NOTION_TOKEN

function Get-ConfigValue {
  param($Object, [string]$Name, $Default = $null)
  if ($null -ne $Object -and $Object.PSObject.Properties.Name -contains $Name -and $null -ne $Object.$Name -and $Object.$Name -ne "") {
    return $Object.$Name
  }
  return $Default
}

function Get-ConfigBool {
  param($Object, [string]$Name, [bool]$Default = $false)
  $value = Get-ConfigValue $Object $Name $null
  if ($null -eq $value) { return $Default }
  if ($value -is [bool]) { return $value }
  return @("1", "true", "yes", "on") -contains ([string]$value).Trim().ToLowerInvariant()
}

function Get-ScratchRoot {
  $configured = Get-ConfigValue $BridgeConfig "scratchRoot" ""
  if ($configured) { return $configured }
  return (Join-Path $BridgeConfig.workspaceRoot ".state\notion-runs")
}

function Get-NotionHeaders {
  if (-not $NotionToken) {
    throw "NOTION_TOKEN is required. Share the Notion parent page with the integration, then set NOTION_TOKEN."
  }

  return @{
    "Authorization"  = "Bearer $NotionToken"
    "Notion-Version" = (Get-ConfigValue $BridgeConfig.notion "notionVersion" "2022-06-28")
    "Content-Type"   = "application/json"
  }
}

function Invoke-Notion {
  param(
    [ValidateSet("GET", "POST", "PATCH")]
    [string]$Method,
    [string]$Path,
    $Body = $null
  )

  $uri = "https://api.notion.com/v1$Path"
  $headers = Get-NotionHeaders
  if ($null -eq $Body) {
    return Invoke-RestMethod -Method $Method -Uri $uri -Headers $headers
  }

  $json = $Body | ConvertTo-Json -Depth 80 -Compress
  return Invoke-RestMethod -Method $Method -Uri $uri -Headers $headers -Body $json
}

function Test-Directory {
  param([string]$Path)
  return (Test-Path -LiteralPath $Path -PathType Container)
}

function Test-CommandAvailable {
  param([string]$Name)
  return [bool](Get-Command $Name -ErrorAction SilentlyContinue)
}

function Get-CodexSandbox {
  param([string]$Requested = "")
  if ($Requested) { return $Requested }
  return (Get-ConfigValue $BridgeConfig.codex "sandbox" "workspace-write")
}

function Get-CodexOutlineSandbox {
  $configured = Get-ConfigValue $BridgeConfig.codex "outlineSandbox" ""
  if ($configured) { return $configured }

  $runSandbox = Get-CodexSandbox
  if ($runSandbox -eq "danger-full-access") { return "danger-full-access" }
  return "workspace-write"
}

function Get-CodexReviewSandbox {
  $configured = Get-ConfigValue $BridgeConfig.codex "reviewSandbox" ""
  if ($configured) { return $configured }
  return (Get-CodexSandbox)
}

function Get-CodexAutoReview {
  return (Get-ConfigBool $BridgeConfig.codex "autoReview" $false)
}

function Invoke-CodexVersion {
  param([string]$Command)

  $previousErrorActionPreference = $ErrorActionPreference
  try {
    $ErrorActionPreference = "Continue"
    $versionOutput = & $Command --version 2>&1
    $exit = $LASTEXITCODE
  } finally {
    $ErrorActionPreference = $previousErrorActionPreference
  }

  return @{
    ExitCode = $exit
    Output   = (($versionOutput | Out-String).Trim())
  }
}

function Invoke-Doctor {
  $script:DoctorOk = $true

  function Add-Check {
    param([bool]$Pass, [string]$Name, [string]$Detail = "")
    $mark = if ($Pass) { "OK " } else { "ERR" }
    Write-Host "[$mark] $Name$(if ($Detail) { " - $Detail" })"
    if (-not $Pass) { $script:DoctorOk = $false }
  }

  Add-Check $true "PowerShell" $PSVersionTable.PSVersion.ToString()
  Add-Check (Test-CommandAvailable "node") "Node.js" "optional fallback"

  $codexCommand = Get-ConfigValue $BridgeConfig.codex "command" "codex"
  Add-Check (Test-CommandAvailable $codexCommand) "Codex CLI command" $codexCommand
  if (Test-CommandAvailable $codexCommand) {
    try {
      $codexVersion = Invoke-CodexVersion -Command $codexCommand
      Add-Check ($codexVersion.ExitCode -eq 0) "Codex CLI execution" $codexVersion.Output
    } catch {
      Add-Check $false "Codex CLI execution" $_.Exception.Message
    }
  }
  Add-Check $true "Codex final sandbox" (Get-CodexSandbox)
  Add-Check $true "Codex outline sandbox" (Get-CodexOutlineSandbox)
  Add-Check $true "Codex auto review" $(if (Get-CodexAutoReview) { "enabled" } else { "disabled" })
  if (Get-CodexAutoReview) {
    Add-Check $true "Codex review sandbox" (Get-CodexReviewSandbox)
    Add-Check (Test-CommandAvailable "git") "Git" "required for auto review"
  }

  Add-Check (Test-Directory $BridgeConfig.workspaceRoot) "workspaceRoot" $BridgeConfig.workspaceRoot
  Add-Check (Test-Directory $BridgeConfig.vaultRoot) "vaultRoot" $BridgeConfig.vaultRoot
  Add-Check ([bool]$BridgeConfig.notion.parentPageId) "Notion parent page ID" $BridgeConfig.notion.parentPageId
  Add-Check ([bool]$BridgeConfig.notion.databaseId) "Notion database ID" $BridgeConfig.notion.databaseId
  Add-Check ([bool]$BridgeConfig.notion.dataSourceId) "Notion data source ID" $BridgeConfig.notion.dataSourceId

  if (-not $NotionToken) {
    Add-Check $false "NOTION_TOKEN" "not set"
  } else {
    Add-Check $true "NOTION_TOKEN" "set"
    try {
      $page = Invoke-Notion -Method GET -Path "/pages/$($BridgeConfig.notion.parentPageId)"
      Add-Check ([bool]$page.id) "Notion parent page access" $page.id
    } catch {
      Add-Check $false "Notion parent page access" $_.Exception.Message
    }

    try {
      [void](Get-PendingPages)
      Add-Check $true "Notion chat database access" $BridgeConfig.notion.databaseId
    } catch {
      Add-Check $false "Notion chat database access" $_.Exception.Message
    }
  }

  if ($script:DoctorOk) {
    Write-Host "Doctor passed."
    return $true
  }

  Write-Host "Doctor found setup issues."
  return $false
}

function Get-PendingPages {
  $body = @{
    filter = @{
      property = "Status"
      select   = @{ equals = "pending" }
    }
    sorts = @(
      @{
        timestamp = "created_time"
        direction = "ascending"
      }
    )
    page_size = [int](Get-ConfigValue $BridgeConfig "maxTasksPerPoll" 1)
  }

  try {
    $result = Invoke-Notion -Method POST -Path "/databases/$($BridgeConfig.notion.databaseId)/query" -Body $body
    return @($result.results)
  } catch {
    if (-not $BridgeConfig.notion.dataSourceId) {
      throw
    }
    $result = Invoke-Notion -Method POST -Path "/data_sources/$($BridgeConfig.notion.dataSourceId)/query" -Body $body
    return @($result.results)
  }
}

function Get-PlainText {
  param($RichText)
  if ($null -eq $RichText) { return "" }
  return (@($RichText) | ForEach-Object {
    if ($_.plain_text) { $_.plain_text }
    elseif ($_.text -and $_.text.content) { $_.text.content }
    else { "" }
  }) -join ""
}

function Get-PageTitle {
  param($Page)
  return (Get-PlainText $Page.properties.Name.title).Trim()
}

function Get-SelectName {
  param($Page, [string]$Property)
  if ($Page.properties.$Property -and $Page.properties.$Property.select) {
    return $Page.properties.$Property.select.name
  }
  return ""
}

function Get-RichTextProperty {
  param($Page, [string]$Property)
  if ($Page.properties.$Property -and $Page.properties.$Property.rich_text) {
    return (Get-PlainText $Page.properties.$Property.rich_text).Trim()
  }
  return ""
}

function Get-BlockChildren {
  param([string]$BlockId)

  $results = @()
  $cursor = $null
  do {
    $query = "?page_size=100"
    if ($cursor) {
      $query += "&start_cursor=$([uri]::EscapeDataString($cursor))"
    }
    $response = Invoke-Notion -Method GET -Path "/blocks/$BlockId/children$query"
    $results += @($response.results)
    $cursor = if ($response.has_more) { $response.next_cursor } else { $null }
  } while ($cursor)

  return $results
}

function Convert-BlockToMarkdown {
  param($Block, [int]$Depth = 0)

  $indent = "  " * $Depth
  $data = $Block.($Block.type)
  $text = ""
  if ($data -and $data.rich_text) {
    $text = Get-PlainText $data.rich_text
  }

  $current = switch ($Block.type) {
    "paragraph" {
      if ($text) { "$indent$text" } else { "" }
    }
    "heading_1" { "$indent# $text" }
    "heading_2" { "$indent## $text" }
    "heading_3" { "$indent### $text" }
    "bulleted_list_item" { "$indent- $text" }
    "numbered_list_item" { "$indent1. $text" }
    "to_do" {
      $checked = if ($data.checked) { "x" } else { " " }
      "$indent- [$checked] $text"
    }
    "quote" { "$indent> $text" }
    "code" {
      $language = if ($data.language) { $data.language } else { "" }
      $fence = '```'
      "$indent$fence$language`n$text`n$indent$fence"
    }
    "child_page" { "$indent# $($data.title)" }
    "child_database" { "$indent[database: $($data.title)]" }
    "divider" { "$indent---" }
    default {
      if ($text) { "$indent$text" } else { "" }
    }
  }

  $parts = @()
  if ($current) { $parts += $current }
  if ($Block.has_children -and $Block.type -ne "child_database") {
    foreach ($child in Get-BlockChildren -BlockId $Block.id) {
      $childMarkdown = Convert-BlockToMarkdown -Block $child -Depth ($Depth + 1)
      if ($childMarkdown) { $parts += $childMarkdown }
    }
  }

  return ($parts -join "`n")
}

function Get-PageMarkdown {
  param([string]$PageId)

  $parts = @()
  foreach ($block in Get-BlockChildren -BlockId $PageId) {
    $markdown = Convert-BlockToMarkdown -Block $block -Depth 0
    if ($markdown) { $parts += $markdown }
  }

  return (($parts -join "`n").Trim())
}

function Split-Text {
  param([string]$Text, [int]$Size = 1800)
  if (-not $Text) { return @("") }
  $chunks = @()
  for ($i = 0; $i -lt $Text.Length; $i += $Size) {
    $length = [Math]::Min($Size, $Text.Length - $i)
    $chunks += $Text.Substring($i, $length)
  }
  return $chunks
}

function New-RichTextValue {
  param([string]$Text)
  $items = @()
  foreach ($chunk in (Split-Text -Text $Text -Size 1900 | Select-Object -First 90)) {
    $items += @{
      type = "text"
      text = @{ content = $chunk }
    }
  }
  return @{ rich_text = $items }
}

function New-SelectValue {
  param([string]$Name)
  return @{ select = @{ name = $Name } }
}

function New-DateValue {
  param([datetime]$Date)
  return @{ date = @{ start = $Date.ToUniversalTime().ToString("o") } }
}

function Update-PageProperties {
  param([string]$PageId, [hashtable]$Properties)
  [void](Invoke-Notion -Method PATCH -Path "/pages/$PageId" -Body @{ properties = $Properties })
}

function New-ParagraphBlocks {
  param([string]$Text)

  $blocks = @()
  $paragraphs = [regex]::Split([string]$Text, "(`r?`n){2,}") | Where-Object { $_.Trim() }
  foreach ($paragraph in $paragraphs) {
    foreach ($chunk in Split-Text -Text $paragraph.Trim() -Size 1800) {
      $blocks += @{
        object    = "block"
        type      = "paragraph"
        paragraph = @{
          rich_text = @(
            @{
              type = "text"
              text = @{ content = $chunk }
            }
          )
        }
      }
    }
  }

  if (-not $blocks.Count) {
    $blocks += @{
      object    = "block"
      type      = "paragraph"
      paragraph = @{
        rich_text = @(
          @{
            type = "text"
            text = @{ content = "(empty)" }
          }
        )
      }
    }
  }

  return @($blocks | Select-Object -First 95)
}

function Add-NotionSection {
  param([string]$PageId, [string]$Title, [string]$Body)

  $children = @(
    @{
      object    = "block"
      type      = "heading_2"
      heading_2 = @{
        rich_text = @(
          @{
            type = "text"
            text = @{ content = (Limit-Text $Title 1800) }
          }
        )
      }
    }
  )
  $children += New-ParagraphBlocks -Text $Body

  for ($i = 0; $i -lt $children.Count; $i += 90) {
    $chunk = @($children[$i..([Math]::Min($i + 89, $children.Count - 1))])
    [void](Invoke-Notion -Method PATCH -Path "/blocks/$PageId/children" -Body @{ children = $chunk })
  }
}

function Read-Metadata {
  param([string]$Markdown)

  $metadata = @{
    project = ""
    area    = ""
    type    = ""
    mode    = ""
  }

  foreach ($line in [regex]::Split($Markdown, "`r?`n")) {
    $match = [regex]::Match($line, "^\s*(Project|Area|Type|Mode):\s*(.+?)\s*$", "IgnoreCase")
    if ($match.Success) {
      $metadata[$match.Groups[1].Value.ToLowerInvariant()] = $match.Groups[2].Value.Trim()
    }
  }

  return $metadata
}

function Get-Mode {
  param($Page, [hashtable]$Metadata, [string]$Markdown)

  if ($Metadata.mode) { return $Metadata.mode.ToLowerInvariant() }
  $propMode = Get-SelectName -Page $Page -Property "Mode"
  if ($propMode) { return $propMode.ToLowerInvariant() }
  if ($Markdown -match "\bfile-heavy\b") { return "file-heavy" }
  if ($Markdown -match "\bquick\b") { return "quick" }
  return "full"
}

function Get-SafeSegment {
  param([string]$Value)
  $clean = ([string]$Value).Trim()
  foreach ($char in [IO.Path]::GetInvalidFileNameChars()) {
    $clean = $clean.Replace([string]$char, "-")
  }
  $clean = [regex]::Replace($clean, "\s+", " ")
  $clean = [regex]::Replace($clean, "\.+$", "")
  if ($clean.Length -gt 90) { $clean = $clean.Substring(0, 90).Trim() }
  if (-not $clean -or $clean -eq "." -or $clean -eq "..") { return "untitled" }
  return $clean
}

function Assert-UnderVault {
  param([string]$Target)

  $vault = [IO.Path]::GetFullPath($BridgeConfig.vaultRoot)
  $full = [IO.Path]::GetFullPath($Target)
  if (-not $full.StartsWith($vault, [StringComparison]::OrdinalIgnoreCase)) {
    throw "Refusing to write outside vaultRoot: $Target"
  }
}

function Assert-UnderWorkspace {
  param([string]$Target)

  $workspace = [IO.Path]::GetFullPath($BridgeConfig.workspaceRoot)
  $full = [IO.Path]::GetFullPath($Target)
  if (-not $full.StartsWith($workspace, [StringComparison]::OrdinalIgnoreCase)) {
    throw "Refusing to write scratch artifacts outside workspaceRoot: $Target"
  }
}

function Get-Timestamp {
  param([datetime]$Date)
  return $Date.ToString("yyyyMMdd-HHmmss")
}

function Get-RunDirectory {
  param([string]$Title, [datetime]$StartedAt)

  $scratchRoot = Get-ScratchRoot
  Assert-UnderWorkspace -Target $scratchRoot
  New-Item -ItemType Directory -Force -Path $scratchRoot | Out-Null

  $taskName = Get-SafeSegment $(if ($Title) { $Title } else { "codex-chat" })
  $runDir = Join-Path $scratchRoot "$(Get-Timestamp $StartedAt)-$taskName"
  $counter = 2
  while (Test-Path -LiteralPath $runDir) {
    $runDir = Join-Path $scratchRoot "$(Get-Timestamp $StartedAt)-$taskName-$counter"
    $counter += 1
  }

  New-Item -ItemType Directory -Force -Path $runDir | Out-Null
  return $runDir
}

function Get-OutputDirectory {
  param($Page, [string]$Title, [string]$Markdown, [hashtable]$Metadata)

  $existing = Get-RichTextProperty -Page $Page -Property "Obsidian Path"
  if ($existing) {
    $path = if ([IO.Path]::IsPathRooted($existing)) { $existing } else { Join-Path $BridgeConfig.vaultRoot $existing }
    Assert-UnderVault -Target $path
    New-Item -ItemType Directory -Force -Path $path | Out-Null
    return $path
  }

  $taskName = Get-SafeSegment $(if ($Title) { $Title } else { "codex-chat" })

  if ($Metadata.project) {
    $base = Join-Path $BridgeConfig.vaultRoot ("01 Projects\" + (Get-SafeSegment $Metadata.project) + "\AI Outputs")
  } elseif ($Metadata.area) {
    $base = Join-Path $BridgeConfig.vaultRoot ("02 Areas\" + (Get-SafeSegment $Metadata.area) + "\AI Outputs")
  } elseif ($Metadata.type -and $Metadata.type.ToLowerInvariant() -eq "experiment") {
    $base = Join-Path $BridgeConfig.vaultRoot "03 Resources\AI Outputs\Experiments"
  } else {
    return ""
  }

  Assert-UnderVault -Target $base
  $outputDir = Join-Path $base $taskName
  if (Test-Path -LiteralPath $outputDir) {
    $outputDir = Join-Path $base "$taskName-$(Get-Timestamp (Get-Date))"
  }

  Assert-UnderVault -Target $outputDir
  New-Item -ItemType Directory -Force -Path $outputDir | Out-Null
  return $outputDir
}

function Write-TextFile {
  param([string]$Path, [string]$Text)
  New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Path) | Out-Null
  Set-Content -LiteralPath $Path -Value $Text -Encoding UTF8
}

function Add-Log {
  param([string]$Path, [string]$Text)
  if (-not $Path) { return }
  New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Path) | Out-Null
  Add-Content -LiteralPath $Path -Value $Text -Encoding UTF8
}

function Limit-Text {
  param([string]$Text, [int]$MaxChars)
  if ($null -eq $Text) { return "" }
  if ($Text.Length -le $MaxChars) { return $Text }
  return $Text.Substring(0, [Math]::Max(0, $MaxChars - 120)) + "`n`n[Truncated for Notion. Full output is in Obsidian.]"
}

function Get-FirstLines {
  param([string]$Text, [int]$Count)
  return (([regex]::Split([string]$Text, "`r?`n") | Where-Object { $_.Trim() } | Select-Object -First $Count) -join "`n")
}

function Get-Summary {
  param([string]$Text)
  $lines = [regex]::Split([string]$Text, "`r?`n") |
    ForEach-Object { $_.Trim() } |
    Where-Object { $_ -and $_ -notmatch '^```' } |
    Select-Object -First 5
  $summary = ($lines -join "`n")
  if (-not $summary) { $summary = "Completed." }
  return (Limit-Text $summary 1200)
}

function New-StrictNotionOutput {
  param([string]$Summary, [string]$Files, [ValidateSet("done", "error")] [string]$Status)
  return "Summary:`n$Summary`n`nFiles:`n$Files`n`nStatus:`n$Status"
}

function New-OutlinePrompt {
  param([string]$Title, [string]$Markdown, [string]$OutputTarget, [string]$Mode)
  return @"
You are preparing a concise execution outline for a Notion-sourced Codex chat.
Do not make file edits. Do not run commands unless absolutely necessary to understand the prompt.
Return only these sections: Understanding, Plan, Outputs, Assumptions.
Keep it under 20 lines.

Chat title: $Title
Mode: $Mode
Output target: $OutputTarget

Notion page content:
$Markdown
"@
}

function New-ExecutionPrompt {
  param(
    [string]$Title,
    [string]$Markdown,
    [string]$OutputDir,
    [string]$Mode,
    [hashtable]$Metadata,
    [string]$Outline,
    [bool]$HasObsidianOutput
  )

  $outputRule = if ($HasObsidianOutput) {
    "An explicit Obsidian output directory was requested. Save only durable user-requested deliverables there. If the prompt establishes durable context, sort it into the normal existing project, area, or resource note and mark only that specific entry with *ACQUIRED FROM NOTION*. Do not create a central Notion-acquired context note. Do not save prompt.md, outline.md, log.txt, timestamped run files, transcripts, or bridge scratch artifacts there."
  } else {
    "No Obsidian output directory was requested. Treat this like a normal Codex chat: answer the prompt, but do not create or update Obsidian notes/files for this chat."
  }
  $outputTarget = if ($HasObsidianOutput) { $OutputDir } else { "chat-only; no Obsidian output directory" }

  return @"
You are executing a prompt that came from the user's Notion mobile prompt page.

System boundaries:
- Notion is only the input/status surface. Do not create Notion pages or store durable knowledge in Notion.
- Obsidian is a curated memory/output system, not a transcript or scratch dump.
- $outputRule
- Avoid destructive commands.
- Keep your final response concise because it will be copied back into Notion.

Chat title: $Title
Mode: $Mode
Project metadata: $($Metadata.project)
Area metadata: $($Metadata.area)
Type metadata: $($Metadata.type)
Output target: $outputTarget

Execution outline already shown to the user in Notion:
$Outline

Notion page content to treat as the user prompt/conversation:
$Markdown
"@
}

function New-AutoReviewPrompt {
  param([string]$Title, [string]$Markdown)
  return @"
This is an automatic review pass for a Codex run triggered from Notion.
Review the uncommitted changes in the current repository.
Prioritize bugs, regressions, security issues, data loss, and missing tests.
If there are no findings, say that clearly and keep the response concise.

Original Notion chat title: $Title

Original Notion prompt:
$Markdown
"@
}

function Add-CodexSandboxArgs {
  param([array]$Args, [string]$Sandbox)

  if ($Sandbox -eq "danger-full-access") {
    return @($Args + "--dangerously-bypass-approvals-and-sandbox")
  }
  if ($Sandbox -eq "full-auto") {
    return @($Args + "--full-auto")
  }
  return @($Args + @("--sandbox", $Sandbox))
}

function Invoke-Codex {
  param(
    [string]$Prompt,
    [string]$OutputLastMessageFile,
    [string]$LogFile,
    [string]$Sandbox = "",
    [bool]$AllowVaultWrite = $false
  )

  $codexCommand = Get-ConfigValue $BridgeConfig.codex "command" "codex"
  if (-not (Get-Command $codexCommand -ErrorAction SilentlyContinue)) {
    throw "Configured Codex command was not found: $codexCommand"
  }

  $codexArgs = @(
    "exec",
    "-C", $BridgeConfig.workspaceRoot
  )
  if ($AllowVaultWrite) {
    $codexArgs += @("--add-dir", $BridgeConfig.vaultRoot)
  }
  $sandboxMode = Get-CodexSandbox -Requested $Sandbox
  $codexArgs = Add-CodexSandboxArgs -Args $codexArgs -Sandbox $sandboxMode
  $codexArgs += @("--output-last-message", $OutputLastMessageFile)

  $model = Get-ConfigValue $BridgeConfig.codex "model" ""
  if ($model) {
    $codexArgs += @("--model", $model)
  }
  $codexArgs += "-"

  Add-Log -Path $LogFile -Text "codex $($codexArgs -join ' ')"
  $tempPrompt = Join-Path (Split-Path -Parent $OutputLastMessageFile) "prompt-input.tmp.md"
  Set-Content -LiteralPath $tempPrompt -Value $Prompt -Encoding UTF8

  Push-Location $BridgeConfig.workspaceRoot
  $previousErrorActionPreference = $ErrorActionPreference
  try {
    $ErrorActionPreference = "Continue"
    $output = Get-Content -LiteralPath $tempPrompt -Raw | & $codexCommand @codexArgs 2>&1
    $exit = $LASTEXITCODE
  } finally {
    $ErrorActionPreference = $previousErrorActionPreference
    Pop-Location
  }

  Add-Log -Path $LogFile -Text (($output | Out-String).TrimEnd())
  Remove-Item -LiteralPath $tempPrompt -Force -ErrorAction SilentlyContinue

  if ($exit -ne 0) {
    throw "codex exited with code ${exit}: $(Limit-Text (($output | Out-String).Trim()) 2000)"
  }

  if (Test-Path -LiteralPath $OutputLastMessageFile) {
    return (Get-Content -LiteralPath $OutputLastMessageFile -Raw).Trim()
  }

  return (($output | Out-String).Trim())
}

function Test-WorkspaceHasReviewableChanges {
  param([string]$LogFile)

  if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
    Add-Log -Path $LogFile -Text "Auto review skipped: git was not found."
    return $false
  }

  $previousErrorActionPreference = $ErrorActionPreference
  try {
    $ErrorActionPreference = "Continue"
    $status = & git -C $BridgeConfig.workspaceRoot status --porcelain 2>&1
    $exit = $LASTEXITCODE
  } finally {
    $ErrorActionPreference = $previousErrorActionPreference
  }

  if ($exit -ne 0) {
    Add-Log -Path $LogFile -Text "Auto review skipped: git status failed: $(($status | Out-String).Trim())"
    return $false
  }

  return [bool]((($status | Out-String).Trim()))
}

function Invoke-CodexReview {
  param(
    [string]$Prompt,
    [string]$OutputLastMessageFile,
    [string]$LogFile,
    [string]$Sandbox = ""
  )

  $codexCommand = Get-ConfigValue $BridgeConfig.codex "command" "codex"
  if (-not (Get-Command $codexCommand -ErrorAction SilentlyContinue)) {
    throw "Configured Codex command was not found: $codexCommand"
  }

  $codexArgs = @("exec", "review", "--uncommitted")
  $sandboxMode = Get-CodexSandbox -Requested $Sandbox
  $codexArgs = Add-CodexSandboxArgs -Args $codexArgs -Sandbox $sandboxMode
  $codexArgs += @("--output-last-message", $OutputLastMessageFile)

  $model = Get-ConfigValue $BridgeConfig.codex "model" ""
  if ($model) {
    $codexArgs += @("--model", $model)
  }
  $codexArgs += "-"

  Add-Log -Path $LogFile -Text "codex $($codexArgs -join ' ')"
  $tempPrompt = Join-Path (Split-Path -Parent $OutputLastMessageFile) "review-input.tmp.md"
  Set-Content -LiteralPath $tempPrompt -Value $Prompt -Encoding UTF8

  Push-Location $BridgeConfig.workspaceRoot
  $previousErrorActionPreference = $ErrorActionPreference
  try {
    $ErrorActionPreference = "Continue"
    $output = Get-Content -LiteralPath $tempPrompt -Raw | & $codexCommand @codexArgs 2>&1
    $exit = $LASTEXITCODE
  } finally {
    $ErrorActionPreference = $previousErrorActionPreference
    Pop-Location
  }

  Add-Log -Path $LogFile -Text (($output | Out-String).TrimEnd())
  Remove-Item -LiteralPath $tempPrompt -Force -ErrorAction SilentlyContinue

  if ($exit -ne 0) {
    throw "codex review exited with code ${exit}: $(Limit-Text (($output | Out-String).Trim()) 2000)"
  }

  if (Test-Path -LiteralPath $OutputLastMessageFile) {
    return (Get-Content -LiteralPath $OutputLastMessageFile -Raw).Trim()
  }

  return (($output | Out-String).Trim())
}

function Invoke-ChatPage {
  param($Page)

  $pageId = $Page.id
  $title = Get-PageTitle -Page $Page
  if (-not $title) { $title = "Untitled Codex Chat" }

  $startedAt = Get-Date
  $outputDir = ""
  $logFile = ""

  try {
    Update-PageProperties -PageId $pageId -Properties @{
      Status     = New-SelectValue "outlining"
      "Last Run" = New-DateValue $startedAt
    }

    $markdown = Get-PageMarkdown -PageId $pageId
    $metadata = Read-Metadata -Markdown $markdown
    $mode = Get-Mode -Page $Page -Metadata $metadata -Markdown $markdown
    $outputDir = Get-OutputDirectory -Page $Page -Title $title -Markdown $markdown -Metadata $metadata
    $hasObsidianOutput = [bool]$outputDir
    $runDir = Get-RunDirectory -Title $title -StartedAt $startedAt
    $runsDir = Join-Path $runDir "runs"
    New-Item -ItemType Directory -Force -Path $runsDir | Out-Null
    $logFile = Join-Path $runDir "log.txt"
    $outputTarget = if ($hasObsidianOutput) { $outputDir } else { "chat-only; no Obsidian output directory" }

    Write-TextFile -Path (Join-Path $runDir "prompt.md") -Text $markdown
    Add-Log -Path $logFile -Text "Started $($startedAt.ToUniversalTime().ToString('o'))"
    Add-Log -Path $logFile -Text "Notion page: $pageId"
    Add-Log -Path $logFile -Text "Mode: $mode"
    Add-Log -Path $logFile -Text "Scratch directory: $runDir"
    Add-Log -Path $logFile -Text "Output target: $outputTarget"

    $stamp = Get-Timestamp $startedAt
    $outlineFile = Join-Path $runDir "outline.md"
    $runOutlineFile = Join-Path $runsDir "$stamp-outline.md"
    $outlinePrompt = New-OutlinePrompt -Title $title -Markdown $markdown -OutputTarget $outputTarget -Mode $mode
    $outline = Invoke-Codex -Prompt $outlinePrompt -OutputLastMessageFile $runOutlineFile -LogFile $logFile -Sandbox (Get-CodexOutlineSandbox) -AllowVaultWrite $false
    Write-TextFile -Path $outlineFile -Text $outline
    Add-NotionSection -PageId $pageId -Title "Codex Outline - $($startedAt.ToUniversalTime().ToString('yyyy-MM-dd HH:mm:ss')) UTC" -Body $outline

    Update-PageProperties -PageId $pageId -Properties @{
      Status          = New-SelectValue "running"
      "Obsidian Path" = New-RichTextValue $(if ($hasObsidianOutput) { $outputDir } else { "" })
      Summary         = New-RichTextValue (Get-FirstLines -Text $outline -Count 3)
    }

    $finalFile = Join-Path $runDir "output.md"
    $runFinalFile = Join-Path $runsDir "$stamp-output.md"
    $executionPrompt = New-ExecutionPrompt -Title $title -Markdown $markdown -OutputDir $outputDir -Mode $mode -Metadata $metadata -Outline $outline -HasObsidianOutput $hasObsidianOutput
    $finalMessage = Invoke-Codex -Prompt $executionPrompt -OutputLastMessageFile $runFinalFile -LogFile $logFile -Sandbox (Get-ConfigValue $BridgeConfig.codex "sandbox" "workspace-write") -AllowVaultWrite $hasObsidianOutput
    Write-TextFile -Path $finalFile -Text $finalMessage

    $reviewMessage = ""
    if (Get-CodexAutoReview) {
      if (Test-WorkspaceHasReviewableChanges -LogFile $logFile) {
        $reviewFile = Join-Path $runDir "review.md"
        $runReviewFile = Join-Path $runsDir "$stamp-review.md"
        $reviewPrompt = New-AutoReviewPrompt -Title $title -Markdown $markdown
        try {
          $reviewMessage = Invoke-CodexReview -Prompt $reviewPrompt -OutputLastMessageFile $runReviewFile -LogFile $logFile -Sandbox (Get-CodexReviewSandbox)
          Write-TextFile -Path $reviewFile -Text $reviewMessage
        } catch {
          $reviewMessage = "Auto review failed: $($_.Exception.Message)"
          Add-Log -Path $logFile -Text "WARNING $reviewMessage"
        }
      } else {
        Add-Log -Path $logFile -Text "Auto review skipped: no reviewable git changes."
      }
    }

    $summary = Get-Summary -Text $finalMessage
    $filesForNotion = if ($hasObsidianOutput) { $outputDir } else { "No Obsidian output. Chat-only result is in this Notion page." }
    $notionOutput = New-StrictNotionOutput -Summary $summary -Files $filesForNotion -Status "done"
    $visibleMessage = if ($reviewMessage) { "$finalMessage`n`nCodex auto review:`n$reviewMessage" } else { $finalMessage }
    $visibleResult = "$notionOutput`n`nCodex message:`n$(Limit-Text $visibleMessage ([int](Get-ConfigValue $BridgeConfig 'notionResultMaxChars' 6000)))"

    Add-NotionSection -PageId $pageId -Title "Codex Result - $((Get-Date).ToUniversalTime().ToString('yyyy-MM-dd HH:mm:ss')) UTC" -Body $visibleResult
    Update-PageProperties -PageId $pageId -Properties @{
      Status          = New-SelectValue "done"
      Summary         = New-RichTextValue $summary
      Output          = New-RichTextValue $notionOutput
      "Obsidian Path" = New-RichTextValue $(if ($hasObsidianOutput) { $outputDir } else { "" })
      "Last Run"      = New-DateValue (Get-Date)
    }

    Add-Log -Path $logFile -Text "Done $((Get-Date).ToUniversalTime().ToString('o'))"
    Write-Host "Done: $title -> $outputTarget"
  } catch {
    $message = $_.Exception.Message
    Write-Warning "Error processing ${title}: $message"
    if ($logFile) {
      Add-Log -Path $logFile -Text "ERROR $((Get-Date).ToUniversalTime().ToString('o')): $message"
    }

    $files = if ($outputDir) { $outputDir } else { "No Obsidian output directory created." }
    $notionOutput = New-StrictNotionOutput -Summary (Limit-Text $message 700) -Files $files -Status "error"

    try { Add-NotionSection -PageId $pageId -Title "Codex Error - $((Get-Date).ToUniversalTime().ToString('yyyy-MM-dd HH:mm:ss')) UTC" -Body $notionOutput } catch {}
    try {
      $props = @{
        Status     = New-SelectValue "error"
        Summary    = New-RichTextValue (Limit-Text $message 700)
        Output     = New-RichTextValue $notionOutput
        "Last Run" = New-DateValue (Get-Date)
      }
      if ($outputDir) { $props["Obsidian Path"] = New-RichTextValue $outputDir }
      Update-PageProperties -PageId $pageId -Properties $props
    } catch {}
  }
}

function Invoke-PollOnce {
  $pages = Get-PendingPages
  if (-not $pages -or $pages.Count -eq 0) {
    Write-Host "[$((Get-Date).ToUniversalTime().ToString('o'))] No pending Codex chats."
    return
  }

  foreach ($page in $pages) {
    Invoke-ChatPage -Page $page
  }
}

if ($Command -eq "help") {
  Show-Help
  exit 0
}

if ($Command -eq "doctor") {
  if (Invoke-Doctor) { exit 0 } else { exit 1 }
}

if (-not $NotionToken) {
  throw "NOTION_TOKEN is required. Share the Notion parent page with the integration, then set NOTION_TOKEN."
}

if (-not (Test-Directory $BridgeConfig.workspaceRoot)) {
  throw "workspaceRoot is not a directory: $($BridgeConfig.workspaceRoot)"
}

if (-not (Test-Directory $BridgeConfig.vaultRoot)) {
  throw "vaultRoot is not a directory: $($BridgeConfig.vaultRoot)"
}

if ($Command -eq "once") {
  Invoke-PollOnce
  exit 0
}

$pollSeconds = [int](Get-ConfigValue $BridgeConfig "pollSeconds" 60)
Write-Host "Watching Notion database $($BridgeConfig.notion.databaseId). Polling every ${pollSeconds}s."
while ($true) {
  Invoke-PollOnce
  Start-Sleep -Seconds $pollSeconds
}
