[CmdletBinding()]
param(
  [string]$FixtureRoot,
  [string]$CaptureOut,
  [switch]$Inert
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'SessionApp.Core.ps1')
$script:AppRoot = if ($FixtureRoot) { [IO.Path]::GetFullPath($FixtureRoot) } else { $script:ProjectRoot }
if ($FixtureRoot) {
  $fixtureFull = [IO.Path]::GetFullPath($FixtureRoot).TrimEnd('\','/')
  $projectFull = [IO.Path]::GetFullPath($script:ProjectRoot).TrimEnd('\','/')
  if ($fixtureFull -ieq $projectFull) { throw 'FixtureRoot deve ser uma cópia descartável, nunca o projeto real.' }
}
if ($Inert -and -not $FixtureRoot) { throw '-Inert exige um -FixtureRoot descartável.' }
$script:InertMode = [bool]$Inert -or [bool]$FixtureRoot
$script:Loading = $false
$script:Dirty = $false
$script:Running = $false
$script:LaunchBusy = $false
$script:ExternalConflict = $false
$script:PreviewIssues = @()
$script:State = $null
$script:Revision = $null
$script:Process = $null
$script:SettingsLock = $null
$script:Mutex = $null
$script:MutexHeld = $false
$script:ProcessTimer = $null
$script:TextTimer = $null
$script:ToggleTimer = $null
$script:InputControls = @()
$script:KeyControls = @{}
$script:KeyErrors = @{}
$script:ConfirmAccepted = $false
function Get-Control {
  param([string]$Name)
  $script:Window.FindName($Name)
}
function Get-Mode {
  if ($script:FinishMode.IsChecked -eq $true) { 'finish' } else { 'setup' }
}
function Get-ScriptMissing {
  $name = if ((Get-Mode) -eq 'setup') { 'setup_session.bat' } else { 'finish_session.bat' }
  -not (Test-Path -LiteralPath (Join-Path $script:AppRoot $name) -PathType Leaf)
}
function Set-SaveState {
  param([string]$Text, [string]$Kind = '')
  $script:SaveStatus.Text = $Text
  $script:SaveStatus.Foreground = switch ($Kind) {
    'ok' { $script:BrushGreen }
    'dirty' { $script:BrushAmber }
    'error' { $script:BrushDanger }
    default { $script:BrushMuted }
  }
}
function Set-Banner {
  param(
    [string]$Kind,
    [string]$Title,
    [string]$Text,
    [bool]$ShowRetry = $false,
    [bool]$ShowReload = $false
  )
  $script:Notice.Visibility = 'Visible'
  $script:NoticeTitle.Text = $Title
  $script:NoticeText.Text = $Text
  $script:NoticeRetry.Visibility = if ($ShowRetry) { 'Visible' } else { 'Collapsed' }
  $script:NoticeReload.Visibility = if ($ShowReload) { 'Visible' } else { 'Collapsed' }
  switch ($Kind) {
    'warning' {
      $script:Notice.Background = $script:BrushAmberBg
      $script:Notice.BorderBrush = $script:BrushAmber
      $script:NoticeTitle.Foreground = $script:BrushAmber
    }
    'error' {
      $script:Notice.Background = $script:BrushDangerBg
      $script:Notice.BorderBrush = $script:BrushDanger
      $script:NoticeTitle.Foreground = $script:BrushDanger
    }
    default {
      $script:Notice.Background = $script:BrushGreenTint
      $script:Notice.BorderBrush = $script:BrushGreen
      $script:NoticeTitle.Foreground = $script:BrushGreenDark
    }
  }
}
function Hide-Banner {
  $script:Notice.Visibility = 'Collapsed'
}
function Set-FormEnabled {
  param([bool]$Enabled)
  foreach ($control in $script:InputControls) { $control.IsEnabled = $Enabled }
  $script:SetupMode.IsEnabled = $Enabled
  $script:FinishMode.IsEnabled = $Enabled
}
function Read-UiValues {
  $values = @{}
  foreach ($setting in $script:UiSettings) {
    $control = $script:KeyControls[$setting.Key]
    if ($setting.Kind -eq 'boolean') {
      $values[$setting.Key] = $control.IsChecked -eq $true
    } else {
      $values[$setting.Key] = [string]$control.Text
    }
  }
  $values
}
function Set-UiValues {
  param($Values)
  $script:Loading = $true
  try {
    foreach ($setting in $script:UiSettings) {
      $control = $script:KeyControls[$setting.Key]
      if ($setting.Kind -eq 'boolean') {
        $control.IsChecked = $Values[$setting.Key] -eq $true
      } else {
        $control.Text = [string]$Values[$setting.Key]
      }
    }
  } finally {
    $script:Loading = $false
  }
}
function Clear-FieldErrors {
  foreach ($key in $script:KeyErrors.Keys) {
    $errorControl = $script:KeyErrors[$key]
    $errorControl.Text = ''
    $errorControl.Visibility = 'Collapsed'
    $script:KeyControls[$key].BorderBrush = $script:BrushLineStrong
    $script:KeyControls[$key].BorderThickness = [System.Windows.Thickness]::new(1)
  }
}
function Apply-FieldErrors {
  param($Issues)
  Clear-FieldErrors
  $seen = @{}
  foreach ($issue in $Issues) {
    if (-not $issue.Key -or $seen.ContainsKey($issue.Key)) { continue }
    $seen[$issue.Key] = $true
    if ($script:KeyErrors.ContainsKey($issue.Key)) {
      $script:KeyErrors[$issue.Key].Text = $issue.Message
      $script:KeyErrors[$issue.Key].Visibility = 'Visible'
      $script:KeyControls[$issue.Key].BorderBrush = $script:BrushDanger
      $script:KeyControls[$issue.Key].BorderThickness = [System.Windows.Thickness]::new(2)
    }
  }
}
function Set-ImpactItems {
  param($Impact)
  $items = @()
  foreach ($item in $Impact.Items) {
    $brush = switch ($item.Severity) {
      'danger' { $script:BrushDanger }
      'warning' { $script:BrushAmber }
      default { $script:BrushGreen }
    }
    $items += [pscustomobject]@{ Text=$item.Text; Brush=$brush }
  }
  $script:ImpactList.ItemsSource = $items
  $lead = $Impact.Items | Where-Object { $_.Severity -eq 'danger' } | Select-Object -First 1
  if (-not $lead) { $lead = $Impact.Items | Where-Object { $_.Severity -eq 'warning' } | Select-Object -First 1 }
  if (-not $lead) { $lead = $Impact.Items | Select-Object -First 1 }
  if ($lead) {
    $script:ImpactLead.Text = $lead.Text
    $script:ImpactLead.Foreground = $script:BrushInk
    $script:ImpactMark.Background = switch ($lead.Severity) {
      'danger' { $script:BrushDanger }
      'warning' { $script:BrushAmber }
      default { $script:BrushGreen }
    }
  }
  $script:ImpactToggle.Content = if ($script:ImpactDetails.Visibility -eq 'Visible') { 'Ocultar efeitos' } else { "Ver todos os efeitos ($($Impact.Items.Count))" }
}
function Update-Preview {
  if (-not $script:State -or -not $script:State.IsValid) { return }
  $values = Read-UiValues
  $mode = Get-Mode
  $script:PreviewIssues = @(Get-SessionWorkflowIssues $mode $values $script:AppRoot)
  Apply-FieldErrors $script:PreviewIssues
  $impact = Get-SessionImpact $mode $values
  Set-ImpactItems $impact
  if ($impact.NoCopyAndCleanup) {
    $script:ImpactSummary.Text = 'Atenção: o projeto será apagado sem cópia.'
  } else {
    $parts = @()
    if ($impact.Cleanup) { $parts += 'limpeza' }
    if ($mode -eq 'setup' -and $impact.CopyProject) { $parts += 'cópia para o WAMP' }
    if ($mode -eq 'finish' -and $impact.CopyProjectBack) { $parts += 'cópia do projeto' }
    $subject = if ($mode -eq 'setup') { 'A preparação' } else { 'O encerramento' }
    $script:ImpactSummary.Text = if ($parts.Count -gt 0) { "$subject inclui $($parts -join ' e ')." } else { "$subject não inclui limpeza nem cópia." }
  }
  Update-Action
}
function Update-Action {
  $missing = Get-ScriptMissing
  $blocked = $script:Running -or $script:LaunchBusy -or -not $script:State.IsValid -or $script:ExternalConflict -or $script:PreviewIssues.Count -gt 0 -or ($missing -and -not $script:InertMode)
  $script:StartButton.IsEnabled = -not $blocked
  if ($script:Running) {
    $script:StartButton.Content = 'Executando…'
  } elseif ($script:LaunchBusy) {
    $script:StartButton.Content = 'Iniciando…'
  } else {
    $script:StartButton.Content = if ((Get-Mode) -eq 'setup') { 'Preparar sessão' } else { 'Encerrar sessão' }
  }
  if ($script:Running) {
    $script:CommandHint.Text = 'O console está em outra janela. O aplicativo só fecha quando o processo terminar.'
  } elseif ($script:InertMode) {
    $script:CommandHint.Text = 'Modo fixture: execução desativada; edição e confirmação são inertes.'
  } elseif ($missing) {
    $script:CommandHint.Text = 'Script do workflow ausente na pasta do projeto.'
  } else {
    $script:CommandHint.Text = 'A execução abre um console separado e informa apenas o código de saída observado.'
  }
}
function Mark-Dirty {
  if ($script:Loading) { return }
  $script:Dirty = $true
  Set-SaveState 'Alterações não salvas' 'dirty'
  Update-Preview
}
function Start-TextTimer {
  $script:TextTimer.Stop()
  $script:TextTimer.Start()
}
function Start-ToggleTimer {
  $script:ToggleTimer.Stop()
  $script:ToggleTimer.Start()
}
function Save-Settings {
  param([switch]$Force)
  $script:TextTimer.Stop()
  $script:ToggleTimer.Stop()
  if (-not $script:State) { return $false }
  if (-not $script:Dirty -and -not $Force) { return $true }
  if (-not $script:State.IsValid) { return $false }
  Set-SaveState 'Salvando…'
  try {
    $values = Read-UiValues
    $result = Save-SessionSettings -ProjectRoot $script:AppRoot -Values $values -ExpectedRevision $script:Revision
    if ($result.Ok) {
      $script:State = $result.State
      $script:Revision = $result.State.Revision
      $script:Dirty = $false
      $script:ExternalConflict = $false
      Set-SaveState ('Salvo às ' + (Get-Date).ToString('HH:mm')) 'ok'
      Hide-Banner
      $script:SettingsWarning.Text = if ($result.State.UnknownKeys.Count) { 'Chaves desconhecidas preservadas: ' + ($result.State.UnknownKeys -join ', ') + '.' } else { '' }
      $script:SettingsWarning.Visibility = if ($result.State.UnknownKeys.Count) { 'Visible' } else { 'Collapsed' }
      Set-FormEnabled (-not $script:Running)
      Update-Preview
      return $true
    }
    if ($result.Code -eq 'INVALID_VALUES') {
      Set-Banner 'error' 'Corrija os campos destacados' $result.Message
      Set-SaveState 'Não foi possível salvar' 'error'
      return $false
    }
    if ($result.Code -eq 'CONFLICT') {
      $script:ExternalConflict = $true
      $text = $result.Message
      if ($result.RecoveryPath) { $text += "`nCópia de recuperação: $($result.RecoveryPath)" }
      Set-Banner 'error' 'Arquivo alterado fora do aplicativo' $text $false $true
      Set-SaveState 'Conflito: recarregue o arquivo' 'error'
      Update-Action
      return $false
    }
    $text = $result.Message
    if ($result.RecoveryPath) { $text += "`nCópia de recuperação: $($result.RecoveryPath)" }
    Set-Banner 'error' 'Não foi possível salvar' $text $true $true
    Set-SaveState 'Não foi possível salvar' 'error'
    return $false
  } finally {
    }
}
function Load-Settings {
  $path = Join-Path $script:AppRoot 'settings.json'
  $script:State = Read-SessionSettings $path
  $script:Revision = $script:State.Revision
  $script:Dirty = $false
  $script:ExternalConflict = $false
  $script:PreviewIssues = @()
  Set-UiValues $script:State.Values
  Clear-FieldErrors
  $script:ProjectPathText.Text = $script:AppRoot
  $script:SettingsFileText.Text = "Arquivo de configuração: $path"
  $script:SettingsWarning.Text = if ($script:State.UnknownKeys.Count) { 'Chaves desconhecidas preservadas: ' + ($script:State.UnknownKeys -join ', ') + '.' } else { '' }
  $script:SettingsWarning.Visibility = if ($script:State.UnknownKeys.Count) { 'Visible' } else { 'Collapsed' }
  if (-not $script:State.IsValid) {
    Set-FormEnabled $false
    Set-Banner 'error' 'settings.json inválido' (($script:State.Errors -join "`n") + "`nO arquivo não será sobrescrito. Corrija-o e recarregue.") $false $true
    Set-SaveState 'Arquivo inválido — não será sobrescrito' 'error'
    Update-Action
    return
  }
  Set-FormEnabled (-not $script:Running)
  if (-not $script:State.Exists) {
    Set-Banner 'info' 'Sem settings.json' 'Os padrões serão usados. A primeira alteração cria o arquivo; ao iniciar, ele será criado vazio para proteger a confirmação.'
    Set-SaveState 'Padrões em uso'
  } else {
    Hide-Banner
    Set-SaveState 'Configuração carregada' 'ok'
  }
  Update-Preview
}
function New-GridRow {
  param([string]$Kind = 'Auto')
  $row = New-Object System.Windows.Controls.RowDefinition
  $row.Height = if ($Kind -eq 'Star') { [System.Windows.GridLength]::new(1, [System.Windows.GridUnitType]::Star) } else { [System.Windows.GridLength]::Auto }
  $row
}
function New-GridColumn {
  param([double]$Width = 1, [switch]$Star)
  $column = New-Object System.Windows.Controls.ColumnDefinition
  $column.Width = if ($Star) { [System.Windows.GridLength]::new($Width, [System.Windows.GridUnitType]::Star) } else { [System.Windows.GridLength]::new($Width) }
  $column
}
function Show-Confirmation {
  param([string]$Mode, $State, $Impact)
  $dialog = New-Object System.Windows.Window
  $dialog.Title = if ($Mode -eq 'setup') { 'Confirmar preparação' } else { 'Confirmar encerramento' }
  $dialog.Width = 560
  $dialog.SizeToContent = 'Height'
  $dialog.MaxHeight = 640
  $dialog.WindowStartupLocation = 'CenterOwner'
  $dialog.ResizeMode = 'NoResize'
  $dialog.ShowInTaskbar = $false
  $dialog.Background = $script:BrushPaper
  $dialog.Owner = $script:Window
  $dialog.FontFamily = $script:Window.FontFamily
  $dialog.FontSize = 13
  $grid = New-Object System.Windows.Controls.Grid
  $grid.RowDefinitions.Add((New-GridRow 'Auto')) | Out-Null
  $grid.RowDefinitions.Add((New-GridRow 'Star')) | Out-Null
  $grid.RowDefinitions.Add((New-GridRow 'Auto')) | Out-Null
  $head = New-Object System.Windows.Controls.Border
  $head.Background = $script:BrushPine
  $head.Padding = [System.Windows.Thickness]::new(20, 14, 20, 12)
  $headStack = New-Object System.Windows.Controls.StackPanel
  $headStack.Children.Add((New-Object System.Windows.Controls.TextBlock -Property @{ Text=$dialog.Title; FontSize=19; FontWeight='SemiBold'; Foreground=$script:BrushOnPine })) | Out-Null
  $intro = if ($Mode -eq 'setup') { 'O console será aberto em uma janela separada. Confirme o impacto abaixo.' } else { 'O encerramento pode salvar o projeto, encerrar o monitor e limpar o computador.' }
  if (-not $State.Exists) { $intro += ' O settings.json ainda não existe e será criado vazio.' }
  if ($script:InertMode) { $intro += ' Modo fixture: a execução real está desativada.' }
  $headStack.Children.Add((New-Object System.Windows.Controls.TextBlock -Property @{ Text=$intro; FontSize=11; Foreground=$script:BrushOnPineMuted; TextWrapping='Wrap'; Margin=[System.Windows.Thickness]::new(0,3,0,0) })) | Out-Null
  $head.Child = $headStack
  [System.Windows.Controls.Grid]::SetRow($head, 0)
  $grid.Children.Add($head) | Out-Null
  $scroll = New-Object System.Windows.Controls.ScrollViewer
  $scroll.VerticalScrollBarVisibility = 'Auto'
  $scroll.MaxHeight = 410
  $scroll.Padding = [System.Windows.Thickness]::new(20, 14, 20, 10)
  $body = New-Object System.Windows.Controls.StackPanel
  $list = New-Object System.Windows.Controls.StackPanel
  foreach ($item in $Impact.Items) {
    $row = New-Object System.Windows.Controls.Grid
    $row.ColumnDefinitions.Add((New-GridColumn 12)) | Out-Null
    $row.ColumnDefinitions.Add((New-GridColumn 1 -Star)) | Out-Null
    $mark = New-Object System.Windows.Controls.Border
    $mark.Width = 5; $mark.Height = 5; $mark.Margin = [System.Windows.Thickness]::new(0, 5, 0, 0); $mark.VerticalAlignment = 'Top'
    $mark.Background = switch ($item.Severity) { 'danger' { $script:BrushDanger } 'warning' { $script:BrushAmber } default { $script:BrushGreen } }
    $row.Children.Add($mark) | Out-Null
    $txt = New-Object System.Windows.Controls.TextBlock -Property @{ Text=$item.Text; FontSize=11; TextWrapping='Wrap'; Margin=[System.Windows.Thickness]::new(0,0,0,5) }
    [System.Windows.Controls.Grid]::SetColumn($txt, 1)
    $row.Children.Add($txt) | Out-Null
    $list.Children.Add($row) | Out-Null
  }
  $body.Children.Add($list) | Out-Null
  if ($Impact.Cleanup) {
    $warning = New-Object System.Windows.Controls.Border
    $warning.Background = $script:BrushAmberBg
    $warning.BorderBrush = $script:BrushAmber
    $warning.BorderThickness = [System.Windows.Thickness]::new(1)
    $warning.Padding = [System.Windows.Thickness]::new(9, 7, 9, 7)
    $warning.Margin = [System.Windows.Thickness]::new(0, 4, 0, 0)
    $warning.Child = New-Object System.Windows.Controls.TextBlock -Property @{ Text='A limpeza do computador está incluída nesta confirmação.'; FontSize=11; Foreground=$script:BrushAmber; TextWrapping='Wrap'; FontWeight='SemiBold' }
    $body.Children.Add($warning) | Out-Null
  }
  if ($Impact.NoCopyAndCleanup) {
    $ack = New-Object System.Windows.Controls.CheckBox
    $ack.Content = 'Entendo que o projeto será apagado do WAMP sem uma cópia no pendrive.'
    $ack.FontSize = 11
    $ack.Foreground = $script:BrushAmber
    $ack.Margin = [System.Windows.Thickness]::new(0, 10, 0, 0)
    $body.Children.Add($ack) | Out-Null
  } else {
    $ack = $null
  }
  $errorText = New-Object System.Windows.Controls.TextBlock -Property @{ Text=''; FontSize=11; Foreground=$script:BrushDanger; TextWrapping='Wrap'; Margin=[System.Windows.Thickness]::new(0, 8, 0, 0); Visibility='Collapsed' }
  $body.Children.Add($errorText) | Out-Null
  $scroll.Content = $body
  [System.Windows.Controls.Grid]::SetRow($scroll, 1)
  $grid.Children.Add($scroll) | Out-Null
  $footer = New-Object System.Windows.Controls.Border
  $footer.Background = $script:BrushPutty
  $footer.BorderBrush = $script:BrushLine
  $footer.BorderThickness = [System.Windows.Thickness]::new(0, 1, 0, 0)
  $footer.Padding = [System.Windows.Thickness]::new(20, 10, 20, 10)
  $buttons = New-Object System.Windows.Controls.StackPanel
  $buttons.Orientation = 'Horizontal'
  $buttons.HorizontalAlignment = 'Right'
  $cancel = New-Object System.Windows.Controls.Button
  $cancel.Content = 'Cancelar'
  $cancel.Style = $script:Window.FindResource('QuietButton')
  $cancel.IsCancel = $true
  $cancel.IsDefault = $true
  $cancel.Margin = [System.Windows.Thickness]::new(0, 0, 8, 0)
  $confirm = New-Object System.Windows.Controls.Button
  $confirm.Content = if ($Mode -eq 'setup') { 'Preparar sessão' } else { 'Encerrar sessão' }
  $confirm.Style = $script:Window.FindResource('PrimaryButton')
  $confirm.IsDefault = $false
  $confirm.IsEnabled = -not $script:InertMode
  if ($Impact.NoCopyAndCleanup) { $confirm.IsEnabled = $false }
  $buttons.Children.Add($cancel) | Out-Null
  $buttons.Children.Add($confirm) | Out-Null
  $footer.Child = $buttons
  [System.Windows.Controls.Grid]::SetRow($footer, 2)
  $grid.Children.Add($footer) | Out-Null
  $dialog.Content = $grid
  $script:ConfirmAccepted = $false
  if ($ack) {
    $ack.Add_Click({ $confirm.IsEnabled = ($ack.IsChecked -eq $true) -and -not $script:InertMode })
  }
  $cancel.Add_Click({ $dialog.Close() })
  $confirm.Add_Click({
    if ($script:InertMode) {
      $errorText.Text = 'A execução está desativada no modo fixture.'
      $errorText.Visibility = 'Visible'
      return
    }
    if ($ack -and $ack.IsChecked -ne $true) {
      $errorText.Text = 'Marque a confirmação de que o projeto será apagado sem cópia.'
      $errorText.Visibility = 'Visible'
      return
    }
    $script:ConfirmAccepted = $true
    $dialog.Close()
  })
  $dialog.Add_Loaded({ $cancel.Focus() | Out-Null }) | Out-Null
  $dialog.ShowDialog() | Out-Null
  $script:ConfirmAccepted
}
function Release-WorkflowResources {
  if ($script:SettingsLock) { try { $script:SettingsLock.Dispose() } catch {}; $script:SettingsLock = $null }
  if ($script:Mutex -and $script:MutexHeld) {
    try { $script:Mutex.ReleaseMutex() } catch {}
    $script:MutexHeld = $false
  }
  if ($script:Mutex) { try { $script:Mutex.Dispose() } catch {}; $script:Mutex = $null }
}
function Invoke-WithChildEnvironment {
  param($Environment, [scriptblock]$Action)
  $base = [Environment]::GetEnvironmentVariables()
  $keys = @($base.Keys) + @($Environment.Keys) | Select-Object -Unique
  $saved = @{}
  $changed = @()
  try {
    foreach ($key in $keys) {
      $old = [Environment]::GetEnvironmentVariable($key, 'Process')
      $new = if ($Environment.ContainsKey($key)) { [string]$Environment[$key] } else { $null }
      if ($old -cne $new) {
        $saved[$key] = $old
        $changed += $key
        if ($null -eq $new) { [Environment]::SetEnvironmentVariable($key, $null, 'Process') }
        else { [Environment]::SetEnvironmentVariable($key, $new, 'Process') }
      }
    }
    & $Action
  } finally {
    foreach ($key in $changed) {
      if ($null -eq $saved[$key]) { [Environment]::SetEnvironmentVariable($key, $null, 'Process') }
      else { [Environment]::SetEnvironmentVariable($key, $saved[$key], 'Process') }
    }
  }
}
function Start-Workflow {
  if ($script:Running -or $script:LaunchBusy) { return }
  $script:LaunchBusy = $true
  Update-Action
  try {
    if (-not (Save-Settings)) { return }
    $state = Read-SessionSettings (Join-Path $script:AppRoot 'settings.json')
    if (-not $state.IsValid) {
      Set-Banner 'error' 'settings.json inválido' 'Corrija o arquivo e recarregue.' $false $true
      return
    }
    $mode = Get-Mode
    $issues = @(Get-SessionWorkflowIssues $mode $state.Values $script:AppRoot)
    if ($issues.Count -gt 0) {
      Apply-FieldErrors $issues
      Set-Banner 'error' 'Corrija os campos destacados' (($issues | ForEach-Object { $_.Message }) -join ' ')
      return
    }
    $impact = Get-SessionImpact $mode $state.Values
    $preSignature = Get-SessionBehaviorSignature $state.Values
    if (-not (Show-Confirmation $mode $state $impact)) { return }
    if ($script:InertMode) {
      Set-Banner 'info' 'Execução desativada' 'Esta é uma fixture inerte; nenhum workflow foi iniciado.'
      return
    }
    $platform = if ($env:OS -eq 'Windows_NT') { 'win32' } else { 'other' }
    $plan = Get-SessionLaunchPlan -ProjectRoot $script:AppRoot -Mode $mode -Platform $platform -SystemRoot $(if ($env:SystemRoot) { $env:SystemRoot } else { 'C:\Windows' })
    if (-not $plan.Ok) {
      Set-Banner 'warning' 'Workflow indisponível' $plan.Message
      return
    }
    if (-not $state.Exists) {
      $created = New-SessionEmptySettingsFile $script:AppRoot
      if (-not $created.Ok -or $created.Created -ne $true) {
        Set-Banner 'error' 'Arquivo apareceu durante a confirmação' 'O settings.json foi criado por outro programa. Nada foi iniciado; recarregue e confirme novamente.' $false $true
        return
      }
      $state = Read-SessionSettings (Join-Path $script:AppRoot 'settings.json')
      if ($state.Revision -cne $created.Revision -or (Get-SessionBehaviorSignature $state.Values) -cne $preSignature) {
        Set-Banner 'error' 'Arquivo mudou durante a confirmação' 'O settings.json não corresponde ao que foi confirmado. Nada foi iniciado.' $false $true
        return
      }
    }
    $mutex = New-Object -TypeName System.Threading.Mutex -ArgumentList @($false, 'Local\SessaoDeProva.Native')
    $acquired = $false
    try { $acquired = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $acquired = $true }
    if (-not $acquired) {
      $mutex.Dispose()
      Set-Banner 'warning' 'Workflow já em execução' 'Já existe um workflow iniciado por este aplicativo.'
      return
    }
    $script:Mutex = $mutex
    $script:MutexHeld = $true
    $lock = Open-SessionSettingsLock (Join-Path $script:AppRoot 'settings.json')
    if (-not $lock.Ok) {
      Release-WorkflowResources
      Set-Banner 'error' 'Não foi possível proteger o settings.json' $lock.Message
      return
    }
    $script:SettingsLock = $lock.Stream
    $locked = Read-SessionSettings (Join-Path $script:AppRoot 'settings.json')
    if (-not (Test-SessionConfirmedSettings -State $locked -ExpectedRevision $state.Revision -ExpectedSignature $preSignature)) {
      Release-WorkflowResources
      Set-Banner 'error' 'Arquivo alterado antes da execução' 'O settings.json mudou depois da confirmação. Nada foi iniciado.' $false $true
      return
    }
    $powershell = Get-SessionSystemPowerShell
    if (-not $powershell) {
      Release-WorkflowResources
      Set-Banner 'error' 'Windows PowerShell 5.1 não encontrado' 'Não foi possível localizar o PowerShell do sistema.'
      return
    }
    $environment = Get-SessionChildEnvironment -Values $locked.Values -BaseEnvironment ([Environment]::GetEnvironmentVariables()) -PowerShellDirectory (Split-Path -Parent $powershell)
    $process = Invoke-WithChildEnvironment $environment {
      Start-Process -FilePath $plan.FileName -ArgumentList $plan.Arguments -WorkingDirectory $plan.WorkingDirectory -WindowStyle Normal -PassThru -ErrorAction Stop
    }
    $script:Process = $process
    $script:Running = $true
      $script:ProcessTimer.Start()
    $script:WorkflowStatus.Text = 'Workflow em execução…'
    $script:WorkflowStatus.Foreground = $script:BrushAmber
    Set-FormEnabled $false
    Update-Action
  } catch {
    Release-WorkflowResources
    Set-Banner 'error' 'Não foi possível iniciar o workflow' $_.Exception.Message
  } finally {
    $script:LaunchBusy = $false
    Update-Action
  }
}
function Complete-Workflow {
  if (-not $script:Process) { return }
  try {
    if (-not $script:Process.HasExited) { return }
    $code = $script:Process.ExitCode
    $script:ProcessTimer.Stop()
    $script:Process.Dispose()
    $script:Process = $null
    $script:Running = $false
    Release-WorkflowResources
    $script:WorkflowStatus.Text = "Processo finalizado. Código observado: $code. Confira o console para o resultado do workflow."
    $script:WorkflowStatus.Foreground = $script:BrushOnPine
    Set-FormEnabled ($script:State.IsValid)
    Update-Preview
    Update-Action
  } catch {
    $script:ProcessTimer.Stop()
    $script:Running = $false
    Release-WorkflowResources
    $script:WorkflowStatus.Text = 'O processo terminou, mas o código de saída não pôde ser lido.'
    $script:WorkflowStatus.Foreground = $script:BrushDanger
    Set-FormEnabled ($script:State.IsValid)
    Update-Preview
    Update-Action
  }
}
function Wire-UI {
  foreach ($setting in $script:UiSettings) {
    if ($setting.Kind -eq 'boolean') {
      $control = $script:KeyControls[$setting.Key]
      $script:InputControls += $control
      $control.Add_Click({ Mark-Dirty; Start-ToggleTimer }) | Out-Null
    } else {
      $control = $script:KeyControls[$setting.Key]
      $script:InputControls += $control
      $control.Add_TextChanged({ Mark-Dirty; Start-TextTimer }) | Out-Null
      $control.Add_LostFocus({ $script:TextTimer.Stop(); Save-Settings | Out-Null }) | Out-Null
      $control.Add_KeyDown({
        param($sender, $eventArgs)
        if ($eventArgs.Key -eq [System.Windows.Input.Key]::Enter) {
          $eventArgs.Handled = $true
          Save-Settings | Out-Null
        }
      }) | Out-Null
    }
  }
  $script:SetupMode.Add_Checked({ if (-not $script:Loading) { Update-Preview } }) | Out-Null
  $script:FinishMode.Add_Checked({ if (-not $script:Loading) { Update-Preview } }) | Out-Null
  $script:ImpactToggle.Add_Click({
    if ($script:ImpactDetails.Visibility -eq 'Visible') {
      $script:ImpactDetails.Visibility = 'Collapsed'
      $script:ImpactToggle.Content = "Ver todos os efeitos ($($script:ImpactList.Items.Count))"
    } else {
      $script:ImpactDetails.Visibility = 'Visible'
      $script:ImpactToggle.Content = 'Ocultar efeitos'
    }
  }) | Out-Null
  $script:NoticeReload.Add_Click({
    if ($script:Dirty) {
      $answer = [System.Windows.MessageBox]::Show($script:Window, 'Descartar as alterações não salvas e recarregar?', 'Recarregar', 'YesNo', 'Question', 'Button2')
      if ($answer -ne 'Yes') { return }
    }
    Load-Settings
  }) | Out-Null
  $script:NoticeRetry.Add_Click({ Save-Settings | Out-Null }) | Out-Null
  $script:StartButton.Add_Click({ Start-Workflow }) | Out-Null
  $script:TextTimer = New-Object System.Windows.Threading.DispatcherTimer
  $script:TextTimer.Interval = [TimeSpan]::FromMilliseconds(650)
  $script:TextTimer.Add_Tick({ $script:TextTimer.Stop(); Save-Settings | Out-Null }) | Out-Null
  $script:ToggleTimer = New-Object System.Windows.Threading.DispatcherTimer
  $script:ToggleTimer.Interval = [TimeSpan]::FromMilliseconds(150)
  $script:ToggleTimer.Add_Tick({ $script:ToggleTimer.Stop(); Save-Settings | Out-Null }) | Out-Null
  $script:ProcessTimer = New-Object System.Windows.Threading.DispatcherTimer
  $script:ProcessTimer.Interval = [TimeSpan]::FromMilliseconds(500)
  $script:ProcessTimer.Add_Tick({ Complete-Workflow }) | Out-Null
  $script:Window.Add_Closing({
    param($sender, $eventArgs)
    if ($script:Running) {
      [System.Windows.MessageBox]::Show($script:Window, 'O workflow continua em execução. Aguarde o console terminar.', 'Workflow em execução', 'OK', 'Information') | Out-Null
      $eventArgs.Cancel = $true
      return
    }
    if ($script:Dirty -and -not (Save-Settings)) {
      [System.Windows.MessageBox]::Show($script:Window, 'Não foi possível salvar as alterações. O aplicativo continuará aberto.', 'Salvamento não confirmado', 'OK', 'Warning') | Out-Null
      $eventArgs.Cancel = $true
      return
    }
    Release-WorkflowResources
  }) | Out-Null
}
function New-MainWindow {
  $xaml = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'App.xaml') -Raw -Encoding UTF8
  $document = New-Object System.Xml.XmlDocument
  $document.XmlResolver = $null
  $document.LoadXml($xaml)
  $reader = New-Object System.Xml.XmlNodeReader $document
  $script:Window = [System.Windows.Markup.XamlReader]::Load($reader)
  $script:Window.Title = 'Sessão de prova'
  $script:ProjectPathText = Get-Control 'ProjectPathText'
  $script:Notice = Get-Control 'Notice'
  $script:NoticeTitle = Get-Control 'NoticeTitle'
  $script:NoticeText = Get-Control 'NoticeText'
  $script:NoticeRetry = Get-Control 'NoticeRetry'
  $script:NoticeReload = Get-Control 'NoticeReload'
  $script:ImpactSummary = Get-Control 'ImpactSummary'
  $script:ImpactLead = Get-Control 'ImpactLead'
  $script:ImpactMark = Get-Control 'ImpactMark'
  $script:ImpactToggle = Get-Control 'ImpactToggle'
  $script:ImpactDetails = Get-Control 'ImpactDetails'
  $script:ImpactList = Get-Control 'ImpactList'
  $script:SaveStatus = Get-Control 'SaveStatus'
  $script:SettingsWarning = Get-Control 'SettingsWarning'
  $script:SettingsFileText = Get-Control 'SettingsFileText'
  $script:WorkflowStatus = Get-Control 'WorkflowStatus'
  $script:CommandHint = Get-Control 'CommandHint'
  $script:StartButton = Get-Control 'StartButton'
  $script:SetupMode = Get-Control 'SetupMode'
  $script:FinishMode = Get-Control 'FinishMode'
  $script:BrushPaper = $script:Window.FindResource('Paper')
  $script:BrushPutty = $script:Window.FindResource('Putty')
  $script:BrushPine = $script:Window.FindResource('Pine')
  $script:BrushGreen = $script:Window.FindResource('Green')
  $script:BrushGreenDark = $script:Window.FindResource('GreenDark')
  $script:BrushGreenTint = $script:Window.FindResource('GreenTint')
  $script:BrushInk = $script:Window.FindResource('Ink')
  $script:BrushMuted = $script:Window.FindResource('Muted')
  $script:BrushLine = $script:Window.FindResource('Line')
  $script:BrushLineStrong = $script:Window.FindResource('LineStrong')
  $script:BrushAmber = $script:Window.FindResource('Amber')
  $script:BrushAmberBg = $script:Window.FindResource('AmberBg')
  $script:BrushDanger = $script:Window.FindResource('Danger')
  $script:BrushDangerBg = $script:Window.FindResource('DangerBg')
  $script:BrushOnPine = $script:Window.FindResource('OnPine')
  $script:BrushOnPineMuted = $script:Window.FindResource('OnPineMuted')
  $map = @{
    cleanup = 'cleanupCheck'; wampFolder = 'wampFolderBox'; sourceFolder = 'sourceFolderBox'
    removeMacosJunk = 'removeMacosJunkCheck'; startWamp = 'startWampCheck'; importDb = 'importDbCheck'
    dbFile = 'dbFileBox'; copyProject = 'copyProjectCheck'; monitorLocalLlm = 'monitorLocalLlmCheck'
    llmProcesses = 'llmProcessesBox'; monitorExternalDrive = 'monitorExternalDriveCheck'
    openInVscode = 'openInVscodeCheck'; copyProjectBack = 'copyProjectBackCheck'; destinationFolder = 'destinationFolderBox'
  }
  foreach ($key in $map.Keys) { $script:KeyControls[$key] = Get-Control $map[$key] }
  $script:KeyErrors = @{
    wampFolder = (Get-Control 'wampFolderError'); sourceFolder = (Get-Control 'sourceFolderError')
    dbFile = (Get-Control 'dbFileError'); llmProcesses = (Get-Control 'llmProcessesError')
    destinationFolder = (Get-Control 'destinationFolderError')
  }
  $script:InputControls = @($script:KeyControls.Values)
}
function Write-CaptureEvidence {
  param($Evidence)
  [IO.File]::WriteAllText(($CaptureOut + '.json'), ($Evidence | ConvertTo-Json -Depth 10), [System.Text.UTF8Encoding]::new($false))
}
function Invoke-Capture {
  $evidence = New-SessionCaptureEvidence -FixtureRoot $script:AppRoot -CaptureBase $CaptureOut
  $evidence | Add-Member -NotePropertyName RenderMode -NotePropertyValue 'json-fallback' -Force
  $evidence | Add-Member -NotePropertyName WpfRendered -NotePropertyValue $false -Force
  $evidence | Add-Member -NotePropertyName UiEditSaved -NotePropertyValue $false -Force
  try { Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase } catch {
    Write-CaptureEvidence $evidence
    Write-Output "WPF indisponível; fallback JSON: $CaptureOut.json"
    return
  }
  New-MainWindow
  Wire-UI
  Load-Settings
  $script:FinishMode.IsChecked = $true
  $script:KeyControls['sourceFolder'].Text = 'captura-ui'
  if (-not (Save-Settings)) { throw 'A captura não conseguiu salvar a edição de fixture.' }
  $after = Read-SessionSettings (Join-Path $script:AppRoot 'settings.json')
  $evidence.SavedSourceFolder = $after.Values['sourceFolder']
  $evidence.Revision = $after.Revision
  $evidence.UiEditSaved = $true
  $evidence.RenderMode = 'headless-wpf'
  $renderPaths = New-Object System.Collections.Generic.List[string]
  $base = if ($CaptureOut -match '\.png$') { $CaptureOut.Substring(0, $CaptureOut.Length - 4) } else { $CaptureOut }
  try {
    foreach ($size in @(@(900,680), @(760,535))) {
      $width = $size[0]; $height = $size[1]
      $script:Window.Width = $width; $script:Window.Height = $height
      $script:Window.Measure([System.Windows.Size]::new($width, $height))
      $script:Window.Arrange([System.Windows.Rect]::new(0, 0, $width, $height))
      $script:Window.UpdateLayout()
      $bitmap = New-Object System.Windows.Media.Imaging.RenderTargetBitmap($width, $height, 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32)
      $bitmap.Render($script:Window)
      $encoder = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
      $encoder.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($bitmap)) | Out-Null
      $path = "$base-$($width)x$($height).png"
      $stream = [IO.File]::Create($path)
      try { $encoder.Save($stream) } finally { $stream.Dispose() }
      $renderPaths.Add($path)
      Write-Output "Captura: $path"
    }
    $evidence.WpfRendered = $true
  } catch {
    $evidence | Add-Member -NotePropertyName RenderError -NotePropertyValue $_.Exception.Message -Force
    $evidence.WpfRendered = $false
  }
  $evidence | Add-Member -NotePropertyName RenderPaths -NotePropertyValue $renderPaths.ToArray() -Force
  Write-CaptureEvidence $evidence
  Write-Output "Evidência JSON: $CaptureOut.json"
}
if ($CaptureOut) {
  if (-not $FixtureRoot) { throw 'CaptureOut exige FixtureRoot inerte.' }
  Invoke-Capture
  return
}
try {
  Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
} catch {
  throw 'Este aplicativo requer Windows com WPF. Use -FixtureRoot/-CaptureOut para evidência inerte.'
}
New-MainWindow
Wire-UI
Load-Settings
$script:SetupMode.Focus() | Out-Null
$script:Window.ShowDialog() | Out-Null
Release-WorkflowResources
