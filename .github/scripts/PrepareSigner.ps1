# Prépare la signature d'une version, sans recevoir la clé : contrôle l'installateur fabriqué par
# la tâche build, puis installe le Python embarqué officiel, fixé par SHA256 et sans pip.
param(
    [Parameter(Mandatory)][string]$Tag,
    [Parameter(Mandatory)][string]$InstallerDir,
    [Parameter(Mandatory)][string]$OutputDir,
    [Parameter(Mandatory)][string]$ToolsDir,
    [Parameter(Mandatory)][string]$PythonDir
)
$ErrorActionPreference = 'Stop'
# Même archive que tools/build_installer.py ; tests/test_release_workflow.py compare les deux.
$PythonUrl = 'https://www.python.org/ftp/python/3.14.7/python-3.14.7-embed-amd64.zip'
$PythonSha256 = 'd297e5ff019966817ad8502465176139f2d3d840fa4ed84b13bed399a6ab1f15'

if ($Tag -cnotmatch '^v[0-9]+\.[0-9]+\.[0-9]+$') { throw 'Expected a vMAJOR.MINOR.PATCH tag' }
$name = 'BetterAutoLoot-Setup-' + $Tag.Substring(1) + '.exe'
$found = @(Get-ChildItem -LiteralPath $InstallerDir -Force | ForEach-Object Name | Sort-Object)
if (($found -join '|') -cne ($name + '|' + $name + '.sha256')) { throw ('Unexpected build files: ' + ($found -join ', ')) }
$installer = Join-Path $InstallerDir $name
$expected, $checksumName = (Get-Content -LiteralPath ($installer + '.sha256') -Raw).Trim() -split '\s+'
if ($checksumName -cne $name -or (Get-FileHash -LiteralPath $installer).Hash.ToLowerInvariant() -cne $expected) { throw 'Installer checksum mismatch' }

New-Item -ItemType Directory -Path $PythonDir, $OutputDir | Out-Null
$archive = Join-Path $PythonDir 'python-embed.zip'
Invoke-WebRequest -Uri $PythonUrl -OutFile $archive
if ((Get-FileHash -LiteralPath $archive).Hash.ToLowerInvariant() -cne $PythonSha256) { throw 'Python SHA256 mismatch' }
Expand-Archive -LiteralPath $archive -DestinationPath $PythonDir
# Ce fichier limite les imports à la bibliothèque standard et aux outils du tag.
$tools = (Resolve-Path -LiteralPath $ToolsDir).ProviderPath
Set-Content -LiteralPath (Join-Path $PythonDir 'python314._pth') -Value @('python314.zip', '.', $tools) -Encoding utf8NoBOM

Copy-Item -LiteralPath $installer, ($installer + '.sha256') -Destination $OutputDir
