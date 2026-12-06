# iobroker diagnostics (Windows / PowerShell)
#
# Windows port of diag.sh - helps getting information about the environment
# the ioBroker installation is running in.
#
# License: MIT
#
# Copyright (c) 2026 Thomas Braun
#
# Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

$SKRIPTV = "2026-12-06" # version of this script

# ---------- parameters ----------
$SKRPTLANG = ""
if ($args -contains "--de") { $SKRPTLANG = "--de" }
$MASKED = ""
if ($args -contains "--unmask") { $MASKED = "unmasked" }
$SUMMARY = ""
if ($args | Where-Object { $_ -match '^(--summary|--short|--zusammenfassung|--kurz|-s|-k)$' }) { $SUMMARY = "summary" }

function Show-Help {
    @"
ioBroker Diagnose-Skript - Hilfe

Verwendung: .\diag.ps1 [OPTIONEN]

Optionen:
  --help            Zeigt diese Hilfe an.
  --de              Ausgabe auf Deutsch (teilweise).
  --unmask          Zeigt maskierte Ausgaben im Klartext an.
  --summary / -s    Zeigt eine kurze Zusammenfassung der wichtigsten Informationen.
  --short / -s      Alias fuer --summary.
  --kurz / -k       Alias fuer --summary.
  --zusammenfassung Alias fuer --summary (deutsch).

Beispiele:
  .\diag.ps1 --de              # Deutsche Ausgabe
  .\diag.ps1 --unmask          # Unmaskierte Ausgabe
  .\diag.ps1 --summary         # Kurze Zusammenfassung
  .\diag.ps1 --help            # Diese Hilfe anzeigen

Hinweis: Fuer eine vollstaendige Diagnose sollten keine Optionen ausser --de oder --unmask verwendet werden.
"@
}

if ($args -contains "--help") {
    Show-Help
    exit 0
}

# ---------- helpers ----------
function T([string]$en, [string]$de) {
    if ($SKRPTLANG -eq "--de") { return $de } else { return $en }
}
function Write-Headline([string]$text) {
    Write-Host $text -ForegroundColor White -BackgroundColor Blue
}
function Write-Ok([string]$text) { Write-Host $text -ForegroundColor Green }
function Write-Warn([string]$text) { Write-Host $text -ForegroundColor Yellow }
function Write-Err([string]$text) { Write-Host $text -ForegroundColor Red }

# ioBroker install dir on Windows (default created by npx @iobroker/install)
$IOB_DIR = "C:\iobroker"
if (-not (Test-Path $IOB_DIR)) {
    $candidate = Join-Path $PSScriptRoot ".." | Resolve-Path -ErrorAction SilentlyContinue
    if ($candidate -and (Test-Path (Join-Path $candidate.Path "iobroker-data"))) { $IOB_DIR = $candidate.Path }
}
$IOB_DATA = Join-Path $IOB_DIR "iobroker-data"
$IOB_LOG = Join-Path $IOB_DIR "log"
$IOB_BACKUPS = Join-Path $IOB_DIR "backups"

$HOST = $env:COMPUTERNAME

# recommended versions from the running controller (CLI works the same on Windows)
$NODERECOM = ""
$NPMRECOM = ""
try {
    $NODERECOM = (iobroker state getValue "system.host.$HOST.versions.nodeNewestNext" 2>$null | Select-Object -First 1)
    $NPMRECOM = (iobroker state getValue "system.host.$HOST.versions.npmNewestNext" 2>$null | Select-Object -First 1)
} catch { }

$IOBLISTINST = ""
try { $IOBLISTINST = (iobroker list instances 2>$null) -join "`n" } catch { }

Write-Host ""
Write-Host (T "*** iob diag is starting up, please wait ***" "*** iob diag startet, bitte etwas warten ***") -ForegroundColor Yellow

# ---------- intro screen ----------
Clear-Host
Write-Host ""
Write-Headline (T "*** ioBroker Diagnosis ***" "*** ioBroker Diagnose ***")
Write-Host ""
Write-Host (T "The following checks may give hints to potential malconfigurations or errors, please post them in our forum:" "Die nachfolgenden Pruefungen liefern Hinweise zu etwaigen Fehlern, bitte im Forum hochladen:")
Write-Host ""
Write-Host "https://forum.iobroker.net"
Write-Host ""
Write-Host (T "Just copy and paste the output, including the ```` characters at start and end." "Bitte die vollstaendige Ausgabe, einschliesslich der ```` Zeichen am Anfang und am Ende markieren und kopieren.")
Write-Host (T "It helps us to help you!" "Es hilft beim helfen!")
if ($MASKED -ne "unmasked") {
    Write-Host ""
    Write-Warn (T "**************************************************************************" "******************************************************************************************************")
    Write-Warn (T "* Some output is masked. For full results please use 'iob diag --unmask' *" "* Einige Testergebnisse sind maskiert. Um alle Ausgaben zu sehen bitte 'iob diag --unmask' aufrufen. *")
    Write-Warn (T "**************************************************************************" "******************************************************************************************************")
    Write-Host ""
}
Write-Host ""
$null = Read-Host (T "Press Enter to continue" "Bitte eine Taste druecken")
Clear-Host

# ---------- output markers ----------
Write-Host (T "========== Start marking the full check here ==========" "========== Langfassung ab hier markieren und kopieren ===========") -ForegroundColor Yellow
Write-Host ""
Write-Host '```bash'
Write-Host "Script v.$SKRIPTV"
Write-Host ""
Write-Headline (T "*** BASE SYSTEM ***" "*** GRUNDSYSTEM ***")

# ---------- base system ----------
$os = Get-CimInstance Win32_OperatingSystem
$cs = Get-CimInstance Win32_ComputerSystem
$cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
Write-Host ""
Write-Host ("Operating System: " + $os.Caption + " " + $os.Version + " (Build " + $os.BuildNumber + ")")
Write-Host ("Computername    : " + $cs.Name)
Write-Host ("Hardware Vendor : " + $cs.Manufacturer)
Write-Host ("Model           : " + $cs.Model)
Write-Host ("Architecture    : " + $os.OSArchitecture)
$virt = if ($cs.HypervisorPresent) { "Hypervisor present (VM)" } else { "none (physical)" }
Write-Host ("Virtualization  : " + $virt)

# install date from registry (epoch seconds)
$installStatus = ""
try {
    $installDateEpoch = [int64](Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion" -Name InstallDate -ErrorAction Stop).InstallDate
    $installDate = [DateTimeOffset]::FromUnixTimeSeconds($installDateEpoch).LocalDateTime
    $daysSinceInstall = [int]([math]::Floor(((Get-Date) - $installDate).TotalDays))
    if ($SKRPTLANG -eq "--de") {
        $installStatus = "Das System wurde vor $daysSinceInstall Tagen installiert (am $($installDate.ToString('dd.MM.yyyy'))) (ermittelt ueber Registry InstallDate)."
    } else {
        $installStatus = "System was installed $daysSinceInstall days ago (on $($installDate.ToString('yyyy-MM-dd'))) (determined via registry InstallDate)."
    }
} catch {
    $installStatus = T "Installation date could not be determined." "Installationsdatum konnte nicht ermittelt werden."
}
Write-Host ""
Write-Host $installStatus

if ($os.OSArchitecture -eq "32-bit") {
    Write-Warn "Outdated 32Bit architecture detected. Only a pure 64Bit-System will be supported in the future. You will have to reinstall your operating system with full 64Bit support or upgrade to more modern hardware soon."
}

Write-Host ""
Write-Host (T "Systemuptime and Load:" "Systemuptime und Load:")
$uptime = (Get-Date) - $os.LastBootUpTime
Write-Host ("Uptime          : " + $uptime.ToString('d\.hh\:mm\:ss'))
Write-Host ("CPU threads     : " + $cpu.NumberOfLogicalProcessors)

# CPU temperature via WMI thermal zone (often unavailable on Windows desktops)
try {
    $tempRaw = (Get-CimInstance -Namespace root/wmi -ClassName MSAcpi_ThermalZoneTemperature -ErrorAction Stop | Select-Object -First 1).CurrentTemperature
    if ($tempRaw) {
        $cpuTemp = [math]::Round(($tempRaw - 2732) / 10.0, 1)
        if ($cpuTemp -ge 80) {
            Write-Err ((T "CPU temperature  : " "CPU-Temperatur   : ") + "$cpuTemp °C - " + (T "CRITICAL, cooling/airflow check required!" "KRITISCH, Kuehlung/Lueftung pruefen!"))
        } elseif ($cpuTemp -ge 70) {
            Write-Warn ((T "CPU temperature  : " "CPU-Temperatur   : ") + "$cpuTemp °C - " + (T "elevated, keep an eye on it" "erhoeht, bitte im Auge behalten"))
        } else {
            Write-Host ((T "CPU temperature  : " "CPU-Temperatur   : ") + "$cpuTemp °C")
        }
    }
} catch {
    Write-Host ((T "CPU temperature  : " "CPU-Temperatur   : ") + (T "not readable via WMI on this system" "ueber WMI nicht lesbar auf diesem System"))
}

# ---------- life cycle status (Windows support lifecycle) ----------
Write-Host ""
Write-Headline (T "*** LIFE CYCLE STATUS ***" "*** LEBENSZYKLUS STATUS ***")
$build = [int]$os.BuildNumber
$releaseStatus = ""
$releaseColor = "Green"
if ($os.Caption -match "Windows 10") {
    # Windows 10 end of support: 2025-10-14
    $releaseStatus = T "Windows 10 reached its END OF LIFE on 2025-10-14 and needs to be upgraded to Windows 11 NOW!" "Windows 10 hat am 14.10.2025 sein Lebensende erreicht und muss JETZT auf Windows 11 aktualisiert werden!"
    $releaseColor = "Red"
} elseif ($build -ge 26200) {
    # Windows 11 25H2 / Server 2025 and newer
    $releaseStatus = T "Operating System is a current Windows 11 / Server 2025 release (Build $build)." "Das Betriebssystem ist ein aktuelles Windows 11 / Server 2025 Release (Build $build)."
} elseif ($build -ge 22631) {
    # Windows 11 24H2 (supported until 2026-10-13 for Enterprise/Education, 2025-10-14 Pro/Home is earlier - keep it simple)
    $releaseStatus = T "Operating System is Windows 11 24H2 (Build $build). Check the Microsoft lifecycle for your edition's end of support." "Das Betriebssystem ist Windows 11 24H2 (Build $build). Bitte das Microsoft-Lifecycle fuer Ihre Edition pruefen."
    $releaseColor = "Yellow"
} elseif ($build -ge 22000) {
    $releaseStatus = T "Windows 11 Build $build is an older Windows 11 release whose support has ended for most editions - please upgrade to a current Windows 11 release!" "Windows 11 Build $build ist ein aelteres Windows-11-Release, dessen Support fuer die meisten Editionen abgelaufen ist - bitte auf ein aktuelles Windows 11 aktualisieren!"
    $releaseColor = "Red"
} else {
    $releaseStatus = T "Unknown Windows release (Build $build). Please check the support status yourself." "Unbekanntes Windows-Release (Build $build). Bitte den Support-Status selber pruefen."
    $releaseColor = "Yellow"
}
Write-Host $releaseStatus -ForegroundColor $releaseColor

# pending reboot?
$rebootRequired = $false
foreach ($p in @(
    "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired",
    "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending",
    "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\PackagesPending"
)) {
    if (Test-Path $p) { $rebootRequired = $true; break }
}
if ($rebootRequired) {
    Write-Host ""
    Write-Err (T "This system needs to be REBOOTED!" "Dieses System benoetigt einen NEUSTART!")
}

# ---------- time and timezone ----------
Write-Host ""
Write-Headline (T "*** TIME AND TIMEZONES ***" "*** ZEIT UND ZEITZONEN ***")
Write-Host ""
Get-Date -Format "u"
Get-Date
$tz = Get-TimeZone
Write-Host ("Timezone        : " + $tz.Id + " (UTC" + $tz.BaseUtcOffset.ToString('hh\:mm') + ")")

# ---------- users ----------
Write-Host ""
Write-Headline (T "*** Users and Groups ***" "*** User und Gruppen ***")
Write-Host ""
Write-Host (T "User that called 'iob diag':" "User der 'iob diag' aufgerufen hat:")
whoami
Write-Host ("HOME=" + $env:USERPROFILE)
Write-Host "GROUPS:"
whoami /groups | Select-Object -First 8
Write-Host ""
Write-Host (T "User that is running 'js-controller':" "User der den 'js-controller' ausfuehrt:")
$ctrlProc = Get-CimInstance Win32_Process -Filter "CommandLine LIKE '%js-controller%'" -ErrorAction SilentlyContinue | Select-Object -First 1
if ($ctrlProc) {
    $owner = Invoke-CimMethod -InputObject $ctrlProc -MethodName GetOwner -ErrorAction SilentlyContinue
    if ($owner) {
        Write-Host ("$($owner.Domain)\$($owner.User)")
    }
} else {
    Write-Err (T "js-controller is not running" "js-controller laeuft nicht")
}
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if ($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host ""
    Write-Host (T "Script is running with administrator rights. On Windows this is usually required, since ioBroker runs as a service." "Skript laeuft mit Administratorrechten. Unter Windows ist das ueblich, da ioBroker als Dienst laeuft.")
}

# ---------- memory ----------
Write-Host ""
Write-Headline "*** MEMORY ***"
$totalGB = [math]::Round($os.TotalVisibleMemorySize / 1MB, 1)
$freeGB = [math]::Round($os.FreePhysicalMemory / 1MB, 1)
Write-Host ("Total memory    : $totalGB GB")
Write-Host ("Free memory     : $freeGB GB")
Write-Host ("Used memory     : " + [math]::Round($totalGB - $freeGB, 1) + " GB")
$pageFile = Get-CimInstance Win32_PageFileUsage -ErrorAction SilentlyContinue | Select-Object -First 1
if ($pageFile) {
    Write-Host ("Page file       : " + [math]::Round($pageFile.AllocatedBaseSize, 0) + " MB allocated")
} else {
    Write-Warn (T "No page file (swap) configured. On low-memory systems this can lead to out-of-memory situations." "Keine Auslagerungsdatei konfiguriert. Auf speicherschwachen Systemen kann das zu Out-of-Memory-Situationen fuehren.")
}
$activeInstances = 0
if ($IOBLISTINST) { $activeInstances = ([regex]::Matches($IOBLISTINST, '(?m)^\+')).Count }
Write-Host ""
Write-Host ((T "Active iob-Instances: " "Aktive iob-Instanzen: ") + $activeInstances)

# memory usage of ioBroker processes (working set, top 10)
$iobProcs = Get-Process -ErrorAction SilentlyContinue | Where-Object {
    $_.Path -and ($_.Path -match 'iobroker' -or $_.ProcessName -match '^(node)$') -and
    (Get-CimInstance Win32_Process -Filter "ProcessId=$($_.Id)" -ErrorAction SilentlyContinue).CommandLine -match 'io\.|iobroker'
}
if ($iobProcs) {
    Write-Host ""
    Write-Host (T "Memory usage of ioBroker processes (working set, top 10):" "Speicherverbrauch der ioBroker-Prozesse (Working Set, Top 10):")
    $iobProcs | Sort-Object WorkingSet64 -Descending | Select-Object -First 10 |
        ForEach-Object { Write-Host ("{0,10:N1} MB  {1} (PID {2})" -f ($_.WorkingSet64 / 1MB), $_.ProcessName, $_.Id) }
    $totalRSS = ($iobProcs | Measure-Object WorkingSet64 -Sum).Sum
    Write-Host ("Total working set of ioBroker processes: " + [math]::Round($totalRSS / 1MB, 1) + " MB")
}

# ---------- failed services / processes ----------
Write-Host ""
Write-Headline (T "*** STOPPED SERVICES (automatic start) ***" "*** GESTOPPTE DIENSTE (Autostart) ***")
Get-Service | Where-Object { $_.StartType -eq 'Automatic' -and $_.Status -eq 'Stopped' } |
    ForEach-Object { Write-Host ($_.Name + " (" + $_.DisplayName + ")") }

# ---------- filesystem ----------
Write-Host ""
Write-Headline "*** FILESYSTEM ***"
Get-CimInstance Win32_LogicalDisk -Filter "DriveType=3" | ForEach-Object {
    $free = [math]::Round($_.FreeSpace / 1GB, 1)
    $size = [math]::Round($_.Size / 1GB, 1)
    Write-Host ($_.DeviceID + "  " + $free + " GB free of " + $size + " GB  (" + $_.FileSystem + ")")
}

if (Test-Path $IOB_BACKUPS) {
    Write-Host ""
    Write-Host ($IOB_BACKUPS + ":")
    Get-ChildItem $IOB_BACKUPS -ErrorAction SilentlyContinue | Sort-Object Length -Descending | Select-Object -First 5 |
        ForEach-Object { Write-Host ("{0,10:N1} MB  {1}" -f ($_.Length / 1MB), $_.Name) }
    # freshness of last local backup
    Write-Host ""
    Write-Host (T "Last local backup:" "Letztes lokales Backup:")
    $newestBackup = Get-ChildItem $IOB_BACKUPS -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($newestBackup) {
        $backupAge = [int]([math]::Floor(((Get-Date) - $newestBackup.LastWriteTime).TotalDays))
        if ($backupAge -gt 7) {
            Write-Warn ((T "The last local backup is " "Das letzte lokale Backup ist ") + "$backupAge" + (T " days old: " " Tage alt: ") + $newestBackup.Name + (T " - please check your backup configuration!" " - bitte die Backup-Konfiguration pruefen!"))
        } else {
            Write-Ok ((T "The last local backup is " "Das letzte lokale Backup ist ") + "$backupAge" + (T " days old: " " Tage alt: ") + $newestBackup.Name)
        }
    } else {
        Write-Warn (T "No backup files found in $IOB_BACKUPS. If your backups are stored externally (NAS, cloud), verify them there; otherwise set up a backup now (backitup adapter or 'iobroker backup')." "In $IOB_BACKUPS wurden keine Backup-Dateien gefunden. Falls die Backups extern (NAS, Cloud) liegen, dort verifizieren, sonst jetzt ein Backup einrichten (backitup-Adapter oder 'iobroker backup').")
    }
} else {
    Write-Warn (T "No backup directory found at $IOB_BACKUPS." "Kein Backup-Verzeichnis unter $IOB_BACKUPS gefunden.")
}

if (Test-Path $IOB_DATA) {
    Write-Host ""
    Write-Host ($IOB_DATA + ":")
    Get-ChildItem $IOB_DATA -ErrorAction SilentlyContinue | Sort-Object {
        if (Test-Path $_.FullName) { (Get-ChildItem $_.FullName -Recurse -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum } else { 0 }
    } -Descending | Select-Object -First 5 | ForEach-Object { Write-Host $_.Name }
    Write-Host ""
    Write-Host (T "The five largest files in iobroker-data are:" "Die fuenf groessten Dateien in iobroker-data sind:")
    Get-ChildItem $IOB_DATA -Recurse -File -ErrorAction SilentlyContinue |
        Sort-Object Length -Descending | Select-Object -First 5 |
        ForEach-Object { Write-Host ("{0,10:N1} MB  {1}" -f ($_.Length / 1MB), $_.FullName) }
}

# USB / serial ports (Windows has no by-id links, COM ports instead)
Write-Host ""
Write-Host (T "USB/serial devices (COM ports):" "USB-/Serielle Geraete (COM-Ports):")
Get-CimInstance Win32_PnPEntity -Filter "Name LIKE '%(COM%'" -ErrorAction SilentlyContinue | ForEach-Object { Write-Host $_.Name }

# ---------- zigbee nvbackup (masked) ----------
$nvbackup = Get-ChildItem (Join-Path $IOB_DATA "zigbee_*\nvbackup.json") -ErrorAction SilentlyContinue | Select-Object -First 1
if ($nvbackup) {
    if ($MASKED -ne "unmasked") {
        Write-Host ""
        Write-Host "Zigbee Network Settings on your coordinator / in nvbackup are:"
        Write-Host "zigbee.X"
        Write-Host "Extended Pan ID:"
        Write-Host "*** MASKED ***"
        Write-Host "Pan ID:"
        Write-Host "*** MASKED ***"
        Write-Host "Channel:"
        Write-Host "*** MASKED ***"
        Write-Host "Network Key:"
        Write-Host "*** MASKED ***"
        Write-Host ""
        Write-Host "To unmask the settings run 'iob diag --unmask'"
    } else {
        $content = Get-Content $nvbackup.FullName -Raw
        Write-Host ""
        Write-Host "Zigbee Network Settings on your coordinator / in nvbackup are:"
        if ($content -match '"extended_pan_id"\s*:\s*"([^"]+)"') { Write-Host ("Extended Pan ID: " + $Matches[1]) }
        if ($content -match '"pan_id"\s*:\s*(\d+)') { Write-Host ("Pan ID: " + $Matches[1]) }
        if ($content -match '"channel"\s*:\s*(\d+)') { Write-Host ("Channel: " + $Matches[1]) }
        if ($content -match '"key"\s*:\s*"([^"]+)"') { Write-Host ("Network Key: " + $Matches[1]) }
    }
} else {
    Write-Host ""
    Write-Host "No nvbackup.json found."
}

# ---------- Node.js ----------
Write-Host ""
Write-Headline "*** NodeJS-Installation ***"
$PATHNODE = (Get-Command node -ErrorAction SilentlyContinue).Source
$PATHNPM = (Get-Command npm -ErrorAction SilentlyContinue).Source
$PATHNPX = (Get-Command npx -ErrorAction SilentlyContinue).Source
$VERNODE = (& node -v 2>$null)
$VERNPM = (& npm -v 2>$null)
$VERNPX = (& npx -v 2>$null)
Write-Host ""
Write-Host ($PATHNODE + "`t`t" + $VERNODE)
Write-Host ($PATHNPM + "`t`t" + $VERNPM)
Write-Host ($PATHNPX + "`t`t" + $VERNPX)

$nodeProblems = @()
if (-not $PATHNODE) { $nodeProblems += " node not found in PATH " }
if ($VERNODE -and $VERNPX -and ($VERNPM -ne $VERNPX)) { $nodeProblems += " npm/npx version mismatch " }
if ($nodeProblems.Count -gt 0) {
    Write-Err ""
    Write-Err (T "*** Node.js is NOT correctly installed ***" "*** Node.js ist NICHT korrekt installiert ***")
    Write-Host ((T "Issues: " "Probleme: ") + ($nodeProblems -join ","))
} else {
    Write-Host ""
    Write-Ok (T "✓ Node.js installation is correct" "✓ Node.js ist korrekt installiert")
}
Write-Host ""
Write-Host ((T "Recommended versions are nodejs " "Empfohlene Versionen sind zurzeit nodejs ") + $NODERECOM + (T " and npm " " und npm ") + $NPMRECOM)

# pre-release and major-version deviation detection
$NODE_PRERELEASE = 0
if ($VERNODE -match '^v?[0-9]+\.[0-9]+\.[0-9]+-') { $NODE_PRERELEASE = 1 }
$NODEMAJOR = ($VERNODE -replace '^v', '' -replace '-.*', '' -replace '\..*', '')
$NPMMAJOR = ($VERNPM -replace '^v', '' -replace '-.*', '' -replace '\..*', '')
$RECNODEMAJOR = ($NODERECOM -replace '^v', '' -replace '-.*', '' -replace '\..*', '')
$RECNPMMAJOR = ($NPMRECOM -replace '^v', '' -replace '-.*', '' -replace '\..*', '')

if ($NODE_PRERELEASE -eq 1) {
    Write-Err (T "*** ATTENTION: Node.js '$VERNODE' is a pre-release version! ***" "*** ACHTUNG: Node.js '$VERNODE' ist eine Vorabversion (Pre-Release)! ***")
    Write-Err (T "Pre-release versions do not receive security updates and are not meant for production use. Please use the recommended stable version $NODERECOM." "Vorabversionen erhalten keine Sicherheitsupdates und sind fuer den Produktivbetrieb nicht vorgesehen. Bitte die empfohlene stabile Version $NODERECOM verwenden.")
} elseif ($RECNODEMAJOR -and $NODEMAJOR -and ($NODEMAJOR -ne $RECNODEMAJOR)) {
    Write-Warn ((T "The installed Node.js major version ($NODEMAJOR) differs from the currently recommended major version: " "Die installierte Node.js-Hauptversion ($NODEMAJOR) weicht von der aktuell empfohlenen Hauptversion ab: ") + "$RECNODEMAJOR ($NODERECOM)")
}
if ($RECNPMMAJOR -and $NPMMAJOR -and ($NPMMAJOR -ne $RECNPMMAJOR)) {
    Write-Warn ((T "The installed npm major version ($NPMMAJOR) differs from the currently recommended major version: " "Die installierte npm-Hauptversion ($NPMMAJOR) weicht von der aktuell empfohlenen Hauptversion ab: ") + "$RECNPMMAJOR ($NPMRECOM)")
}

# npm tree errors
$NPMLS = ""
try { $NPMLS = (npm ls -a --prefix $IOB_DIR 2>&1 | Out-String) } catch { }
$npmTmpDirs = 0
if (Test-Path (Join-Path $IOB_DIR "node_modules")) {
    $npmTmpDirs = (Get-ChildItem (Join-Path $IOB_DIR "node_modules") -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^\.\S+-\????????$' }).Count
}
Write-Host ""
Write-Host ((T "Temp directories causing deletion problem: " "Temp-Verzeichnisse, die Loeschprobleme verursachen: ") + $npmTmpDirs)
if ($npmTmpDirs -gt 0) {
    Write-Err (T "Some problems detected, please run 'iob fix'" "Einige Probleme erkannt, bitte 'iob fix' ausfuehren")
} else {
    Write-Ok (T "No problems detected" "Keine Probleme erkannt")
}
if ($NPMLS -match 'ERR') {
    Write-Host ""
    Write-Host (T "Errors in npm tree:" "Fehler im npm tree:")
    $NPMLS -split "`n" | Where-Object { $_ -match 'ERR' } | ForEach-Object { Write-Host $_ }
} else {
    Write-Host ""
    Write-Host (T "Errors in npm tree: 0 - No problems detected" "Fehler im npm tree: 0 - Keine Probleme erkannt")
}

# ---------- ioBroker installation ----------
Write-Host ""
Write-Host ""
Write-Headline "*** ioBroker-Installation ***"
Write-Host ""
Write-Host (T "ioBroker Status" "ioBroker Status") -ForegroundColor Green
try { iob status 2>$null | ForEach-Object { Write-Host $_ } } catch { }
Write-Host ""
Write-Host (T "Hosts:" "Hosts:") -ForegroundColor Green
$IOBHOSTS = ""
try { $IOBHOSTS = (iob list hosts 2>$null) -join "`n"; Write-Host $IOBHOSTS } catch { }

# compare controller uptime with system uptime
if ($IOBHOSTS -match 'uptime: (\d+)') {
    $controllerUptime = [int]$Matches[1]
    $sysUptime = [int]((Get-Date) - $os.LastBootUpTime).TotalSeconds
    if (($sysUptime - $controllerUptime) -gt 300) {
        Write-Warn (T "The js-controller uptime is significantly shorter than the system uptime: the controller was restarted after the system booted (check why, e.g. crash or update)." "Die js-controller-Uptime ist deutlich kuerzer als die System-Uptime: Der Controller wurde nach dem Systemboot neu gestartet (Grund pruefen, z. B. Absturz oder Update).")
    }
}

Write-Host ""
Write-Host (T "Core adapters versions" "Core-Adapter Versionen") -ForegroundColor Green
$JSCONTROLLERVER = ""
try { $JSCONTROLLERVER = (iob -v 2>$null | Select-Object -First 1) } catch { }
Write-Host ("js-controller: `t" + $JSCONTROLLERVER)
if ($JSCONTROLLERVER -match '^[0-9]+\.[0-9]+\.[0-9]+-') {
    Write-Warn (T "ATTENTION: The js-controller '$JSCONTROLLERVER' is a pre-release/nightly build! Such versions are not meant for production use." "ACHTUNG: Der js-controller '$JSCONTROLLERVER' ist eine Vorab-/Nightly-Version! Solche Versionen sind nicht fuer den Produktivbetrieb vorgesehen.")
}
$ADMINVER = ""; $JSVER = ""
try { $ADMINVER = (iob version admin 2>$null | Select-Object -First 1) } catch { }
try { $JSVER = (iob version javascript 2>$null | Select-Object -First 1) } catch { }
Write-Host ("admin: `t`t`t" + $ADMINVER)
Write-Host ("javascript: `t" + $JSVER)

# admin authentication status (native.auth of admin.0)
Write-Host ""
$ADMAUTH = ""
try { $ADMAUTH = (iobroker object get system.adapter.admin.0 2>$null | Out-String) } catch { }
if ($ADMAUTH -match '"auth"\s*:\s*true') {
    Write-Ok (T "Admin: login is enforced ('force login' enabled)." "Admin: Anmeldung ist erzwungen ('Login erzwingen' aktiv).")
} elseif ($ADMAUTH -match '"auth"\s*:\s*false') {
    Write-Warn (T "Admin: login is NOT enforced - the admin interface can be opened without authentication. Unless another security layer (firewall, VPN) is in place, please enable 'force login'." "Admin: Anmeldung ist NICHT erzwungen - das Admin-Interface laesst sich ohne Authentifizierung oeffnen. Sofern keine andere Schutzschicht (Firewall, VPN) wirkt, bitte 'Login erzwingen' aktivieren.")
}

Write-Host ""
Write-Host (T "Adapter State" "Adapter-Status") -ForegroundColor Green
Write-Host ""
Write-Host $IOBLISTINST
Write-Host (T "Enabled adapters with bindings" "Aktive Adapter mit Bindings") -ForegroundColor Green
if ($IOBLISTINST) { $IOBLISTINST -split "`n" | Where-Object { $_ -match 'enabled.*port' } | ForEach-Object { Write-Host $_ } }
Write-Host ""
Write-Host (T "ioBroker-Repositories" "ioBroker-Repositories") -ForegroundColor Green
try { iob repo list 2>$null | ForEach-Object { Write-Host $_ } } catch { }
Write-Host ""
Write-Host (T "Installed ioBroker-Adapters" "Installierte ioBroker-Adapter") -ForegroundColor Green
try { iob list adapters 2>$null | ForEach-Object { Write-Host $_ } } catch { }
Write-Host ""
Write-Host (T "ioBroker-Adapter Versions and update status" "ioBroker-Adapter Versionen und Updatestatus") -ForegroundColor Green
try { iob update -i 2>$null | ForEach-Object { Write-Host $_ } } catch { }
Write-Host ""
Write-Host (T "Objects and States" "Objects und States") -ForegroundColor Green
Write-Host (T "Please stand by - This may take a while" "Bitte etwas warten - das kann eine Weile dauern")
$IOBOBJECTS = 0; $IOBSTATES = 0
try { $IOBOBJECTS = ((iob list objects 2>$null) | Measure-Object -Line).Lines } catch { }
try { $IOBSTATES = ((iob list states 2>$null) | Measure-Object -Line).Lines } catch { }
Write-Host ("Objects: `t" + $IOBOBJECTS)
Write-Host ("States: `t" + $IOBSTATES)

# ---------- listening ports ----------
Write-Host ""
Write-Host ""
Write-Headline "*** Listening Ports ***"
if (Get-Command Get-NetTCPConnection -ErrorAction SilentlyContinue) {
    Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue |
        ForEach-Object {
            $proc = Get-Process -Id $_.OwningProcess -ErrorAction SilentlyContinue
            Write-Host ($_.LocalAddress.ToString() + ":" + $_.LocalPort + "  " + $(if ($proc) { $proc.ProcessName } else { "?" }))
        }
} else {
    & netstat -ano 2>$null | Select-String "LISTENING"
}

# ---------- malware check ----------
$malwareProc = Get-Process -Name "pawns-cli" -ErrorAction SilentlyContinue
if ($malwareProc) {
    Write-Err ""
    Write-Err (T "WARNING: The process 'pawns-cli' is running on this system!" "WARNUNG: Der Prozess 'pawns-cli' laeuft auf diesem System!")
    Write-Host (T "This could be an indication of malware infection." "Dies koennte ein Hinweis auf Malwarebefall sein.")
    Write-Host (T "Please check the system and remove the process if it is not legitimate." "Bitte ueberpruefen Sie das System und entfernen Sie den Prozess, falls er nicht legitim ist.")
    Write-Host (T "Check the scripts in the Global folder for any suspicious entries." "Schauen Sie im Ordner Global bei den Skripten nach verdaechtigen Eintraegen.")
    Write-Host (T "Often, the cause is an ioBroker installation that is openly accessible on the internet. The system must be reinstalled securely." "Oftmals ist ein offen im Internet stehender ioBroker die Ursache. Das System muss abgesichert neuinstalliert werden.")
    Write-Host (T "A backup must be from before the infection." "Ein Backup muss aus der Zeit vor dem Befall stammen.")
    $malFiles = Get-ChildItem $env:TEMP -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'pawns-cli' }
    Write-Host (T "Found files:" "Gefundene Dateien:")
    $malFiles | ForEach-Object { Write-Host $_.FullName }
    Write-Host ((T "Number of malware files: " "Anzahl der Malware-Dateien: ") + $malFiles.Count)
}

# ---------- log analysis ----------
Write-Host ""
Write-Host ""
Write-Headline (T "*** Log Analysis (available log files) ***" "*** Log-Analyse (verfuegbare Logdateien) ***")
$existingLogs = @()
if (Test-Path $IOB_LOG) {
    $existingLogs = Get-ChildItem $IOB_LOG -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^iobroker\.(current|\d{8}|\d{4}-\d{2}-\d{2})\.log(\.gz)?$' } |
        ForEach-Object { $_.FullName } | Sort-Object -Unique
}
$LOGERRTOTAL = 0; $LOGWARNTOTAL = 0
if ($existingLogs.Count -eq 0) {
    Write-Host (T "No readable log files found in $IOB_LOG." "In $IOB_LOG wurden keine lesbaren Logdateien gefunden.")
} else {
    Write-Host ((T "Analyzing " "Analyse von ") + $existingLogs.Count + (T " available log file(s):" " verfuegbaren Logdatei(en):"))
    $existingLogs | ForEach-Object { Write-Host $_ }
    $tmpLog = Join-Path $env:TEMP ("iobdiag_" + [guid]::NewGuid().ToString("N") + ".log")
    try {
        $lines = foreach ($f in $existingLogs) {
            if ($f -match '\.gz$') {
                $gz = [System.IO.Compression.GZipStream]::new([System.IO.File]::OpenRead($f), [System.IO.Compression.CompressionMode]::Decompress)
                $reader = New-Object System.IO.StreamReader($gz)
                while (-not $reader.EndOfStream) { $reader.ReadLine() }
                $reader.Dispose(); $gz.Dispose()
            } else {
                Get-Content $f -ErrorAction SilentlyContinue
            }
        }
        $lines | ForEach-Object { $_ -replace '\x1b\[[0-9;]*m', '' } |
            Where-Object { $_ -match ' - (error|warn): |started with pid|restart loop detected' -or $_.Contains([char]0) } |
            Set-Content $tmpLog -ErrorAction Stop

        $snapshot = Get-Content $tmpLog -ErrorAction SilentlyContinue
        $LOGERRTOTAL = ($snapshot | Where-Object { $_ -match ' - error: ' }).Count
        $LOGWARNTOTAL = ($snapshot | Where-Object { $_ -match ' - warn: ' }).Count
        Write-Host ""
        Write-Host ("Errors: $LOGERRTOTAL / Warnings: $LOGWARNTOTAL")

        Write-Host ""
        Write-Host (T "Errors and warnings per instance (top 10):" "Fehler und Warnungen pro Instanz (Top 10):")
        Write-Host ("{0,-10} {1,-10} {2}" -f "Errors", "Warnings", (T "Instance" "Instanz"))
        $snapshot | Where-Object { $_ -match ' - (error|warn): ' } |
            ForEach-Object {
                if ($_ -match ' - (error|warn): (\S+)') {
                    $lvl = $Matches[1]; $inst = $Matches[2] -replace '\(.*', ''
                    if ($inst -match '^[a-z0-9_-]+\.\d+$') { return @{ Level = $lvl; Instance = $inst } }
                }
            } | Group-Object Instance | ForEach-Object {
                $errs = ($_.Group | Where-Object { $_.Level -eq 'error' }).Count
                $wrns = ($_.Group | Where-Object { $_.Level -eq 'warn' }).Count
                [PSCustomObject]@{ Errors = $errs; Warnings = $wrns; Instance = $_.Name }
            } | Sort-Object Errors -Descending | Select-Object -First 10 |
            ForEach-Object { Write-Host ("{0,-10} {1,-10} {2}" -f $_.Errors, $_.Warnings, $_.Instance) }

        # instance starts
        $starts = $snapshot | Where-Object { $_ -match 'started with pid' } |
            ForEach-Object { if ($_ -match 'system\.adapter\.[A-Za-z0-9_-]+\.\d+') { $Matches[0] } } |
            Group-Object | Sort-Object Count -Descending
        if ($starts) {
            Write-Host ""
            Write-Host (T "Instance starts within the available log files:" "Instanz-Starts innerhalb der verfuegbaren Logdateien:")
            $starts | ForEach-Object { Write-Host ("   " + $_.Count + "  " + $_.Name) }
        }

        # restart loops (detected by js-controller itself)
        $loopLines = $snapshot | Where-Object { $_ -match 'restart loop detected' }
        if ($loopLines.Count -gt 0) {
            Write-Host ""
            Write-Err ((T "ATTENTION: A RESTART LOOP was detected (" "ACHTUNG: Es wurde eine RESTART-SCHLEIFE erkannt (") + $loopLines.Count + (T " occurrences)! Affected instances:" ") Vorkommnisse)! Betroffene Instanzen:"))
            $loopLines | ForEach-Object { if ($_ -match 'system\.adapter\.[A-Za-z0-9_-]+\.\d+') { $Matches[0] } } |
                Group-Object | Sort-Object Count -Descending | ForEach-Object { Write-Host ("   " + $_.Count + "  " + $_.Name) }
            Write-Host (T "Check the log or 'iobroker logs' for details." "Details im Log bzw. unter 'iobroker logs' pruefen.")
        }

        if (($snapshot | Where-Object { $_.Contains([char]0) }).Count -gt 0) {
            Write-Warn (T "WARNING: At least one adapter logs binary garbage (NUL bytes) into the log! Counts are not affected by this, but the originator should be checked." "WARNUNG: Mindestens ein Adapter loggt Binaermuell (NUL-Bytes) ins Log! Die Zaehlung bleibt davon unberuehrt, der Verursacher sollte aber geprueft werden.")
        }
    } finally {
        Remove-Item $tmpLog -ErrorAction SilentlyContinue
    }
}

# ---------- last log lines ----------
Write-Host ""
Write-Host ""
Write-Headline (T "*** Log File - Last 25 Lines ***" "*** Logdatei - letzte 25 Zeilen ***")
$currentLog = Join-Path $IOB_LOG "iobroker.current.log"
if (Test-Path $currentLog) {
    Get-Content $currentLog -Tail 25 | ForEach-Object { ($_ -replace '\x1b\[[0-9;]*m', '') }
} else {
    Write-Host (T "No current log found." "Kein aktuelles Log gefunden.")
}
Write-Host '```'
Write-Host ""
Write-Host (T "============= Mark until here for C&P =============" "============ Langfassung bis hier markieren ============") -ForegroundColor Yellow
Write-Host ""
Write-Host (T "iob diag has finished." "iob diag hat das System inspiziert.")

if ($SUMMARY -ne "summary") {
    exit 0
}
$null = Read-Host (T "Press Enter for a summary" "Beliebige Taste fuer eine Zusammenfassung druecken")
Clear-Host

# ---------- summary ----------
Write-Host (T "Copy text starting here:" "Zusammenfassung ab hier markieren und kopieren:")
Write-Host ""
Write-Host '```bash'
Write-Host (T "========================== SUMMARY ==========================" "====================== ZUSAMMENFASSUNG ======================")
Write-Host ("`t`t`t" + "v." + $SKRIPTV)
Write-Host ""
Write-Host ("Operating System: " + $os.Caption + " " + $os.Version + " (Build " + $os.BuildNumber + ")")
Write-Host ("Installation    : " + (T "native (Windows service)" "nativ (Windows-Dienst)"))
Write-Host ("Architecture    : " + $os.OSArchitecture)
Write-Host ("Timezone        : " + $tz.Id)
Write-Host ("User-ID         : " + $identity.Name)
Write-Host ("Uptime          : " + $uptime.ToString('d\.hh\:mm\:ss'))
Write-Host ""
Write-Host ((T "Last local backup: " "Letztes lokales Backup: ") + $(if ($newestBackup) { "$backupAge" + (T " days ago" " Tage alt") } else { (T "no local backup files found" "keine lokalen Backup-Dateien gefunden") }))
Write-Host ""
Write-Host (T "Nodejs-Installation:") -NoNewline
Write-Host ""
Write-Host ($PATHNODE + "`t`t" + $VERNODE)
Write-Host ($PATHNPM + "`t`t" + $VERNPM)
Write-Host ($PATHNPX + "`t`t" + $VERNPX)
Write-Host ((T "Recommended versions are nodejs " "Empfohlene Versionen sind zurzeit nodejs ") + $NODERECOM + (T " and npm " " und npm ") + $NPMRECOM)
if ($nodeProblems.Count -eq 0) {
    Write-Ok (T "✓ Node.js installation is correct" "✓ Node.js ist korrekt installiert")
} else {
    Write-Err (T "⚠ Node.js is NOT correctly installed! Please execute 'iob nodejs-update' to fix these errors." "⚠ Node.js ist nicht korrekt installiert! Bitte den Befehl 'iob nodejs-update' zur Korrektur ausfuehren.")
}
if ($NODE_PRERELEASE -eq 1) {
    Write-Err ((T "Node.js PRE-RELEASE in use: " "Node.js-VORABVERSION im Einsatz: ") + "$VERNODE ($NODERECOM)")
}
Write-Host ""
Write-Host ("MEMORY: " + $totalGB + " GB total, " + $freeGB + " GB free")
Write-Host ((T "Active iob-Instances: " "Aktive iob-Instanzen: ") + $activeInstances)
Write-Host ""
Write-Host (T "ioBroker Core:" "ioBroker Core:")
Write-Host ("js-controller`t" + $JSCONTROLLERVER)
Write-Host ("admin`t`t`t" + $ADMINVER)
if ($JSCONTROLLERVER -match '^[0-9]+\.[0-9]+\.[0-9]+-') {
    Write-Warn ((T "js-controller pre-release in use: " "js-controller-Vorabversion im Einsatz: ") + $JSCONTROLLERVER)
}
Write-Host ""
Write-Host (T "ioBroker Status: " "ioBroker Status: ")
try { iobroker status 2>$null | ForEach-Object { Write-Host $_ } } catch { }
Write-Host ""
Write-Host (T "Status admin and web instance:" "Status Admin- und Web-Instanz:")
if ($IOBLISTINST) { $IOBLISTINST -split "`n" | Where-Object { $_ -match 'admin\.|system\.adapter\.web\.' } | ForEach-Object { Write-Host $_ } }
Write-Host ("Objects: `t`t" + $IOBOBJECTS)
Write-Host ("States: `t`t" + $IOBSTATES)
Write-Host ""
Write-Host (T "Size of iob-Database:" "Groesse der iob-Datenbank:")
if (Test-Path $IOB_DATA) {
    Get-ChildItem $IOB_DATA -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match 'objects|states' } |
        Sort-Object Length -Descending | Select-Object -First 5 |
        ForEach-Object { Write-Host ("{0,10:N1} MB  {1}" -f ($_.Length / 1MB), $_.Name) }
}
Write-Host ""
Write-Host ((T "Log errors (available files): " "Log-Fehler (verfuegbare Dateien): ") + "$LOGERRTOTAL / " + (T "warnings: " "Warnungen: ") + $LOGWARNTOTAL)
if ($rebootRequired) {
    Write-Err (T "This system needs to be REBOOTED NOW!" "Das System muss JETZT neugestartet werden!")
}
Write-Host $releaseStatus -ForegroundColor $releaseColor
Write-Host ""
Write-Host (T "=================== END OF SUMMARY ====================" "=================== ENDE DER ZUSAMMENFASSUNG ====================")
Write-Host '```'
Write-Host ""
Write-Host (T "=== Mark text until here for copying ===" "=== Ausgabe bis hier markieren und kopieren ===")
exit 0
