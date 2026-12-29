<#
.SYNOPSIS
  Installe sur ce PC les runners GitHub Actions des depots prives.

.DESCRIPTION
  Cree une distribution WSL dediee (ci-runner), distincte de vos autres
  distributions, puis enregistre un runner par depot. Voir runner/README.md.
  Aucun droit administrateur n'est necessaire si WSL est deja installe.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File installer.ps1

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File installer.ps1 -Depots my-personal-digital-space,Korpus-PM

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File installer.ps1 -Desinstaller
#>
param(
  # Un seul depot par defaut : les autres s'ajoutent apres un essai concluant.
  [string[]]$Depots = @('GuardIAn'),
  [string]$Proprietaire = 'brissonjo-sudo',
  [string]$Etiquette = 'maison',
  [switch]$Desinstaller
)

$ErrorActionPreference = 'Stop'
$env:WSL_UTF8 = '1'
$Depots = $Depots -split ',' | Where-Object { $_ }  # avec -File, la liste arrive en un seul texte
$Distribution = 'ci-runner'
$Raccourci = Join-Path ([Environment]::GetFolderPath('Startup')) 'ci-runner.lnk'

function Invoke-Runner([string[]]$Commande) {
  & wsl.exe -d $Distribution -u root --exec @Commande
  if ($LASTEXITCODE -ne 0) { throw "Echec ($LASTEXITCODE) : $($Commande -join ' ')" }
}

function Copy-VersRunner([string]$Nom) {
  # Les disques Windows ne sont pas montes : le contenu passe par l'entree
  # standard, en base64 pour neutraliser encodage et fins de ligne.
  $texte = [IO.File]::ReadAllText((Join-Path $PSScriptRoot $Nom)).Replace("`r`n", "`n")
  $base64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($texte))
  $base64 | & wsl.exe -d $Distribution -u root --exec sh -c "base64 -di > /opt/ci-runner/$Nom"
  if ($LASTEXITCODE -ne 0) { throw "Copie impossible : $Nom" }
}

function Get-Distributions {
  @(& wsl.exe --list --quiet) | ForEach-Object { "$_".Trim() } | Where-Object { $_ }
}

if ($Desinstaller) {
  $reponse = Read-Host "Supprimer la distribution $Distribution et tout son contenu ? (oui/non)"
  if ($reponse -ne 'oui') { return }
  if (Test-Path $Raccourci) { Remove-Item $Raccourci }
  if ((Get-Distributions) -contains $Distribution) { & wsl.exe --unregister $Distribution }
  Write-Host "Termine. Retirez aussi les runners et la variable CI_RUNNER dans les reglages de chaque depot."
  return
}

Write-Host '1/4 Distribution Ubuntu dediee'
if ((Get-Distributions) -contains $Distribution) {
  & wsl.exe -d $Distribution -u root --exec test -d /opt/ci-runner
  if ($LASTEXITCODE -ne 0) {
    throw "Une distribution $Distribution existe deja et ne vient pas de ce script."
  }
} else {
  & wsl.exe --install -d Ubuntu-24.04 --name $Distribution --no-launch
  if ($LASTEXITCODE -ne 0) { throw 'Installation WSL impossible. Essayez : wsl --update' }
}

Write-Host '2/4 Arret des runners, outils et cloisonnement (quelques minutes)'
Invoke-Runner @('mkdir', '-p', '/opt/ci-runner')
# Rien d'autre n'est modifie avant l'arret constate. Les runners restent arretes
# et desactives jusqu'a la fin des controles, meme si une etape echoue.
Copy-VersRunner 'preparer.sh'
Invoke-Runner @('bash', '/opt/ci-runner/preparer.sh', 'arreter')
foreach ($nom in 'enregistrer.sh', 'nettoyer.sh', 'purger.sh', 'reseau_bloque.py',
                 'cirunners.slice', 'ci-runner@.service') {
  Copy-VersRunner $nom
}
Invoke-Runner @('bash', '/opt/ci-runner/preparer.sh', 'isoler')
& wsl.exe --terminate $Distribution | Out-Null
Invoke-Runner @('bash', '/opt/ci-runner/preparer.sh', 'installer')
Invoke-Runner @('bash', '/opt/ci-runner/preparer.sh', 'demarrer')

Write-Host '3/4 Demarrage a l''ouverture de session'
# WSL arrete une distribution inactive : ce processus sans fenetre la garde active.
# Avant l'enregistrement, pour que les runners remis en service tournent pendant
# que le script attend un jeton.
$lien = (New-Object -ComObject WScript.Shell).CreateShortcut($Raccourci)
$lien.TargetPath = Join-Path $env:SystemRoot 'System32\conhost.exe'
$lien.Arguments = "--headless wsl.exe -d $Distribution --exec sleep infinity"
$lien.Description = 'Garde actifs les runners GitHub Actions'
$lien.Save()
Start-Process $Raccourci

Write-Host '4/4 Enregistrement des depots'
foreach ($depot in $Depots) {
  $page = "https://github.com/$Proprietaire/$depot/settings/actions/runners/new?arch=x64&os=linux"
  Write-Host ''
  Write-Host "$depot : dans la page qui s'ouvre, copiez le jeton qui suit --token"
  Write-Host $page
  Start-Process $page
  $secret = Read-Host "Jeton pour $depot (Entree pour passer)" -AsSecureString
  if ($secret.Length -eq 0) { Write-Host 'Passe.'; continue }
  $jeton = [Net.NetworkCredential]::new('', $secret).Password
  $jeton | & wsl.exe -d $Distribution -u root --exec bash /opt/ci-runner/enregistrer.sh "$Proprietaire/$depot" $Etiquette
  $code = $LASTEXITCODE
  Remove-Variable jeton
  if ($code -ne 0) { Write-Warning "$depot : enregistrement echoue (code $code). Relancez le script pour reessayer." }
}

Write-Host ''
Write-Host "Termine. Pour chaque depot : Settings > Secrets and variables > Actions > Variables,"
Write-Host "creez la variable CI_RUNNER avec la valeur $Etiquette. La supprimer renvoie les jobs chez GitHub."
