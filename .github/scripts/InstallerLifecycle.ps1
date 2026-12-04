<#
Cycle de vie de l'installeur sur un runner Windows jetable :
  Baseline        état du compte avant toute installation (fichiers, registre, tâches, services)
  Install         installe un setup en silencieux puis vérifie que le mod fonctionne
  Uninstall       désinstalle, puis compare l'état final avec Baseline : tout reste fait échouer
  Snapshot/Compare  mêmes mesures, utilisables seules pour diagnostiquer

Ne lancez pas ce script sur un PC de joueur : il installe et désinstalle Better AutoLoot
dans le profil courant.
#>
param(
    [ValidateSet('Baseline', 'Install', 'Uninstall', 'Snapshot', 'Compare')][string]$Phase,
    [string]$WorkDir = (Join-Path ([IO.Path]::GetTempPath()) 'autoloot-lifecycle'),
    [string]$Installer,
    [string]$ExpectedVersion,
    [ValidateSet('previous', 'upgrade')][string]$Label = 'previous',
    [string]$PayloadDir,
    [string]$Output,
    [string]$Before,
    [string]$After
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 1.0

$AppId = 'BetterAutoLoot-DLTB'
$UninstallKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\' + $AppId + '_is1'
$StartupShortcutName = 'Better AutoLoot.lnk'
$InstallTimeoutSeconds = 1200
$script:Failures = [Collections.Generic.List[string]]::new()

New-Item -ItemType Directory -Path $WorkDir -Force | Out-Null
$WorkDir = (Resolve-Path -LiteralPath $WorkDir).ProviderPath

function Folder([Environment+SpecialFolder]$Name) { [Environment]::GetFolderPath($Name) }
$LocalAppData = Folder LocalApplicationData
$TempRoot = Join-Path $LocalAppData 'Temp'
$DefaultInstallDir = Join-Path $LocalAppData 'Programs\Better AutoLoot'

function Write-Step([string]$Message) { Write-Host ('==> ' + $Message) }
function Add-Failure([string]$Message) {
    $script:Failures.Add($Message)
    Write-Host ('::error::' + $Message)
}
function Assert-True([bool]$Condition, [string]$Message) {
    if ($Condition) { Write-Host ('  ok  ' + $Message) } else { Add-Failure $Message }
    return $Condition
}
function Complete-Phase([string]$Name) {
    if ($script:Failures.Count) {
        throw ($Name + ' : ' + $script:Failures.Count + ' vérification(s) en échec.' + [Environment]::NewLine +
            ($script:Failures -join [Environment]::NewLine))
    }
    Write-Step ($Name + ' : toutes les vérifications passent.')
}
function Add-Summary([string]$Markdown) {
    if ($env:GITHUB_STEP_SUMMARY) { Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Value $Markdown -Encoding utf8 }
}

# ---------------------------------------------------------------- inventaire

function Format-RegistryData($Data) {
    if ($null -eq $Data) { return '<null>' }
    if ($Data -is [byte[]]) {
        $head = [Convert]::ToHexString($Data, 0, [Math]::Min($Data.Length, 64))
        return 'bin:' + $Data.Length + ':' + $head
    }
    if ($Data -is [string[]]) { $text = $Data -join "`n" } else { $text = [string]$Data }
    if ($text.Length -gt 512) { $text = $text.Substring(0, 512) + '...' }
    return $text
}

function Add-RegistryTree($Map, [Microsoft.Win32.RegistryKey]$Hive, [string]$Prefix, [string]$SubPath, [bool]$Recurse = $true) {
    $stack = [Collections.Generic.Stack[string]]::new()
    $stack.Push($SubPath)
    while ($stack.Count) {
        $path = $stack.Pop()
        $key = $null
        try { $key = if ($path) { $Hive.OpenSubKey($path, $false) } else { $Hive } } catch { continue }
        if (-not $key) { continue }
        try {
            $display = if ($path) { $Prefix + '\' + $path } else { $Prefix }
            $Map['K' + "`t" + $display] = ''
            foreach ($name in $key.GetValueNames()) {
                try { $data = $key.GetValue($name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames) }
                catch { $data = '<unreadable>' }
                $Map['V' + "`t" + $display + "`t" + $name] = Format-RegistryData $data
            }
            if ($Recurse) {
                foreach ($child in $key.GetSubKeyNames()) { $stack.Push($(if ($path) { $path + '\' + $child } else { $child })) }
            }
        } catch {
        } finally { if ($path) { $key.Dispose() } }
    }
}

function Add-FileTree($Map, [string]$Tag, [string]$Root, [int]$Depth = [int]::MaxValue, [string]$Pattern = '*', [string]$NameRegex, [switch]$SkipReparse) {
    if (-not $Root -or -not (Test-Path -LiteralPath $Root -PathType Container)) { return }
    $options = [IO.EnumerationOptions]::new()
    $options.RecurseSubdirectories = $Depth -gt 0
    $options.MaxRecursionDepth = [Math]::Max($Depth, 0)
    $options.IgnoreInaccessible = $true
    $options.AttributesToSkip = if ($SkipReparse) { [IO.FileAttributes]::ReparsePoint } else { [IO.FileAttributes]0 }
    $options.MatchType = [IO.MatchType]::Win32
    try {
        foreach ($entry in [IO.Directory]::EnumerateFileSystemEntries($Root, $Pattern, $options)) {
            if ($NameRegex -and [IO.Path]::GetFileName($entry) -notmatch $NameRegex) { continue }
            $kind = if ([IO.Directory]::Exists($entry)) { 'dir' } else { 'file' }
            $Map[$Tag + "`t" + $entry] = $kind
        }
    } catch { Write-Host ('  (lecture partielle de ' + $Root + ' : ' + $_.Exception.Message + ')') }
}

function Get-Inventory {
    $map = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase)
    $watch = [Diagnostics.Stopwatch]::StartNew()
    # Emplacements qu'un installeur utilisateur peut toucher, en entier.
    foreach ($root in @((Join-Path $LocalAppData 'Programs'), (Folder StartMenu), (Folder CommonStartMenu),
                        (Folder Desktop), (Folder CommonDesktopDirectory), (Folder MyDocuments), (Folder CommonDocuments))) {
        Add-FileTree $map 'F' $root
    }
    # Premier niveau des dossiers de données : un nouveau dossier d'application s'y voit.
    foreach ($root in @((Folder ApplicationData), $LocalAppData, (Join-Path (Split-Path $LocalAppData) 'LocalLow'), (Folder CommonApplicationData))) {
        Add-FileTree $map 'F' $root -Depth 0
    }
    # Fichiers temporaires de l'installeur, du désinstalleur et du runtime (Frida).
    Add-FileTree $map 'F' $TempRoot -Depth 0 -NameRegex '^(is-.*\.tmp|_iu.*\.tmp|frida-.*|Setup Log.*|Uninstall Log.*)$|autoloot'
    Add-FileTree $map 'F' $env:USERPROFILE -Depth 0
    # Recherche par nom dans tout le profil et ProgramData, à toute profondeur.
    foreach ($root in @((Split-Path $LocalAppData), (Folder MyDocuments), (Folder Desktop), (Folder CommonApplicationData))) {
        foreach ($pattern in @('*autoloot*', '*dying light*', '*dyinglight*')) {
            Add-FileTree $map 'N' $root -Pattern $pattern -SkipReparse
        }
    }
    # Registre : tout HKCU, plus les points de démarrage et de désinstallation machine.
    Add-RegistryTree $map ([Microsoft.Win32.Registry]::CurrentUser) 'HKCU' ''
    $hklm = [Microsoft.Win32.Registry]::LocalMachine
    foreach ($path in @('SOFTWARE\Microsoft\Windows\CurrentVersion\Run', 'SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce',
                        'SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run', 'SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\RunOnce',
                        'SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer\Run')) {
        Add-RegistryTree $map $hklm 'HKLM' $path
    }
    foreach ($path in @('SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall')) {
        Add-RegistryTree $map $hklm 'HKLM' $path -Recurse $false
        $key = $hklm.OpenSubKey($path, $false)
        if ($key) { try { foreach ($name in $key.GetSubKeyNames()) { $map['K' + "`t" + 'HKLM\' + $path + '\' + $name] = '' } } finally { $key.Dispose() } }
    }
    foreach ($task in @(Get-ScheduledTask -ErrorAction SilentlyContinue)) {
        $actions = @($task.Actions | ForEach-Object {
            $action = $_
            @('Execute', 'Arguments', 'ClassId', 'Data') | Where-Object { $action.PSObject.Properties[$_] } |
                ForEach-Object { [string]$action.$_ }
        }) -join ' '
        $map['T' + "`t" + $task.TaskPath + $task.TaskName] = $actions
    }
    foreach ($service in @(Get-CimInstance Win32_Service -ErrorAction SilentlyContinue)) {
        $map['S' + "`t" + $service.Name] = [string]$service.PathName
    }
    Write-Host ('  inventaire : ' + $map.Count + ' entrées en ' + [int]$watch.Elapsed.TotalSeconds + ' s')
    return $map
}

function Save-Inventory([string]$Path) {
    $inventory = Get-Inventory
    $inventory | ConvertTo-Json -Depth 2 -Compress | Set-Content -LiteralPath $Path -Encoding utf8
}

function Read-Inventory([string]$Path) {
    Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable
}

# Écritures que Windows fait seul quand un programme est lancé ou un raccourci créé.
# Elles sont listées dans le rapport, sans faire échouer : elles ne viennent pas de l'installeur.
$WindowsTracePatterns = @(
    '^HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer(\\(?!StartupApproved)|$)',
    '^HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\(UFH|CloudStore|Shell Extensions|Notifications|Internet Settings|ApplicationFrame|Search|SearchSettings|ContentDeliveryManager|PushNotifications)(\\|$)',
    '^HKCU\\Software\\Microsoft\\Windows\\Shell\\(Bags|BagMRU)(\\|$)',
    '^HKCU\\Software\\Classes\\Local Settings\\(MuiCache|Software\\Microsoft\\Windows\\Shell\\(MuiCache|Bags|BagMRU))(\\|$)',
    '^HKCU\\Software\\Microsoft\\Windows NT\\CurrentVersion\\AppCompatFlags\\Compatibility Assistant(\\|$)',
    '^HKCU\\Software\\Microsoft\\RestartManager(\\|$)',
    '^HKCU\\Software\\Microsoft\\SystemCertificates(\\|$)',
    '^HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\(WinTrust|Diagnostics|DeviceAccess|CapabilityAccessManager|BackgroundAccessApplications)(\\|$)',
    '^HKCU\\Console(\\|$)',
    '^HKCU\\Software\\Microsoft\\(Windows Search|InputPersonalization|Input|Speech_OneCore|IdentityCRL|Office)(\\|$)',
    '^HKCU\\Software\\Microsoft\\Windows NT\\CurrentVersion\\(TileDataModel|HostActivityManager)(\\|$)',
    '^HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\(Group Policy|GameDVR|Privacy|Authentication|Lock Screen|Holographic)(\\|$)',
    '^HKCU\\(Volatile Environment|SessionInformation)(\\|$)'
)
# Un changement de valeur existante n'échoue que sur ces points de démarrage et d'environnement,
# ou s'il mentionne le mod.
$PersistencePattern = '\\(Run|RunOnce|RunServices|RunServicesOnce|RunNotification|StartupApproved|Environment|Uninstall|App Paths|Winlogon|Policies)(\\|$|\t)'
# Enregistrement en tâche de fond des applications du Store (paquets AppX) par Windows sur le runner.
$PackagedAppPattern = 'AppX[0-9a-z]{32}|_8wekyb3d8bbwe|\\WindowsApps\\|\\Extensions\\ContractId(\\|$|\t)|\\CurrentVersion\\(AppModel|AppContainer)(\\|$|\t)'
# Dossier temporaire que le désinstalleur Inno Setup ne peut pas supprimer pendant qu'il s'exécute.
$InnoUninstallTempPattern = '\\is-[0-9A-Z]+-uninstall\.tmp$'
# Dossiers de données créés en tâche de fond par des logiciels de l'image du runner (Firefox, ses mises à jour),
# sans lien avec le mod, qui ne lance aucun navigateur.
$RunnerDataPattern = '\\AppData\\(Local|Roaming|LocalLow)\\Mozilla$'

function Get-EntryPath([string]$Entry) { ($Entry -split "`t")[1] }

function Test-WindowsTrace([string]$Entry) {
    $kind = $Entry.Substring(0, 1)
    if ($kind -notin @('K', 'V')) { return $false }
    $path = Get-EntryPath $Entry
    foreach ($pattern in $WindowsTracePatterns) { if ($path -match $pattern) { return $true } }
    return $false
}

function Format-Entry([string]$Entry, $Value) {
    $parts = $Entry -split "`t"
    $label = switch ($parts[0]) {
        'F' { 'fichier/dossier' }
        'N' { 'nom trouvé' }
        'K' { 'clé de registre' }
        'V' { 'valeur de registre' }
        'T' { 'tâche planifiée' }
        'S' { 'service' }
        default { $parts[0] }
    }
    $text = $label + ' : ' + $parts[1]
    if ($parts.Count -gt 2) { $text += ' -> ' + $parts[2] }
    if ($Value) { $text += ' = ' + $Value }
    return $text
}

# Fichiers, tâches et services : toute différence est un reste.
# Registre : Windows y écrit sans cesse pour lui-même ; un ajout, retrait ou changement n'échoue
# que s'il nomme le mod (hors traces connues de Windows) ou touche un point de démarrage,
# d'environnement ou de désinstallation. Le reste est compté dans le rapport.
function Get-EntryVerdict([string]$Entry, [string]$Value, [string]$Mention, $PackagedKeys) {
    $kind = $Entry.Substring(0, 1)
    $path = Get-EntryPath $Entry
    if ($kind -eq 'F' -and $path -match $InnoUninstallTempPattern) { return 'trace' }
    if ($kind -eq 'F' -and $path -match $RunnerDataPattern) { return 'trace' }
    if ($kind -notin @('K', 'V')) { return 'leftover' }
    $text = $Entry + "`t" + $Value
    if ($text -match $PackagedAppPattern -or ($kind -eq 'K' -and $PackagedKeys.Contains($path))) { return 'windows' }
    if ($text -match $Mention) { if (Test-WindowsTrace $Entry) { return 'trace' } else { return 'leftover' } }
    if ($Entry -match $PersistencePattern -and -not (Test-WindowsTrace $Entry)) { return 'leftover' }
    return 'windows'
}

function Compare-Inventory($BeforeMap, $AfterMap, [string]$InstallDir, $PreviousMap) {
    $mention = 'autoloot|dying ?light'
    if ($InstallDir) { $mention += '|' + [regex]::Escape($InstallDir.TrimEnd('\')) }
    $leftovers = [Collections.Generic.List[string]]::new()
    $traces = [Collections.Generic.List[string]]::new()
    $windows = [Collections.Generic.List[string]]::new()
    $legacy = [Collections.Generic.List[string]]::new()
    # Clés dont une valeur désigne un paquet du Store : la clé elle-même vient aussi de Windows.
    $packagedKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($map in @($BeforeMap, $AfterMap)) {
        foreach ($entry in $map.Keys) {
            if ($entry.StartsWith('V') -and ($entry + "`t" + [string]$map[$entry]) -match $PackagedAppPattern) { [void]$packagedKeys.Add((Get-EntryPath $entry)) }
        }
    }
    function Add-Verdict([string]$Verdict, [string]$Text) {
        switch ($Verdict) { 'leftover' { $leftovers.Add($Text) } 'trace' { $traces.Add($Text) } default { $windows.Add($Text) } }
    }
    foreach ($entry in $AfterMap.Keys) {
        $value = [string]$AfterMap[$entry]
        if (-not $BeforeMap.ContainsKey($entry)) {
            $verdict = Get-EntryVerdict $entry $value $mention $packagedKeys
            # Temporaires déjà présents juste après l'installation de la version publiée : la version
            # construite ne les a pas créés. Signalés sans bloquer, pour ne mesurer que ce qu'on livre.
            if ($verdict -eq 'leftover' -and $PreviousMap -and $entry.StartsWith('F') -and $PreviousMap.ContainsKey($entry) -and
                (Get-EntryPath $entry).StartsWith($TempRoot, [StringComparison]::OrdinalIgnoreCase)) {
                $legacy.Add('reste ' + (Format-Entry $entry $value)); continue
            }
            Add-Verdict $verdict ('reste ' + (Format-Entry $entry $value))
        } elseif ([string]$BeforeMap[$entry] -cne $value) {
            $previous = [string]$BeforeMap[$entry]
            Add-Verdict (Get-EntryVerdict $entry ($previous + "`t" + $value) $mention $packagedKeys) ('modifié ' + (Format-Entry $entry ($previous + ' => ' + $value)))
        }
    }
    foreach ($entry in $BeforeMap.Keys) {
        if ($AfterMap.ContainsKey($entry)) { continue }
        $path = Get-EntryPath $entry
        # Les temporaires préexistants peuvent être nettoyés par d'autres programmes.
        if ($entry.StartsWith('F') -and $path.StartsWith($TempRoot, [StringComparison]::OrdinalIgnoreCase)) { continue }
        Add-Verdict (Get-EntryVerdict $entry ([string]$BeforeMap[$entry]) $mention $packagedKeys) ('supprimé (existait avant installation) ' + (Format-Entry $entry $null))
    }
    return [pscustomobject]@{ Leftovers = @($leftovers | Sort-Object); WindowsTraces = @($traces | Sort-Object); PreviousVersionLeftovers = @($legacy | Sort-Object)
                              WindowsChanges = @($windows | Sort-Object); ChangedValues = $windows.Count }
}

# ---------------------------------------------------------------- installation

function Get-UninstallEntry {
    if (-not (Test-Path -LiteralPath $UninstallKey)) { return $null }
    return Get-ItemProperty -LiteralPath $UninstallKey
}

function Get-InstallDir {
    $entry = Get-UninstallEntry
    if ($entry -and $entry.PSObject.Properties['InstallLocation'] -and $entry.InstallLocation) {
        return $entry.InstallLocation.TrimEnd('\')
    }
    return $DefaultInstallDir
}

function Invoke-Setup([string]$Path, [string[]]$Arguments, [string]$Name) {
    Write-Step ($Name + ' : ' + $Path + ' ' + ($Arguments -join ' '))
    $watch = [Diagnostics.Stopwatch]::StartNew()
    # Pas de Start-Process -Wait : il attendrait aussi le watcher lancé en arrière-plan par le setup.
    $process = Start-Process -FilePath $Path -ArgumentList $Arguments -PassThru
    $null = $process.Handle
    if (-not $process.WaitForExit($InstallTimeoutSeconds * 1000)) {
        Add-Failure ($Name + ' ne s''est pas terminé en ' + $InstallTimeoutSeconds + ' s')
        try { $process.Kill($true) } catch { }
        return $null
    }
    Write-Host ('  terminé en ' + [int]$watch.Elapsed.TotalSeconds + ' s, code ' + $process.ExitCode)
    return $process.ExitCode
}

function Read-JsonFile([string]$Path) {
    try { return Get-Content -LiteralPath $Path -Raw -Encoding utf8 | ConvertFrom-Json } catch { return $null }
}

function Get-WatcherState([string]$InstallDir) {
    Read-JsonFile (Join-Path $InstallDir 'evidence\autoloot5m\watch-status.json')
}

function Wait-Watcher([string]$InstallDir, [scriptblock]$Condition, [int]$TimeoutSeconds = 60) {
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    do {
        $state = Get-WatcherState $InstallDir
        try { if ($state -and (& $Condition $state)) { return $state } } catch { }
        Start-Sleep -Milliseconds 500
    } while ([DateTime]::UtcNow -lt $deadline)
    return Get-WatcherState $InstallDir
}

function Test-ProcessFromInstall([int]$ProcessId, [string]$InstallDir) {
    if ($ProcessId -le 0) { return $null }
    $process = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
    if (-not $process) { return $null }
    $expected = Join-Path $InstallDir 'runtime\pythonw.exe'
    if ($process.Path -and -not [string]::Equals($process.Path, $expected, [StringComparison]::OrdinalIgnoreCase)) { return $null }
    return $process
}

function Get-StartupShortcut {
    $path = Join-Path (Folder Startup) $StartupShortcutName
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    return (New-Object -ComObject WScript.Shell).CreateShortcut($path)
}

function Invoke-Lifecycle([string]$InstallDir, [string]$Action) {
    $powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    & $powershell -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $InstallDir 'tools\manage.ps1') -Action $Action -Root $InstallDir | Out-Host
    return $LASTEXITCODE
}

function Test-Payload([string]$InstallDir, [string]$Stage) {
    Write-Step 'Fichiers installés identiques au paquet construit'
    $stageRoot = (Resolve-Path -LiteralPath $Stage).ProviderPath.TrimEnd('\')
    $expected = @{}
    foreach ($file in Get-ChildItem -LiteralPath $stageRoot -Recurse -File -Force) {
        $expected[$file.FullName.Substring($stageRoot.Length + 1)] = $file
    }
    $missing = [Collections.Generic.List[string]]::new(); $different = [Collections.Generic.List[string]]::new()
    foreach ($relative in $expected.Keys) {
        $installed = Join-Path $InstallDir $relative
        if (-not (Test-Path -LiteralPath $installed -PathType Leaf)) { $missing.Add($relative); continue }
        if ((Get-FileHash -LiteralPath $installed).Hash -ne (Get-FileHash -LiteralPath $expected[$relative].FullName).Hash) { $different.Add($relative) }
    }
    # Fichiers produits par le mod ou par Inno Setup : attendus en plus du paquet.
    $allowed = '^(evidence\\|unins\d+\.(exe|dat)$|\.autoloot-(owned|disabled)$|autoloot\.local\.json$)|(^|\\)__pycache__\\'
    $stale = @(Get-ChildItem -LiteralPath $InstallDir -Recurse -File -Force | ForEach-Object { $_.FullName.Substring($InstallDir.Length + 1) } |
        Where-Object { -not $expected.ContainsKey($_) -and $_ -notmatch $allowed })
    Assert-True ($expected.Count -gt 0) ('le paquet construit contient ' + $expected.Count + ' fichiers') | Out-Null
    Assert-True ($missing.Count -eq 0) ('aucun fichier du paquet manquant' + $(if ($missing.Count) { ' : ' + (($missing | Select-Object -First 20) -join ', ') })) | Out-Null
    Assert-True ($different.Count -eq 0) ('aucun fichier différent du paquet' + $(if ($different.Count) { ' : ' + (($different | Select-Object -First 20) -join ', ') })) | Out-Null
    Assert-True ($stale.Count -eq 0) ('aucun fichier obsolète de la version précédente' + $(if ($stale.Count) { ' : ' + (($stale | Select-Object -First 20) -join ', ') })) | Out-Null
}

function Test-Installation([string]$Version, [string]$Kind, [string]$Stage, [datetime]$StartedAt) {
    $strict = $Kind -eq 'upgrade'
    Write-Step ('Vérification de l''installation (' + $Kind + ', attendu ' + $Version + ')')
    $entry = Get-UninstallEntry
    if (-not (Assert-True ($null -ne $entry) ('entrée de désinstallation ' + $UninstallKey))) { return }
    $installDir = Get-InstallDir
    Write-Host ('  dossier : ' + $installDir)
    $displayVersion = if ($entry.PSObject.Properties['DisplayVersion']) { [string]$entry.DisplayVersion } else { '' }
    if ($strict) { Assert-True ($displayVersion -eq $Version) ('version affichée par Windows = ' + $Version + ' (lu : ' + $displayVersion + ')') | Out-Null }
    elseif ($displayVersion -ne $Version) { Write-Host ('::warning::La version ' + $Version + ' publiée s''enregistre comme ' + $displayVersion) }
    Assert-True (@(Get-ChildItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall' | Where-Object { (Get-ItemProperty -LiteralPath $_.PSPath).PSObject.Properties['DisplayName'] -and (Get-ItemProperty -LiteralPath $_.PSPath).DisplayName -like 'Better AutoLoot*' }).Count -eq 1) 'une seule entrée Better AutoLoot dans Programmes et fonctionnalités' | Out-Null
    $uninstaller = if ($entry.PSObject.Properties['UninstallString']) { ([string]$entry.UninstallString).Trim('"') } else { '' }
    Assert-True ($uninstaller -and (Test-Path -LiteralPath $uninstaller -PathType Leaf)) ('désinstalleur présent : ' + $uninstaller) | Out-Null
    Assert-True ((Test-Path -LiteralPath (Join-Path $installDir '.autoloot-owned')) -and (Get-Content -LiteralPath (Join-Path $installDir '.autoloot-owned') -Raw) -eq 'BetterAutoLoot-DLTB-v1') 'marqueur .autoloot-owned' | Out-Null
    foreach ($relative in @('runtime\python.exe', 'runtime\pythonw.exe', 'tools\manage.ps1', 'tools\autoloot_watch.py', 'tools\autoloot_runtime.py')) {
        Assert-True (Test-Path -LiteralPath (Join-Path $installDir $relative) -PathType Leaf) ('fichier ' + $relative) | Out-Null
    }
    $versionFile = Join-Path $installDir 'tools\mod_version.py'
    if ($strict -or (Test-Path -LiteralPath $versionFile)) {
        $declared = if (Test-Path -LiteralPath $versionFile) { [regex]::Match((Get-Content -LiteralPath $versionFile -Raw), "VERSION\s*=\s*'([^']+)'").Groups[1].Value } else { '' }
        Assert-True ($declared -eq $Version) ('tools\mod_version.py déclare ' + $Version + ' (lu : ' + $declared + ')') | Out-Null
    }

    Write-Step 'Runtime Python embarqué'
    $probe = 'import sys,frida,capstone,pefile,runtime_paths,runtime_profile; print(sys.version.split()[0], frida.__version__)'
    $output = & (Join-Path $installDir 'runtime\python.exe') -B -c $probe 2>&1
    Assert-True ($LASTEXITCODE -eq 0) ('imports frida/capstone/pefile/outils : ' + ($output -join ' ')) | Out-Null

    Write-Step 'Raccourcis'
    $shortcut = Get-StartupShortcut
    if (Assert-True ($null -ne $shortcut) ('raccourci de démarrage Windows ' + $StartupShortcutName)) {
        Assert-True ([string]::Equals($shortcut.TargetPath, (Join-Path $installDir 'runtime\pythonw.exe'), [StringComparison]::OrdinalIgnoreCase)) ('démarrage -> ' + $shortcut.TargetPath) | Out-Null
        Assert-True ($shortcut.Arguments -like ('*' + (Join-Path $installDir 'tools\autoloot_watch.py') + '*')) ('arguments de démarrage : ' + $shortcut.Arguments) | Out-Null
    }
    $group = Join-Path (Folder Programs) 'Better AutoLoot'
    $links = @(Get-ChildItem -LiteralPath $group -Filter '*.lnk' -ErrorAction SilentlyContinue)
    Assert-True ($links.Count -gt 0) ('menu Démarrer : ' + (($links | ForEach-Object Name) -join ', ')) | Out-Null
    $shell = New-Object -ComObject WScript.Shell
    foreach ($link in $links) {
        $target = $shell.CreateShortcut($link.FullName)
        Assert-True (Test-Path -LiteralPath $target.TargetPath -PathType Leaf) ($link.Name + ' -> ' + $target.TargetPath) | Out-Null
        $script = [regex]::Match($target.Arguments, '"([^"]+\.(py|ps1|vbs))"').Groups[1].Value
        if ($script) { Assert-True (Test-Path -LiteralPath $script -PathType Leaf) ($link.Name + ' script ' + $script) | Out-Null }
    }

    Write-Step 'Watcher lancé par l''installation'
    $state = Wait-Watcher $installDir { param($s) $s.running -eq $true -and $s.phase -notin @('starting', 'error') } 60
    $watcherOk = Assert-True ($state -and $state.running -eq $true -and $state.phase -notin @('starting', 'error', 'stopped')) ('watcher actif, phase ' + $(if ($state) { $state.phase } else { '<absent>' }))
    $watcher = if ($state) { Test-ProcessFromInstall ([int]$state.host_pid) $installDir } else { $null }
    Assert-True ($null -ne $watcher) ('processus watcher ' + $(if ($state) { $state.host_pid }) + ' issu de runtime\pythonw.exe') | Out-Null
    if ($watcher -and $strict) {
        Assert-True ($watcher.StartTime -ge $StartedAt.AddSeconds(-1)) ('watcher relancé par la mise à jour (démarré ' + $watcher.StartTime.ToString('HH:mm:ss') + ')') | Out-Null
    }
    if ($watcher) { @{ pid = $watcher.Id; started = $watcher.StartTime.ToString('o') } | ConvertTo-Json | Set-Content (Join-Path $WorkDir ($Kind + '-watcher.json')) }

    if ($watcherOk) {
        Write-Step 'Pause puis reprise (actions des raccourcis du menu Démarrer)'
        Assert-True ((Invoke-Lifecycle $installDir 'Pause') -eq 0) 'Pause : code 0' | Out-Null
        $paused = Wait-Watcher $installDir { param($s) $s.paused -eq $true } 45
        Assert-True ($paused -and $paused.paused -eq $true -and $paused.running -eq $true) ('watcher en pause, phase ' + $(if ($paused) { $paused.phase })) | Out-Null
        Assert-True ((Invoke-Lifecycle $installDir 'Resume') -eq 0) 'Resume : code 0' | Out-Null
        $resumed = Wait-Watcher $installDir { param($s) $s.paused -eq $false -and $s.running -eq $true } 45
        Assert-True ($resumed -and $resumed.paused -eq $false -and $resumed.running -eq $true) ('watcher repris, phase ' + $(if ($resumed) { $resumed.phase })) | Out-Null
    }

    $updates = Read-JsonFile (Join-Path $installDir 'evidence\updates\state.json')
    if ($updates) { Write-Host ('  vérification des mises à jour : ' + $updates.status + $(if ($updates.PSObject.Properties['error'] -and $updates.error) { ' (' + $updates.error + ')' })) }

    if ($Stage) { Test-Payload $installDir $Stage }
}

function Copy-Evidence([string]$Name) {
    $installDir = Get-InstallDir
    $target = Join-Path $WorkDir ('evidence-' + $Name)
    if (Test-Path -LiteralPath (Join-Path $installDir 'evidence')) {
        Copy-Item -LiteralPath (Join-Path $installDir 'evidence') -Destination $target -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ---------------------------------------------------------------- phases

# Le dot-sourcing expose les fonctions sans lancer de phase (diagnostic, tests).
if ($MyInvocation.InvocationName -eq '.') { return }
if (-not $Phase) { throw 'Choisissez -Phase Baseline, Install, Uninstall, Snapshot ou Compare.' }

switch ($Phase) {
    'Snapshot' {
        if (-not $Output) { throw '-Output requis' }
        Save-Inventory $Output
    }
    'Compare' {
        $result = Compare-Inventory (Read-Inventory $Before) (Read-Inventory $After) $DefaultInstallDir
        $result.Leftovers | ForEach-Object { Write-Host ('RESTE  ' + $_) }
        $result.WindowsTraces | ForEach-Object { Write-Host ('trace  ' + $_) }
        Write-Host ('changements de registre faits par Windows (ignorés) : ' + $result.ChangedValues)
        if ($Output) { $result | ConvertTo-Json -Depth 3 | Set-Content -LiteralPath $Output -Encoding utf8 }
    }
    'Baseline' {
        if ((Get-UninstallEntry) -or (Test-Path -LiteralPath $DefaultInstallDir)) { throw 'Better AutoLoot est déjà installé sur ce compte : le cycle doit partir d''une machine propre.' }
        # Premiers lancements que l'installeur provoquera de toute façon : Windows PowerShell et WScript.Shell.
        $powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        & $powershell -NoLogo -NoProfile -NonInteractive -Command 'exit 0'
        $null = (New-Object -ComObject WScript.Shell).SpecialFolders('Startup')
        Write-Step 'Inventaire de référence avant installation'
        Save-Inventory (Join-Path $WorkDir 'inventory-before.json')
    }
    'Install' {
        if (-not $Installer -or -not $ExpectedVersion) { throw '-Installer et -ExpectedVersion requis' }
        if ($Label -eq 'upgrade' -and -not (Get-UninstallEntry)) { throw 'Aucune version précédente installée : la mise à jour ne serait pas testée.' }
        # Les setups 1.4.0 et antérieurs relançaient sur la machine un contrôle Frida qui échoue
        # parfois (« Operation pending ») : la version publiée a droit à un second essai, signalé.
        # La version construite n'en a qu'un.
        $attempts = if ($Label -eq 'previous') { 2 } else { 1 }
        for ($attempt = 1; $attempt -le $attempts; $attempt++) {
            $script:Failures.Clear()
            $startedAt = Get-Date
            $log = Join-Path $WorkDir ('setup-' + $Label + $(if ($attempt -gt 1) { '-' + $attempt }) + '.log')
            $code = Invoke-Setup $Installer @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/SP-', ('/LOG="' + $log + '"')) ('Installation ' + $Label)
            if (Assert-True ($code -eq 0) ('setup ' + $ExpectedVersion + ' terminé avec le code 0 (lu : ' + $code + ')')) {
                # En mode silencieux, Inno Setup rend 0 même si la configuration a levé une erreur.
                $raised = Select-String -LiteralPath $log -Pattern 'raised an exception' -SimpleMatch -Quiet
                Assert-True (-not $raised) 'configuration du mod sans erreur (journal du setup)' | Out-Null
                Test-Installation $ExpectedVersion $Label $PayloadDir $startedAt
            }
            Copy-Evidence ($Label + $(if ($attempt -gt 1) { '-' + $attempt }))
            if (-not $script:Failures.Count) { break }
            if ($attempt -lt $attempts) {
                Write-Host ('::warning::Installation de la version publiée ' + $ExpectedVersion + ' en échec, nouvel essai : ' + ($script:Failures -join ' | '))
            }
        }
        if ($Label -eq 'previous') {
            Write-Step 'Inventaire après installation de la version publiée'
            Save-Inventory (Join-Path $WorkDir 'inventory-previous.json')
        }
        Complete-Phase ('Installation ' + $Label + ' ' + $ExpectedVersion)
    }
    'Uninstall' {
        $entry = Get-UninstallEntry
        if (-not $entry) { throw 'Rien à désinstaller.' }
        $installDir = Get-InstallDir
        Copy-Evidence 'before-uninstall'
        $uninstaller = ([string]$entry.UninstallString).Trim('"')
        $log = Join-Path $WorkDir 'uninstall.log'
        $code = Invoke-Setup $uninstaller @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', ('/LOG="' + $log + '"')) 'Désinstallation'
        Assert-True ($code -eq 0) ('désinstalleur terminé avec le code 0 (lu : ' + $code + ')') | Out-Null
        # Le désinstalleur Inno se relance depuis %TEMP% : attendre la fin de cette seconde phase.
        $deadline = [DateTime]::UtcNow.AddSeconds(180)
        do {
            $busy = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -like '_iu*' }).Count -gt 0
            if (-not $busy -and -not (Get-UninstallEntry) -and -not (Test-Path -LiteralPath $installDir)) { break }
            Start-Sleep -Seconds 1
        } while ([DateTime]::UtcNow -lt $deadline)
        Start-Sleep -Seconds 5

        Write-Step 'Rien ne doit rester'
        Assert-True (-not (Get-UninstallEntry)) 'entrée de désinstallation supprimée' | Out-Null
        if (-not (Assert-True (-not (Test-Path -LiteralPath $installDir)) ('dossier d''installation supprimé : ' + $installDir))) {
            Get-ChildItem -LiteralPath $installDir -Recurse -Force | ForEach-Object { Write-Host ('    reste ' + $_.FullName) }
        }
        Assert-True (-not (Test-Path -LiteralPath (Join-Path (Folder Startup) $StartupShortcutName))) 'raccourci de démarrage supprimé' | Out-Null
        $pattern = [regex]::Escape($installDir) + '|autoloot_watch|autoloot_runtime|BetterAutoLoot-Setup'
        $running = @(Get-CimInstance Win32_Process | Where-Object { $_.ProcessId -ne $PID -and (([string]$_.ExecutablePath) -match $pattern -or ([string]$_.CommandLine) -match $pattern) })
        Assert-True ($running.Count -eq 0) ('aucun processus du mod encore actif' + $(if ($running.Count) { ' : ' + (($running | ForEach-Object { [string]$_.ProcessId + ' ' + $_.CommandLine }) -join ' | ') })) | Out-Null

        Write-Step 'Comparaison avec l''inventaire de référence'
        $afterPath = Join-Path $WorkDir 'inventory-after.json'
        Save-Inventory $afterPath
        $previousPath = Join-Path $WorkDir 'inventory-previous.json'
        $previousMap = if (Test-Path -LiteralPath $previousPath) { Read-Inventory $previousPath } else { $null }
        $result = Compare-Inventory (Read-Inventory (Join-Path $WorkDir 'inventory-before.json')) (Read-Inventory $afterPath) $installDir $previousMap
        $result | ConvertTo-Json -Depth 3 | Set-Content -LiteralPath (Join-Path $WorkDir 'leftovers.json') -Encoding utf8
        foreach ($item in $result.Leftovers) { Add-Failure $item }
        foreach ($item in $result.PreviousVersionLeftovers) { Write-Host ('::warning::Laissé par la version publiée précédente : ' + $item) }
        if (-not $result.Leftovers.Count) { Write-Host '  ok  aucun fichier, dossier, raccourci, clé de registre, tâche ou service restant' }
        foreach ($item in $result.WindowsTraces) { Write-Host ('  trace Windows (non bloquante) : ' + $item) }
        Write-Host ('  changements de registre faits par Windows, sans lien avec le mod (ignorés) : ' + $result.ChangedValues)

        $summary = @('### Désinstallation', '')
        if ($result.Leftovers.Count) { $summary += 'Restes détectés :'; $summary += $result.Leftovers | ForEach-Object { '- ' + $_ } }
        else { $summary += 'Aucun reste : fichiers, dossiers, raccourcis, registre, tâches planifiées et services identiques à l''état d''avant installation.' }
        if ($result.PreviousVersionLeftovers.Count) { $summary += ''; $summary += 'Temporaires laissés par la version publiée précédente (non bloquants) :'; $summary += $result.PreviousVersionLeftovers | ForEach-Object { '- ' + $_ } }
        if ($result.WindowsTraces.Count) { $summary += ''; $summary += ('<details><summary>' + $result.WindowsTraces.Count + ' traces écrites par Windows (non bloquantes)</summary>'); $summary += ''; $summary += $result.WindowsTraces | ForEach-Object { '- ' + $_ }; $summary += '</details>' }
        Add-Summary ($summary -join [Environment]::NewLine)
        Complete-Phase 'Désinstallation'
    }
}
