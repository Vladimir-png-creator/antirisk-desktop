# Диагностика: проверяет по шагам, что именно не работает при определении ФИО по ИНН.
# Запускать в папке программы:  powershell -ExecutionPolicy Bypass -File diagnose.ps1
#
# Ничего не меняет и никуда не отправляет, только читает открытые данные и печатает отчёт.
# Результат можно целиком скопировать и прислать разработчику.

$ErrorActionPreference = 'Continue'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

$webMode = $false
$inn = '463200754810'
foreach ($a in $args) {
    if ($a -eq '-Web') { $webMode = $true }
    elseif (-not [string]::IsNullOrWhiteSpace($a) -and -not ($a -like '-*')) { $inn = $a }
}

# Всё, что печатаем, одновременно копим в буфер: в конце сохраним в файл.
$script:LogLines = New-Object System.Collections.ArrayList

function Line {
    param([string]$t = '')
    Write-Host $t
    [void]$script:LogLines.Add([string]$t)
}
function Head {
    param([string]$t)
    Line ''
    Write-Host ('--- ' + $t + ' ---') -ForegroundColor Cyan
    [void]$script:LogLines.Add('--- ' + $t + ' ---')
}
function Warn {
    param([string]$t)
    Write-Host $t -ForegroundColor Yellow
    [void]$script:LogLines.Add([string]$t)
}
function Fail {
    param([string]$t)
    Write-Host $t -ForegroundColor Red
    [void]$script:LogLines.Add($t)
}

Line ''
Line '============================================================'
Line '  ДИАГНОСТИКА ПРОГРАММЫ ПРОВЕРКИ КОНТРАГЕНТА'
Line '============================================================'
Line ''
Line '  Проверяет, почему не определяется ФИО по ИНН.'
Line '  Ничего не меняет, только читает открытые данные.'
Line ''
Line '  Когда закончится - откроется Блокнот с отчётом.'
Line '  Скопируйте его целиком и пришлите разработчику.'
Line ''
Line '============================================================'

Head 'СРЕДА'
Line ('PowerShell       : ' + $PSVersionTable.PSVersion.ToString())
Line ('Редакция         : ' + $PSVersionTable.PSEdition)
Line ('ОС               : ' + [System.Environment]::OSVersion.VersionString)
Line ('Папка программы  : ' + $(if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }))
Line ('ИНН для проверки : ' + $inn)

$root = $PSScriptRoot
if ([string]::IsNullOrEmpty($root)) { $root = (Get-Location).Path }

Head 'ФАЙЛЫ ПРОГРАММЫ'
foreach ($f in @('core.ps1', 'resolve.ps1', 'engine.ps1', 'launcher.ps1', 'check.ps1')) {
    $p = Join-Path $root $f
    if (Test-Path -LiteralPath $p) {
        $item = Get-Item -LiteralPath $p
        Line ('  ' + $f.PadRight(16) + ' есть, ' + $item.Length + ' байт, изменён ' + $item.LastWriteTime.ToString('dd.MM.yyyy HH:mm'))
    } else {
        Fail ('  ' + $f.PadRight(16) + ' НЕТ')
    }
}

# Версия лаунчера
$lp = Join-Path $root 'launcher.ps1'
if (Test-Path -LiteralPath $lp) {
    $lt = [System.IO.File]::ReadAllText($lp)
    $m = [regex]::Match($lt, '\$ScriptVersion\s*=\s*''([0-9.]+)''')
    if ($m.Success) { Line ('  Версия launcher : ' + $m.Groups[1].Value) }
}

Head 'ПОДКЛЮЧЕНИЕ МОДУЛЕЙ'
$corePath = Join-Path $root 'core.ps1'
$resolvePath = Join-Path $root 'resolve.ps1'
$coreOk = $false
if (Test-Path -LiteralPath $corePath) {
    try {
        . $corePath
        $coreOk = $true
        Line '  core.ps1     подключён'
    } catch {
        Fail ('  core.ps1     ОШИБКА: ' + $_.Exception.Message)
    }
}
if ($coreOk -and (Test-Path -LiteralPath $resolvePath)) {
    try {
        . $resolvePath
        Line '  resolve.ps1  подключён'
    } catch {
        Fail ('  resolve.ps1  ОШИБКА: ' + $_.Exception.Message)
    }
}

Head 'TLS'
try {
    Line ('  до настройки : ' + [Net.ServicePointManager]::SecurityProtocol)
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Line ('  после        : ' + [Net.ServicePointManager]::SecurityProtocol)
} catch {
    Fail ('  ОШИБКА: ' + $_.Exception.Message)
}

Head 'ПРОКСИ'
Line ('  HTTP_PROXY  : ' + $(if ($env:HTTP_PROXY) { $env:HTTP_PROXY } else { 'нет' }))
Line ('  HTTPS_PROXY : ' + $(if ($env:HTTPS_PROXY) { $env:HTTPS_PROXY } else { 'нет' }))
try {
    $wp = [System.Net.WebRequest]::DefaultWebProxy
    if ($wp -ne $null) {
        Line ('  системный   : ' + $wp.GetProxy('https://egrul.nalog.ru/'))
    } else {
        Line '  системный   : не задан'
    }
} catch {
    Line ('  системный   : не удалось определить (' + $_.Exception.Message + ')')
}

# --- Шаг 1: GET страницы ЕГРЮЛ
Head 'ШАГ 1. GET https://egrul.nalog.ru/index.html'
$step1Ok = $false
try {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $r1 = Invoke-WebRequest -Uri 'https://egrul.nalog.ru/index.html' -UseBasicParsing -TimeoutSec 20 -ErrorAction Stop
    $sw.Stop()
    $step1Ok = $true
    Line ('  КОД: ' + $r1.StatusCode + ' | размер: ' + $r1.RawContentLength + ' | время: ' + $sw.ElapsedMilliseconds + ' мс')
} catch {
    $msg = $_.Exception.Message
    Fail ('  ОШИБКА: ' + $msg)
    if ($msg -match 'current state of the object') {
        Line '  Это известная особенность редиректа. Проверьте пункт ШАГ 2.'
    }
}

# --- Шаг 2: POST поиска
Head 'ШАГ 2. POST на корень сайта'
$token = ''
if ($step1Ok) {
    $session = $null
    try { $session = New-Object Microsoft.PowerShell.Commands.WebRequestSession } catch { }
    try { [void](Invoke-WebRequest -Uri 'https://egrul.nalog.ru/index.html' -UseBasicParsing -TimeoutSec 20 -WebSession $session -ErrorAction SilentlyContinue) } catch { }

    $body = 'query=' + [System.Uri]::EscapeDataString($inn) + '&page=1&pageSize=10&nameEq=&vyp3CaptchaToken=&region='
    $headers = @{ 'X-Requested-With' = 'XMLHttpRequest'; 'Referer' = 'https://egrul.nalog.ru/index.html' }

    # Пробуем два варианта: с запретом редиректа и без
    $attempts = @(
        @{ Name = 'MaximumRedirection=0'; Max = 0 },
        @{ Name = 'без ограничения'; Max = 5 }
    )
    foreach ($a in $attempts) {
        try {
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            $p2 = @{
                Uri = 'https://egrul.nalog.ru/'
                Method = 'POST'
                Body = $body
                ContentType = 'application/x-www-form-urlencoded'
                Headers = $headers
                UseBasicParsing = $true
                TimeoutSec = 25
                WebSession = $session
                ErrorAction = 'Stop'
            }
            if ($a.Max -ge 0) { $p2['MaximumRedirection'] = $a.Max }
            $r2 = Invoke-WebRequest @p2
            $sw.Stop()
            $txt = [string]$r2.Content
            Line ('  [' + $a.Name + '] КОД: ' + $r2.StatusCode + ' | размер: ' + $txt.Length + ' | время: ' + $sw.ElapsedMilliseconds + ' мс')
            if ($txt.Length -gt 0) {
                Line ('  ответ: ' + $txt.Substring(0, [Math]::Min(160, $txt.Length)))
                try {
                    $parsed = ConvertFrom-Json -InputObject $txt -ErrorAction Stop
                    if ($parsed.PSObject.Properties.Name -contains 't') {
                        $token = [string]$parsed.t
                        Line ('  ТОКЕН ПОЛУЧЕН, длина: ' + $token.Length)
                        if ($parsed.PSObject.Properties.Name -contains 'captchaRequired') {
                            Line ('  captchaRequired: ' + $parsed.captchaRequired)
                        }
                    }
                } catch {
                    Line ('  ответ не разобран как JSON: ' + $_.Exception.Message)
                }
            }
            if (-not [string]::IsNullOrEmpty($token)) { break }
        } catch {
            Fail ('  [' + $a.Name + '] ОШИБКА: ' + $_.Exception.Message)
            if ($_.Exception.Response -ne $null) {
                try { Line ('     код ответа: ' + [int]$_.Exception.Response.StatusCode) } catch { }
            }
        }
    }
} else {
    Line '  пропущен: шаг 1 не удался'
}

# --- Шаг 3: результат по токену
Head 'ШАГ 3. GET результата по токену'
if (-not [string]::IsNullOrEmpty($token)) {
    try {
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $r3 = Invoke-WebRequest -Uri ('https://egrul.nalog.ru/search-result/' + $token) -UseBasicParsing -TimeoutSec 25 -ErrorAction Stop
        $sw.Stop()
        $txt3 = [string]$r3.Content
        Line ('  КОД: ' + $r3.StatusCode + ' | размер: ' + $txt3.Length + ' | время: ' + $sw.ElapsedMilliseconds + ' мс')
        Line ('  ответ: ' + $txt3.Substring(0, [Math]::Min(300, $txt3.Length)))
    } catch {
        Write-Host ('  ОШИБКА: ' + $_.Exception.Message) -ForegroundColor Red
    }
} else {
    Line '  пропущен: токен не получен'
}

# --- Проверка через саму программу
Head 'ЧЕРЕЗ ФУНКЦИЮ ПРОГРАММЫ'
if ($coreOk -and (Get-Command Resolve-PersonFio -ErrorAction SilentlyContinue)) {
    try {
        $res = Resolve-PersonFio -Inn $inn
        Line ('  статус : ' + $res.Status)
        Line ('  ФИО    : [' + $res.Fio + ']')
        Line ('  текст  : ' + $res.Detail)
    } catch {
        Write-Host ('  ОШИБКА: ' + $_.Exception.Message) -ForegroundColor Red
    }
} else {
    Line '  функция Resolve-PersonFio недоступна (модуль не подключился)'
}

# --- Проверка банкротства (ЧЕКО)
Head 'ПРОВЕРКА БАНКРОТСТВА (checko.ru)'
try {
    $r4 = Invoke-WebRequest -Uri ('https://checko.ru/search?query=' + [System.Uri]::EscapeDataString($inn)) -UseBasicParsing -TimeoutSec 20 -ErrorAction Stop
    Line ('  КОД: ' + $r4.StatusCode + ' | размер: ' + $r4.RawContentLength)
} catch {
    Write-Host ('  ОШИБКА: ' + $_.Exception.Message) -ForegroundColor Red
    if ($_.Exception.Response -ne $null) {
        try { Line ('     код ответа: ' + [int]$_.Exception.Response.StatusCode) } catch { }
    }
}

Line ''
Line '============================================================'

# --- Собираем итоговый текст диагностики
$lines = New-Object System.Collections.ArrayList
foreach ($entry in $script:LogLines) { [void]$lines.Add($entry) }
$enc = New-Object System.Text.UTF8Encoding($true)
$nl = [string][char]13 + [string][char]10
$reportText = [string]::Join($nl, $lines.ToArray())

# --- Веб-режим: сохраняем файл в temp (ASCII-путь) и печатаем ТОЛЬКО путь.
# Вывод текста через консоль перекодируется родителем, поэтому пишем в файл и
# возвращаем путь; лаунчер читает байты сам и отдаёт как скачивание.
if ($webMode) {
    $webPath = ''
    try {
        $webDate = (Get-Date).ToString('yyyyMMdd-HHmmss')
        $webPath = Join-Path ([System.IO.Path]::GetTempPath()) ('diag_' + $webDate + '.txt')
        [System.IO.File]::WriteAllText($webPath, $reportText, $enc)
    } catch {
        $webPath = ''
    }
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
    Write-Output $webPath
    exit 0
}

# --- Обычный режим: сохраняем в файл, чтобы не копировать из окна вручную
try {
    $reportPath = Join-Path $root ('ДИАГНОСТИКА_' + (Get-Date).ToString('yyyyMMdd-HHmmss') + '.txt')
} catch {
    $reportPath = Join-Path ([System.IO.Path]::GetTempPath()) ('diagnose_' + (Get-Date).ToString('yyyyMMdd-HHmmss') + '.txt')
}

try {
    [System.IO.File]::WriteAllText($reportPath, $reportText, $enc)
    Line ('Отчёт сохранён: ' + $reportPath)
    Line ''
    Line 'Сейчас откроется Блокнот с этим отчётом.'
    Line 'Скопируйте его содержимое целиком и пришлите разработчику.'
    Line '============================================================'
    try { Start-Process notepad.exe -ArgumentList ('"' + $reportPath + '"') } catch { }
} catch {
    Write-Host ('Не удалось сохранить отчёт: ' + $_.Exception.Message) -ForegroundColor Yellow
    Line 'Скопируйте текст из этого окна вручную.'
}

Line ''
if ($Host.Name -eq 'ConsoleHost' -and $MyInvocation.MyCommand.Path) {
    try { Read-Host 'Нажмите Enter, чтобы закрыть' } catch { }
}
