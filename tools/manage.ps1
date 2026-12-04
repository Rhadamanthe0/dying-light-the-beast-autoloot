param(
    [ValidateSet('Install', 'Prepare', 'Configure', 'Pause', 'Resume', 'Uninstall', 'EnableStartup', 'DisableStartup')][string]$Action,
    [string]$Root = (Split-Path -Parent $PSScriptRoot),
    [string]$StatePath,
    [switch]$NoAutoStart
)
$ErrorActionPreference = 'Stop'

function Get-AutoLootProcess([string]$StatusPath) {
    if (-not (Test-Path -LiteralPath $StatusPath -PathType Leaf)) { return $null }
    try {
        $state = Get-Content -LiteralPath $StatusPath -Raw | ConvertFrom-Json
        $process = Get-Process -Id ([int]$state.host_pid) -ErrorAction Stop
        $stamp = if ($state.updated_at_utc -is [DateTime]) { $state.updated_at_utc.ToUniversalTime() } else {
            [DateTimeOffset]::Parse([string]$state.updated_at_utc, [Globalization.CultureInfo]::InvariantCulture).UtcDateTime
        }
        if ($process.ProcessName -notlike 'python*' -or $process.StartTime.ToUniversalTime() -gt $stamp) { return $null }
        # Retain this process identity before requesting a cooperative stop.
        $process.Handle | Out-Null
        return $process
    } catch { return $null }
}

function Get-AutoLootWatcher([string]$InstallationRoot) {
    Get-AutoLootProcess (Join-Path $InstallationRoot 'evidence\autoloot5m\watch-status.json')
}

function Test-AutoLootUserPaused([string]$InstallationRoot) {
    $data = Join-Path $InstallationRoot 'evidence\autoloot5m'
    return (Test-Path -LiteralPath (Join-Path $data 'watch.pause')) -and
        -not (Test-Path -LiteralPath (Join-Path $data 'installation.pause'))
}

function Pause-AutoLoot([string]$InstallationRoot, [switch]$InstallationStop) {
    $data = Join-Path $InstallationRoot 'evidence\autoloot5m'
    New-Item -ItemType Directory -Path $data -Force | Out-Null
    if (-not $InstallationStop -and (Test-Path -LiteralPath (Join-Path $data 'installation.pause'))) {
        Remove-Item -LiteralPath (Join-Path $data 'installation.pause') -Force
    }
    Set-Content -LiteralPath (Join-Path $data 'watch.pause') -Value 'user pause' -Encoding utf8
    $worker = Get-AutoLootProcess (Join-Path $data 'status.json')
    Set-Content -LiteralPath (Join-Path $data 'stop.request') -Value 'user stop' -Encoding utf8
    if ($worker -and -not $worker.WaitForExit(30000)) {
        throw 'AutoLoot is still finishing an in-game call. Wait before retrying; no process was terminated.'
    }
    Write-Host 'AutoLoot paused. Any pending launch will also be cancelled.'
}

function Stop-AutoLootInstallation([string]$InstallationRoot) {
    $data = Join-Path $InstallationRoot 'evidence\autoloot5m'
    New-Item -ItemType Directory -Path $data -Force | Out-Null
    # Keep installer shutdown distinct from a manual pause across interrupted retries.
    if (-not (Test-Path -LiteralPath (Join-Path $data 'watch.pause'))) {
        Set-Content -LiteralPath (Join-Path $data 'installation.pause') -Value 'temporary installation pause' -Encoding utf8
    }
    Set-Content -LiteralPath (Join-Path $data 'watch.pause') -Value 'installation stopped' -Encoding utf8
    $watcher = Get-AutoLootWatcher $InstallationRoot
    Set-Content -LiteralPath (Join-Path $data 'watch.stop') -Value 'installation stopped' -Encoding utf8
    Pause-AutoLoot $InstallationRoot -InstallationStop
    if ($watcher -and -not $watcher.WaitForExit(30000)) {
        throw 'The watcher is still shutting down. Wait before retrying.'
    }
}

function Get-AutoLootStartupPath {
    Join-Path ([Environment]::GetFolderPath('Startup')) 'Better AutoLoot.lnk'
}

function Get-AutoLootPython([string]$InstallationRoot, [switch]$Windowed) {
    $name = if ($Windowed) { 'pythonw.exe' } else { 'python.exe' }
    $directory = if (Test-Path -LiteralPath (Join-Path $InstallationRoot 'runtime') -PathType Container) {
        'runtime'
    } else { '.venv\Scripts' }
    $python = Join-Path (Join-Path $InstallationRoot $directory) $name
    if (-not (Test-Path -LiteralPath $python -PathType Leaf)) {
        throw ('Python runtime is missing: ' + $python + '. Reinstall Better AutoLoot.')
    }
    return $python
}

function Get-AutoLootPreviousRoot {
    $path = Get-AutoLootStartupPath
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    $shortcut = (New-Object -ComObject WScript.Shell).CreateShortcut($path)
    $previous = $shortcut.WorkingDirectory
    if (-not $previous -or $shortcut.Description -ne 'DLTB AutoLoot automatic startup v1' -or
        $shortcut.TargetPath -notin @((Join-Path $previous '.venv\Scripts\pythonw.exe'), (Join-Path $previous 'runtime\pythonw.exe')) -or
        $shortcut.Arguments -ne ('"' + (Join-Path $previous 'tools\autoloot_watch.py') + '" --live')) {
        throw 'An unrecognized Better AutoLoot startup shortcut already exists. It was not changed.'
    }
    return $previous
}

function Register-AutoLootStartup([string]$InstallationRoot) {
    $shortcut = (New-Object -ComObject WScript.Shell).CreateShortcut((Get-AutoLootStartupPath))
    $shortcut.TargetPath = Get-AutoLootPython $InstallationRoot -Windowed
    $shortcut.Arguments = '"' + (Join-Path $InstallationRoot 'tools\autoloot_watch.py') + '" --live'
    $shortcut.WorkingDirectory = $InstallationRoot
    $shortcut.Description = 'DLTB AutoLoot automatic startup v1'
    $shortcut.WindowStyle = 7
    $shortcut.Save()
}

function Test-AutoLootStartupDisabled([string]$InstallationRoot) {
    Test-Path -LiteralPath (Join-Path $InstallationRoot 'evidence\autoloot5m\startup.disabled')
}

function Set-AutoLootStartup([string]$InstallationRoot, [bool]$Enabled) {
    $marker = Join-Path $InstallationRoot 'evidence\autoloot5m\startup.disabled'
    if ($Enabled) {
        Register-AutoLootStartup $InstallationRoot
        Remove-Item -LiteralPath $marker -Force -ErrorAction SilentlyContinue
        Write-Host 'AutoLoot will start with Windows.'
        return
    }
    New-Item -ItemType Directory -Path (Split-Path -Parent $marker) -Force | Out-Null
    Set-Content -LiteralPath $marker -Value 'start with Windows disabled' -Encoding utf8
    if ((Get-AutoLootPreviousRoot) -eq $InstallationRoot) { Remove-Item -LiteralPath (Get-AutoLootStartupPath) }
    Write-Host 'AutoLoot will no longer start with Windows.'
}

function Resume-AutoLoot([string]$InstallationRoot, [switch]$KeepPaused) {
    $python = Get-AutoLootPython $InstallationRoot -Windowed
    $data = Join-Path $InstallationRoot 'evidence\autoloot5m'
    New-Item -ItemType Directory -Path $data -Force | Out-Null
    $watcher = Get-AutoLootWatcher $InstallationRoot
    $closing = (Test-Path -LiteralPath (Join-Path $data 'watch.stop')) -or (Test-Path -LiteralPath (Join-Path $data 'watch.quit'))
    if ($watcher) {
        try {
            $previous = Get-Content -LiteralPath (Join-Path $data 'watch-status.json') -Raw | ConvertFrom-Json
            if ($previous.host_pid -eq $watcher.Id -and $previous.running -eq $false) { $closing = $true }
        } catch { }
    }
    if ($watcher -and $closing) {
        if (-not $watcher.WaitForExit(30000)) { throw 'The watcher is still shutting down.' }
        $watcher = $null
    }
    if (Test-Path -LiteralPath (Join-Path $data 'installation.pause')) {
        Remove-Item -LiteralPath (Join-Path $data 'installation.pause') -Force
    }
    if ($KeepPaused) {
        Set-Content -LiteralPath (Join-Path $data 'watch.pause') -Value 'user pause preserved' -Encoding utf8
    } else {
        Set-Content -LiteralPath (Join-Path $data 'watch.resume') -Value ([guid]::NewGuid().ToString('N')) -Encoding utf8
        Remove-Item -LiteralPath (Join-Path $data 'watch.pause') -Force -ErrorAction SilentlyContinue
    }
    if ($watcher) {
        if ($KeepPaused) { Write-Host 'Watcher active. AutoLoot remains paused.' }
        else { Write-Host 'Automatic operation resumed.' }
        return
    }
    Remove-Item -LiteralPath (Join-Path $data 'watch.stop') -Force -ErrorAction SilentlyContinue
    $token = [guid]::NewGuid().ToString('N')
    $arguments = '"' + (Join-Path $InstallationRoot 'tools\autoloot_watch.py') + '" --live --launch-token ' + $token
    Start-Process -FilePath $python -ArgumentList $arguments -WorkingDirectory $InstallationRoot -WindowStyle Hidden | Out-Null
    $deadline = [DateTime]::UtcNow.AddSeconds(20)
    do {
        $state = $null
        $statusPath = Join-Path $data 'watch-status.json'
        try {
            if (Test-Path -LiteralPath $statusPath) { $state = Get-Content -LiteralPath $statusPath -Raw | ConvertFrom-Json }
        } catch { }
        if ($state -and $state.launch_token -eq $token -and $state.phase -eq 'error') {
            throw ('Watcher startup failed: ' + $state.last_error)
        }
        if ($state -and $state.launch_token -eq $token -and $state.running -and $state.phase -ne 'starting') {
            if ($KeepPaused) { Write-Host 'Watcher active. AutoLoot remains paused.' }
            else { Write-Host 'Watcher active: game detection every 10 seconds; looting within 2 m every 100 ms.' }
            return
        }
        Start-Sleep -Milliseconds 200
    } while ([DateTime]::UtcNow -lt $deadline)
    throw 'Watcher startup was not confirmed. See evidence\autoloot5m\watch-status.json and watch.log.'
}

function Prepare-AutoLoot([string]$InstallationRoot, [string]$InstallerStatePath, [switch]$SkipAutoStart) {
    if (-not $InstallerStatePath) { throw 'An installer state path is required.' }
    $previous = if (-not $SkipAutoStart) { Get-AutoLootPreviousRoot } else { $null }
    # Capture the user's choice before cooperative shutdown itself creates watch.pause.
    $keepPaused = Test-AutoLootUserPaused $InstallationRoot
    if ($previous -and $previous -ne $InstallationRoot -and (Test-Path -LiteralPath $previous -PathType Container)) {
        $keepPaused = $keepPaused -or (Test-AutoLootUserPaused $previous)
        Stop-AutoLootInstallation $previous
    }
    Stop-AutoLootInstallation $InstallationRoot
    @{ version = 1; root = [IO.Path]::GetFullPath($InstallationRoot); keep_paused = [bool]$keepPaused;
       no_auto_start = [bool]$SkipAutoStart } | ConvertTo-Json | Set-Content -LiteralPath $InstallerStatePath -Encoding utf8
}

$AutoLootQualificationCheck = @'
import json,sys
sys.path.insert(0,sys.argv[1])
try:
    import autoloot_runtime as runtime
    for name in sys.argv[2:]:
        profile=runtime.profile_by_name(name)
        path=runtime.qualification_path(profile)
        if not path.is_file():raise ValueError('No qualification evidence yet for '+name)
        proof=json.loads(path.read_text(encoding='utf-8'))
        binding=runtime.qualification_binding(profile)
        cases=proof.get('cases')
        if (proof.get('passed') is not True or proof.get('mode')!='owned_runtime_fixture_no_game_access'
            or proof.get('live_executed') is not False or proof.get('errors')!=[]
            or not isinstance(cases,list) or len(cases)!=158
            or any(not isinstance(case,dict) or case.get('passed') is not True for case in cases)
            or proof.get('host_tests',{}).get('passed') is not True
            or any(proof.get(key)!=value for key,value in binding.items())):
            raise ValueError('Qualification evidence differs from installed sources: '+name)
except Exception as error:
    print(type(error).__name__+': '+str(error));sys.exit(1)
'@

function Test-AutoLootQualification([string]$Python, [string]$InstallationRoot, [string[]]$Profiles) {
    & $Python -B -c $AutoLootQualificationCheck (Join-Path $InstallationRoot 'tools') @Profiles | ForEach-Object { Write-Host $_ }
    return $LASTEXITCODE -eq 0
}

function Invoke-AutoLootNativeFixture([string]$Python, [string]$InstallationRoot, [string]$ProfileId, [int]$TimeoutSeconds = 600) {
    $evidence = Join-Path $InstallationRoot 'evidence'
    New-Item -ItemType Directory -Path $evidence -Force | Out-Null
    $output = Join-Path $evidence ('Fixture-' + $ProfileId + '.log')
    $errors = Join-Path $evidence ('Fixture-' + $ProfileId + '.err.log')
    $arguments = '-B "' + (Join-Path $InstallationRoot 'tools\autoloot_runtime.py') + '" --dummy --profile ' + $ProfileId
    $process = Start-Process -FilePath $Python -ArgumentList $arguments -WorkingDirectory $InstallationRoot -WindowStyle Hidden `
        -RedirectStandardOutput $output -RedirectStandardError $errors -PassThru
    # Keep the handle so ExitCode stays readable after exit on Windows PowerShell 5.1.
    $process.Handle | Out-Null
    if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
        # Only the fixture and its own disposable child are stopped; the game is never touched.
        & "$env:SystemRoot\System32\taskkill.exe" /PID $process.Id /T /F | Out-Null
        throw ('Offline checks failed for ' + $ProfileId + ': no result after ' + $TimeoutSeconds + ' seconds. See ' + $output + '.')
    }
    $process.WaitForExit()
    if ($process.ExitCode -ne 0) {
        throw ('Offline checks failed for ' + $ProfileId + '. See ' + $output + '.')
    }
}

function Configure-AutoLoot([string]$InstallationRoot, [string]$InstallerStatePath, [switch]$SkipAutoStart, [switch]$AllowNativeFixture) {
    if (-not $InstallerStatePath -or -not (Test-Path -LiteralPath $InstallerStatePath -PathType Leaf)) {
        throw 'Installer preparation state is missing. Run the installer again.'
    }
    $state = Get-Content -LiteralPath $InstallerStatePath -Raw | ConvertFrom-Json
    if ($state.version -ne 1 -or $state.root -ne [IO.Path]::GetFullPath($InstallationRoot) -or
        $state.no_auto_start -ne [bool]$SkipAutoStart) { throw 'Installer preparation state does not match this installation.' }
    $python = Get-AutoLootPython $InstallationRoot
    $profiles = @('1.7.1.0na', '1.8.1.0na')
    # Release setup relies on CI: the build ships its owned-fixture proofs and
    # setup only checks they match the installed files. Only a source checkout
    # (Install action) generates missing proofs, and never without a deadline.
    if ($AllowNativeFixture) {
        foreach ($profile in $profiles) {
            if (-not (Test-AutoLootQualification $python $InstallationRoot @($profile))) {
                Write-Host ('Offline checks: running the native fixture for ' + $profile + '...')
                Invoke-AutoLootNativeFixture $python $InstallationRoot $profile
            }
        }
    }
    # Les deux preuves locales doivent correspondre aux sources installées.
    # Une qualification hors jeu ne remplace pas les gardes actives en partie.
    if (-not (Test-AutoLootQualification $python $InstallationRoot $profiles)) {
        throw 'Offline checks failed: missing or stale qualification evidence. Reinstall with the official setup. See the installation log.'
    }
    if ($SkipAutoStart) {
        Write-Host 'Offline checks passed. Automatic startup is disabled; AutoLoot remains paused.'
        return
    }
    if (Test-AutoLootStartupDisabled $InstallationRoot) {
        Write-Host 'Start with Windows stays off, as chosen in the notification-area menu.'
    } else { Register-AutoLootStartup $InstallationRoot }
    # Prepare always sets this pause; an explicit Resume may have cleared it since.
    $pausePresent = Test-Path -LiteralPath (Join-Path $InstallationRoot 'evidence\autoloot5m\watch.pause')
    $keepPaused = $pausePresent -and ([bool]$state.keep_paused -or (Test-AutoLootUserPaused $InstallationRoot))
    Resume-AutoLoot $InstallationRoot -KeepPaused:$keepPaused
    Write-Host 'Installation complete. AutoLoot will start automatically with your games and at Windows sign-in.'
}

function Install-AutoLoot([string]$InstallationRoot) {
    $installerState = Join-Path $InstallationRoot 'evidence\installer-state.json'
    Prepare-AutoLoot $InstallationRoot $installerState -SkipAutoStart:$NoAutoStart
    if (Test-Path -LiteralPath (Join-Path $InstallationRoot 'runtime') -PathType Container) {
        Configure-AutoLoot $InstallationRoot $installerState -SkipAutoStart:$NoAutoStart
        return
    }
    $python = Join-Path $InstallationRoot '.venv\Scripts\python.exe'
    if (-not (Test-Path -LiteralPath $python -PathType Leaf)) {
        $basePython = $null
        foreach ($command in @('py', 'python')) {
            if (-not (Get-Command $command -ErrorAction SilentlyContinue)) { continue }
            $arguments = if ($command -eq 'py') { @('-3', '-c', 'import sys; print(sys.executable)') } else { @('-c', 'import sys; print(sys.executable)') }
            $candidate = (& $command @arguments | Select-Object -Last 1)
            if ($LASTEXITCODE -eq 0 -and $candidate -and (Test-Path -LiteralPath $candidate.Trim() -PathType Leaf)) {
                $basePython = $candidate.Trim(); break
            }
        }
        if (-not $basePython) { throw 'Install 64-bit Python 3.11 or newer from python.org, then retry.' }
        & $basePython -c 'import struct,sys; sys.exit(0 if sys.version_info >= (3,11) and struct.calcsize(chr(80))==8 else 1)'
        if ($LASTEXITCODE -ne 0) { throw '64-bit Python 3.11 or newer is required.' }
        & $basePython -m venv (Join-Path $InstallationRoot '.venv')
        if ($LASTEXITCODE -ne 0) { throw 'Could not create the Python environment.' }
    }
    & $python -m pip install --disable-pip-version-check -r (Join-Path $InstallationRoot 'requirements.txt')
    if ($LASTEXITCODE -ne 0) { throw 'Dependency installation failed.' }
    Configure-AutoLoot $InstallationRoot $installerState -SkipAutoStart:$NoAutoStart -AllowNativeFixture
}

function Uninstall-AutoLoot([string]$InstallationRoot, [switch]$SkipAutoStart) {
    Stop-AutoLootInstallation $InstallationRoot
    if (-not $SkipAutoStart) {
        $previous = Get-AutoLootPreviousRoot
        if ($previous -and $previous -eq $InstallationRoot) { Remove-Item -LiteralPath (Get-AutoLootStartupPath) }
    }
    Write-Host 'Automatic startup removed. You can now delete this folder.'
}

# Dot-sourcing exposes the same lifecycle functions to isolated Windows tests.
if ($MyInvocation.InvocationName -eq '.') { return }
if (-not $Action) { throw 'Choose Install, Prepare, Configure, Pause, Resume or Uninstall.' }
New-Item -ItemType Directory -Path (Join-Path $Root 'evidence') -Force | Out-Null
Start-Transcript -LiteralPath (Join-Path $Root ('evidence\' + $Action + '-AutoLoot.log')) -Force | Out-Null
try {
    switch ($Action) {
        'Install' { Install-AutoLoot $Root }
        'Prepare' { Prepare-AutoLoot $Root $StatePath -SkipAutoStart:$NoAutoStart }
        'Configure' { Configure-AutoLoot $Root $StatePath -SkipAutoStart:$NoAutoStart }
        'Pause' { Pause-AutoLoot $Root }
        'Resume' { Resume-AutoLoot $Root }
        'Uninstall' { Uninstall-AutoLoot $Root -SkipAutoStart:$NoAutoStart }
        'EnableStartup' { Set-AutoLootStartup $Root $true }
        'DisableStartup' { Set-AutoLootStartup $Root $false }
    }
} catch {
    Write-Output $_
    exit 1
} finally { Stop-Transcript | Out-Null }
