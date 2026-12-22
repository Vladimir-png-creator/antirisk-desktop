<#
.SYNOPSIS
    Веб-форма для проверки контрагента-физлица.

.DESCRIPTION
    Поднимает локальный веб-сервер только на 127.0.0.1 и открывает форму в браузере.
    Проверка выполняется модулями в этом же процессе: Росфинмониторинг, иноагенты,
    ФССП (с вводом капчи прямо в форме), банкротство. Для источников, которые
    нельзя проверить программно, форма показывает отдельные блоки
    «требуется ручная проверка» со ссылками.

    Наружу ничего не уходит: сервер слушает только петлевой адрес.
    Прав администратора не требует.

.PARAMETER Port
    Порт. 0 (по умолчанию) - подобрать свободный из диапазона 8787-8799.

.PARAMETER NoBrowser
    Не открывать браузер автоматически.

.PARAMETER TimeoutSec
    Сколько секунд ждать проверки одного источника.

.PARAMETER Update / UpdateSource / NoUpdateCheck
    Самообновление из папки _update.

.EXAMPLE
    .\launcher.ps1

.EXAMPLE
    .\launcher.ps1 -Port 9000 -NoBrowser
#>
#requires -Version 5.0
[CmdletBinding()]
param(
    [int]$Port = 0,
    [switch]$NoBrowser,
    [int]$TimeoutSec = 90,
    [switch]$Update,
    [string]$UpdateSource = '',
    [string]$UpdateUrl = 'https://api.github.com/repos/Vladimir-png-creator/antirisk-desktop/releases/latest',
    [switch]$NoUpdateCheck,
    [switch]$NoCache,
    [switch]$DumpFssp
)

$ErrorActionPreference = 'Stop'

$ScriptVersion = '3.7.2'

# ---------------------------------------------------------------- модули

function Get-RootFolder {
    if ($PSScriptRoot) { return $PSScriptRoot }
    if ($MyInvocation.MyCommand.Path) { return (Split-Path -Parent $MyInvocation.MyCommand.Path) }
    return (Get-Location).Path
}

$root = Get-RootFolder

$moduleNames = @('core.ps1', 'requisites.ps1', 'resolve.ps1', 'cache.ps1', 'sources_auto.ps1', 'fedresurs.ps1', 'fns_registry.ps1', 'sources_manual.ps1', 'engine.ps1', 'report.ps1', 'pdf.ps1')
$missing = @()
foreach ($m in $moduleNames) {
    $p = Join-Path $root $m
    if (Test-Path -LiteralPath $p) {
        . $p
    } else {
        $missing += $m
    }
}

# Настраиваем кэш ФССП: папка программы, включён если не указан -NoCache
if (Get-Command Set-CheckRuntime -ErrorAction SilentlyContinue) {
    Set-CheckRuntime -Root $root -UseCache (-not $NoCache)
}

# Отладка ФССП: сохранять сырые ответы в папку fssp_debug
if ($DumpFssp -and (Get-Command Set-FsspDump -ErrorAction SilentlyContinue)) {
    $dumpDir = Join-Path $root 'fssp_debug'
    Set-FsspDump -Root $dumpDir
    Write-Host ''
    Write-Host '   Режим отладки ФССП включён.' -ForegroundColor Yellow
    Write-Host ('   Сырые ответы сохраняются в: ' + $dumpDir) -ForegroundColor Yellow
    Write-Host '   ВНИМАНИЕ: там персональные данные. После разбора папку удалите.' -ForegroundColor Yellow
    Write-Host ''
}

if ($missing.Count -gt 0) {
    Write-Host ''
    Write-Host '  Не найдены модули программы:' -ForegroundColor Red
    foreach ($m in $missing) { Write-Host ('    ' + $m) -ForegroundColor Red }
    Write-Host ('  Искал в: ' + $root)
    Write-Host '  Распакуйте архив целиком: launcher.ps1 и модули должны лежать вместе.'
    Write-Host ''
    Read-Host 'Нажмите Enter, чтобы закрыть'
    exit 1
}

# ---------------------------------------------------------------- обновление

function Get-SelfPath {
    if ($PSCommandPath) { return $PSCommandPath }
    if ($MyInvocation.MyCommand.Path) { return $MyInvocation.MyCommand.Path }
    return $null
}

function Get-PowerShellExePath {
    if ($env:OS -eq 'Windows_NT') {
        $winPs = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        if (Test-Path -LiteralPath $winPs) { return $winPs }
        return 'powershell.exe'
    }
    try { return (Get-Process -Id $PID).Path } catch { return 'pwsh' }
}

function Test-ScriptSyntax {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $false }
    try {
        $errs = $null; $tokens = $null
        [void][System.Management.Automation.Language.Parser]::ParseInput($Text, [ref]$tokens, [ref]$errs)
        return ($errs -eq $null -or $errs.Count -eq 0)
    } catch { return $false }
}

function Get-VersionFromText {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return $null }
    $m = [regex]::Match($Text, '\$ScriptVersion\s*=\s*[''"]?([0-9]+(?:\.[0-9]+)*)[''"]?')
    if ($m.Success) { return $m.Groups[1].Value }
    return $null
}

function Invoke-LauncherUpdate {
    param([string]$SelfPath, [string]$Folder, [string]$CurrentVersion, [switch]$Silent)

    if ([string]::IsNullOrEmpty($SelfPath)) {
        if (-not $Silent) { Write-Host '  Не удалось определить свой файл.' -ForegroundColor Yellow }
        return $false
    }
    if (-not (Test-Path -LiteralPath $Folder)) {
        if (-not $Silent) { Write-Host ('  Папка обновлений не найдена: ' + $Folder) -ForegroundColor Yellow }
        return $false
    }
    $remoteFile = Join-Path $Folder 'launcher.ps1'
    if (-not (Test-Path -LiteralPath $remoteFile)) {
        if (-not $Silent) { Write-Host ('  В папке обновлений нет launcher.ps1') -ForegroundColor Yellow }
        return $false
    }

    $remoteText = $null
    try { $remoteText = [System.IO.File]::ReadAllText($remoteFile) } catch {
        if (-not $Silent) { Write-Host ('  Не удалось прочитать: ' + $_.Exception.Message) -ForegroundColor Yellow }
        return $false
    }
    $remoteVersion = Get-VersionFromText $remoteText
    if ([string]::IsNullOrEmpty($remoteVersion)) {
        if (-not $Silent) { Write-Host '  В новой версии нет строки с номером версии - пропускаю.' -ForegroundColor Yellow }
        return $false
    }

    $cur = $null; $rem = $null
    try { $cur = [version]$CurrentVersion } catch { }
    try { $rem = [version]$remoteVersion } catch { }
    if ($cur -ne $null -and $rem -ne $null -and $rem -le $cur) {
        if (-not $Silent) { Write-Host ('  Версия ' + $CurrentVersion + ' - последняя.') -ForegroundColor Green }
        return $false
    }
    if (-not (Test-ScriptSyntax $remoteText)) {
        if (-not $Silent) { Write-Host '  Новая версия не прошла проверку синтаксиса - не ставлю.' -ForegroundColor Red }
        return $false
    }

    $backup = $SelfPath + '.bak'
    try {
        Copy-Item -LiteralPath $SelfPath -Destination $backup -Force -ErrorAction Stop
        [System.IO.File]::WriteAllText($SelfPath, $remoteText, (New-Object System.Text.UTF8Encoding($true)))
    } catch {
        if (-not $Silent) { Write-Host ('  Не удалось записать: ' + $_.Exception.Message) -ForegroundColor Red }
        return $false
    }
    Write-Host ('  Обновлено: ' + $CurrentVersion + ' -> ' + $remoteVersion) -ForegroundColor Green
    return $true
}

function Restart-Launcher {
    param([string]$SelfPath)
    if ([string]::IsNullOrEmpty($SelfPath)) { return $false }
    $exe = Get-PowerShellExePath
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', ('"' + $SelfPath + '"'))
    if ($Port -gt 0) { $argList += @('-Port', [string]$Port) }
    if ($NoBrowser) { $argList += '-NoBrowser' }
    try { Start-Process -FilePath $exe -ArgumentList $argList | Out-Null; return $true } catch { return $false }
}

# ---------------------------------------------------------------- обновление через GitHub Release + тег

function Get-UnescapedTagRef {
    <# Возвращает ссылку на тег, экранированную для URL (точка - это допустима, но для надёжности
       заменяем её: в api.github.com путь тега допускает точку, оставляем как есть). #>
    param([string]$Tag)
    return $Tag
}

function Get-GithubReleaseInfo {
    <# Опрашивает https://api.github.com/repos/.../releases/latest и возвращает
       { Ok, Version, Tag, Files, Error }.
       Version = tag_name без ведущей буквы 'v' (v3.1.0 -> 3.1.0).
       Files = список имён 13 модулей, которые лежат в корне тега.
       Тихий вызов: сеть недоступна - Ok=false, программу не роняет. #>
    param([string]$Url)
    $out = [pscustomobject]@{ Ok = $false; Version = ''; Tag = ''; Files = @(); Error = 'не настроен' }
    if ([string]::IsNullOrWhiteSpace($Url)) { return $out }
    if (-not (Get-Command Invoke-HttpGet -ErrorAction SilentlyContinue)) { return $out }
    try {
        $r = Invoke-HttpGet -Url $Url -TimeoutSec 15
        if (-not $r.Ok) { $out.Error = $r.Error; return $out }
        $out.Ok = $true
        try { $j = $r.Text | ConvertFrom-Json } catch { $out.Ok = $false; $out.Error = 'некорректный JSON ответа GitHub'; return $out }
        $tag = [string]$j.tag_name
        if ([string]::IsNullOrWhiteSpace($tag)) {
            $out.Ok = $false; $out.Error = 'в ответе нет tag_name'; return $out
        }
        $out.Tag = $tag
        $ver = $tag
        if ($ver -match '^v(?<num>[0-9])') { $ver = $ver.Substring(1) }
        $out.Version = $ver
        $out.Files = @('launcher.ps1','check.ps1','core.ps1','requisites.ps1','resolve.ps1','cache.ps1','sources_auto.ps1','fedresurs.ps1','fns_registry.ps1','sources_manual.ps1','engine.ps1','report.ps1','pdf.ps1','favicon.png')
        $out.Error = ''
    } catch {
        $out.Ok = $false; $out.Error = $_.Exception.Message
    }
    return $out
}

function Test-RemoteUpdateAvailable {
    <# Только проверка на старте: есть ли новая версия. Возвращает $true, если сервер новее. #>
    param([string]$Url)
    $info = Get-GithubReleaseInfo -Url $Url
    if (-not $info.Ok -or [string]::IsNullOrWhiteSpace($info.Version)) { return $false }
    $c = $null; $r = $null
    try { $c = [version]$ScriptVersion } catch { }
    try { $r = [version]$info.Version } catch { }
    return ($c -ne $null -and $r -ne $null -and $r -gt $c)
}

function Get-RawTagUrl {
    <# Собирает raw-URL файла по тегу: https://raw.githubusercontent.com/<repo>/<tag>/<file>.
       Извлекает 'repos/owner/repo' из API-URL релиза. #>
    param([string]$ApiUrl, [string]$Tag, [string]$FileName)
    $m = [regex]::Match($ApiUrl, 'repos/(?<repo>[^/]+/[^/]+)/')
    if (-not $m.Success) { return $null }
    return 'https://raw.githubusercontent.com/' + $m.Groups['repo'].Value + '/' + $Tag + '/' + $FileName
}

function Invoke-GithubUpdate {
    <# Сетевой механизм обновления через GitHub Release + git-тег, пофайлово.
       Версия берётся из tag_name релиза latest. Файлы качаются по raw-URL с тегом
       из корня репозитория, делаются резервные .bak и выкобываются рабочие версии.
       Каждый файл проверяется на синтаксис до замены. #>
    param([string]$Url)
    $info = Get-GithubReleaseInfo -Url $Url
    if (-not $info.Ok) {
        Write-Host ('  Не удалось получить релиз GitHub: ' + $info.Error) -ForegroundColor Yellow
        return $false
    }
    Write-Host ''
    Write-Host ('  Релиз: ' + $info.Tag + ' (версия ' + $info.Version + '), файлов: ' + $info.Files.Count) -ForegroundColor DarkGray

    $c = $null; $r = $null
    try { $c = [version]$ScriptVersion } catch { }
    try { $r = [version]$info.Version } catch { }
    if ($c -ne $null -and $r -ne $null -and $r -le $c) {
        Write-Host '  Версия актуальна, обновление не требуется.' -ForegroundColor Green
        return $false
    }

    if ($info.Files.Count -eq 0) {
        Write-Host '  В релизе нет списка файлов для обновления.' -ForegroundColor Yellow
        return $false
    }

    $downloaded = @(); $failed = @()
    foreach ($name in $info.Files) {
        if ([string]::IsNullOrWhiteSpace($name)) { continue }
        $target = Join-Path $root $name
        $remoteUrl = Get-RawTagUrl -ApiUrl $Url -Tag $info.Tag -FileName $name
        if ([string]::IsNullOrWhiteSpace($remoteUrl)) {
            Write-Host ('  Не удалось собрать URL для ' + $name) -ForegroundColor Yellow
            $failed += $name
            continue
        }
        Write-Host ('  Скачиваю: ' + $name) -ForegroundColor DarkGray

        # Бинарный файл (favicon.png): качаем через curl в файл как есть,
        # проверку синтаксиса не делаем (это картинка, а не скрипт).
        $isBinary = ($name -eq 'favicon.png')
        if ($isBinary) {
            $tmpPng = Join-Path ([System.IO.Path]::GetTempPath()) ('fav_' + [guid]::NewGuid().ToString('N').Substring(0,8) + '.png')
            $curlPath = Get-CurlPath
            if (-not [string]::IsNullOrEmpty($curlPath)) {
                & $curlPath -s -S -o $tmpPng -A $script:UserAgent --max-time 30 $remoteUrl 2>$null
            }
            $okBin = $false
            if (Test-Path -LiteralPath $tmpPng) {
                $head = [System.IO.File]::ReadAllBytes($tmpPng)
                # PNG сигнатура: 89 50 4E 47 0D 0A 1A 0A
                if ($head.Length -ge 8 -and $head[0] -eq 0x89 -and $head[1] -eq 0x50 -and $head[2] -eq 0x4E -and $head[3] -eq 0x47) {
                    $okBin = $true
                }
            }
            if (-not $okBin) {
                Write-Host ('    не удалось скачать ' + $name) -ForegroundColor Red
                if (Test-Path -LiteralPath $tmpPng) { Remove-Item -LiteralPath $tmpPng -Force -ErrorAction SilentlyContinue }
                $failed += $name
                continue
            }
            # резервная копия текущей версии
            if (Test-Path -LiteralPath $target) {
                $backup = $target + '.bak'
                try { Copy-Item -LiteralPath $target -Destination $backup -Force -ErrorAction Stop }
                catch { Write-Host ('    не удалось сделать .bak: ' + $_.Exception.Message) -ForegroundColor Yellow }
            }
            try {
                [System.IO.File]::Copy($tmpPng, $target, $true)
                [System.IO.File]::WriteAllText($target + '.marker', '', (New-Object System.Text.UTF8Encoding($false)))
                Remove-Item -LiteralPath ($target + '.marker') -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $tmpPng -Force -ErrorAction SilentlyContinue
                $downloaded += $name
            } catch {
                Write-Host ('    не удалось записать: ' + $_.Exception.Message) -ForegroundColor Red
                Remove-Item -LiteralPath $tmpPng -Force -ErrorAction SilentlyContinue
                $failed += $name
            }
            continue
        }

        $rq = Invoke-HttpGet -Url $remoteUrl -TimeoutSec 30
        if (-not $rq.Ok) {
            Write-Host ('    нет ответа: ' + $rq.Error) -ForegroundColor Red
            $failed += $name
            continue
        }
        if (-not (Test-ScriptSyntax $rq.Text)) {
            Write-Host ('    не прошёл проверку синтаксиса - не ставлю.') -ForegroundColor Red
            $failed += $name
            continue
        }
        try {
            [System.IO.File]::WriteAllText($target, $rq.Text, (New-Object System.Text.UTF8Encoding($true)))
            $downloaded += $name
        } catch {
            Write-Host ('    не удалось записать: ' + $_.Exception.Message) -ForegroundColor Red
            $failed += $name
        }
    }

    Write-Host ''
    if ($downloaded.Count -gt 0) {
        Write-Host ('  Обновлено файлов: ' + $downloaded.Count) -ForegroundColor Green
        Write-Host ('  Версия: ' + $ScriptVersion + ' -> ' + $info.Version) -ForegroundColor Green
        Write-Host '  Резервные копии (.bak) сохранены рядом с файлами.' -ForegroundColor DarkGray
    }
    if ($failed.Count -gt 0) {
        Write-Host ('  Не удалось обновить: ' + ($failed -join ', ')) -ForegroundColor Red
    }
    return ($downloaded.Count -gt 0 -and $failed.Count -eq 0)
}

$selfPath = Get-SelfPath
$updateFolder = $(if ([string]::IsNullOrEmpty($UpdateSource)) { Join-Path $root '_update' } else { $UpdateSource })

if ($Update) {
    # Сначала сетевой механизм, если указан UpdateUrl. Локальный - как запасной.
    $done = $false
    if (-not [string]::IsNullOrWhiteSpace($UpdateUrl)) {
        Write-Host ''
        Write-Host ('  Проверяю обновления (GitHub): ' + $UpdateUrl) -ForegroundColor DarkGray
        if (Invoke-GithubUpdate -Url $UpdateUrl) { $done = $true }
    }
    if (-not $done) {
        Write-Host ''
        Write-Host ('  Проверяю обновления в: ' + $updateFolder) -ForegroundColor DarkGray
        if (Invoke-LauncherUpdate -SelfPath $selfPath -Folder $updateFolder -CurrentVersion $ScriptVersion) { $done = $true }
    }
    if ($done) {
        Write-Host '  Перезапускаюсь...' -ForegroundColor Green
        if (Restart-Launcher -SelfPath $selfPath) { exit 0 }
        Read-Host 'Нажмите Enter, чтобы закрыть'
        exit 0
    }
    Write-Host ('  Текущая версия: ' + $ScriptVersion) -ForegroundColor DarkGray
    Write-Host ''
    Read-Host 'Нажмите Enter, чтобы закрыть'
    exit 0
}

# ---------------------------------------------------------------- HTML и утилиты

function ConvertTo-HtmlText {
    param([string]$Text)
    if ($null -eq $Text) { return '' }
    $s = [string]$Text
    $s = $s.Replace('&', '&amp;')
    $s = $s.Replace('<', '&lt;')
    $s = $s.Replace('>', '&gt;')
    $s = $s.Replace('"', '&quot;')
    return $s
}

function Get-FormCss {
    return @'
:root{
  --brand-dark:#0F3460; --brand-accent:#2E86DE; --ink:#1A1A1A; --muted:#666666;
  --line:#E3E9EF; --bg:#0d2c46; --card:#FFFFFF;
  --ok:#1E8E4E; --warn:#C77700; --bad:#C62828; --blue:#2E86DE;
  --radius:12px;
}
*{box-sizing:border-box}
body{margin:0;background-color:var(--bg);
  background-image:
    radial-gradient(1100px 640px at 18% -10%, rgba(105,196,232,.55) 0%, rgba(105,196,232,0) 62%),
    radial-gradient(900px 560px at 88% 8%, rgba(88,176,220,.42) 0%, rgba(88,176,220,0) 60%),
    radial-gradient(1200px 700px at 60% 118%, rgba(9,41,68,.72) 0%, rgba(9,41,68,0) 66%),
    linear-gradient(172deg,#4CABDA 0%, #3E9CD2 20%, #2E82BC 46%, #1F6396 72%, #14527E 100%);
  background-attachment:fixed;
  color:var(--ink);font-family:'Segoe UI','Segoe UI Variable',Roboto,'Helvetica Neue',Arial,sans-serif;font-size:15px;line-height:1.5;-webkit-font-smoothing:antialiased}
.wrap{max-width:960px;margin:0 auto 60px;padding:0 20px}

/* ---------- шапка (по левому краю) ---------- */
.header{max-width:960px;margin:0 auto;padding:40px 20px 24px;text-align:left}
.logo{display:flex;align-items:center;gap:20px}
.logo .icon{width:104px;height:116px;display:block;flex:none}
.brand{display:flex;flex-direction:column;justify-content:center}
.title{color:#FFFFFF;font-family:'Segoe UI','Segoe UI Variable',Tahoma,Arial,sans-serif;font-size:50px;font-weight:800;text-decoration:underline;letter-spacing:.5px;margin:0;line-height:1.05;text-shadow:0 2px 14px rgba(6,28,48,.35)}
.subtitle{color:rgba(255,255,255,.92);font-family:Arial,'Helvetica Neue',sans-serif;font-size:14px;line-height:1.4;margin:8px 0 0;letter-spacing:.2px}
.subtitle .sub2{font-size:10px;display:block}

/* ---------- блок поиска (карточка до 600px) ---------- */
.search-block{max-width:600px;margin:0 auto 40px;padding:24px;background:var(--card);border-radius:var(--radius);box-shadow:0 4px 12px rgba(0,0,0,.08);border:1px solid #E6EBF1}
.section-head{display:flex;align-items:flex-start;justify-content:space-between;gap:12px;margin-bottom:4px}
.section-title{font-size:18px;font-weight:700;color:var(--brand-dark);margin:0}
.section-title-top{display:flex;align-items:center;gap:12px}
.hist-top-btn{margin:0;white-space:nowrap}
.section-hint{font-size:13px;color:var(--muted);margin:0 0 22px}
.tabs{display:flex;gap:8px;margin-bottom:24px}
.tab{flex:1;padding:11px 12px;border-radius:8px;border:1px solid transparent;background:#F5F7FA;color:var(--brand-accent);font-size:14px;font-family:inherit;cursor:pointer;transition:.16s;font-weight:600}
.tab:hover{background:#EDF3FA}
.tab.active{background:var(--brand-dark);color:#FFFFFF}
.tab.recommended{border-color:var(--brand-accent)}
.search-form{display:flex;flex-direction:column;gap:16px}
.input{width:100%;padding:12px 16px;border:1px solid var(--line);border-radius:8px;font-size:16px;font-family:inherit;color:var(--ink);background:var(--card);transition:.15s}
.input::placeholder{color:#9AA3AE}
.input:hover{border-color:#A7B4C2}
.input:focus{outline:none;border-color:var(--brand-accent);box-shadow:0 0 0 3px rgba(46,134,222,.16)}
.field-hint{font-size:12px;color:var(--muted);margin:-6px 2px 0;line-height:1.4}
.btn-primary{background:var(--brand-dark);color:#FFFFFF;padding:14px 24px;border-radius:8px;font-size:16px;font-family:inherit;font-weight:600;cursor:pointer;border:none;transition:.15s}
.btn-primary:hover{background:#14406e}
.btn-primary:active{transform:translateY(0)}
.btn-primary:disabled{background:#7d93af;cursor:default}
.disclaimer{margin-top:24px;font-size:12px;color:#666666;line-height:1.5}
.disclaimer p{margin:4px 0}
.update-float{display:flex;flex-direction:column;align-items:flex-end;gap:6px;margin-top:14px}
.update-btn{background:#EAF3F9;color:var(--brand-dark);border:1px solid #C2DBEF;padding:8px 14px;font-size:12px;font-weight:700;letter-spacing:.03em;border-radius:8px;cursor:pointer;font-family:inherit;transition:.15s}
.update-btn:hover{background:#D8E9F7}
.update-btn:disabled{opacity:.6;cursor:default}
.update-btn.shutdown-btn{background:#FDECEC;color:#8E1F1F;border-color:#F5C6C6;margin-top:8px}
.update-btn.shutdown-btn:hover{background:#F9DADA}
.update-btn.history-btn{background:#EAF3F9;color:var(--brand-dark);border:1px solid #C2DBEF;margin-top:8px}
.update-btn.history-btn:hover{background:#D8E9F7}
.update-float-left{display:flex;flex-direction:column;align-items:flex-start;gap:6px}
.update-msg{font-size:12px;color:var(--muted);text-align:right;min-height:16px}
.update-msg.ok{color:var(--ok)} .update-msg.warn{color:#C77700} .update-msg.err{color:var(--bad)}
.update-confirm{display:flex;gap:6px;flex-wrap:wrap;justify-content:flex-end;align-items:center}
.update-confirm .update-btn{padding:6px 12px}
.update-confirm .update-btn.up-yes{background:#0b6cb8;color:#fff;border-color:#0b6cb8}
.update-confirm .update-btn.up-yes:hover{background:#095a9a;border-color:#095a9a}
.bottom-bar{display:flex;align-items:flex-end;justify-content:space-between;gap:12px;margin-top:20px;flex-wrap:wrap}
.bottom-bar .update-btn{margin-top:0;align-self:center}
.bottom-bar .shutdown-btn{margin-top:0}

/* ---------- страница результата ---------- */
.alert{border-radius:var(--radius);padding:14px 16px;font-size:14px;margin-bottom:18px;line-height:1.5}
.alert.err{background:#FDECEC;color:#8E1F1F;border:1px solid #F5C6C6}
.alert.info{background:#E6F1FB;color:#06456F;border:1px solid #C2DBEF}
.alert.warn{background:#FFF6E6;color:#7A4B00;border:1px solid #F3DBAC}
.card{background:var(--card);border:1px solid #E6EBF1;border-radius:var(--radius);padding:22px 24px;margin-bottom:16px;box-shadow:0 1px 3px rgba(0,0,0,.06)}
.card h2{font-size:15px;margin:0 0 14px;font-weight:700;color:var(--brand-dark)}
.card .hint{font-size:13px;color:var(--muted);margin:0 0 16px}
.risk{display:flex;align-items:center;gap:16px;flex-wrap:wrap}
.risk-badge{padding:10px 22px;border-radius:12px;color:#fff;font-weight:750;font-size:16px}
.risk-badge.low{background:#1E8E4E}.risk-badge.mid{background:#C77700}.risk-badge.high{background:#C62828}
.risk-meta{font-size:14px;color:var(--ink);font-weight:600}
.person{display:grid;grid-template-columns:auto 1fr;gap:6px 18px;font-size:15px}
.person .k{color:var(--muted)}
table{width:100%;border-collapse:collapse;font-size:14px}
th,td{padding:10px 12px;text-align:left;border-bottom:1px solid #EEF1F5;vertical-align:top}
tr th{background:#F2F6FB}
th{font-size:12px;text-transform:uppercase;letter-spacing:.04em;color:#486076;font-weight:700}
tbody tr:last-child td{border-bottom:none}
.pill{display:inline-block;padding:3px 12px;border-radius:20px;font-size:12px;font-weight:650;white-space:nowrap}
.pill.ok{background:#E6F5EC;color:var(--ok)}
.pill.bad{background:#FDECEC;color:var(--bad)}
.pill.warn{background:#FFF3E0;color:var(--warn)}
.pill.info{background:#EAF3F9;color:var(--blue)}
.pill.mut{background:#E7EEF5;color:#5A6E85}
.manual{border:1px solid #C9DBEA;background:#F4F9FD;border-radius:var(--radius);padding:16px 18px;margin-bottom:12px}
.manual .h{display:flex;align-items:center;gap:10px;flex-wrap:wrap;margin-bottom:8px}
.manual .name{font-weight:700;font-size:15px;color:var(--brand-dark)}
.manual .url{font-family:Consolas,'Cascadia Mono',monospace;font-size:13px;color:var(--blue);word-break:break-all;display:block;margin:4px 0}
.manual .row{font-size:14px;margin-top:6px}
.manual .lbl{color:var(--muted)}
.manual .query{background:var(--card);border:1px solid var(--line);border-radius:7px;padding:5px 10px;font-family:Consolas,'Cascadia Mono',monospace;font-size:13px;display:inline-block;margin-top:3px}
.captcha{text-align:center;padding:16px;background:var(--card);border:1px solid var(--line);border-radius:var(--radius);margin-bottom:14px}
.captcha img{border:1px solid #CBD9E6;border-radius:8px;max-width:100%}
.captcha .in{display:flex;gap:8px;justify-content:center;margin-top:12px;flex-wrap:wrap}
.captcha input{padding:9px 12px;border:1.5px solid var(--line);border-radius:8px;font-size:15px;width:170px}
.captcha .msg{font-size:13px;margin-top:8px;min-height:18px}
.capdock{position:fixed;left:12px;right:12px;bottom:12px;z-index:900;background:var(--card);border:1px solid var(--line);border-radius:var(--radius);box-shadow:0 12px 40px -10px rgba(6,28,48,.5);max-width:560px;margin:0 auto}
.capdock-head{display:flex;align-items:center;justify-content:space-between;gap:10px;padding:12px 16px;border-bottom:1px solid var(--line);background:#F2F7FB;border-radius:var(--radius) var(--radius) 0 0}
.capdock-title{font-weight:700;font-size:15px;color:var(--brand-dark)}
.capdock-toggle{border:1px solid var(--line);background:#fff;color:var(--ink);border-radius:7px;width:28px;height:28px;font-size:18px;line-height:1;cursor:pointer;flex:none}
.capdock-toggle:hover{background:#EAF3F9}
.capdock-body{padding:14px 16px 16px}
.capdock-body .hint{margin:0 0 12px}
.capdock.open .capdock-body{display:block}
.capdock.min .capdock-body{display:none}
.capdock .captcha{background:#fff;margin-bottom:0;border:1px solid var(--line);border-radius:var(--radius)}
.capdock.min{border-bottom:none}
.capdock.min .capdock-head{border-bottom:none}
.capdock-spacer{height:320px}
.actions{display:flex;align-items:center;gap:12px;margin-top:6px;flex-wrap:wrap}
.btn{display:inline-flex;align-items:center;justify-content:center;gap:8px;background:var(--brand-dark);color:#fff;border:0;border-radius:8px;padding:12px 28px;font-size:15px;font-weight:600;font-family:inherit;cursor:pointer;transition:.15s;text-decoration:none}
.btn:hover{background:#14406e}
.btn.ghost{background:var(--card);color:var(--ink);border:1.5px solid var(--line)}
.btn.ghost:hover{background:#F5F8FC}
.btn.small{padding:9px 18px;font-size:14px}
.foot{font-size:12px;color:var(--muted);margin-top:8px}
.site-foot{max-width:960px;margin:0 auto;padding:0 20px 34px;text-align:center}
.site-foot .legal-link{font-size:13px;color:rgba(255,255,255,.85);text-decoration:none;border-bottom:1px solid rgba(255,255,255,.35);padding-bottom:1px;cursor:pointer}
.site-foot .legal-link:hover{color:#FFFFFF;border-bottom-color:#FFFFFF}
.site-foot .site-ver{display:block;margin-top:10px;font-size:12px;color:rgba(255,255,255,.55)}
.legal-page .legal-txt{font-size:14px;color:var(--ink);line-height:1.6}
.legal-page .legal-txt p{margin:0 0 12px}
.legal-page .legal-txt p:last-child{margin-bottom:0}
.legal-back{margin:20px 0 0}
.settings-form{margin:14px 0 6px;padding:16px;background:#fff;border:1px solid var(--line);border-radius:12px}
.settings-form .s-row{margin-bottom:12px}
.settings-form label{display:block;font-size:13px;font-weight:600;color:var(--ink);margin-bottom:4px}
.settings-form input[type=text],.settings-form input[type=password]{width:100%;max-width:460px;padding:9px 12px;border:1px solid var(--line);border-radius:8px;font-size:14px;font-family:inherit;box-sizing:border-box}
.settings-form .s-row-check{display:flex;align-items:center;gap:8px;font-size:14px;color:var(--ink)}
.settings-form .s-ok,.settings-form .s-err{margin:12px 0 8px;padding:9px 12px;border-radius:8px;font-size:14px}
.settings-form .s-ok{background:#E6F5EC;color:#1E5C38;border:1px solid #BFE5CB}
.settings-form .s-err{background:#FDECEC;color:#8E1F1F;border:1px solid #F5C6C6}
.hist-search{margin-bottom:16px}
.hist-table{margin-top:14px}
.hist-table .hist-date{white-space:nowrap;color:var(--muted)}
.hist-table .hist-fio{font-weight:600}
.hist-table .hist-act{text-align:right}
.hist-table .hist-empty{text-align:center;color:var(--muted);padding:22px 12px}
.hist-table tbody tr:hover{background:#F4F8FC}
.mono{font-family:Consolas,'Cascadia Mono',monospace}
@media(max-width:640px){.wrap{padding:0 14px}.header{padding:28px 14px 20px}.search-block{padding:18px}.tabs{flex-direction:column}.tab{padding:11px 12px}}

/* ---------- экран результата: подтверждение и список проверок ---------- */
.res-panel{background:linear-gradient(135deg,#153A58,#1B5B8A);color:#fff;border-radius:var(--radius);padding:18px 22px;margin-bottom:16px;box-shadow:0 6px 20px -10px rgba(6,28,48,.5)}
.res-panel .rp-top{display:flex;align-items:center;justify-content:space-between;gap:14px;flex-wrap:wrap}
.res-panel .rp-title{font-size:13px;font-weight:800;letter-spacing:2.2px;text-transform:uppercase;color:#A8DBF4}
.res-panel .rp-sub{display:flex;flex-wrap:wrap;align-items:center;gap:12px;margin-top:10px}
.res-panel .rp-sub .rp-name{font-size:21px;font-weight:800;letter-spacing:-.2px}
.res-panel .rp-meta{font-size:12.5px;color:rgba(255,255,255,.82);display:flex;flex-wrap:wrap;gap:6px 14px;margin-top:8px}
.res-panel .rp-badge{font-size:12px;font-weight:700;color:#fff;border-radius:999px;padding:3px 12px;letter-spacing:.4px;text-transform:uppercase;white-space:nowrap}
.res-panel .rp-badge.b-low{background:linear-gradient(135deg,#25A05C,#1E8E4E)}
.res-panel .rp-badge.b-mid{background:linear-gradient(135deg,#D68A1B,#C77700)}
.res-panel .rp-badge.b-high{background:linear-gradient(135deg,#DA3A3A,#C62828)}
.res-layout{display:grid;grid-template-columns:minmax(0,1fr) minmax(340px,420px);gap:16px;align-items:start;margin-bottom:16px}
.res-layout .res-main{min-width:0}
.res-layout .res-side{position:sticky;top:16px}
.risk-hero{border-radius:var(--radius);padding:24px 22px;color:#fff;text-align:center;font-weight:800;font-size:24px;letter-spacing:.4px;box-shadow:0 10px 26px -12px rgba(0,0,0,.4)}
.risk-hero.low{background:linear-gradient(135deg,#25A05C,#1E8E4E)}
.risk-hero.mid{background:linear-gradient(135deg,#D68A1B,#C77700)}
.risk-hero.high{background:linear-gradient(135deg,#DA3A3A,#C62828)}
.risk-verdict{margin-top:14px;background:#F4F9FD;border:1px solid var(--line);border-radius:12px;padding:12px 14px;font-size:14px;color:var(--ink)}
.risk-verdict.warn{background:#FFF6E6;color:#7A4B00;border-color:#F3DBAC}
.risk-verdict ul{margin:6px 0 0;padding-left:18px}
.risk-meta{font-size:14px;color:var(--ink);font-weight:600;margin-top:10px;line-height:1.5}
.autocheck{display:flex;flex-direction:column}
.ac-row{display:flex;align-items:flex-start;gap:14px;padding:12px 4px;border-bottom:1px solid #EFF3F7;position:relative}
.arb-details{margin-top:8px;font-size:12.5px}
.arb-details summary{cursor:pointer;list-style:none;color:#0F3460;font-weight:700;font-size:12.5px;letter-spacing:.2px;user-select:none}
.arb-details summary::-webkit-details-marker{display:none}
.arb-details summary::before{content:"▸ ";color:#0F3460}
.arb-details[open] summary::before{content:"▾ "}
.arb-details .dlist{margin-top:8px;border:1px solid #D4E0EB;border-radius:8px;padding:6px 12px;background:#FAFCFE}
.arb-details .dtable{overflow-x:auto}
.arb-details table.dt{width:100%;border-collapse:collapse;font-size:11.5px;min-width:560px}
.arb-details .dt th{text-align:left;font-size:10px;text-transform:uppercase;letter-spacing:.4px;color:#5A6E85;font-weight:700;padding:5px 8px;border-bottom:1px solid #E1E8F0}
.arb-details .dt td{padding:6px 8px;border-bottom:1px solid #E1E8F0;color:#1F2A38;vertical-align:top;word-break:break-word}
.arb-details .dt tr:last-child td{border-bottom:0}
.arb-details .dt td:last-child,.arb-details .dt th:last-child{white-space:nowrap}
.arb-details .dt td:first-child,.arb-details .dt td:nth-child(2){white-space:nowrap}
.ac-row:last-child{border-bottom:none}
.ac-name{flex:none;width:36%;font-weight:700;color:var(--brand-dark);font-size:14px}
.ac-body{flex:1;min-width:0;font-size:14px;color:var(--ink)}
.ac-body .ok{color:#177954}
.ac-body .bad{color:#A9352C;font-weight:600}
.ac-body .warn{color:#7A4B00}
.req-det{margin-top:12px;padding:12px 14px;background:#F4F9FD;border:1px solid var(--line);border-radius:10px;font-size:13px;color:var(--muted)}
@media(max-width:880px){.res-layout{grid-template-columns:1fr}.res-layout .res-side{position:static}.ac-row{flex-direction:column;gap:6px}.ac-name{width:auto}}
'@
}

function Get-PageShell {
    param([string]$Title, [string]$BodyHtml, [string]$ExtraScript = '')
    $css = Get-FormCss
    $t = ConvertTo-HtmlText $Title
    $shell = @'
<!DOCTYPE html>
<html lang="ru"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<link rel="icon" href="/favicon.png" type="image/png">
<title>{{TITLE}}</title><style>{{CSS}}</style></head>
<body>
<header class="header">
  <div class="logo">
    <svg width="104" height="116" viewBox="0 0 72 82" xmlns="http://www.w3.org/2000/svg" class="icon">
      <defs><linearGradient id="sg" x1="0" y1="0" x2="1" y2="1">
        <stop offset="0%" stop-color="#2E5C8A"/><stop offset="100%" stop-color="#1B3A5C"/>
      </linearGradient></defs>
      <path d="M36 2 L68 12 L68 42 C68 60 54 72 36 80 C18 72 4 60 4 42 L4 12 Z" fill="url(#sg)" stroke="#16304A" stroke-width="2"/>
      <path d="M36 8 L62 16 L62 42 C62 56 51 66 36 73 C21 66 10 56 10 42 L10 16 Z" fill="none" stroke="#7FA8CC" stroke-width="1.5" opacity="0.6"/>
      <path d="M22 40 L32 50 L50 30" fill="none" stroke="#FFFFFF" stroke-width="6" stroke-linecap="round" stroke-linejoin="round"/>
    </svg>
    <div class="brand">
      <h1 class="title">АНТИРИСК</h1>
      <p class="subtitle"><span class="sub1">ПРОВЕРКА КОНТРАГЕНТА</span><br /><span class="sub2">ФИЗИЧЕСКОЕ ЛИЦО</span></p>
    </div>
  </div>
</header>
<div class="wrap">{{BODY}}</div>
<footer class="site-foot">
  <a class="legal-link" href="/about">Сведения о продукте</a>
  <a class="legal-link" href="/legal">Правовая информация</a>
  <span class="site-ver">{{VERSION}}</span>
</footer>
<script>{{SCRIPT}}</script>
</body></html>
'@
    return $shell.Replace('{{TITLE}}', $t).Replace('{{CSS}}', $css).Replace('{{BODY}}', $BodyHtml).Replace('{{SCRIPT}}', $ExtraScript).Replace('{{VERSION}}', $ScriptVersion)
}

# ---------------------------------------------------------------- форма ввода

function Get-FormPage {
    param([string]$ErrorMessage = '', [hashtable]$Values = @{})

    $err = ''
    if (-not [string]::IsNullOrEmpty($ErrorMessage)) {
        $err = '<div class="alert err">' + (ConvertTo-HtmlText $ErrorMessage) + '</div>'
    }

    $vFio   = ConvertTo-HtmlText ([string]$Values['fio'])
    $vBirth = ConvertTo-HtmlText ([string]$Values['birth'])
    $vInn   = ConvertTo-HtmlText ([string]$Values['inn'])
    $mode = [string]$Values['mode']
    if ([string]::IsNullOrEmpty($mode)) { $mode = 'fio' }

    $mFio = ''; $mBirth = ''; $mInn = ''
    switch ($mode) {
        'inn'   { $mInn = ' active' }
        'birth' { $mBirth = ' active' }
        default { $mFio = ' active' }
    }

    $body = @'
{{ERR}}
<section class="search-block">
  <div class="section-head">
    <h2 class="section-title">Кого проверяем</h2>
    <button type="button" class="update-btn hist-top-btn" id="historyBtn">ИСТОРИЯ ПОИСКА</button>
  </div>
  <p class="section-hint">Выберите режим — поля переключатся сами. Чем больше данных, тем точнее проверка.</p>

  <div class="tabs" id="tabs">
    <button type="button" class="tab{{M_FIO}}" data-mode="fio">Только ФИО</button>
    <button type="button" class="tab recommended{{M_BIRTH}}" data-mode="birth">ФИО + дата рождения</button>
    <button type="button" class="tab{{M_INN}}" data-mode="inn">По ИНН</button>
  </div>

  <form id="f" class="search-form" method="post" action="/check">
    <input type="hidden" name="mode" id="modeField" value="{{MODE}}">

    <div id="blockFio">
      <input type="text" name="fio" id="fio" class="input" autocomplete="off" placeholder="Иванов Иван Иванович" value="{{V_FIO}}">
      <div id="blockBirth">
        <input type="text" name="birth" id="birth" class="input" autocomplete="off" placeholder="дд.мм.гггг" value="{{V_BIRTH}}">
      </div>
    </div>

    <div id="blockInn">
      <input type="text" name="inn" id="inn" class="input" inputmode="numeric" autocomplete="off" placeholder="10 или 12 цифр" maxlength="12" value="{{V_INN}}">
      <p class="field-hint" id="innHint">С ИНН дополнительно проверяется банкротство. Для ИП по ИНН можно определить ФИО. ИНН — необязательно.</p>
    </div>

    <button type="submit" class="btn-primary" id="go">Проверить</button>
    <span class="pill" id="wait" style="display:none;color:var(--brand-accent);background:#EAF3F9;text-align:center">Идёт проверка, это может занять до минуты…</span>

    <div class="disclaimer">
      <p>Данные никуда не отправляются: сервер работает только на этом компьютере.</p>
      <p>Часть реестров закрыта капчей — по ним форма покажет отдельные блоки «требуется ручная проверка» со ссылками.</p>
    </div>

    <div class="bottom-bar">
      <div class="update-float-left">
        <span class="update-msg" id="updateMsg"></span>
        <span class="update-confirm" id="updateConfirm" style="display:none">
          <button type="button" class="update-btn up-yes" id="updateGo">Скачать сейчас</button>
          <button type="button" class="update-btn" id="updateLater">Позже</button>
        </span>
        <button type="button" class="update-btn" id="updateBtn">ПРОВЕРКА ОБНОВЛЕНИЙ</button>
      </div>
      <button type="button" class="update-btn shutdown-btn" id="shutdownBtn">ЗАВЕРШИТЬ РАБОТУ</button>
    </div>
  </form>
</section>
'@

    $body = $body.Replace('{{ERR}}', $err)
    $body = $body.Replace('{{M_FIO}}', $mFio).Replace('{{M_BIRTH}}', $mBirth).Replace('{{M_INN}}', $mInn)
    $body = $body.Replace('{{MODE}}', $mode)
    $body = $body.Replace('{{V_FIO}}', $vFio).Replace('{{V_BIRTH}}', $vBirth).Replace('{{V_INN}}', $vInn)

    $js = @'
(function(){
  var tabs=document.querySelectorAll('.tab');
  var modeField=document.getElementById('modeField');
  var bFio=document.getElementById('blockFio'), bBirth=document.getElementById('blockBirth'), bInn=document.getElementById('blockInn');
  var innHint=document.getElementById('innHint');
  function markOn(m){
    for(var i=0;i<tabs.length;i++){
      if(tabs[i].getAttribute('data-mode')===m){ tabs[i].className=tabs[i].className.replace(/\s*active/,'')+' active'; }
      else { tabs[i].className=tabs[i].className.replace(/\s*active/,''); }
    }
  }
  function apply(m){
    modeField.value=m;
    bFio.style.display=(m==='inn')?'none':'';
    bBirth.style.display=(m==='birth')?'':'none';
    bInn.style.display='';
    if(m==='inn'){
      innHint.textContent='По ИНН попробуем определить ФИО через ЕГРИП. Работает для ИП; для обычного физлица ФНС ФИО не публикует. ИНН — обязательное поле.';
    } else {
      innHint.textContent='С ИНН дополнительно проверяется банкротство. Для ИП по ИНН можно определить ФИО. ИНН — необязательно.';
    }
    markOn(m);
  }
  for(var i=0;i<tabs.length;i++){
    tabs[i].addEventListener('click', function(){ apply(this.getAttribute('data-mode')); });
  }
  apply(modeField.value||'fio');

  document.getElementById('f').addEventListener('submit',function(e){
    var m=modeField.value, err='';
    var inn=(document.getElementById('inn').value||'').replace(/\s+/g,'');
    var fio=(document.getElementById('fio').value||'').trim();
    var birth=(document.getElementById('birth').value||'').trim();
    if(m==='inn'){
      if(inn===''){err='Введите ИНН.';}
      else if(!/^\d{10}$|^\d{12}$/.test(inn)){err='ИНН бывает из 10 или 12 цифр.';}
    }else{
      if(inn!=='' && !/^\d{10}$|^\d{12}$/.test(inn)){err='ИНН бывает из 10 или 12 цифр. Проверьте или очистите поле.';}
      if(fio===''){err='Введите ФИО.';}
      else if(fio.split(/\s+/).length<2){err='Укажите хотя бы фамилию и имя.';}
      if(err===''&&m==='birth'&&!/^\d{2}\.\d{2}\.\d{4}$/.test(birth)){err='Дата рождения в формате дд.мм.гггг.';}
    }
    if(err!==''){e.preventDefault();alert(err);return;}
    document.getElementById('go').disabled=true;
    document.getElementById('wait').style.display='';
  });

  // Автоформат даты рождения: вводятся только цифры, точки подставляются сами (дд.мм.гггг)
  var birthInput=document.getElementById('birth');
  if(birthInput){
    birthInput.addEventListener('input',function(){
      var d=(birthInput.value||'').replace(/\D/g,'').slice(0,8);
      var out=d;
      if(d.length>4) out=d.slice(0,2)+'.'+d.slice(2,4)+'.'+d.slice(4);
      else if(d.length>2) out=d.slice(0,2)+'.'+d.slice(2);
      if(birthInput.value!==out) birthInput.value=out;
    });
  }

  // Кнопка «ПРОВЕРКА ОБНОВЛЕНИЙ»: сначала только проверяем, затем спрашиваем — скачивать ли
  var updateBtn=document.getElementById('updateBtn');
  var updateMsg=document.getElementById('updateMsg');
  var updateConfirm=document.getElementById('updateConfirm');
  var updateGo=document.getElementById('updateGo');
  var updateLater=document.getElementById('updateLater');
  var pendingVersion=null;
  function applyUpdate(){
    updateConfirm.style.display='none';
    updateBtn.disabled=true;
    updateMsg.className='update-msg warn';
    updateMsg.textContent='Доступна версия '+pendingVersion+'. Скачиваю…';
    fetch('/update-apply',{method:'POST'}).then(function(r){return r.json();}).then(function(a){
      if(a.ok){
        updateMsg.className='update-msg ok';
        updateMsg.textContent='Обновлено до '+pendingVersion+'. Перезапускаю…';
        setTimeout(function(){ location.href='/health'; }, 2500);
      } else {
        updateMsg.className='update-msg err';
        updateMsg.textContent=a.error||'Ошибка обновления.';
        updateBtn.disabled=false;
      }
    }).catch(function(){
      updateMsg.className='update-msg err';
      updateMsg.textContent='Сеть недоступна при скачивании обновления.';
      updateBtn.disabled=false;
    });
  }
  if(updateBtn){
    updateBtn.addEventListener('click',function(){
      updateBtn.disabled=true;
      updateConfirm.style.display='none';
      updateMsg.className='update-msg';
      updateMsg.textContent='Проверяю обновления…';
      fetch('/update-check',{method:'POST'}).then(function(r){return r.json();}).then(function(j){
        if(j.ok && j.available){
          pendingVersion=j.version;
          updateMsg.className='update-msg warn';
          updateMsg.textContent='Доступна версия '+j.version+'. Скачать сейчас?';
          updateConfirm.style.display='flex';
          updateBtn.disabled=false;
        } else {
          updateMsg.className='update-msg ok';
          updateMsg.textContent=j.ok ? 'Версия актуальна ('+j.current+').' : (j.error||'Не удалось проверить.');
          if(!j.ok){ updateMsg.className='update-msg err'; }
          updateBtn.disabled=false;
        }
      }).catch(function(){
        updateMsg.className='update-msg err';
        updateMsg.textContent='Сеть недоступна или сервер недоступен.';
        updateBtn.disabled=false;
      });
    });
    if(updateGo){ updateGo.addEventListener('click',applyUpdate); }
    if(updateLater){
      updateLater.addEventListener('click',function(){
        updateConfirm.style.display='none';
        updateMsg.className='update-msg warn';
        updateMsg.textContent='Новая версия '+pendingVersion+' доступна. Нажмите «ПРОВЕРКА ОБНОВЛЕНИЙ», чтобы установить её позже.';
      });
    }
  }

  var shutdownBtn=document.getElementById('shutdownBtn');
  if(shutdownBtn){
    shutdownBtn.addEventListener('click',function(){
      if(!confirm('Завершить работу программы?')){return;}
      shutdownBtn.disabled=true;
      shutdownBtn.textContent='Завершаю…';
      // Отправляем как обычный POST-переход: сервер ответит «прощальной страницей»
      // и заменит текущую вкладку, где можно нажать «Закрыть вкладку».
      var f=document.createElement('form');
      f.method='POST'; f.action='/shutdown'; f.style.display='none';
      document.body.appendChild(f); f.submit();
    });
  }

  var historyBtn=document.getElementById('historyBtn');
  if(historyBtn){
    historyBtn.addEventListener('click',function(){
      location.href='/history';
    });
  }
})();
'@

    return Get-PageShell -Title 'Проверка контрагента' -BodyHtml $body -ExtraScript $js
}

# ---------------------------------------------------------------- правовая информация

function Get-LegalPage {
    $body = @'
<section class="search-block legal-page">
  <h2 class="section-title">Правовая информация</h2>
  <div class="legal-txt">
    <p>Исключительное право на программу «АНТИРИСК» принадлежит Рождественскому Владимиру Анатольевичу.</p>
    <p>Уведомление относится к программе «АНТИРИСК», её собственному исходному коду и документации.</p>
    <p>Без письменного разрешения правообладателя не допускаются копирование, изменение, распространение программы, передача её копий третьим лицам и развёртывание самостоятельных экземпляров, за исключением случаев, предусмотренных законом.</p>
    <p>Обычная работа через предоставленный веб-интерфейс, включая необходимую для неё загрузку файлов браузером, а также сохранение и использование сформированных отчётов разрешены в пределах предоставленного доступа. Доступ к сервису не означает передачу исключительного права на программу.</p>
    <p>Отдельное соглашение с правообладателем может разрешать дополнительные способы использования. Права, предоставленные законом и не допускающие ограничения договором, сохраняются.</p>
    <p>Сторонние библиотеки, шрифты, модели и другие компоненты сохраняют собственные лицензии и указания правообладателей. Настоящее уведомление их не изменяет и не устанавливает исключительных прав на сведения ФССП и данные пользователей.</p>
    <p>Проверки и использование полученных сведений допускаются только при наличии законных оснований.</p>
  </div>
  <p class="legal-back"><a class="btn ghost small" href="/">На главную</a></p>
</section>
'@
    return Get-PageShell -Title 'Правовая информация' -BodyHtml $body
}

# ---------------------------------------------------------------- сведения о продукте

function Get-AboutPage {
    param([string]$Message = '')
    $body = @'
<section class="search-block legal-page">
  <h2 class="section-title">Сведения о продукте</h2>
  <div class="about-ver">АНТИРИСК &nbsp;·&nbsp; ПРОВЕРКА КОНТРАГЕНТА</div>
  <div class="about-ver-sub">Версия {{VERSION}}</div>
  <div class="legal-txt">
    <p>Программа «АНТИРИСК» проверяет контрагента — физическое лицо по публичным российским реестрам:
    Росфинмониторинг, иностранные агенты, ФССП (исполнительные производства), банкротство и другие источники.
    Итог проверки сводится в риск-оценку (низкий / средний / высокий) и отчёт.</p>
    <p>Всё выполняется локально на этом компьютере. Данные никуда не отправляются: сервер слушает только
    адрес 127.0.0.1, а часть закрытых капчей реестров показывается в форме для ручной проверки.</p>
    <p>Правообладатель — Рождественский Владимир Анатольевич. Условия использования см. в разделе
    <a href="/legal">«Правовая информация»</a>.</p>
  </div>

  <h3 class="about-h">Подключение ЕФРСБ (банкротство)</h3>
  <div class="legal-txt">
    <p>Проверка банкротства может идти по одному из двух путей. Если указан ключ
    <b>api-assist</b> — банкротство проверяется автоматически через платный шлюз
    (service.api-assist.com), без капчи и ключей ЕФРСБ. Без ключа — по обычному
    пути (официальный API ЕФРСБ → резерв → ссылка на ручную проверку).</p>
  </div>
  <form method="POST" action="/save-fedresurs-config" class="settings-form">
    <div class="s-row"><label>Ключ api-assist (опционально)</label>
      <input type="text" name="api_assist_key" value="{{API_ASSIST_KEY}}" placeholder="напр. 6c0487c8..."></div>
    <div class="s-row"><label>Логин ЕФРСБ (опционально)</label>
      <input type="text" name="login" value="{{LOGIN}}" autocomplete="off"></div>
    <div class="s-row"><label>Пароль ЕФРСБ</label>
      <input type="password" name="password" value="{{PASSWORD}}" autocomplete="off"></div>
    <div class="s-row-check"><label><input type="checkbox" name="use_demo" {{USE_DEMO}}> Демо-контур (тестовые данные)</label></div>
    {{MESSAGE}}
    <p class="legal-back">
      <button type="submit" class="btn small">Сохранить настройки</button>
    </p>
    <p class="foot">Ключ и пароль хранятся в файле fedresurs_config.json рядом с программой,
    доступ только у владельца. Пустые поля не меняют уже сохранённые значения.</p>
  </form>

  <h3 class="about-h">Поддержка</h3>
  <p class="legal-txt">Если возникла ошибка, скачайте диагностику и передайте файл разработчику.</p>
  <p class="legal-back">
    <a class="btn small" href="/diagnostic">Скачать диагностику &#8595;</a>
  </p>
  <p class="foot">Диагностика собирает сведения об окружении и открытых данных за последние 14 дней
  в пределах объёма журнала, без ФИО и содержимого отчётов.</p>

  <p class="legal-back"><a class="btn ghost small" href="/">На главную</a></p>
</section>
'@
    # Подставляем текущие значения настроек ЕФРСБ
    $loginV = ''; $passV = ''; $keyV = ''; $demo = ''
    if (Get-Command Read-FedresursConfig -ErrorAction SilentlyContinue) {
        $cfgNow = Read-FedresursConfig -Root $root
        if ($cfgNow -ne $null) {
            $loginV = [string]$cfgNow.Login
            $passV  = [string]$cfgNow.Password
            if ($cfgNow.PSObject.Properties.Name -contains 'ApiAssistKey') { $keyV = [string]$cfgNow.ApiAssistKey }
            if ($cfgNow.UseDemo) { $demo = 'checked' }
        }
    }
    $body = $body.Replace('{{VERSION}}', $ScriptVersion)
    $body = $body.Replace('{{LOGIN}}', (ConvertTo-HtmlText $loginV))
    $body = $body.Replace('{{PASSWORD}}', (ConvertTo-HtmlText $passV))
    $body = $body.Replace('{{API_ASSIST_KEY}}', (ConvertTo-HtmlText $keyV))
    $body = $body.Replace('{{USE_DEMO}}', $demo)
    $msgHtml = ''
    if (-not [string]::IsNullOrEmpty($Message)) {
        $msgClass = 's-ok'
        if ($Message -match '^ERR:') { $msgClass = 's-err'; $Message = $Message.Substring(5) }
        $msgHtml = '<div class="' + $msgClass + '">' + (ConvertTo-HtmlText $Message) + '</div>'
    }
    $body = $body.Replace('{{MESSAGE}}', $msgHtml)
    return Get-PageShell -Title 'Сведения о продукте' -BodyHtml $body
}

# ---------------------------------------------------------------- история поиска

function Get-HistoryPage {
    <# Список web-отчётов из out\ за последние 14 дней.
       Имя файла: АНТИРИСК_<ФИО или ИНН>_<yyyyMMdd-HHmmss>.html. #>
    $outDir = Join-Path $root 'out'
    $cutoff = (Get-Date).AddDays(-14)
    $rows = @()
    if (Test-Path -LiteralPath $outDir) {
        $files = Get-ChildItem -LiteralPath $outDir -Filter '*.html' -File -ErrorAction SilentlyContinue |
            Where-Object { $_.LastWriteTime -ge $cutoff } |
            Sort-Object LastWriteTime -Descending
        foreach ($f in $files) {
            $base = [System.IO.Path]::GetFileNameWithoutExtension($f.Name)
            # АНТИРИСК_<who>_<yyyyMMdd-HHmmss>
            $m = [regex]::Match($base, '^АНТИРИСК_(.*)_(\d{8}-\d{6})$')
            $who = $base; $stamp = ''
            if ($m.Success) { $who = $m.Groups[1].Value; $stamp = $m.Groups[2].Value }
            $disp = $stamp
            if ($disp -match '^(\d{4})(\d{2})(\d{2})-(\d{2})(\d{2})(\d{2})$') {
                $disp = '{0}.{1}.{2} {3}:{4}' -f $matches[3], $matches[2], $matches[1], $matches[4], $matches[5]
            }
            $rows += [pscustomobject]@{
                Fio   = $who
                Stamp = $disp
                Name  = [System.IO.Path]::GetFileName($f.Name)
                File  = [System.IO.Path]::GetFileName($f.Name)
            }
        }
    }

    $trHtml = ''
    if ($rows.Count -eq 0) {
        $trHtml = '<tr><td colspan="3" class="hist-empty">Отчётов за последние 14 дней нет.</td></tr>'
    } else {
        foreach ($row in $rows) {
            $fioE = ConvertTo-HtmlText $row.Fio
            $enc = [uri]::EscapeDataString($row.File)
            $trHtml += @'
<tr data-fio="__FIO__">
  <td class="hist-date">__STAMP__</td>
  <td class="hist-fio">__FIO__</td>
  <td class="hist-act"><a class="btn small" href="/report?file=__ENC__">Открыть</a></td>
</tr>
'@.Replace('__FIO__', $fioE).Replace('__STAMP__', (ConvertTo-HtmlText $row.Stamp)).Replace('__ENC__', $enc)
        }
    }

    $body = @'
<section class="search-block legal-page hist-page">
  <h2 class="section-title">История поиска</h2>
  <p class="section-hint">Проверки за последние 14 дней. Нажмите на строку или «Открыть», чтобы посмотреть отчёт.</p>

  <input type="text" id="histSearch" class="input hist-search" autocomplete="off" placeholder="Поиск по ФИО…">

  <table class="hist-table">
    <thead>
      <tr><th>Дата и время</th><th>ФИО / ИНН</th><th style="width:120px"></th></tr>
    </thead>
    <tbody>
__ROWS__
    </tbody>
  </table>

  <p class="legal-back"><a class="btn ghost small" href="/">На главную</a></p>
</section>
'@
    $body = $body.Replace('__ROWS__', $trHtml)

    $js = @'
(function(){
  var inp=document.getElementById('histSearch');
  if(!inp){return;}
  var rows=document.querySelectorAll('.hist-table tbody tr');
  inp.addEventListener('input',function(){
    var q=inp.value.trim().toLowerCase();
    for(var i=0;i<rows.length;i++){
      var fio=(rows[i].getAttribute('data-fio')||'').toLowerCase();
      rows[i].style.display=(q==='' || fio.indexOf(q)!==-1)?'':'none';
    }
  });
  // Клик по строке = открыть отчёт
  for(var i=0;i<rows.length;i++){
    rows[i].style.cursor='pointer';
    rows[i].addEventListener('click',function(e){
      var a=e.currentTarget.querySelector('a');
      if(a){ location.href=a.getAttribute('href'); }
    });
  }
})();
'@

    return Get-PageShell -Title 'История поиска' -BodyHtml $body -ExtraScript $js
}

# ---------------------------------------------------------------- страница результата

function Get-StatusPill {
    param([string]$Status, [bool]$Critical = $false)
    switch ($Status) {
        'found'     { if ($Critical) { return '<span class="pill bad">НАЙДЕНО (критично)</span>' } return '<span class="pill bad">НАЙДЕНО</span>' }
        'not_found' { return '<span class="pill ok">не найдено</span>' }
        'manual'    { return '<span class="pill warn">ручная проверка</span>' }
        'captcha'   { return '<span class="pill info">нужна капча</span>' }
        'error'     { return '<span class="pill mut">недоступен</span>' }
        default     { return '<span class="pill mut">' + (ConvertTo-HtmlText $Status) + '</span>' }
    }
}

function Get-ResultPage {
    param($Result, [string]$ReportUrl = '', [string]$RunId = '')

    $person = $Result.Person
    $risk = $Result.Risk
    $full = Get-FullName $person

    $badgeClass = 'high'
    if ($risk.Risk -eq 'НИЗКИЙ') { $badgeClass = 'low' }
    elseif ($risk.Risk -eq 'СРЕДНИЙ') { $badgeClass = 'mid' }

    $parts = New-Object System.Collections.ArrayList

    # --- панель результата (шапка проверки)
    $birthTxt = ''
    if ($person.ContainsKey('birth_date') -and -not [string]::IsNullOrEmpty($person['birth_date'])) {
        $birthTxt = ' &middot; ' + (ConvertTo-HtmlText $person['birth_date'])
    }
    $innTxt = ''
    if ($person.ContainsKey('inn') -and -not [string]::IsNullOrEmpty($person['inn'])) {
        $innTxt = ' &middot; ИНН <span class="mono">' + (ConvertTo-HtmlText $person['inn']) + '</span>'
    }
    $head = '<div class="res-panel"><div class="rp-top">' +
            '<div class="rp-title">Результат проверки</div>' +
            '<div class="rp-badge ' + $(if ($badgeClass -eq 'low') { 'b-low' } elseif ($badgeClass -eq 'mid') { 'b-mid' } else { 'b-high' }) + '">' + (ConvertTo-HtmlText $risk.Risk) + '</div></div>' +
            '<div class="rp-sub"><span class="rp-name">' + (ConvertTo-HtmlText $full) + '</span></div>' +
            '<div class="rp-meta">' +
            'Дата проверки: ' + $Result.Started.ToString('dd.MM.yyyy HH:mm') +
            ' &middot; Заняло: ' + $Result.ElapsedSec + ' с' +
            $innTxt + '</div></div>'
    [void]$parts.Add($head)

    # --- основная область: список проверок + справа панель результата и «Кого проверяли»
    $main = '<div class="card"><h2>Автоматические проверки</h2><div class="autocheck">'
    $auto = @($Result.Results | Where-Object { $_.Status -ne 'manual' })
    foreach ($r in $auto) {
        $state = 'ok'
        $icon = 'не найдено'
        if ($r.Status -eq 'found') {
            $state = 'bad'
            $icon = 'НАЙДЕНО'
        } elseif ($r.Status -eq 'error' -or $r.Status -eq 'captcha') {
            $state = 'warn'
            $icon = 'недоступно'
        } elseif ($r.Status -eq 'not_found') {
            $state = 'ok'
            $icon = 'не найдено'
        }
        $detailHtml = ConvertTo-HtmlText $r.Detail
        $detailHtml = $detailHtml.Replace("`r`n", '<br>').Replace("`n", '<br>')
        $acBody = '<div class="' + $state + '">' + $detailHtml + '</div>'
        # Дополнительная пометка Федресурса (проверка-подтверждение) для банкротства:
        # если Федресурс не пропустил автоматически - предлагаем перепроверить по ссылке.
        if ($r.Source -eq 'bankruptcy' -and $r.Extra -ne $null -and $r.Extra.ContainsKey('FedresursConfirm')) {
            $fc = $r.Extra['FedresursConfirm']
            # Показываем «перепроверить по ссылке», когда Федресурс не пропустил
            # автоматическую проверку (статус manual/заблокировано) или не подтвердил.
            $blocked = ($fc -eq $null -or -not $fc.Confirmed)
            if ($blocked) {
                $fLink = ''
                if ($fc -ne $null -and $fc.PSObject.Properties.Name -contains 'Link') { $fLink = [string]$fc.Link }
                if ([string]::IsNullOrEmpty($fLink)) { $fLink = $script:FedresursUrl }
                $acBody += '<div style="margin-top:8px;font-size:12px;color:#7A4B00">Федресурс автоматической проверке не поддался. При необходимости перепроверьте: <a href="' + (ConvertTo-HtmlText $fLink) + '" target="_blank" rel="noopener" style="color:#0F3460;text-decoration:underline">Федресурс (по ИНН)</a></div>'
            }
        }
        # Для ФССП-долгов, если есть разобранная таблица производств, добавляем
        # сворачиваемый блок «Подробно» ВНУТРИ строки.
        if ($r.Source -eq 'fssp_debts' -and $r.Extra -ne $null -and $r.Extra.ContainsKey('Table') -and $r.Extra['Table'] -ne $null) {
            $fsspTable = $r.Extra['Table']
            $rows = @($fsspTable.Items)
            if ($rows.Count -gt 0) {
                $acBody += '<details class="arb-details"><summary>Подробно</summary>'
                $acBody += '<thead><tr><th>№ ИП</th><th>Сумма</th><th>Основание окончания</th><th>Предмет исполнения</th></tr></thead><tbody>'
                foreach ($ip in $rows) {
                    $acBody += '<tr><td>' + (ConvertTo-HtmlText $ip.Number) + '</td>' +
                               '<td>' + (ConvertTo-HtmlText (Format-FsspMoney $ip.Sum)) + '</td>' +
                               '<td>' + (ConvertTo-HtmlText $ip.Ending) + '</td>' +
                               '<td>' + (ConvertTo-HtmlText $ip.Type) + '</td></tr>'
                }
                $acBody += '</tbody></table></div></details>'
            }
        }
        # Автопроверка арбитража: таблица дел под кнопкой «Подробно» + сводка
        if ($r.Source -eq 'arbitration' -and $r.Extra -ne $null -and $r.Extra.ContainsKey('Table') -and $r.Extra['Table'] -ne $null) {
            $arbTable = $r.Extra['Table']
            $arbRows = @($arbTable.Items)
            $arbSummary = ''
            if ($r.Extra.ContainsKey('Summary')) { $arbSummary = [string]$r.Extra['Summary'] }
            if ($arbRows.Count -gt 0) {
                $acBody += '<details class="arb-details"><summary>Подробно</summary>'
                $acBody += '<div class="dlist dtable">'
                if (-not [string]::IsNullOrEmpty($arbSummary)) { $acBody += '<div style="font-size:12px;margin-bottom:6px">' + (ConvertTo-HtmlText $arbSummary) + '</div>' }
                $acBody += '<table class="dt"><thead><tr><th>№ дела</th><th>Суд</th><th>Тип</th><th>Роль</th><th>Дата</th><th>Сумма иска</th><th>Статус</th></tr></thead><tbody>'
                foreach ($ar in $arbRows) {
                    $arbSumTxt = ''
                    if ($ar -ne $null -and $ar.PSObject.Properties.Name -contains 'Sum' -and [double]$ar.Sum -gt 0) {
                        try { $arbSumTxt = ([double]$ar.Sum).ToString('N0', [Globalization.CultureInfo]::GetCultureInfo('ru-RU')) + ' ₽' } catch { $arbSumTxt = [string]$ar.Sum }
                    }
                    if ([string]::IsNullOrEmpty($arbSumTxt)) { $arbSumTxt = '—' }
                    $arbStatusTxt = ''
                    if ($ar -ne $null -and $ar.PSObject.Properties.Name -contains 'Status') { $arbStatusTxt = [string]$ar.Status }
                    if ([string]::IsNullOrEmpty($arbStatusTxt)) { $arbStatusTxt = '—' }
                    $acBody += '<tr><td>' + (ConvertTo-HtmlText $ar.Number) + '</td>' +
                               '<td>' + (ConvertTo-HtmlText $ar.Court) + '</td>' +
                               '<td>' + (ConvertTo-HtmlText $ar.Type) + '</td>' +
                               '<td>' + (ConvertTo-HtmlText $ar.Role) + '</td>' +
                               '<td>' + (ConvertTo-HtmlText $ar.Start) + '</td>' +
                               '<td>' + (ConvertTo-HtmlText $arbSumTxt) + '</td>' +
                               '<td>' + (ConvertTo-HtmlText $arbStatusTxt) + '</td></tr>'
                }
                $acBody += '</tbody></table></div></details>'
            }
        }
        $main += '<div class="ac-row"><div class="ac-name">' + (ConvertTo-HtmlText (Get-SourceLabel $r.Source)) + '</div><div class="ac-body">' + $acBody + '</div></div>'
    }
    $main += '</div></div>'

    # --- правая колонка: «Кого проверяли» + плашка риска
    $side = '<div class="res-side">'
    $ved = ''
    if ($risk.Reasons.Count -gt 0) {
        $ved = '<div class="risk-verdict' + $(if ($risk.Risk -ne 'НИЗКИЙ') { ' warn' } else { '' }) + '"><b>Почему такой уровень:</b><ul>'
        foreach ($r in $risk.Reasons) { $ved += '<li>' + (ConvertTo-HtmlText $r) + '</li>' }
        $ved += '</ul></div>'
    } else {
        $ved = '<div class="risk-verdict"><b>По выбранным критериям признаки риска не выявлены.</b></div>'
    }
    $side += '<div class="card"><h2>Кого проверяли</h2><div class="person">'
    if (-not [string]::IsNullOrEmpty($full)) {
        $fioMark = ''
        if ($Result.FioAuto) {
            $fioMark = ' <span class="pill warn">определено по ИНН</span>'
        }
        $side += '<div class="k">ФИО</div><div><b>' + (ConvertTo-HtmlText $full) + '</b>' + $fioMark + '</div>'
    }
    if ($person.ContainsKey('birth_date') -and -not [string]::IsNullOrEmpty($person['birth_date'])) {
        $side += '<div class="k">Дата рождения</div><div>' + (ConvertTo-HtmlText $person['birth_date']) + '</div>'
    }
    if ($person.ContainsKey('inn') -and -not [string]::IsNullOrEmpty($person['inn'])) {
        $side += '<div class="k">ИНН</div><div class="mono">' + (ConvertTo-HtmlText $person['inn']) + '</div>'
    }
    $side += '<div class="k">Дата проверки</div><div>' + $Result.Started.ToString('dd.MM.yyyy HH:mm') + '</div>'
    $side += '<div class="k">Заняло</div><div>' + $Result.ElapsedSec + ' с</div>'
    $side += '</div></div>'

    # ФИО не определилось - показываем причину в правой колонке
    if ([string]::IsNullOrEmpty($full) -and $Result.Resolved -ne $null) {
        $rs = $Result.Resolved
        $why = [string]$rs.Detail
        if ([string]::IsNullOrEmpty($why)) { $why = 'причина не указана' }
        $side += '<div class="alert warn" style="margin-top:16px">'
        $side += '<b>ФИО по ИНН определить не удалось</b><br>'
        $side += '<span style="font-size:14px">' + (ConvertTo-HtmlText $why) + '</span><br>'
        $side += '<span style="font-size:13px">Источники, которым нужно ФИО, остались непроверенными. '
        $side += 'Проверить вручную: <a href="https://egrul.nalog.ru/index.html" target="_blank" rel="noopener">egrul.nalog.ru</a></span>'
        $side += '</div>'
    }
    $side += '<div class="risk-hero ' + $badgeClass + '" style="margin-top:16px">Риск: ' + (ConvertTo-HtmlText $risk.Risk) + '</div>' +
             '<div class="risk-meta">Баллы: ' + $risk.Score + ' из порога ' + $risk.Threshold +
             ' &middot; проверено автоматически: ' + $risk.CheckedCount +
             ' &middot; вручную: ' + $risk.ManualCount + '</div>' +
             $ved
    $side += '</div>'

    $layout = '<div class="res-layout"><div class="res-main">' + $main

    # --- реквизиты (идут сразу после «Автоматические проверки» в левой колонке)
    if ($Result.Requisites -ne $null -and $Result.Requisites.Checks.Count -gt 0) {
        $q = '<div class="card" style="margin-top:16px"><h2>Проверка реквизитов</h2><table>' +
             '<tr><th style="width:34%">Что проверяли</th><th style="width:18%">Результат</th><th>Детали</th></tr>'
        foreach ($c in $Result.Requisites.Checks) {
            $cls = 'ok'
            if ($c.Status -eq 'warn') { $cls = 'bad' } elseif ($c.Status -eq 'info') { $cls = 'info' }
            $q += '<tr><td>' + (ConvertTo-HtmlText $c.Title) + '</td>'
            $q += '<td><span class="pill ' + $cls + '">' + (ConvertTo-HtmlText $c.Status) + '</span></td>'
            $q += '<td>' + (ConvertTo-HtmlText $c.Detail) + '</td></tr>'
        }
        $q += '</table></div>'
        $layout += $q
    }

    $layout += '</div>' + $side + '</div>'
    [void]$parts.Add($layout)

    # --- ALARM
    if ($Result.Requisites -ne $null -and $Result.Requisites.HasAlarm) {
        $al = '<div class="card"><div class="alert err" style="margin-bottom:0"><b>Проблемы с реквизитами</b><ul style="margin:8px 0 0;padding-left:20px">'
        foreach ($w in $Result.Requisites.WarnChecks) { $al += '<li>' + (ConvertTo-HtmlText $w) + '</li>' }
        $al += '</ul><div style="margin-top:8px;font-size:13px">По некорректным реквизитам результат может быть недостоверен. Риск поднят до ВЫСОКОГО.</div></div></div>'
        [void]$parts.Add($al)
    }

    # --- капчи (плавающая панель внизу, повторно открывается после перезагрузки)
    $captchas = @($Result.Results | Where-Object { $_.Status -eq 'captcha' })
    if ($captchas.Count -gt 0) {
        $cap = '<div class="capdock" id="capdock">' +
               '<div class="capdock-head"><span class="capdock-title">Нужно ввести капчу</span>' +
               '<button type="button" class="capdock-toggle" title="Свернуть / развернуть">&ndash;</button></div>' +
               '<div class="capdock-body">' +
               '<p class="hint">ФССП просит подтвердить, что запрос делает человек. Введите код с картинки — проверка продолжится.</p>'
        foreach ($c in $captchas) {
            $cid = ''; $img = ''
            if ($c.Extra -ne $null -and $c.Extra.ContainsKey('CaptchaId')) { $cid = [string]$c.Extra['CaptchaId'] }
            if ($c.Extra -ne $null -and $c.Extra.ContainsKey('ImageB64')) { $img = [string]$c.Extra['ImageB64'] }
            $cap += '<div class="captcha" data-cid="' + (ConvertTo-HtmlText $cid) + '" data-run-id="' + (ConvertTo-HtmlText $RunId) + '">'
            $cap += '<div style="font-weight:600;margin-bottom:10px">' + (ConvertTo-HtmlText (Get-SourceLabel $c.Source)) + '</div>'
            if (-not [string]::IsNullOrEmpty($img)) {
                $cap += '<img src="data:image/png;base64,' + $img + '" alt="капча">'
            }
            $cap += '<div class="in"><input type="text" class="cap-in" placeholder="Код с картинки" maxlength="10">'
            $cap += '<button type="button" class="btn small cap-go">Проверить</button></div>'
            $cap += '<div class="msg"></div></div>'
        }
        $cap += '</div></div>'
        [void]$parts.Add($cap)
    }

    # --- ручные блоки
    $manual = @($Result.Results | Where-Object { $_.Status -eq 'manual' })
    if ($manual.Count -gt 0) {
        $m = '<div class="card"><h2>Требуется ручная проверка</h2>' +
             '<p class="hint">Эти источники закрыты капчей или защитой от роботов. Откройте ссылку, вставьте данные и проверьте результат. Категория риска определяется пользователем самостоятельно после проверки.</p>'
        foreach ($x in $manual) {
            $title = Get-SourceLabel $x.Source
            $steps = ''; $note = ''
            if ($x.Extra -ne $null) {
                if ($x.Extra.ContainsKey('Title')) { $title = [string]$x.Extra['Title'] }
                if ($x.Extra.ContainsKey('Steps')) { $steps = [string]$x.Extra['Steps'] }
                if ($x.Extra.ContainsKey('Note')) { $note = [string]$x.Extra['Note'] }
            }
            $m += '<div class="manual"><div class="h"><span class="name">' + (ConvertTo-HtmlText $title) + '</span>' +
                  '<span class="pill warn">требуется ручная проверка</span></div>'
            if (-not [string]::IsNullOrEmpty($x.Detail) -and $x.Detail -ne 'Требуется ручная проверка') {
                $m += '<div class="row" style="color:#7A4B00">' + (ConvertTo-HtmlText $x.Detail) + '</div>'
            }
            if (-not [string]::IsNullOrEmpty($steps)) {
                $m += '<div class="row"><span class="lbl">Как проверить:</span> ' + (ConvertTo-HtmlText $steps) + '</div>'
            }
            if (-not [string]::IsNullOrEmpty($x.Query)) {
                $m += '<div class="row"><span class="lbl">Что вставить:</span><br><span class="query">' + (ConvertTo-HtmlText $x.Query) + '</span></div>'
            }
            if (-not [string]::IsNullOrEmpty($note)) {
                $m += '<div class="row"><span class="lbl">На что смотреть:</span> ' + (ConvertTo-HtmlText $note) + '</div>'
            }
            # Основная ссылка
            if (-not [string]::IsNullOrEmpty($x.Link)) {
                $m += '<div style="margin-top:12px"><a class="btn small" href="' + (ConvertTo-HtmlText $x.Link) + '" target="_blank" rel="noopener">Открыть источник</a></div>'
                $m += '<span class="url">' + (ConvertTo-HtmlText $x.Link) + '</span>'
            }

            # Альтернативная ссылка (есть у судов общей юрисдикции)
            $altUrl = ''
            $altTitle = ''
            if ($x.Extra -ne $null -and $x.Extra.ContainsKey('Url2')) { $altUrl = [string]$x.Extra['Url2'] }
            if ($x.Extra -ne $null -and $x.Extra.ContainsKey('Url2Title')) { $altTitle = [string]$x.Extra['Url2Title'] }
            if (-not [string]::IsNullOrEmpty($altUrl)) {
                if ([string]::IsNullOrEmpty($altTitle)) { $altTitle = 'Альтернативный источник' }
                $m += '<div style="margin-top:10px"><a class="btn small ghost" style="background:#FFF3E0;color:#7A4B00;border:1.5px solid var(--warn)" href="' + (ConvertTo-HtmlText $altUrl) + '" target="_blank" rel="noopener">' + (ConvertTo-HtmlText $altTitle) + '</a></div>'
                $m += '<span class="url">' + (ConvertTo-HtmlText $altUrl) + '</span>'
            }
            $m += '</div>'
        }
        $m += '</div>'
        [void]$parts.Add($m)
    }

    # --- действия
    # Кнопки: «Скачать отчёт» (PDF) и «Новая проверка».
    # «Открыть полный отчёт» убрана: карта рисков уже показана на этой странице,
    # открывать её ещё раз в новой вкладке - двойная работа.
    $acts = '<div class="actions">'
    if (-not [string]::IsNullOrEmpty($RunId)) {
        $acts += '<a class="btn" href="/report?id=' + (ConvertTo-HtmlText $RunId) + '&download=1">Скачать отчёт</a>'
    }
    $acts += '<a class="btn ghost" href="/">Новая проверка</a></div>'
    [void]$parts.Add($acts)

    # отступ внизу, чтобы плавающая панель капч не перекрывала кнопки
    if (@($Result.Results | Where-Object { $_.Status -eq 'captcha' }).Count -gt 0) {
        [void]$parts.Add('<div class="capdock-spacer"></div>')
    }

    $js = @'
(function(){
  // Плавающая панель капч: всегда открыта при загрузке страницы с капчей,
  // сворачивается кнопкой в заголовке, чтобы посмотреть отчёт.
  var dock = document.getElementById('capdock');
  if (dock) {
    dock.classList.add('open');
    var tg = dock.querySelector('.capdock-toggle');
    if (tg) {
      tg.addEventListener('click', function(){
        dock.classList.toggle('min');
        dock.classList.toggle('open');
      });
    }
  }
  document.querySelectorAll('.captcha').forEach(function(box){
    var cid = box.getAttribute('data-cid');
    var rid = box.getAttribute('data-run-id') || '';
    var inp = box.querySelector('.cap-in');
    var btn = box.querySelector('.cap-go');
    var msg = box.querySelector('.msg');
    btn.addEventListener('click', function(){
      var code = (inp.value||'').trim();
      if(!code){ msg.textContent='Введите код с картинки'; msg.style.color='#C62828'; return; }
      btn.disabled = true; msg.textContent='Проверяю…'; msg.style.color='#6B7684';
      fetch('/captcha', {
        method:'POST',
        headers:{'Content-Type':'application/json'},
        body: JSON.stringify({captcha_id: cid, code: code, run_id: rid})
      }).then(function(r){ return r.json(); }).then(function(d){
        if(d.ok){
          msg.textContent = d.message || 'Код принят, обновляю результаты…';
          msg.style.color = '#1E8E4E';
          // Переходим на страницу результата: остальные капчи отрисуются заново
          setTimeout(function(){ location.href = d.redirect || '/'; }, 900);
        } else {
          msg.textContent = d.error || 'Не удалось принять код';
          msg.style.color = '#C62828';
          btn.disabled = false;
          if (d.image_b64) {
            var im = box.querySelector('img');
            if (im) { im.src = 'data:image/png;base64,' + d.image_b64; }
          }
          inp.value = '';
        }
      }).catch(function(e){
        msg.textContent = 'Ошибка связи с сервером';
        msg.style.color = '#C62828';
        btn.disabled = false;
      });
    });
    inp.addEventListener('keydown', function(e){ if(e.key==='Enter'){ btn.click(); } });
  });
})();
'@

    return Get-PageShell -Title 'Результат проверки' -BodyHtml ([string]::Join("`n", $parts.ToArray())) -ExtraScript $js
}

# ---------------------------------------------------------------- HTTP

function Get-BytesIndex {
    param([byte[]]$Haystack, [byte[]]$Needle)
    $limit = $Haystack.Length - $Needle.Length
    for ($i = 0; $i -le $limit; $i++) {
        $ok = $true
        for ($j = 0; $j -lt $Needle.Length; $j++) {
            if ($Haystack[$i + $j] -ne $Needle[$j]) { $ok = $false; break }
        }
        if ($ok) { return $i }
    }
    return -1
}

function Read-HttpRequest {
    param([System.IO.Stream]$Stream)
    $buffer = New-Object byte[] 16384
    $headerEndMark = [byte[]](13, 10, 13, 10)
    $ms = New-Object System.IO.MemoryStream
    $headerEnd = -1
    try { $Stream.ReadTimeout = 30000 } catch { }

    while ($headerEnd -lt 0) {
        $n = $Stream.Read($buffer, 0, $buffer.Length)
        if ($n -le 0) { break }
        $ms.Write($buffer, 0, $n)
        $headerEnd = Get-BytesIndex -Haystack $ms.ToArray() -Needle $headerEndMark
        if ($ms.Length -gt (4 * 1024 * 1024)) { break }
    }

    $all = $ms.ToArray()
    if ($headerEnd -lt 0) { return $null }

    $headerText = [System.Text.Encoding]::ASCII.GetString($all, 0, $headerEnd)
    $lines = $headerText -split "`r`n"
    $requestLine = ''
    if ($lines.Length -gt 0) { $requestLine = $lines[0] }

    $headers = @{}
    for ($i = 1; $i -lt $lines.Length; $i++) {
        $ln = $lines[$i]
        if ([string]::IsNullOrWhiteSpace($ln)) { continue }
        $idx = $ln.IndexOf(':')
        if ($idx -gt 0) {
            $headers[$ln.Substring(0, $idx).Trim().ToLower()] = $ln.Substring($idx + 1).Trim()
        }
    }

    $contentLength = 0
    if ($headers.ContainsKey('content-length')) {
        $parsed = 0
        if ([int]::TryParse([string]$headers['content-length'], [ref]$parsed)) { $contentLength = $parsed }
    }

    $bodyStart = $headerEnd + 4
    $already = [Math]::Max(0, $all.Length - $bodyStart)
    $bodyMs = New-Object System.IO.MemoryStream
    if ($already -gt 0) { $bodyMs.Write($all, $bodyStart, $already) }
    while ($bodyMs.Length -lt $contentLength) {
        $need = [int]([Math]::Min($buffer.Length, $contentLength - $bodyMs.Length))
        if ($need -le 0) { break }
        $n = $Stream.Read($buffer, 0, $need)
        if ($n -le 0) { break }
        $bodyMs.Write($buffer, 0, $n)
    }

    return @{
        RequestLine = $requestLine
        Headers     = $headers
        Body        = [System.Text.Encoding]::UTF8.GetString($bodyMs.ToArray())
    }
}

function Send-HttpResponse {
    param(
        [System.IO.Stream]$Stream,
        [int]$Status = 200,
        [string]$StatusText = 'OK',
        [string]$ContentType = 'text/html',
        [byte[]]$Body = $null,
        [hashtable]$ExtraHeaders = @{}
    )
    if ($null -eq $Body) { $Body = New-Object byte[] 0 }
    $head = "HTTP/1.1 $Status $StatusText`r`n" +
            "Content-Type: $ContentType; charset=utf-8`r`n" +
            "Content-Length: $($Body.Length)`r`n" +
            "Cache-Control: no-store, must-revalidate`r`n" +
            "X-Content-Type-Options: nosniff`r`n"
    foreach ($k in $ExtraHeaders.Keys) { $head += ($k + ': ' + $ExtraHeaders[$k] + "`r`n") }
    $head += "Connection: close`r`n`r`n"
    $headBytes = [System.Text.Encoding]::ASCII.GetBytes($head)
    $Stream.Write($headBytes, 0, $headBytes.Length)
    if ($Body.Length -gt 0) { $Stream.Write($Body, 0, $Body.Length) }
    $Stream.Flush()
}

function Build-ContentDisposition {
    <# Собирает заголовок Content-Disposition для скачивания с правильным именем.
       Указываем и файл с русским именем через filename* (UTF-8), и ASCII-фолбэк
       filename= (латиницей без расширения), чтобы браузеры гарантированно взяли
       кириллическое имя, а не подставляли дефолтное "report.pdf". #>
    param([string]$FileName)
    if ([string]::IsNullOrWhiteSpace($FileName)) {
        return 'attachment; filename="report.pdf"; filename*=UTF-8''''report.pdf'
    }
    # Для filename= (ASCII) берём транслит/чистую латиницу + расширение;
    # кириллица идёт только через filename*.
    $ext = [System.IO.Path]::GetExtension($FileName)   # .pdf / .html
    $nameOnly = [System.IO.Path]::GetFileNameWithoutExtension($FileName)
    # Транслит имени: простой ASCII-фолбэк ANTIRISK_<без пробелов и кириллицы>_<хвост>
    $asciiName = 'ANTIRISK_report' + $ext
    # Юникод-имя: всё как есть (АНТИРИСК_ФИО_дата + расширение), URL-кодированное
    $utfName = [System.Uri]::EscapeDataString($FileName)
    return ('attachment; filename="{0}"; filename*=UTF-8''''{1}' -f $asciiName, $utfName)
}

function Send-Html {
    param([System.IO.Stream]$Stream, [string]$Html, [int]$Status = 200, [string]$StatusText = 'OK')
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Html)
    Send-HttpResponse -Stream $Stream -Status $Status -StatusText $StatusText -ContentType 'text/html' -Body $bytes
}

function Read-FormBody {
    param([string]$Body)
    $data = @{}
    if ([string]::IsNullOrEmpty($Body)) { return $data }
    foreach ($pair in ($Body -split '&')) {
        if ([string]::IsNullOrEmpty($pair)) { continue }
        $eq = $pair.IndexOf('=')
        if ($eq -lt 0) { $key = $pair; $val = '' } else { $key = $pair.Substring(0, $eq); $val = $pair.Substring($eq + 1) }
        $key = [System.Uri]::UnescapeDataString($key.Replace('+', ' '))
        $val = [System.Uri]::UnescapeDataString($val.Replace('+', ' '))
        $data[$key] = $val
    }
    return $data
}

function Test-FormInput {
    param([hashtable]$Form)
    $mode = [string]$Form['mode']
    $inn = ([string]$Form['inn']).Trim() -replace '\s', ''
    $fio = ([string]$Form['fio']).Trim()
    $birth = ([string]$Form['birth']).Trim()

    # ИНН, если заполнен, проверяем в любом режиме
    if ($inn -ne '') {
        if ($inn -notmatch '^\d+$') { return 'ИНН должен состоять только из цифр.' }
        if ($inn.Length -ne 10 -and $inn.Length -ne 12) {
            return 'ИНН бывает из 10 цифр (организация) или 12 (ИП, физлицо).'
        }
    }

    if ($mode -eq 'inn') {
        if ($inn -eq '') { return 'Введите ИНН.' }
    } else {
        if ($fio -eq '') { return 'Введите ФИО.' }
        if (($fio -split '\s+').Count -lt 2) { return 'Введите хотя бы фамилию и имя.' }
        if ($mode -eq 'birth' -and $birth -eq '' -and $inn -eq '') {
            return 'Введите дату рождения или ИНН.'
        }
    }
    return ''
}

function ConvertTo-PersonFromForm {
    param([hashtable]$Form)
    $mode = [string]$Form['mode']
    $fio = ([string]$Form['fio']).Trim()
    $parts = @()
    if (-not [string]::IsNullOrEmpty($fio)) { $parts = @($fio -split '\s+' | Where-Object { $_ -ne '' }) }

    $person = @{
        last_name   = $(if ($parts.Count -ge 1) { $parts[0] } else { '' })
        first_name  = $(if ($parts.Count -ge 2) { $parts[1] } else { '' })
        middle_name = $(if ($parts.Count -ge 3) { ($parts[2..($parts.Count - 1)] -join ' ') } else { '' })
        birth_date  = ''
        inn         = ''
        region_id   = ''
    }

    # ИНН берём всегда, если заполнен: он расширяет проверку в любом режиме
    $innValue = ([string]$Form['inn']).Trim() -replace '\s', ''
    if (-not [string]::IsNullOrEmpty($innValue)) { $person['inn'] = $innValue }

    # Дату рождения берём в любом режиме, кроме "только ИНН"
    if ($mode -ne 'inn') {
        $birth = ([string]$Form['birth']).Trim()
        if (-not [string]::IsNullOrEmpty($birth)) {
            $bd = ConvertTo-DateRu $birth
            if ([string]::IsNullOrEmpty($bd)) { $bd = $birth }
            $person['birth_date'] = $bd
        }
    }
    return $person
}

# ---------------------------------------------------------------- состояние

# Последний результат по id: нужен, чтобы после ввода капчи обновить страницу
# и чтобы отдать полный отчёт по ссылке.
$script:Runs = @{}
$script:ReportFiles = @{}

function Remove-OldRuns {
    <# Держит хранилища в памяти под контролем.
       Логика: ReportFiles - это подмножество Runs. Всё, чего нет в Runs,
       в ReportFiles держать незачем.

       Такой подход надёжнее поштучного удаления: не важно, в каком порядке
       вызывающие функции добавляют записи, лишнее всё равно уйдёт. #>
    param([int]$Keep = 20)

    # 1. Обрезаем Runs до лимита: удаляем самые старые по порядку добавления
    if ($script:Runs.Count -gt $Keep) {
        $keys = @($script:Runs.Keys)
        $excess = $script:Runs.Count - $Keep
        for ($i = 0; $i -lt $excess; $i++) {
            [void]$script:Runs.Remove($keys[$i])
        }
    }

    # 2. Чистим ReportFiles от того, чему больше нет пары в Runs
    #    (плюс страховка на случай, если RunId есть только в ReportFiles)
    foreach ($k in @($script:ReportFiles.Keys)) {
        if (-not $script:Runs.ContainsKey($k)) {
            [void]$script:ReportFiles.Remove($k)
        }
    }
}

function Save-RunState {
    <# Сохраняет состояние прогона: человека, реквизиты и изменяемый список результатов.
       Именно список, а не готовый результат: после ввода капчи один источник
       заменяется, и риск пересчитывается заново. #>
    param([string]$RunId, $Person, $Requisites, $Results, [string]$ReportPath = '')

    $script:Runs[$RunId] = @{
        Person     = $Person
        Requisites = $Requisites
        Results    = $Results
        Started    = (Get-Date)
        ReportPath = $ReportPath
    }

    Remove-OldRuns -Keep 20
}

function Recompute-RunState {
    <# Пересобирает результат из сохранённого состояния: пересчитывает риск
       и сводку. Нужно после того, как капча решена и один источник обновился. #>
    param([string]$RunId)

    $st = $null
    if ($script:Runs.ContainsKey($RunId)) { $st = $script:Runs[$RunId] }
    if ($null -eq $st) { return $null }

    if ($st.Requisites -ne $null -and $st.Requisites.HasAlarm) {
        $risk.Risk = 'ВЫСОКИЙ'
        $risk.Reasons += 'реквизиты некорректны - проверка недостоверна'
    }

    # Если в долгах ФССП есть производства, оконченные по ст. 47 (признак
    # банкротства), отражаем это в блоке «Банкротство». Здесь это нужно потому,
    # что после решения капчи согласование ФССП пересобирается: блок банкротства,
    # собранный до этого, мог остаться «не найдено» при реальном факте банкротства.
    $out = Set-FsspBankruptcyMarker -Results $st.Results
    if ($out -ne $null) { $st.Results = $out }

    $risk = Get-RiskScore -Results $st.Results
    if ($st.Requisites -ne $null -and $st.Requisites.HasAlarm) {
        $risk.Risk = 'ВЫСОКИЙ'
        $risk.Reasons += 'реквизиты некорректны - проверка недостоверна'
    }

    $summary = New-CheckSummary -Person $st.Person -Risk $risk -Results $st.Results -Requisites $st.Requisites

    return [pscustomobject]@{
        Person      = $st.Person
        Mode        = (Get-CheckMode $st.Person)
        Started     = $st.Started
        ElapsedSec  = [Math]::Round(((Get-Date) - $st.Started).TotalSeconds, 1)
        Requisites  = $st.Requisites
        Results     = $st.Results
        Risk        = $risk
        Summary     = $summary
        NeedCaptcha = @($st.Results | Where-Object { $_.Status -eq 'captcha' })
    }
}

function Save-RunReport {
    <# Сохраняет HTML-отчёт по состоянию прогона и возвращает путь.
       Вызывается и при первой проверке, и после каждой решённой капчи.

       Важно: для одного прогона (RunId) HTML-файл создаётся один раз, а затем
       ПЕРЕЗАПИСЫВАЕТСЯ той же строкой. Так по одной проверке в папке out
       остаётся одноитоговый HTML (последний, без капч), а не по файлу на
       каждую капчу. Раньше каждый вызов делал новый файл со штампом времени,
       и при вводе нескольких капч папка out засорялась черновиками. #>
    param([string]$RunId, $Result)

    try {
        $outDir = Join-Path $root 'out'
        if (-not (Test-Path -LiteralPath $outDir)) {
            New-Item -ItemType Directory -Path $outDir -Force | Out-Null
        }
        $who = Get-FullName $Result.Person
        if ([string]::IsNullOrEmpty($who)) {
            $inn = ''
            if ($Result.Person.ContainsKey('inn')) { $inn = [string]$Result.Person['inn'] }
            $who = $inn
        }
        $safe = [regex]::Replace($who, '[\\/:*?"<>|]', '_')

        # Переиспользуем уже выбранный путь для этого RunId, если он есть:
        # перезаписываем тот же файл, а не создаём новый с новым штампом.
        $fpath = ''
        if (-not [string]::IsNullOrEmpty($RunId) -and $script:ReportFiles.ContainsKey($RunId) -and
            -not [string]::IsNullOrEmpty([string]$script:ReportFiles[$RunId])) {
            $fpath = [string]$script:ReportFiles[$RunId]
        } else {
            $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
            $fname = 'АНТИРИСК_' + $safe + '_' + $stamp + '.html'
            $fpath = Join-Path $outDir $fname
        }

        [void](Save-HtmlReport -Result $Result -OutputPath $fpath)
        $script:ReportFiles[$RunId] = $fpath
        # Подчищаем: ReportFiles не должен обгонять Runs
        Remove-OldRuns -Keep 20
        # Автоочистка отчётов старше 14 дней
        $cutoff = (Get-Date).AddDays(-14)
        Get-ChildItem -LiteralPath $outDir -Filter '*.html' -ErrorAction SilentlyContinue |
            Where-Object { $_.LastWriteTime -lt $cutoff } |
            Remove-Item -Force -ErrorAction SilentlyContinue
        return $fpath
    } catch {
        Write-Host ('   Не удалось сохранить отчёт: ' + $_.Exception.Message) -ForegroundColor Yellow
        return ''
    }
}

function New-RunId {
    return [guid]::NewGuid().ToString('N').Substring(0, 12)
}

# ---------------------------------------------------------------- сервер

function Hide-ConsoleWindow {
    <# Прячет консольное окно текущего процесса (SW_HIDE = 0).
       Работает независимо от того, как запущен launcher: через start-form.bat,
       ярлык, 1_install.bat или напрямую. Если окна консоли нет (например,
       запуск уже скрыт) - безопасно ничего не делает. #>
    try {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class ConHider {
    [DllImport("kernel32.dll", SetLastError=true)]
    public static extern IntPtr GetConsoleWindow();
    [DllImport("user32.dll")]
    public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
}
'@ -ErrorAction Stop
        $hwnd = [ConHider]::GetConsoleWindow()
        if ($hwnd -ne [IntPtr]::Zero) {
            [void][ConHider]::ShowWindow($hwnd, 0) # SW_HIDE
        }
    } catch { # игнорируем: если не удалось спрятать, работаем дальше как раньше
    }
}

function Test-PortFree {
    param([int]$Port)
    $probe = $null
    try {
        $probe = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, $Port)
        $probe.Start()
        return $true
    } catch { return $false } finally {
        if ($probe -ne $null) { try { $probe.Stop() } catch { } }
    }
}

function Find-FreePort {
    param([int]$Preferred = 0)
    if ($Preferred -gt 0) { return $Preferred }
    for ($p = 8787; $p -le 8799; $p++) { if (Test-PortFree -Port $p) { return $p } }
    return 8799
}

$listener = $null
$activePort = 0
try {
    $activePort = Find-FreePort -Preferred $Port
    $listener = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, $activePort)
    $listener.Start()
} catch {
    Write-Host ''
    Write-Host '  Не удалось открыть локальный порт для формы.' -ForegroundColor Red
    Write-Host ('  ' + $_.Exception.Message)
    Write-Host '  Попробуйте другой порт: .\launcher.ps1 -Port 9100'
    Write-Host ''
    Read-Host 'Нажмите Enter, чтобы закрыть'
    exit 1
}

$url = "http://127.0.0.1:$activePort/"

Write-Host ''
Write-Host '  ============================================================' -ForegroundColor DarkGray
Write-Host '   ПРОВЕРКА КОНТРАГЕНТА - веб-форма' -ForegroundColor White
Write-Host ('   версия ' + $ScriptVersion) -ForegroundColor DarkGray
Write-Host '  ============================================================' -ForegroundColor DarkGray
Write-Host ''
Write-Host ('   Адрес формы:  ' + $url) -ForegroundColor Cyan
Write-Host ''
Write-Host '   Проверяются: Росфинмониторинг, иноагенты, ФССП, банкротство.' -ForegroundColor DarkGray
Write-Host '   Остальные источники - отдельными блоками со ссылками.' -ForegroundColor DarkGray
Write-Host ''
Write-Host '   Чтобы закрыть форму - закройте это окно или нажмите Ctrl+C.' -ForegroundColor DarkGray
Write-Host ''

# Прячем консольное окно: программа управляется из веб-формы.
# Неважно, как её запустили (start-form.bat / ярлык / 1_install.bat / напрямую).
Hide-ConsoleWindow

# тихая проверка обновлений
if (-not $NoUpdateCheck -and (Test-Path -LiteralPath $updateFolder)) {
    $rf = Join-Path $updateFolder 'launcher.ps1'
    if (Test-Path -LiteralPath $rf) {
        $rt = $null
        try { $rt = [System.IO.File]::ReadAllText($rf) } catch { }
        $rv = Get-VersionFromText $rt
        if ($rv) {
            $c = $null; $r2 = $null
            try { $c = [version]$ScriptVersion } catch { }
            try { $r2 = [version]$rv } catch { }
            if ($c -ne $null -and $r2 -ne $null -and $r2 -gt $c) {
                Write-Host ('   Доступна версия ' + $rv + ' (у вас ' + $ScriptVersion + ').') -ForegroundColor Cyan
                Write-Host '   Обновить: .\launcher.ps1 -Update' -ForegroundColor Cyan
                Write-Host ''
            }
        }
    }
}

# тихая интернет-проверка обновлений через GitHub Release + тег (если настроен UpdateUrl)
if (-not $NoUpdateCheck -and -not [string]::IsNullOrWhiteSpace($UpdateUrl)) {
    if (Test-RemoteUpdateAvailable -Url $UpdateUrl) {
        $ri = Get-GithubReleaseInfo -Url $UpdateUrl
        $rvMsg = $ScriptVersion
        if ($ri.Ok -and -not [string]::IsNullOrWhiteSpace($ri.Version)) { $rvMsg = $ri.Version }
        Write-Host ''
        Write-Host ('   Доступна версия ' + $rvMsg + ' (у вас ' + $ScriptVersion + ').') -ForegroundColor Cyan
        Write-Host '   Обновить: .\launcher.ps1 -Update' -ForegroundColor Cyan
        Write-Host ''
    }
}

# --- ручная проверка обновлений: кнопка в правом нижнем углу веб-формы.
# Форма открывается сразу; проверку/обновление запускает кнопка «ПРОВЕРКА ОБНОВЛЕНИЙ»
# через маршруты /update-check и /update-apply ниже.
$pendingRestart = $false
$pendingShutdown = $false

# Трей-иконка не используется: NotifyIcon требует message-loop в том же потоке,
# а отдельный STA-поток с Application.Run в PowerShell 5.1 блокирует главный и
# роняет запуск. Осталась надёжная кнопка «Завершить работу» на форме.

if (-not $NoBrowser) {
    try { Start-Process $url } catch { Write-Host '   Браузер не открылся сам - скопируйте адрес выше.' -ForegroundColor Yellow }
}

while ($true) {
    $client = $null
    try { $client = $listener.AcceptTcpClient() } catch { break }

    $stream = $null
    try {
        $client.ReceiveTimeout = 30000
        $client.SendTimeout = 180000
        $stream = $client.GetStream()

        $req = Read-HttpRequest -Stream $stream
        if ($null -eq $req) { continue }

        $line = [string]$req.RequestLine
        $parts = $line -split ' '
        $method = 'GET'; $target = '/'
        if ($parts.Length -ge 1) { $method = $parts[0].ToUpper() }
        if ($parts.Length -ge 2) { $target = $parts[1] }
        $routePath = $target
        $qpos = $routePath.IndexOf('?')
        if ($qpos -ge 0) { $routePath = $routePath.Substring(0, $qpos) }

        Write-Host ('   ' + $method + ' ' + $target) -ForegroundColor DarkGray

        # --- главная
        if ($routePath -eq '/favicon.png' -or $routePath -eq '/favicon.ico') {
            $icoPath = Join-Path $root 'favicon.png'
            if (Test-Path -LiteralPath $icoPath) {
                $icoBytes = [System.IO.File]::ReadAllBytes($icoPath)
                Send-HttpResponse -Stream $stream -ContentType 'image/png' -Body $icoBytes
            } else {
                Send-HttpResponse -Stream $stream -Status 204 -StatusText 'No Content' -ContentType 'image/png' -Body (New-Object byte[] 0)
            }
        }
        elseif ($method -eq 'GET' -and $routePath -eq '/') {
            Send-Html -Stream $stream -Html (Get-FormPage)
        }
        elseif ($method -eq 'GET' -and $routePath -eq '/health') {
            Send-HttpResponse -Stream $stream -ContentType 'application/json' -Body ([System.Text.Encoding]::UTF8.GetBytes('{"status":"ok","version":"' + $ScriptVersion + '"}'))
        }
        # --- правовая информация
        elseif ($method -eq 'GET' -and $routePath -eq '/legal') {
            Send-Html -Stream $stream -Html (Get-LegalPage)
        }
        # --- сведения о продукте
        elseif ($method -eq 'GET' -and $routePath -eq '/about') {
            Send-Html -Stream $stream -Html (Get-AboutPage)
        }
        # --- сохранить настройки ЕФРСБ (ключ api-assist, логин/пароль, демо)
        elseif ($method -eq 'POST' -and $routePath -eq '/save-fedresurs-config') {
            $form = Read-FormBody ([string]$req.Body)
            $keyV = ([string]$form['api_assist_key']).Trim()
            $loginV = ([string]$form['login']).Trim()
            $passV = [string]$form['password']
            $demoV = $false
            if ($form.ContainsKey('use_demo') -and [string]$form['use_demo'] -ne '') { $demoV = $true }

            $cfg = $null
            if (Get-Command Read-FedresursConfig -ErrorAction SilentlyContinue) { $cfg = Read-FedresursConfig -Root $root }

            # Пустое поле не стирает уже сохранённое значение (упрощение для пользователя)
            if ([string]::IsNullOrEmpty($keyV) -and [string]::IsNullOrEmpty($loginV) -and [string]::IsNullOrEmpty($passV)) {
                # Всё пусто и конфига нет - просто показать страницу
                Send-Html -Stream $stream -Html (Get-AboutPage -Message 'Настройки пусты — сохранено как было')
            } else {
                $saveOk = $false
                $errMsg = ''
                if (Get-Command Save-FedresursConfig -ErrorAction SilentlyContinue) {
                    try {
                        # Если поля пусты - подставляем уже сохранённые, чтобы не стереть
                        if ([string]::IsNullOrEmpty($keyV)) { $keyV = $(if($cfg -ne $null){[string]$cfg.ApiAssistKey}else{''}) }
                        if ([string]::IsNullOrEmpty($loginV)) { $loginV = $(if($cfg -ne $null){[string]$cfg.Login}else{''}) }
                        if ([string]::IsNullOrEmpty($passV)) { $passV = $(if($cfg -ne $null){[string]$cfg.Password}else{''}) }
                        [void](Save-FedresursConfig -Root $root -Login $loginV -Password $passV -UseDemo $demoV -ApiAssistKey $keyV)
                        $saveOk = $true
                    } catch { $errMsg = $_.Exception.Message }
                } else {
                    $errMsg = 'Модуль конфигурации ЕФРСБ не подключён'
                }
                if ($saveOk) {
                    $msgText = 'Настройки сохранены.'
                    if (-not [string]::IsNullOrEmpty($keyV)) { $msgText += ' Ключ api-assist задан — банкротство пойдёт через шлюз.' }
                    Send-Html -Stream $stream -Html (Get-AboutPage -Message $msgText)
                } else {
                    Send-Html -Stream $stream -Html (Get-AboutPage -Message ('ERR:' + $errMsg))
                }
            }
        }
        # --- история поиска
        elseif ($method -eq 'GET' -and $routePath -eq '/history') {
            Send-Html -Stream $stream -Html (Get-HistoryPage)
        }
        # --- скачать диагностику (кнопка на странице «Сведения о продукте»)
        elseif ($method -eq 'GET' -and $routePath -eq '/diagnostic') {
            $diagPath = Join-Path $root 'diagnose.ps1'
            $diagFile = ''
            if (Test-Path -LiteralPath $diagPath) {
                try {
                    $li = @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $diagPath -Web 2>&1)
                    # Последняя непустая строка вывода - это путь к временному файлу диагностики
                    $diagFile = ''
                    for ($idx = $li.Count - 1; $idx -ge 0; $idx--) {
                        $cand = ([string]$li[$idx]).Trim()
                        if ($cand -ne '') { $diagFile = $cand; break }
                    }
                } catch {
                    $diagFile = ''
                }
            } else {
                $diagFile = ''
            }
            $bytes = $null
            if (-not [string]::IsNullOrEmpty($diagFile) -and (Test-Path -LiteralPath $diagFile)) {
                try { $bytes = [System.IO.File]::ReadAllBytes($diagFile) } catch { $bytes = $null }
                try { Remove-Item -LiteralPath $diagFile -Force -ErrorAction SilentlyContinue } catch { }
            }
            if ($null -eq $bytes) {
                $errText = 'Не удалось собрать диагностику. Запустите diagnose.bat в папке программы и передайте отчёт разработчику.'
                $bytes = [System.Text.Encoding]::UTF8.GetBytes($errText)
            }
            $fname = 'ДИАГНОСТИКА_' + (Get-Date).ToString('yyyyMMdd-HHmmss') + '.txt'
            Send-HttpResponse -Stream $stream -ContentType 'text/plain' -Body $bytes `
                -ExtraHeaders @{ 'Content-Disposition' = ('attachment; filename*=UTF-8''''{0}''' -f [System.Uri]::EscapeDataString($fname)) }
        }
        # --- завершение работы (кнопка на форме): отвечаем «прощальной страницей» и выходим из цикла
        elseif ($method -eq 'POST' -and $routePath -eq '/shutdown') {
            $shutHtml = @'
<!DOCTYPE html>
<html lang="ru"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>АНТИРИСК - работа завершена</title>
<style>
  body{margin:0;background:#E9F1FA;color:#1A1A1A;font-family:'Segoe UI','Segoe UI Variable',Roboto,Arial,sans-serif;display:flex;align-items:center;justify-content:center;min-height:100vh}
  .card{max-width:480px;margin:24px;padding:36px 32px;background:#fff;border-radius:14px;box-shadow:0 6px 18px rgba(0,0,0,.10);text-align:center;border:1px solid #E6EBF1}
  .ico{font-size:52px;line-height:1}
  h1{font-size:22px;margin:16px 0 8px;color:#0F3460}
  p{font-size:15px;color:#555;margin:0 0 22px;line-height:1.5}
  .btn{display:inline-block;background:#0F3460;color:#fff;border:0;border-radius:8px;padding:12px 26px;font-size:15px;font-weight:600;font-family:inherit;cursor:pointer}
  .btn:hover{background:#14406e}
</style></head>
<body>
<div class="card">
  <div class="ico">&#10004;</div>
  <h1>Работа программы завершена</h1>
  <p>Программа «АНТИРИСК» остановлена. Эту вкладку можно закрыть.</p>
  <button type="button" class="btn" onclick="window.close()">Закрыть вкладку</button>
</div>
</body></html>
'@
            Send-Html -Stream $stream -Html $shutHtml
            $pendingShutdown = $true
            try { $listener.Stop() } catch { }
            continue
        }
        # --- проверка
        elseif ($method -eq 'POST' -and $routePath -eq '/check') {
            $form = Read-FormBody ([string]$req.Body)
            $err = Test-FormInput -Form $form
            if ($err -ne '') {
                Send-Html -Stream $stream -Html (Get-FormPage -ErrorMessage $err -Values $form)
            } else {
                $person = ConvertTo-PersonFromForm -Form $form
                try {
                    $result = Invoke-ContractorCheck -Person $person
                } catch {
                    Send-Html -Stream $stream -Html (Get-FormPage -ErrorMessage ('Ошибка проверки: ' + $_.Exception.Message) -Values $form)
                    continue
                }

                # Запоминаем состояние: после капчи будем пересобирать результат
                $runId = New-RunId
                Save-RunState -RunId $runId -Person $person -Requisites $result.Requisites -Results $result.Results

                # Отчёт пишем сразу, но после каждой капчи перезапишем тем же путём:
                # в папке out не должно появляться по файлу на каждый ввод кода.
                $fpath = Save-RunReport -RunId $runId -Result $result
                $reportUrl = ''
                if (-not [string]::IsNullOrEmpty($fpath)) { $reportUrl = '/report?id=' + $runId }

                Send-Html -Stream $stream -Html (Get-ResultPage -Result $result -ReportUrl $reportUrl -RunId $runId)
            }
        }
        # --- проверка обновлений (кнопка в правом нижнем углу формы)
        elseif ($method -eq 'POST' -and $routePath -eq '/update-check') {
            $info = Get-GithubReleaseInfo -Url $UpdateUrl
            $json = ''
            if (-not $info.Ok) {
                $json = '{"ok":false,"error":"' + ($info.Error -replace '"','\\"') + '"}'
            } elseif ([string]::IsNullOrWhiteSpace($UpdateUrl)) {
                $json = '{"ok":false,"error":"Обновление не настроено"}'
            } else {
                $c = $null; $r = $null
                try { $c = [version]$ScriptVersion } catch { }
                try { $r = [version]$info.Version } catch { }
                $available = ($c -ne $null -and $r -ne $null -and $r -gt $c)
                $json = '{"ok":true,"available":' + $(if($available){'true'}else{'false'}) +
                        ',"current":"' + $ScriptVersion + '","version":"' + $info.Version + '"}'
            }
            Send-HttpResponse -Stream $stream -ContentType 'application/json' -Body ([System.Text.Encoding]::UTF8.GetBytes($json))
        }
        # --- применить обновление (скачать пофайлово, перезапустить)
        elseif ($method -eq 'POST' -and $routePath -eq '/update-apply') {
            $ok = Invoke-GithubUpdate -Url $UpdateUrl
            if ($ok) { $pendingRestart = $true }
            $json = '{"ok":' + $(if($ok){'true'}else{'false'}) + '}'
            Send-HttpResponse -Stream $stream -ContentType 'application/json' -Body ([System.Text.Encoding]::UTF8.GetBytes($json))
        }
        # --- капча
        elseif ($method -eq 'POST' -and $routePath -eq '/captcha') {
            $payload = $null
            try { $payload = ConvertFrom-Json -InputObject ([string]$req.Body) -ErrorAction Stop } catch { }

            if ($payload -eq $null -or [string]::IsNullOrEmpty([string]$payload.captcha_id)) {
                Send-HttpResponse -Stream $stream -ContentType 'application/json' `
                    -Body ([System.Text.Encoding]::UTF8.GetBytes('{"ok":false,"error":"Не передан идентификатор капчи"}'))
            } else {
                $cid = [string]$payload.captcha_id
                $code = [string]$payload.code

                $res = Resolve-FsspCaptcha -CaptchaId $cid -Code $code

                if ($res.Status -eq 'captcha') {
                    $img = ''
                    if ($res.Extra -ne $null -and $res.Extra.ContainsKey('ImageB64')) { $img = [string]$res.Extra['ImageB64'] }
                    $json = '{"ok":false,"error":"' + $res.Detail.Replace('"', '\"') + '","image_b64":"' + $img + '"}'
                    Send-HttpResponse -Stream $stream -ContentType 'application/json' -Body ([System.Text.Encoding]::UTF8.GetBytes($json))
                } elseif ($res.Status -eq 'error') {
                    $json = '{"ok":false,"error":"' + $res.Detail.Replace('"', '\"') + '"}'
                    Send-HttpResponse -Stream $stream -ContentType 'application/json' -Body ([System.Text.Encoding]::UTF8.GetBytes($json))
                } else {
                    # Код принят: заменяем результат этого источника в сохранённом состоянии
                    $runId = [string]$payload.run_id
                    $updated = $false
                    if (-not [string]::IsNullOrEmpty($runId) -and $script:Runs.ContainsKey($runId)) {
                        $st = $script:Runs[$runId]
                        $newList = New-Object System.Collections.ArrayList
                        foreach ($item in $st.Results) {
                            # Меняем только ту запись, чья капча была решена
                            if ($item.Status -eq 'captcha' -and
                                $item.Extra -ne $null -and
                                $item.Extra.ContainsKey('CaptchaId') -and
                                [string]$item.Extra['CaptchaId'] -eq $cid) {
                                [void]$newList.Add($res)
                            } else {
                                [void]$newList.Add($item)
                            }
                        }
                        $st.Results = $newList
                        $script:Runs[$runId] = $st
                        $updated = $true

                        # Пересчитываем риск и перезаписываем отчёт
                        $fresh = Recompute-RunState -RunId $runId
                        if ($fresh -ne $null) {
                            $rep = Save-RunReport -RunId $runId -Result $fresh
                        }
                    }

                    # Остались ещё капчи?
                    $left = 0
                    if (-not [string]::IsNullOrEmpty($runId) -and $script:Runs.ContainsKey($runId)) {
                        $left = @($script:Runs[$runId].Results | Where-Object { $_.Status -eq 'captcha' }).Count
                    }

                    $msg = $res.Detail
                    if ($left -gt 0) { $msg = $res.Detail + '. Осталось капч: ' + $left }
                    $redirect = '/'
                    if (-not [string]::IsNullOrEmpty($runId)) { $redirect = '/result?id=' + $runId }

                    $json = '{"ok":true,"message":"' + $msg.Replace('"', '\"') + '","redirect":"' + $redirect + '","left":' + $left + '}'
                    Send-HttpResponse -Stream $stream -ContentType 'application/json' -Body ([System.Text.Encoding]::UTF8.GetBytes($json))
                }
            }
        }
        # --- страница результата по id (после капчи возвращаемся сюда)
        elseif ($method -eq 'GET' -and $routePath -eq '/result') {
            $query = ''
            $sp = $target.IndexOf('?')
            if ($sp -ge 0) {
                $rest = $target.Substring($sp + 1)
                $sp2 = $rest.IndexOf(' ')
                if ($sp2 -ge 0) { $rest = $rest.Substring(0, $sp2) }
                $query = $rest
            }
            $q = Read-FormBody $query
            $rid = [string]$q['id']

            $fresh = $null
            if (-not [string]::IsNullOrEmpty($rid)) { $fresh = Recompute-RunState -RunId $rid }

            if ($null -eq $fresh) {
                Send-Html -Stream $stream -Html '<h1>Результат не найден</h1><p>Возможно, сервер был перезапущен. <a href="/">Начните проверку заново</a>.</p>' -Status 404 -StatusText 'Not Found'
            } else {
                $rUrl = ''
                if ($script:ReportFiles.ContainsKey($rid)) { $rUrl = '/report?id=' + $rid }
                Send-Html -Stream $stream -Html (Get-ResultPage -Result $fresh -ReportUrl $rUrl -RunId $rid)
            }
        }
        # --- отчёт
        elseif ($method -eq 'GET' -and $routePath -eq '/report') {
            $query = ''
            $sp = $target.IndexOf('?')
            if ($sp -ge 0) {
                $rest = $target.Substring($sp + 1)
                $sp2 = $rest.IndexOf(' ')
                if ($sp2 -ge 0) { $rest = $rest.Substring(0, $sp2) }
                $query = $rest
            }
            $q = Read-FormBody $query
            $id = [string]$q['id']
            $reffile = [string]$q['file']
            $download = [string]$q['download']

            # Резолвим путь к отчёту: по памяти сессии (id) ИЛИ по файлу из out (file).
            $fpath = $null
            if (-not [string]::IsNullOrEmpty($id) -and $script:ReportFiles.ContainsKey($id)) { $fpath = $script:ReportFiles[$id] }
            if ($null -eq $fpath -and -not [string]::IsNullOrEmpty($reffile)) {
                $cand = Join-Path (Join-Path $root 'out') ([System.IO.Path]::GetFileName($reffile))
                if (Test-Path -LiteralPath $cand) { $fpath = $cand }
            }

            if ($null -eq $fpath -or -not (Test-Path -LiteralPath $fpath)) {
                Send-Html -Stream $stream -Html '<h1>Отчёт не найден</h1><p><a href="/">На главную</a></p>' -Status 404 -StatusText 'Not Found'
                continue
            }

            # download=1 - отдаём PDF (карта рисков). Без параметра - HTML как раньше.
            if ($download -eq '1') {
                # PDF формируем во временный файл (не в папку out), отдаём в браузер
                # и удаляем: постоянный PDF-файл в папке не храним. Пользователь
                # смотрит PDF в браузере и сохраняет куда нужно; повторно PDF
                # можно сформировать при открытии отчёта из истории.
                $pdfPath = [System.IO.Path]::GetTempFileName()
                [System.IO.Path]::ChangeExtension($pdfPath, '.pdf') | Out-Null
                $pdfPath = [System.IO.Path]::ChangeExtension($pdfPath, '.pdf')

                Write-Host '   Печатаю PDF-отчёт...' -ForegroundColor DarkGray
                $pr = Save-HtmlToPdf -HtmlPath $fpath -PdfPath $pdfPath -TimeoutSec 60
                if (-not $pr.Ok) {
                    Write-Host ('   PDF не создан: ' + $pr.Error) -ForegroundColor Yellow
                }

                if (Test-Path -LiteralPath $pdfPath) {
                    $bytes = [System.IO.File]::ReadAllBytes($pdfPath)
                    # Имя для скачивания берём из имени HTML, но с расширением .pdf
                    $fname = [System.IO.Path]::ChangeExtension([System.IO.Path]::GetFileName($fpath), '.pdf')
                    $cd = Build-ContentDisposition -FileName $fname
                    Send-HttpResponse -Stream $stream -ContentType 'application/pdf' -Body $bytes `
                        -ExtraHeaders @{ 'Content-Disposition' = $cd }
                    # Удаляем временный PDF после отправки
                    try { Remove-Item -LiteralPath $pdfPath -Force -ErrorAction Stop } catch { }
                    continue
                }

                # PDF не получился - отдаём HTML, чтобы кнопка не была мёртвой
                Write-Host '   Отдаю HTML вместо PDF (PDF недоступен)' -ForegroundColor Yellow
                $bytes = [System.IO.File]::ReadAllBytes($fpath)
                $cd = Build-ContentDisposition -FileName ([System.IO.Path]::GetFileName($fpath))
                Send-HttpResponse -Stream $stream -ContentType 'text/html' -Body $bytes `
                    -ExtraHeaders @{ 'Content-Disposition' = $cd }
                continue
            }

            $bytes = [System.IO.File]::ReadAllBytes($fpath)
            # При открытии из истории (без download) вставляем панель действий
            # «Проверить заново» и «Скачать PDF» перед </body>, не меняя файл на диске.
            if ($download -ne '1') {
                $html = [System.Text.Encoding]::UTF8.GetString($bytes)
                if ($html -match '(?i)</body>') {
                    $s0 = 'display:inline-block;background:linear-gradient(135deg,#2E86DE,#064154);color:#fff;text-decoration:none;padding:12px 24px;border-radius:9px;font-size:15px;font-weight:600;font-family:Arial,Helvetica,sans-serif;margin:6px'
                    $s1 = 'display:inline-block;background:#fff;color:#0F3460;border:1.5px solid #C2DBEF;text-decoration:none;padding:12px 24px;border-radius:9px;font-size:15px;font-weight:600;font-family:Arial,Helvetica,sans-serif;margin:6px'
                    $efname = [uri]::EscapeDataString([System.IO.Path]::GetFileName($fpath))
                    $panel = '<div style="max-width:720px;margin:28px auto 64px;padding:20px;background:#fff;border:1px solid #E6EBF1;border-radius:12px;text-align:center;box-shadow:0 2px 8px rgba(0,0,0,.06)">'
                    $panel += '<a href="/" style="' + $s1 + '">На главную</a>'
                    $panel += '<a href="/" style="' + $s0 + '">Проверить заново</a>'
                    $panel += '<a href="/report?file=' + $efname + '&amp;download=1" style="' + $s1 + '">Скачать отчёт PDF</a>'
                    $panel += '<p style="font-size:12px;color:#666;margin:10px 0 0">Информация могла измениться. «Проверить заново» — актуальная проверка.</p>'
                    $panel += '</div>'
                    $html = $html -replace '(?i)</body>', ($panel + '</body>')
                    $bytes = [System.Text.Encoding]::UTF8.GetBytes($html)
                }
            }
            Send-HttpResponse -Stream $stream -ContentType 'text/html' -Body $bytes
        }
        else {
            Send-Html -Stream $stream -Html '<h1>404</h1><p><a href="/">На главную</a></p>' -Status 404 -StatusText 'Not Found'
        }
    } catch {
        # Обрыв соединения (браузер закрыл вкладку / отменил скачивание / потерял сеть)
        # — это не ошибка программы: писать в лог не нужно, клиента всё равно нет.
        $msg = [string]$_.Exception.Message
        $isAbort = ($msg -match 'read data from the transport connection' -or
                    $msg -match 'write data to the transport connection' -or
                    $msg -match 'connection.*(closed|reset|aborted|failed to respond)' -or
                    $msg -match 'Existing connection was forcibly closed' -or
                    $_.Exception.InnerException -ne $null -and
                        ([string]$_.Exception.InnerException.Message -match 'read data from the transport connection'))
        if (-not $isAbort) {
            Write-Host ('   Ошибка обработки запроса: ' + $msg) -ForegroundColor Yellow
        }
    } finally {
        if ($stream -ne $null) { try { $stream.Dispose() } catch { } }
        if ($client -ne $null) { try { $client.Close() } catch { } }
    }

    if ($pendingRestart) {
        Write-Host ''
        Write-Host '  Обновление применено. Перезапускаю программу...' -ForegroundColor Green
        if (Restart-Launcher -SelfPath $selfPath) { exit 0 }
        Write-Host '  Не удалось перезапуститься автоматически.' -ForegroundColor Yellow
        Write-Host '  Закройте это окно и запустите программу заново.' -ForegroundColor Yellow
        # зацикливание могло бы держать форму; выходим принудительно
        exit 0
    }
}

if ($listener -ne $null) { try { $listener.Stop() } catch { } }
Write-Host ''
Write-Host '   Форма закрыта.' -ForegroundColor DarkGray
exit 0

