param([switch]$Apply)

# enable-ssh.ps1 - version autonome (lib + script fusionnes). param() doit rester en tete.

# ===== lib commune =====
# _lib.ps1 - fonctions communes aux scripts de customisation Windows 11 (AORUS 16X)
# ASCII strict, pas d'accents : PowerShell 5.1 lit un .ps1 sans BOM en ANSI et casse
# les caracteres non ASCII. Cible : Windows PowerShell 5.1 (pas de ternaire, pas de &&/||).
#
# Toutes les fonctions sont NON DESTRUCTIVES. Elles n'ecrivent que si $script:Apply est $true.
# Chaque script appelle Enter-Apply au debut pour creer un point de restauration si -Apply.

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p  = New-Object Security.Principal.WindowsPrincipal($id)
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Write-Audit {
    param([string]$Name, [string]$Etat, [string]$Detail = '')
    # Etat : OK (deja conforme) / A-FAIRE (sera change si -Apply) / INFO
    $tag = switch ($Etat) {
        'OK'      { '[OK]   ' }
        'A-FAIRE' { '[CHG]  ' }
        default   { '[INFO] ' }
    }
    Write-Host ($tag + $Name) -NoNewline
    if ($Detail) { Write-Host ("  -> " + $Detail) } else { Write-Host '' }
}

function Enter-Apply {
    param([bool]$Apply, [string]$Label = 'Customisation Windows')
    $script:Apply = $Apply
    if (-not $Apply) {
        Write-Host "=== MODE AUDIT (lecture seule). Relancer avec -Apply pour appliquer. ===" -ForegroundColor Yellow
        return
    }
    if (-not (Test-Admin)) { throw "Mode -Apply : lancer ce script dans un PowerShell ADMIN." }
    Write-Host "=== MODE -Apply : les changements seront ecrits. ===" -ForegroundColor Cyan
    # Point de restauration (best effort, ne bloque pas si desactive par GPO).
    try {
        Enable-ComputerRestore -Drive 'C:\' -ErrorAction SilentlyContinue
        Checkpoint-Computer -Description $Label -RestorePointType 'MODIFY_SETTINGS' -ErrorAction Stop
        Write-Host "Point de restauration cree." -ForegroundColor Green
    } catch {
        Write-Host ("Point de restauration non cree (" + $_.Exception.Message + ") - on continue.") -ForegroundColor Yellow
    }
}

function Set-RegistryValueIfNeeded {
    # Compare-puis-ecris une valeur de registre. N'ecrit que si $script:Apply.
    param(
        [string]$Path, [string]$Name, $Value,
        [string]$Type = 'DWord', [string]$Label
    )
    if (-not $Label) { $Label = "$Path\$Name" }
    $cur = $null
    try { $cur = (Get-ItemProperty -Path $Path -Name $Name -ErrorAction Stop).$Name } catch { }
    if ($null -ne $cur -and "$cur" -eq "$Value") {
        Write-Audit $Label 'OK' "deja = $Value"
        return
    }
    Write-Audit $Label 'A-FAIRE' ("$cur -> $Value")
    if ($script:Apply) {
        if (-not (Test-Path $Path)) { New-Item -Path $Path -Force | Out-Null }
        New-ItemProperty -Path $Path -Name $Name -Value $Value -PropertyType $Type -Force | Out-Null
    }
}

# ===== script principal =====
<#
  00-enable-ssh.ps1 - Ouvre l'acces SSH d'administration sur le portable AORUS 16X.
  A lancer par Leo, dans un PowerShell ADMIN, sur la machine.

  Ce que ca fait (idempotent, non destructif tant que -Apply n'est pas passe) :
   1. Installe la capability OpenSSH.Server si absente.
   2. Service sshd en demarrage automatique + demarre.
   3. Shell par defaut = PowerShell (registre HKLM\SOFTWARE\OpenSSH\DefaultShell).
   4. Pose la cle publique de Grosminet dans administrators_authorized_keys
      (encodage ASCII, permissions SYSTEM + Administrateurs via SID, pas de doublon).
   5. Regle de pare-feu entrante port 22 RESTREINTE aux plages Tailscale (CGNAT).
      (On ne laisse pas 22 ouvert au monde : ce portable ira sur du Wi-Fi public.)

  NOTE : OpenSSH fournit le SSH, Tailscale fournit le reseau. "Tailscale SSH" (serveur)
  n'existe pas sous Windows ; on expose donc sshd via l'IP Tailscale de la machine.

  Usage :
    powershell -ExecutionPolicy Bypass -File .\00-enable-ssh.ps1            # audit
    powershell -ExecutionPolicy Bypass -File .\00-enable-ssh.ps1 -Apply     # applique

  Remplacer la valeur de $PubKey ci-dessous par la vraie cle publique de Grosminet
  AVANT de lancer avec -Apply (placeholder sinon).
#>

Enter-Apply -Apply:$Apply -Label 'OpenSSH admin'

# --- Cle publique d'administration de Grosminet (UNE seule ligne). Placeholder a remplacer. ---
$PubKey = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKwcpmKyN14c0TzkaS36AakHl04u12zESZveDJCqJCUi grosminet@homelab'

# 1. Capability OpenSSH.Server
$sshdSvc = Get-Service -Name sshd -ErrorAction SilentlyContinue
$cap = $null
if ($sshdSvc) {
    Write-Audit 'OpenSSH.Server' 'OK' 'service sshd deja present (ex. installe par winget) - capability ignoree'
} else {
    $cap = Get-WindowsCapability -Online | Where-Object { $_.Name -like 'OpenSSH.Server*' }
}
if ($sshdSvc) {
    # rien a faire
} elseif (-not $cap) {
    Write-Audit 'OpenSSH.Server' 'INFO' 'capability introuvable (build Windows inattendu) - verifier manuellement'
} elseif ($cap.State -eq 'Installed') {
    Write-Audit 'OpenSSH.Server' 'OK' 'installe'
} else {
    Write-Audit 'OpenSSH.Server' 'A-FAIRE' 'installation capability'
    if ($Apply) { Add-WindowsCapability -Online -Name $cap.Name | Out-Null }
}

# 2. Service sshd : Automatic + demarre
$svc = Get-Service -Name sshd -ErrorAction SilentlyContinue
if ($svc) {
    if ((Get-Service sshd).StartType -ne 'Automatic') {
        Write-Audit 'sshd StartType' 'A-FAIRE' 'Automatic'
        if ($Apply) { Set-Service -Name sshd -StartupType Automatic }
    } else { Write-Audit 'sshd StartType' 'OK' 'Automatic' }
    if ((Get-Service sshd).Status -ne 'Running') {
        Write-Audit 'sshd Status' 'A-FAIRE' 'demarrage'
        if ($Apply) { Start-Service sshd }
    } else { Write-Audit 'sshd Status' 'OK' 'Running' }
} else {
    Write-Audit 'sshd' 'INFO' 'service absent (sera cree apres installation de la capability ; relancer le script)'
}

# 3. Shell par defaut = PowerShell
Set-RegistryValueIfNeeded -Path 'HKLM:\SOFTWARE\OpenSSH' -Name 'DefaultShell' `
    -Value 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe' -Type 'String' `
    -Label 'OpenSSH DefaultShell'

# 4. Cle publique dans administrators_authorized_keys
$akFile = Join-Path $env:ProgramData 'ssh\administrators_authorized_keys'
if ($PubKey -like '*REMPLACER*') {
    Write-Audit 'Cle publique' 'INFO' 'PLACEHOLDER encore present : editer $PubKey avant -Apply'
} else {
    $present = $false
    if (Test-Path $akFile) {
        $lines = Get-Content -Path $akFile -ErrorAction SilentlyContinue
        if ($lines -contains $PubKey) { $present = $true }
    }
    if ($present) {
        Write-Audit 'administrators_authorized_keys' 'OK' 'cle deja presente'
    } else {
        Write-Audit 'administrators_authorized_keys' 'A-FAIRE' 'ajout de la cle (ASCII)'
        if ($Apply) {
            # Add-Content en ASCII : evite l'UTF-16 de > / Out-File qui casse l'auth par cle.
            Add-Content -Path $akFile -Value $PubKey -Encoding Ascii
        }
    }
    # Permissions : SYSTEM (S-1-5-18) + Administrateurs (S-1-5-32-544) par SID
    # (les noms "Administrators"/"SYSTEM" n'existent pas sur un Windows francais).
    if ($Apply -and (Test-Path $akFile)) {
        icacls.exe $akFile /inheritance:r /grant '*S-1-5-32-544:F' /grant '*S-1-5-18:F' | Out-Null
        Write-Audit 'Permissions cle' 'OK' 'SYSTEM + Administrateurs (SID)'
    }
}

# 5. Pare-feu : 22 entrant restreint aux plages Tailscale (IPv4 CGNAT + IPv6 ULA)
$tsRanges = @('100.64.0.0/10','fd7a:115c:a1e0::/48')
$ruleName = 'OpenSSH-Grosminet-Tailscale'
$rule = Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue
if ($rule) {
    Write-Audit 'Pare-feu 22' 'OK' 'regle restreinte Tailscale presente'
} else {
    Write-Audit 'Pare-feu 22' 'A-FAIRE' 'creation regle restreinte aux plages Tailscale'
    if ($Apply) {
        New-NetFirewallRule -DisplayName $ruleName -Direction Inbound -Action Allow `
            -Protocol TCP -LocalPort 22 -RemoteAddress $tsRanges -Profile Any | Out-Null
    }
}
# La regle inbox "OpenSSH SSH Server (sshd)" / OpenSSH-Server-In-TCP ouvre 22 a TOUT.
# On la desactive pour ne garder QUE la regle restreinte Tailscale.
$inbox = Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue
if ($inbox) {
    if ($inbox.Enabled -eq 'True') {
        Write-Audit 'Regle inbox OpenSSH (22 ouvert a tous)' 'A-FAIRE' 'desactivation'
        if ($Apply) { Disable-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' }
    } else { Write-Audit 'Regle inbox OpenSSH' 'OK' 'deja desactivee' }
}

Write-Host ''
Write-Host "Rappel : apres -Apply, verifier l'IP Tailscale (tailscale ip -4) et activer le" -ForegroundColor Yellow
Write-Host "mode non surveille Tailscale pour joindre la machine a l'ecran de login." -ForegroundColor Yellow
Write-Host "Ne couper l'auth par mot de passe (sshd_config) QU'APRES un login par cle reussi." -ForegroundColor Yellow
