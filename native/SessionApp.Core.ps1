$ErrorActionPreference = 'Stop'
$script:NativeRoot = $PSScriptRoot
$script:ProjectRoot = Split-Path -Parent $script:NativeRoot
. (Join-Path $script:ProjectRoot 'Read-Settings.ps1')
$script:UiSettings = @(
  [pscustomobject]@{ Key='cleanup'; Kind='boolean'; Default=$true; Group='machine'; Env=$SettingDefinitions['cleanup'].Env; Label='Limpar o computador' },
  [pscustomobject]@{ Key='wampFolder'; Kind='string'; Default=''; Group='machine'; Env=$SettingDefinitions['wampFolder'].Env; Label='Pasta do WAMP (www)' },
  [pscustomobject]@{ Key='sourceFolder'; Kind='string'; Default=''; Group='project'; Env=$SettingDefinitions['sourceFolder'].Env; Label='Pasta da prova' },
  [pscustomobject]@{ Key='removeMacosJunk'; Kind='boolean'; Default=$true; Group='project'; Env=$SettingDefinitions['removeMacosJunk'].Env; Label='Remover metadados do macOS' },
  [pscustomobject]@{ Key='startWamp'; Kind='boolean'; Default=$true; Group='machine'; Env=$SettingDefinitions['startWamp'].Env; Label='Iniciar o WAMP' },
  [pscustomobject]@{ Key='importDb'; Kind='boolean'; Default=$true; Group='project'; Env=$SettingDefinitions['importDb'].Env; Label='Importar o banco da prova' },
  [pscustomobject]@{ Key='dbFile'; Kind='string'; Default=''; Group='project'; Env=$SettingDefinitions['dbFile'].Env; Label='Arquivo .sql' },
  [pscustomobject]@{ Key='copyProject'; Kind='boolean'; Default=$true; Group='project'; Env=$SettingDefinitions['copyProject'].Env; Label='Copiar a prova para o WAMP' },
  [pscustomobject]@{ Key='monitorLocalLlm'; Kind='boolean'; Default=$true; Group='monitor'; Env=$SettingDefinitions['monitorLocalLlm'].Env; Label='Monitorar LLMs locais' },
  [pscustomobject]@{ Key='llmProcesses'; Kind='string'; Default=''; Group='monitor'; Env=$SettingDefinitions['llmProcesses'].Env; Label='Processos monitorados' },
  [pscustomobject]@{ Key='monitorExternalDrive'; Kind='boolean'; Default=$true; Group='monitor'; Env=$SettingDefinitions['monitorExternalDrive'].Env; Label='Registrar dispositivos externos' },
  [pscustomobject]@{ Key='openInVscode'; Kind='boolean'; Default=$true; Group='project'; Env=$SettingDefinitions['openInVscode'].Env; Label='Abrir o projeto no VS Code' },
  [pscustomobject]@{ Key='copyProjectBack'; Kind='boolean'; Default=$true; Group='finish'; Env=$SettingDefinitions['copyProjectBack'].Env; Label='Copiar o projeto de volta' },
  [pscustomobject]@{ Key='destinationFolder'; Kind='string'; Default=''; Group='finish'; Env=$SettingDefinitions['destinationFolder'].Env; Label='Pasta de resultados' }
)
$script:SettingByKey = @{}
foreach ($setting in $script:UiSettings) { $script:SettingByKey[$setting.Key] = $setting }
function Get-SessionDefaults {
  $values = [ordered]@{}
  foreach ($setting in $script:UiSettings) { $values[$setting.Key] = $setting.Default }
  $values
}
function Get-SessionSettingForName {
  param([string]$Name)
  foreach ($setting in $script:UiSettings) {
    if ($setting.Key -ieq $Name) { return $setting }
  }
  $null
}
function Get-SessionHashBytes {
  param([byte[]]$Bytes)
  $sha = [System.Security.Cryptography.SHA256]::Create()
  try { $hash = $sha.ComputeHash($Bytes) } finally { $sha.Dispose() }
  'sha256:' + ([BitConverter]::ToString($hash).Replace('-', '').ToLowerInvariant())
}
function Get-SessionFileFingerprint {
  param([string]$Path)
  if (-not [IO.File]::Exists($Path)) { return 'ABSENT' }
  Get-SessionHashBytes ([IO.File]::ReadAllBytes($Path))
}
function Get-JsonStringEnd {
  param([string]$Text, [int]$Start)
  if ($Start -ge $Text.Length -or $Text[$Start] -ne '"') { return -1 }
  $i = $Start + 1
  while ($i -lt $Text.Length) {
    if ($Text[$i] -eq '\') { $i += 2; continue }
    if ($Text[$i] -eq '"') { return $i + 1 }
    $i++
  }
  -1
}
function Get-JsonValueEnd {
  param([string]$Text, [int]$Start)
  if ($Start -ge $Text.Length) { return -1 }
  $c = $Text[$Start]
  if ($c -eq '"') { return Get-JsonStringEnd $Text $Start }
  if ($c -eq '{' -or $c -eq '[') {
    $depth = 0
    $i = $Start
    while ($i -lt $Text.Length) {
      if ($Text[$i] -eq '"') {
        $end = Get-JsonStringEnd $Text $i
        if ($end -lt 0) { return -1 }
        $i = $end
        continue
      }
      if ($Text[$i] -eq '{' -or $Text[$i] -eq '[') { $depth++ }
      elseif ($Text[$i] -eq '}' -or $Text[$i] -eq ']') {
        $depth--
        if ($depth -eq 0) { return $i + 1 }
      }
      $i++
    }
    return -1
  }
  if ($Text.Substring($Start).StartsWith('true')) { return $Start + 4 }
  if ($Text.Substring($Start).StartsWith('false')) { return $Start + 5 }
  if ($Text.Substring($Start).StartsWith('null')) { return $Start + 4 }
  $i = $Start
  while ($i -lt $Text.Length) {
    $ch = $Text[$i]
    if ([char]::IsWhiteSpace($ch) -or $ch -eq ',' -or $ch -eq '}' -or $ch -eq ']') { break }
    $i++
  }
  $i
}
function Get-JsonTopLevelMembers {
  param([string]$Text)
  $members = New-Object System.Collections.Generic.List[object]
  $errors = New-Object System.Collections.Generic.List[string]
  $i = 0
  while ($i -lt $Text.Length -and [char]::IsWhiteSpace($Text[$i])) { $i++ }
  if ($i -ge $Text.Length -or $Text[$i] -ne '{') {
    $errors.Add('O arquivo deve conter um objeto JSON.')
    return [pscustomobject]@{ Members=$members.ToArray(); Errors=$errors.ToArray() }
  }
  $i++
  $seen = @{}
  while ($true) {
    while ($i -lt $Text.Length -and [char]::IsWhiteSpace($Text[$i])) { $i++ }
    if ($i -lt $Text.Length -and $Text[$i] -eq '}') { $i++; break }
    if ($i -ge $Text.Length -or $Text[$i] -ne '"') { $errors.Add('Chave JSON inválida.'); break }
    $keyStart = $i
    $keyEnd = Get-JsonStringEnd $Text $i
    if ($keyEnd -lt 0) { $errors.Add('Chave JSON não terminada.'); break }
    $keyRaw = $Text.Substring($keyStart, $keyEnd - $keyStart)
    try { $name = ConvertFrom-Json -InputObject $keyRaw } catch { $errors.Add('Chave JSON inválida.'); break }
    if ($seen.ContainsKey($name)) { $errors.Add("A chave '$name' está duplicada."); break }
    $seen[$name] = $true
    $i = $keyEnd
    while ($i -lt $Text.Length -and [char]::IsWhiteSpace($Text[$i])) { $i++ }
    if ($i -ge $Text.Length -or $Text[$i] -ne ':') { $errors.Add('Dois-pontos ausente no JSON.'); break }
    $i++
    while ($i -lt $Text.Length -and [char]::IsWhiteSpace($Text[$i])) { $i++ }
    $valueStart = $i
    $valueEnd = Get-JsonValueEnd $Text $i
    if ($valueEnd -lt 0) { $errors.Add('Valor JSON inválido.'); break }
    $members.Add([pscustomobject]@{
      Name=$name
      KeyRaw=$keyRaw
      ValueRaw=$Text.Substring($valueStart, $valueEnd - $valueStart)
      ValueStart=$valueStart
      ValueEnd=$valueEnd
    })
    $i = $valueEnd
    while ($i -lt $Text.Length -and [char]::IsWhiteSpace($Text[$i])) { $i++ }
    if ($i -lt $Text.Length -and $Text[$i] -eq ',') { $i++; continue }
    if ($i -lt $Text.Length -and $Text[$i] -eq '}') { $i++; break }
    $errors.Add('Separador JSON inválido.')
    break
  }
  while ($i -lt $Text.Length -and [char]::IsWhiteSpace($Text[$i])) { $i++ }
  if ($i -lt $Text.Length -and $errors.Count -eq 0) { $errors.Add('Conteúdo extra depois do objeto JSON.') }
  [pscustomobject]@{ Members=$members.ToArray(); Errors=$errors.ToArray() }
}
function Test-SessionStrictJson {
  param([string]$Text)
  $errors = New-Object System.Collections.Generic.List[string]
  $i = 0
  $lastWasString = $false
  $isDelimiter = {
    param([char]$Char)
    $Char -eq ',' -or $Char -eq '}' -or $Char -eq ']' -or $Char -eq ' ' -or $Char -eq "`t" -or $Char -eq "`r" -or $Char -eq "`n"
  }
  while ($i -lt $Text.Length) {
    $c = $Text[$i]
    if ($c -eq '"') {
      $end = Get-JsonStringEnd $Text $i
      if ($end -lt 0) { $errors.Add('Texto JSON não terminado.'); break }
      $j = $i + 1
      $valid = $true
      while ($j -lt ($end - 1)) {
        $charCode = [int][char]$Text[$j]
        if ($charCode -lt 0x20) { $errors.Add('Caractere de controle não escapado no texto JSON.'); $valid = $false; break }
        if ($Text[$j] -eq '\') {
          if ($j + 1 -ge ($end - 1)) { $errors.Add('Escape JSON incompleto.'); $valid = $false; break }
          $escape = $Text[$j + 1]
          if ($escape -eq 'u') {
            if ($j + 5 -ge ($end - 1) -or $Text.Substring($j + 2, 4) -notmatch '^[0-9A-Fa-f]{4}$') {
              $errors.Add('Escape Unicode JSON inválido.'); $valid = $false; break
            }
            $j += 6
            continue
          }
          if ('"\/bfnrt'.IndexOf($escape) -lt 0) { $errors.Add('Escape JSON inválido.'); $valid = $false; break }
          $j += 2
          continue
        }
        $j++
      }
      if (-not $valid) { break }
      $i = $end
      $lastWasString = $true
      continue
    }
    if ([char]::IsWhiteSpace($c)) {
      if ($c -ne ' ' -and $c -ne "`t" -and $c -ne "`r" -and $c -ne "`n") { $errors.Add('Espaço em branco não ASCII no JSON.'); break }
      $i++
      continue
    }
    if ($c -eq ':') {
      if (-not $lastWasString) { $errors.Add('Dois-pontos deve seguir uma chave de texto JSON.'); break }
      $lastWasString = $false
      $i++
      continue
    }
    if ($c -eq ',') {
      $lastWasString = $false
      $j = $i + 1
      while ($j -lt $Text.Length -and ($Text[$j] -eq ' ' -or $Text[$j] -eq "`t" -or $Text[$j] -eq "`r" -or $Text[$j] -eq "`n")) { $j++ }
      if ($j -lt $Text.Length -and ($Text[$j] -eq '}' -or $Text[$j] -eq ']')) { $errors.Add('Vírgula final não é permitida no settings.json.'); break }
      $i++
      continue
    }
    if ($c -eq '{' -or $c -eq '}' -or $c -eq '[' -or $c -eq ']') {
      $lastWasString = $false
      $i++
      continue
    }
    $tokenLength = 0
    if ($Text.Substring($i).StartsWith('true')) { $tokenLength = 4 }
    elseif ($Text.Substring($i).StartsWith('false')) { $tokenLength = 5 }
    elseif ($Text.Substring($i).StartsWith('null')) { $tokenLength = 4 }
    if ($tokenLength -gt 0) {
      $next = $i + $tokenLength
      if ($next -lt $Text.Length -and -not (& $isDelimiter $Text[$next])) { $errors.Add('Literal JSON inválido.'); break }
      $lastWasString = $false
      $i = $next
      continue
    }
    $number = [regex]::Match($Text.Substring($i), '^-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?')
    if ($number.Success -and $number.Length -gt 0) {
      $next = $i + $number.Length
      if ($next -lt $Text.Length -and -not (& $isDelimiter $Text[$next])) { $errors.Add('Número JSON inválido.'); break }
      $lastWasString = $false
      $i = $next
      continue
    }
    $errors.Add("Token JSON inválido na posição $i.")
    break
  }
  $errors.ToArray()
}
function ConvertFrom-SessionSettingsText {
  param(
    [string]$Text,
    [string]$SettingsPath,
    [bool]$HasBom,
    [string]$Revision,
    [bool]$Exists
  )
  $values = Get-SessionDefaults
  $rawValues = @{}
  $errors = New-Object System.Collections.Generic.List[string]
  $warnings = New-Object System.Collections.Generic.List[string]
  foreach ($lexical in (Test-SessionStrictJson $Text)) { $errors.Add($lexical) }
  $reader = ConvertFrom-SettingsJson $Text
  foreach ($error in $reader.Errors) { $errors.Add($error) }
  $scan = Get-JsonTopLevelMembers $Text
  foreach ($error in $scan.Errors) { $errors.Add($error) }
  $unknown = New-Object System.Collections.Generic.List[string]
  foreach ($member in $scan.Members) {
    $setting = Get-SessionSettingForName $member.Name
    if (-not $setting) {
      $unknown.Add($member.Name)
      $warnings.Add("A chave desconhecida '$($member.Name)' será preservada.")
      continue
    }
    if ($member.ValueRaw -eq 'null') { continue }
    if ($setting.Kind -eq 'boolean') {
      if ($member.ValueRaw -eq 'true') { $values[$setting.Key] = $true }
      elseif ($member.ValueRaw -eq 'false') { $values[$setting.Key] = $false }
      continue
    }
    try { $decoded = ConvertFrom-Json -InputObject $member.ValueRaw } catch { $errors.Add("Valor inválido em '$($setting.Key)'."); continue }
    if ($decoded -is [string]) {
      $textValue = $decoded.Trim()
      if ($textValue) { $values[$setting.Key] = $textValue }
    }
    $rawValues[$setting.Key] = $member.ValueRaw
  }
  [pscustomobject]@{
    Path = $SettingsPath
    Exists = $Exists
    IsValid = ($errors.Count -eq 0)
    Errors = $errors.ToArray()
    Warnings = $warnings.ToArray()
    UnknownKeys = $unknown.ToArray()
    Values = $values
    RawValues = $rawValues
    Members = $scan.Members
    Text = $Text
    HasBom = $HasBom
    Revision = $Revision
    Fingerprint = $Revision
  }
}
function Read-SessionSettings {
  param([string]$Path)
  if (-not [IO.File]::Exists($Path)) {
    return ConvertFrom-SessionSettingsText -Text '{}' -SettingsPath $Path -HasBom $false -Revision 'ABSENT' -Exists $false
  }
  $bytes = [IO.File]::ReadAllBytes($Path)
  $revision = Get-SessionHashBytes $bytes
  $hasBom = $false
  $offset = 0
  if ($bytes.Length -ge 4 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE -and $bytes[2] -eq 0x00 -and $bytes[3] -eq 0x00) {
    return [pscustomobject]@{ Path=$Path; Exists=$true; IsValid=$false; Errors=@('O settings.json está em UTF-32. Salve em UTF-8.'); Warnings=@(); UnknownKeys=@(); Values=(Get-SessionDefaults); RawValues=@{}; Members=@(); Text=''; HasBom=$false; Revision=$revision; Fingerprint=$revision }
  }
  if ($bytes.Length -ge 4 -and $bytes[0] -eq 0x00 -and $bytes[1] -eq 0x00 -and $bytes[2] -eq 0xFE -and $bytes[3] -eq 0xFF) {
    return [pscustomobject]@{ Path=$Path; Exists=$true; IsValid=$false; Errors=@('O settings.json está em UTF-32. Salve em UTF-8.'); Warnings=@(); UnknownKeys=@(); Values=(Get-SessionDefaults); RawValues=@{}; Members=@(); Text=''; HasBom=$false; Revision=$revision; Fingerprint=$revision }
  }
  if (($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) -or ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF)) {
    return [pscustomobject]@{ Path=$Path; Exists=$true; IsValid=$false; Errors=@('O settings.json está em UTF-16. Salve em UTF-8.'); Warnings=@(); UnknownKeys=@(); Values=(Get-SessionDefaults); RawValues=@{}; Members=@(); Text=''; HasBom=$false; Revision=$revision; Fingerprint=$revision }
  }
  if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
    $hasBom = $true
    $offset = 3
  }
  try {
    $strict = [System.Text.UTF8Encoding]::new($false, $true)
    $text = $strict.GetString($bytes, $offset, $bytes.Length - $offset)
  } catch {
    return [pscustomobject]@{ Path=$Path; Exists=$true; IsValid=$false; Errors=@('O settings.json não está em UTF-8 válido. Salve novamente em UTF-8.'); Warnings=@(); UnknownKeys=@(); Values=(Get-SessionDefaults); RawValues=@{}; Members=@(); Text=''; HasBom=$hasBom; Revision=$revision; Fingerprint=$revision }
  }
  ConvertFrom-SessionSettingsText -Text $text -SettingsPath $Path -HasBom $hasBom -Revision $revision -Exists $true
}
function ConvertTo-SessionValueRaw {
  param($Value, [string]$Kind)
  if ($Kind -eq 'boolean') { if ($Value) { 'true' } else { 'false' } }
  else { ConvertTo-Json -InputObject ([string]$Value) -Compress }
}
function Test-SessionSettingValue {
  param([string]$Key, $Value)
  $setting = $script:SettingByKey[$Key]
  if (-not $setting) { return [pscustomobject]@{ Ok=$false; Message="Configuração desconhecida: $Key" } }
  if ($setting.Kind -eq 'boolean') {
    if ($Value -isnot [bool]) { return [pscustomobject]@{ Ok=$false; Message="A chave '$Key' deve ser true ou false." } }
    return [pscustomobject]@{ Ok=$true; Message='' }
  }
  if ($Value -isnot [string]) { return [pscustomobject]@{ Ok=$false; Message="A chave '$Key' deve ser texto." } }
  $text = $Value.Trim()
  if (-not $text) { return [pscustomobject]@{ Ok=$true; Message='' } }
  $unsafe = [regex]::Match($text, '["%!&|<>^()\r\n]')
  if ($unsafe.Success) {
    $char = if ($unsafe.Value -eq "`r" -or $unsafe.Value -eq "`n") { 'quebra de linha' } else { "'$($unsafe.Value)'" }
    return [pscustomobject]@{ Ok=$false; Message="A chave '$Key' contém $char, inseguro para os scripts .bat." }
  }
  if ($Key -eq 'dbFile' -and $text -match '(^|[\\/])\.\.([\\/]|$)|^[\\/]|:') {
    return [pscustomobject]@{ Ok=$false; Message='A chave dbFile deve ser um nome ou caminho dentro da pasta da prova.' }
  }
  if ($Key -eq 'llmProcesses' -and -not (($text -split ',') | Where-Object { $_.Trim() })) {
    return [pscustomobject]@{ Ok=$false; Message='A chave llmProcesses precisa de pelo menos um nome de processo.' }
  }
  [pscustomobject]@{ Ok=$true; Message='' }
}
function Build-SessionSettingsText {
  param($State, $Values)
  $errors = New-Object System.Collections.Generic.List[string]
  foreach ($setting in $script:UiSettings) {
    $check = Test-SessionSettingValue $setting.Key $Values[$setting.Key]
    if (-not $check.Ok) { $errors.Add($check.Message) }
  }
  if ($errors.Count -gt 0) { return [pscustomobject]@{ Ok=$false; Text=$State.Text; ChangedKeys=@(); Errors=$errors.ToArray() } }
  $set = @{}
  $remove = @{}
  foreach ($setting in $script:UiSettings) {
    $key = $setting.Key
    $original = $State.Values[$key]
    $desired = if ($setting.Kind -eq 'boolean') { [bool]$Values[$key] } else { ([string]$Values[$key]).Trim() }
    $same = if ($setting.Kind -eq 'boolean') { $desired -eq $original } else { $desired -ceq $original }
    if ($same) { continue }
    if ($setting.Kind -eq 'string' -and $desired -eq '') { $remove[$key] = $true }
    else { $set[$key] = $desired }
  }
  if ($set.Count -eq 0 -and $remove.Count -eq 0) {
    return [pscustomobject]@{ Ok=$true; Text=$State.Text; ChangedKeys=@(); Errors=@() }
  }
  $entries = New-Object System.Collections.Generic.List[string]
  $present = @{}
  foreach ($member in $State.Members) {
    $setting = Get-SessionSettingForName $member.Name
    if ($setting) {
      $present[$setting.Key] = $true
      if ($remove.ContainsKey($setting.Key)) { continue }
      if ($set.ContainsKey($setting.Key)) {
        $raw = ConvertTo-SessionValueRaw $set[$setting.Key] $setting.Kind
        $entries.Add($member.KeyRaw + ': ' + $raw)
      } else {
        $entries.Add($member.KeyRaw + ': ' + $member.ValueRaw)
      }
    } else {
      $entries.Add($member.KeyRaw + ': ' + $member.ValueRaw)
    }
  }
  foreach ($key in $set.Keys) {
    if (-not $present.ContainsKey($key)) {
      $setting = $script:SettingByKey[$key]
      $keyRaw = ConvertTo-Json -InputObject $key -Compress
      $entries.Add($keyRaw + ': ' + (ConvertTo-SessionValueRaw $set[$key] $setting.Kind))
    }
  }
  $newline = if ($State.Text -match "`r`n") { "`r`n" } else { [Environment]::NewLine }
  $indent = '  '
  $indentMatch = [regex]::Match($State.Text, '(?m)^([ \t]+)"')
  if ($indentMatch.Success) { $indent = $indentMatch.Groups[1].Value }
  if ($entries.Count -eq 0) {
    $text = '{}'
  } else {
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('{')
    for ($i = 0; $i -lt $entries.Count; $i++) {
      $suffix = if ($i -lt $entries.Count - 1) { ',' } else { '' }
      $lines.Add($indent + $entries[$i] + $suffix)
    }
    $lines.Add('}')
    $text = $lines -join $newline
  }
  if ($State.Text -match '\r?\n$' -or -not $State.Exists) { $text += $newline }
  $verify = ConvertFrom-SessionSettingsText -Text $text -SettingsPath $State.Path -HasBom $State.HasBom -Revision 'PENDING' -Exists $true
  if (-not $verify.IsValid) {
    return [pscustomobject]@{ Ok=$false; Text=$State.Text; ChangedKeys=@(); Errors=$verify.Errors }
  }
  foreach ($setting in $script:UiSettings) {
    $desired = if ($setting.Kind -eq 'boolean') { [bool]$Values[$setting.Key] } else { ([string]$Values[$setting.Key]).Trim() }
    $same = if ($setting.Kind -eq 'boolean') { $verify.Values[$setting.Key] -eq $desired } else { $verify.Values[$setting.Key] -ceq $desired }
    if (-not $same) {
      return [pscustomobject]@{ Ok=$false; Text=$State.Text; ChangedKeys=@(); Errors=@("Não foi possível gravar '$($setting.Key)' sem alterar o significado do arquivo.") }
    }
  }
  [pscustomobject]@{ Ok=$true; Text=$text; ChangedKeys=@($set.Keys + $remove.Keys); Errors=@() }
}
function ConvertTo-SessionNormalizedWindowsPath {
  param([string]$Path)
  if (-not $Path) { return '' }
  $text = $Path.Replace('/', '\').Trim()
  $prefix = ''
  if ($text -match '^[A-Za-z]:') { $prefix = $text.Substring(0, 2); $text = $text.Substring(2) }
  $segments = New-Object System.Collections.Generic.List[string]
  foreach ($segment in ($text -split '\\+')) {
    if (-not $segment -or $segment -eq '.') { continue }
    if ($segment -eq '..') {
      if ($segments.Count -gt 0) { $segments.RemoveAt($segments.Count - 1) }
    } else {
      $segments.Add($segment)
    }
  }
  $joined = ($segments -join '\')
  if ($prefix) { return ($prefix + '\' + $joined).TrimEnd('\').ToLowerInvariant() }
  if ($joined) { return ('\' + $joined).ToLowerInvariant() }
  ''
}
function Get-SessionWorkflowIssues {
  param([string]$Mode, $Values, [string]$AppRoot = '')
  $issues = New-Object System.Collections.Generic.List[object]
  foreach ($setting in $script:UiSettings) {
    if ($setting.Kind -ne 'string') { continue }
    $value = [string]$Values[$setting.Key]
    if ($value -match '["%!&|<>^()\r\n]') {
      $issues.Add([pscustomobject]@{ Key=$setting.Key; Message="A chave '$($setting.Key)' contém um caractere inseguro para os scripts .bat." })
    }
  }
  $source = ([string]$Values['sourceFolder']).Trim()
  if ($Mode -eq 'setup' -and $source -and ($source -match '[\\/]' -or $source.Contains('..'))) {
    $issues.Add([pscustomobject]@{ Key='sourceFolder'; Message='O setup recusa separadores e ".." na pasta da prova. Use apenas o nome da pasta.' })
  }
  $destination = ([string]$Values['destinationFolder']).Trim()
  if ($Mode -eq 'finish' -and $Values['copyProjectBack'] -eq $true -and $destination -and $destination -match '[:*?<>|]') {
    $issues.Add([pscustomobject]@{ Key='destinationFolder'; Message='O encerramento recusa os caracteres : * ? < > | na pasta de resultados.' })
  }
  if ($Mode -eq 'finish' -and $Values['copyProjectBack'] -eq $true -and $Values['cleanup'] -eq $true -and $destination) {
    $www = ([string]$Values['wampFolder']).Trim()
    if (-not $www) { $www = 'C:\wamp64\www' }
    $wwwFull = ConvertTo-SessionNormalizedWindowsPath $www
    $destFull = ''
    if ($destination -match '^[A-Za-z]:' -or $destination.StartsWith('\\')) {
      $destFull = ConvertTo-SessionNormalizedWindowsPath $destination
    } else {
      $rootDrive = ''
      if ($AppRoot -match '^[A-Za-z]:') { $rootDrive = $AppRoot.Substring(0, 2) }
      elseif ($wwwFull -match '^[A-Za-z]:') { $rootDrive = $wwwFull.Substring(0, 2) }
      if ($rootDrive) { $destFull = ConvertTo-SessionNormalizedWindowsPath ($rootDrive + '\' + $destination) }
    }
    if ($wwwFull -and $destFull -and $destFull.Substring(0, 2) -ieq $wwwFull.Substring(0, 2)) {
      if ($destFull -ieq $wwwFull -or $destFull.StartsWith($wwwFull + '\')) {
        $issues.Add([pscustomobject]@{ Key='destinationFolder'; Message="Com limpeza ativa, a pasta de resultados não pode ficar dentro de $www; a limpeza apagaria a cópia." })
      }
    }
  }
  $issues.ToArray()
}
function Get-SessionImpact {
  param([string]$Mode, $Values)
  $items = New-Object System.Collections.Generic.List[object]
  $wamp = ([string]$Values['wampFolder']).Trim()
  if (-not $wamp) { $wamp = 'C:\wamp64\www' }
  $source = ([string]$Values['sourceFolder']).Trim()
  $dbFile = ([string]$Values['dbFile']).Trim()
  $destination = ([string]$Values['destinationFolder']).Trim()
  $cleanup = $Values['cleanup'] -eq $true
  $copy = $Values['copyProject'] -eq $true
  $copyBack = $Values['copyProjectBack'] -eq $true
  $noCopyAndCleanup = ($Mode -eq 'finish' -and -not $copyBack -and $cleanup)
  if ($Mode -eq 'setup') {
    if ($cleanup) {
      $items.Add([pscustomobject]@{ Severity='warning'; Text="A limpeza apaga TODOS os projetos em $wamp (inclusive os não copiados), bancos, Documentos, Área de Trabalho, Downloads, Imagens, Vídeos e Músicas do usuário atual, perfil ALUNO, áreas públicas, extensões e lixeira." })
    } else { $items.Add([pscustomobject]@{ Severity='info'; Text='A limpeza do computador não será executada.' }) }
    $items.Add([pscustomobject]@{ Severity='info'; Text=$(if ($Values['startWamp'] -eq $true) { 'O WAMP será iniciado e o console aguarda o MySQL.' } else { 'O WAMP não será iniciado; o MySQL precisa estar ligado para importar ou remover bancos.' }) })
    $items.Add([pscustomobject]@{ Severity='info'; Text=$(if ($Values['importDb'] -eq $true) { if ($dbFile) { "O banco '$dbFile' será importado." } else { 'O único .sql encontrado será importado.' } } else { 'Nenhum banco será importado.' }) })
    if ($copy) { $items.Add([pscustomobject]@{ Severity='info'; Text="Apenas a pasta da prova escolhida será copiada para $wamp." }) }
    else { $items.Add([pscustomobject]@{ Severity='info'; Text='A prova não será copiada para o WAMP.' }) }
    if ($Values['openInVscode'] -eq $true) {
      $items.Add([pscustomobject]@{ Severity=$(if ($copy) { 'info' } else { 'warning' }); Text=$(if ($copy) { 'O projeto copiado será aberto no VS Code.' } else { 'O VS Code não abre porque a cópia está desligada.' }) })
    }
    $needsSource = $Values['removeMacosJunk'] -eq $true -or $Values['importDb'] -eq $true -or $copy
    if ($needsSource -and -not $source) { $items.Add([pscustomobject]@{ Severity='warning'; Text='O console pedirá o nome da pasta da prova.' }) }
    if ($Values['removeMacosJunk'] -eq $true) {
      $items.Add([pscustomobject]@{ Severity='info'; Text='Os metadados do macOS serão removidos da pasta da prova, mesmo que a limpeza do computador esteja desligada.' })
    }
    if ($Values['monitorLocalLlm'] -ne $true -and $Values['monitorExternalDrive'] -ne $true) {
      $items.Add([pscustomobject]@{ Severity='info'; Text='O monitor não será iniciado.' })
    } else { $items.Add([pscustomobject]@{ Severity='info'; Text='O monitor registrará LLMs e/ou dispositivos externos.' }) }
  } else {
    if ($copyBack) {
      $items.Add([pscustomobject]@{ Severity='info'; Text=$(if ($destination) { "Apenas um projeto do WAMP será copiado para '$destination' no pendrive." } else { 'Apenas um projeto do WAMP será copiado para uma pasta de resultados escolhida no console.' }) })
      if (-not $source) { $items.Add([pscustomobject]@{ Severity='info'; Text='O console pedirá qual projeto do www copiar.' }) }
      if ($cleanup -and -not $destination) { $items.Add([pscustomobject]@{ Severity='warning'; Text="O console perguntará a pasta de resultados; escolha fora de $wamp e das pastas apagadas pela limpeza." }) }
    } else { $items.Add([pscustomobject]@{ Severity='warning'; Text='O projeto do WAMP não será copiado de volta para o pendrive.' }) }
    if ($noCopyAndCleanup) { $items.Add([pscustomobject]@{ Severity='danger'; Text='O projeto será apagado do www sem cópia. Esta ação não pode ser desfeita.' }) }
    if ($cleanup) {
      $items.Add([pscustomobject]@{ Severity='warning'; Text="A limpeza apaga TODOS os projetos em $wamp (inclusive os não copiados), bancos, Documentos, Área de Trabalho, Downloads, Imagens, Vídeos e Músicas do usuário atual, perfil ALUNO, áreas públicas, extensões e lixeira." })
    } else { $items.Add([pscustomobject]@{ Severity='info'; Text='A limpeza do computador não será executada.' }) }
    if ($Values['monitorLocalLlm'] -ne $true -and $Values['monitorExternalDrive'] -ne $true) {
      $items.Add([pscustomobject]@{ Severity='info'; Text='Monitoramento desativado: o encerramento do monitor será ignorado.' })
    } elseif ($copyBack) {
      $items.Add([pscustomobject]@{ Severity='info'; Text='Se houver monitor ativo e a exportação for concluída, o log será gravado dentro da cópia do projeto no pendrive.' })
    } else {
      $items.Add([pscustomobject]@{ Severity='info'; Text='Se houver monitor ativo e a exportação for concluída, o log será gravado na pasta do executável/scripts, não necessariamente na raiz do pendrive.' })
    }
  }
  $items.Add([pscustomobject]@{ Severity='info'; Text='O workflow abre um console separado. O aplicativo informa apenas o código de saída observado.' })
  [pscustomobject]@{ Mode=$Mode; Items=$items.ToArray(); Cleanup=$cleanup; CopyProject=$copy; CopyProjectBack=$copyBack; NoCopyAndCleanup=$noCopyAndCleanup }
}
function Get-SessionBehaviorSignature {
  param($Values)
  $ordered = [ordered]@{}
  foreach ($setting in $script:UiSettings) {
    $ordered[$setting.Key] = if ($setting.Kind -eq 'boolean') { [bool]$Values[$setting.Key] } else { ([string]$Values[$setting.Key]).Trim() }
  }
  ConvertTo-Json -InputObject $ordered -Compress
}
function Save-SessionSettings {
  param([string]$ProjectRoot, $Values, [string]$ExpectedRevision, [scriptblock]$ReplaceFile = $null)
  $path = Join-Path $ProjectRoot 'settings.json'
  $current = Read-SessionSettings $path
  if (-not $current.IsValid) {
    return [pscustomobject]@{ Ok=$false; Code='INVALID_SETTINGS'; Message='O settings.json atual é inválido e não será sobrescrito.'; State=$current; RecoveryPath=$null; ChangedKeys=@() }
  }
  if ($current.Revision -ne $ExpectedRevision) {
    return [pscustomobject]@{ Ok=$false; Code='CONFLICT'; Message='O settings.json foi alterado fora deste aplicativo. Recarregue e tente novamente.'; State=$current; RecoveryPath=$null; ChangedKeys=@() }
  }
  $built = Build-SessionSettingsText $current $Values
  if (-not $built.Ok) {
    return [pscustomobject]@{ Ok=$false; Code='INVALID_VALUES'; Message=($built.Errors -join ' '); Errors=$built.Errors; State=$current; RecoveryPath=$null; ChangedKeys=@() }
  }
  if ($built.ChangedKeys.Count -eq 0) {
    return [pscustomobject]@{ Ok=$true; Code='NO_CHANGE'; Message='Sem alterações.'; State=$current; RecoveryPath=$null; ChangedKeys=@() }
  }
  $body = [System.Text.UTF8Encoding]::new($current.HasBom).GetBytes($built.Text)
  if ($current.HasBom) { $bytes = [byte[]](@(0xEF,0xBB,0xBF) + $body) } else { $bytes = $body }
  $newRevision = Get-SessionHashBytes $bytes
  $temp = Join-Path $ProjectRoot ('.settings.json.' + [guid]::NewGuid().ToString('N') + '.tmp')
  $backup = Join-Path $ProjectRoot ('.settings.json.' + [guid]::NewGuid().ToString('N') + '.bak')
  $keepBackup = $false
  try {
    $stream = [IO.File]::Open($temp, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try { $stream.Write($bytes, 0, $bytes.Length); $stream.Flush($true) } finally { $stream.Dispose() }
    if (-not $current.Exists) {
      try { [IO.File]::Move($temp, $path) }
      catch {
        $latest = Read-SessionSettings $path
        return [pscustomobject]@{ Ok=$false; Code='CONFLICT'; Message='O settings.json foi criado por outro programa. Recarregue e tente novamente.'; State=$latest; RecoveryPath=$null; ChangedKeys=@() }
      }
    } else {
      $keepBackup = $true
      try {
        if ($ReplaceFile) { & $ReplaceFile $temp $path $backup }
        else { [IO.File]::Replace($temp, $path, $backup, $true) }
      }
      catch {
        $recovery = if ([IO.File]::Exists($backup)) { $backup } else { $null }
        $message = "Não foi possível substituir o settings.json. Verifique o arquivo e a cópia de recuperação."
        if ($recovery) { $message += " Cópia de recuperação: $recovery" }
        return [pscustomobject]@{ Ok=$false; Code='WRITE_FAILED'; Message=$message; State=$current; RecoveryPath=$recovery; ChangedKeys=@() }
      }
      $targetFp = Get-SessionFileFingerprint $path
      if ($targetFp -cne $newRevision) {
        return [pscustomobject]@{ Ok=$false; Code='READ_AFTER_WRITE'; Message='O settings.json foi alterado durante o salvamento. Recarregue o arquivo.'; State=(Read-SessionSettings $path); RecoveryPath=$(if ([IO.File]::Exists($backup)) { $backup } else { $null }); ChangedKeys=@() }
      }
      $displaced = Get-SessionFileFingerprint $backup
      if ($displaced -cne $current.Revision) {
        return [pscustomobject]@{ Ok=$false; Code='CONFLICT'; Message="O settings.json foi alterado fora do aplicativo. A cópia exata dos bytes deslocados foi preservada em $backup."; State=(Read-SessionSettings $path); RecoveryPath=$backup; ChangedKeys=@() }
      }
      $after = Read-SessionSettings $path
      if (-not $after.IsValid -or $after.Revision -cne $newRevision) {
        return [pscustomobject]@{ Ok=$false; Code='READ_AFTER_WRITE'; Message='O settings.json mudou depois do salvamento. Recarregue o arquivo.'; State=$after; RecoveryPath=$(if ([IO.File]::Exists($backup)) { $backup } else { $null }); ChangedKeys=@() }
      }
      try {
        [IO.File]::Delete($backup)
        $keepBackup = $false
      } catch {
      }
    }
    $after = Read-SessionSettings $path
    if (-not $after.IsValid -or $after.Revision -cne $newRevision) {
      return [pscustomobject]@{ Ok=$false; Code='READ_AFTER_WRITE'; Message='O arquivo foi gravado, mas a revisão não confere. Recarregue o arquivo.'; State=$after; RecoveryPath=$null; ChangedKeys=@() }
    }
    [pscustomobject]@{ Ok=$true; Code='SAVED'; Message='Configuração salva.'; State=$after; RecoveryPath=$null; ChangedKeys=$built.ChangedKeys }
  } catch {
    $recovery = if ($keepBackup -and [IO.File]::Exists($backup)) { $backup } else { $null }
    $message = "Não foi possível concluir o salvamento: $($_.Exception.Message)"
    if ($recovery) { $message += " Cópia de recuperação: $recovery" }
    [pscustomobject]@{ Ok=$false; Code='WRITE_FAILED'; Message=$message; State=$current; RecoveryPath=$recovery; ChangedKeys=@() }
  } finally {
    if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) }
    if (-not $keepBackup -and [IO.File]::Exists($backup)) { [IO.File]::Delete($backup) }
  }
}
function New-SessionEmptySettingsFile {
  param([string]$ProjectRoot)
  $path = Join-Path $ProjectRoot 'settings.json'
  if ([IO.File]::Exists($path)) {
    return [pscustomobject]@{ Ok=$true; Created=$false; Revision=(Get-SessionFileFingerprint $path); Message='settings.json já existe.' }
  }
  $temp = Join-Path $ProjectRoot ('.settings.json.' + [guid]::NewGuid().ToString('N') + '.tmp')
  try {
    $bytes = [System.Text.UTF8Encoding]::new($false).GetBytes("{`n}`n")
    [IO.File]::WriteAllBytes($temp, $bytes)
    try { [IO.File]::Move($temp, $path) } catch { return [pscustomobject]@{ Ok=$false; Created=$false; Revision=$null; Message='O settings.json foi criado por outro programa.' } }
    [pscustomobject]@{ Ok=$true; Created=$true; Revision=(Get-SessionHashBytes $bytes); Message='settings.json criado vazio.' }
  } finally {
    if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) }
  }
}
function Test-SessionConfirmedSettings {
  param($State, [string]$ExpectedRevision, [string]$ExpectedSignature)
  if (-not $State -or -not $State.IsValid) { return $false }
  if ($State.Revision -cne $ExpectedRevision) { return $false }
  (Get-SessionBehaviorSignature $State.Values) -ceq $ExpectedSignature
}
function Open-SessionSettingsLock {
  param([string]$Path)
  try {
    $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    [pscustomobject]@{ Ok=$true; Stream=$stream; Message='' }
  } catch {
    [pscustomobject]@{ Ok=$false; Stream=$null; Message="Não foi possível proteger o settings.json: $($_.Exception.Message)" }
  }
}
function Get-SessionSystemPowerShell {
  param([string]$SystemRoot = $(if ($env:SystemRoot) { $env:SystemRoot } else { 'C:\Windows' }))
  $roots = @($SystemRoot, $env:SystemRoot, $env:WINDIR, 'C:\Windows') | Where-Object { $_ } | Select-Object -Unique
  foreach ($root in $roots) {
    foreach ($part in @('System32','Sysnative')) {
      $candidate = ($root.TrimEnd('\') + '\' + $part + '\WindowsPowerShell\v1.0\powershell.exe')
      if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    }
  }
  $null
}
function Get-SessionLaunchPlan {
  param(
    [string]$ProjectRoot,
    [string]$Mode,
    [string]$Platform = $(if ($env:OS -eq 'Windows_NT') { 'win32' } else { 'other' }),
    [string]$SystemRoot = $(if ($env:SystemRoot) { $env:SystemRoot } else { 'C:\Windows' })
  )
  if ($Mode -ne 'setup' -and $Mode -ne 'finish') { return [pscustomobject]@{ Ok=$false; Code='INVALID_MODE'; Message='Modo inválido.' } }
  if ($Platform -ne 'win32') { return [pscustomobject]@{ Ok=$false; Code='WINDOWS_ONLY'; Message='A execução do workflow está disponível apenas no Windows.' } }
  $scriptName = if ($Mode -eq 'setup') { 'setup_session.bat' } else { 'finish_session.bat' }
  $scriptPath = Join-Path $ProjectRoot $scriptName
  if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf)) {
    return [pscustomobject]@{ Ok=$false; Code='SCRIPT_MISSING'; Message="$scriptName não foi encontrado na pasta do projeto."; ScriptPath=$scriptPath }
  }
  $cmd = ($SystemRoot.TrimEnd('\') + '\System32\cmd.exe')
  [pscustomobject]@{
    Ok=$true
    Code='OK'
    Mode=$Mode
    ScriptName=$scriptName
    ScriptPath=$scriptPath
    FileName=$cmd
    Arguments=@('/d','/c',('.\' + $scriptName))
    WorkingDirectory=$ProjectRoot
  }
}
function Get-SessionChildEnvironment {
  param($Values, $BaseEnvironment, [string]$PowerShellDirectory)
  if (-not $BaseEnvironment) { $BaseEnvironment = [Environment]::GetEnvironmentVariables() }
  $environment = @{}
  $basePath = ''
  foreach ($key in $BaseEnvironment.Keys) {
    $upper = ([string]$key).ToUpperInvariant()
    if ($upper -eq 'PATH') { if (-not $basePath) { $basePath = [string]$BaseEnvironment[$key] }; continue }
    if ($upper.StartsWith('CFG_') -or $upper.StartsWith('SESSIONAPP_') -or $upper -eq 'WAMP_AUTOSTART' -or $upper -eq 'DB_FILE' -or $upper -eq 'SOURCE_FOLDER' -or $upper -eq 'WAMP_WWW' -or $upper -in @('SETUP_WAMP_SKIP_MONITOR','SETUP_WAMP_SKIP_CODE_LAUNCH','SETUP_WAMP_SKIP_RECYCLE_BIN','CLEANUP_WAMP_NO_PAUSE','IMPORT_DATABASE_NO_PAUSE','START_WAMP_NO_PAUSE','USER_PROFILE_ROOT','DOC_PATH','DOCS_PATH','ALUNO_PROFILE','EXTENSION_LIST')) { continue }
    $environment[$key] = $BaseEnvironment[$key]
  }
  foreach ($setting in $script:UiSettings) {
    if ($setting.Kind -eq 'boolean') {
      $environment[$setting.Env] = if ($Values[$setting.Key] -eq $true) { '1' } else { '0' }
    } else {
      $text = ([string]$Values[$setting.Key]).Trim()
      if ($setting.Key -eq 'wampFolder') { $environment[$setting.Env] = if ($text) { $text } else { 'C:\wamp64\www' } }
      elseif ($text) { $environment[$setting.Env] = $text }
    }
  }
  $parts = @($basePath -split ';' | Where-Object { $_ })
  if ($PowerShellDirectory) {
    $trusted = $PowerShellDirectory.TrimEnd('\')
    $parts = @($parts | Where-Object { $_.TrimEnd('\') -ine $trusted })
    $parts = @($trusted) + $parts
  }
  if ($parts.Count -gt 0) { $environment['PATH'] = ($parts -join ';') }
  $environment['NoDefaultCurrentDirectoryInExePath'] = '1'
  $environment
}
function New-SessionCaptureEvidence {
  param([string]$FixtureRoot, [string]$CaptureBase)
  if (-not (Test-Path -LiteralPath $FixtureRoot -PathType Container)) { throw "FixtureRoot não existe: $FixtureRoot" }
  $path = Join-Path $FixtureRoot 'settings.json'
  if (-not [IO.File]::Exists($path)) {
    $created = New-SessionEmptySettingsFile $FixtureRoot
    if (-not $created.Ok) { throw $created.Message }
  }
  $state = Read-SessionSettings $path
  if (-not $state.IsValid) { throw 'O settings.json da fixture é inválido.' }
  $values = @{}
  foreach ($setting in $script:UiSettings) { $values[$setting.Key] = $state.Values[$setting.Key] }
  $values['sourceFolder'] = 'captura-fixture'
  $save = Save-SessionSettings -ProjectRoot $FixtureRoot -Values $values -ExpectedRevision $state.Revision
  if (-not $save.Ok) { throw "Falha ao gravar evidência de edição: $($save.Message)" }
  $after = Read-SessionSettings $path
  $impact = Get-SessionImpact 'finish' $after.Values
  $evidence = [pscustomobject]@{
    FixtureRoot = $FixtureRoot
    SettingsPath = $path
    SavedSourceFolder = $after.Values['sourceFolder']
    Revision = $after.Revision
    Valid = $after.IsValid
    UnknownKeys = $after.UnknownKeys
    Impact = $impact.Items
    CapturedAt = (Get-Date).ToString('o')
    Inert = $true
  }
  [IO.File]::WriteAllText(($CaptureBase + '.json'), ($evidence | ConvertTo-Json -Depth 8), [System.Text.UTF8Encoding]::new($false))
  $evidence
}
