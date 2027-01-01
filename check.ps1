<#
.SYNOPSIS
    Проверка контрагента-физлица по открытым источникам.

.DESCRIPTION
    Три режима: по ИНН, по ФИО + дате рождения, только по ФИО.
    Автоматически проверяются: Росфинмониторинг (115-ФЗ), реестр иноагентов,
    ФССП (долги и розыск, с капчей), банкротство.
    Остальные источники закрыты капчей или защитой от роботов - по ним
    формируются блоки «требуется ручная проверка» со ссылками.

    Работает без установки Python и без прав администратора.

.PARAMETER Inn
    ИНН (10 или 12 цифр).

.PARAMETER Fio
    ФИО одной строкой.

.PARAMETER Birth
    Дата рождения, дд.мм.гггг.

.PARAMETER Region
    Код региона для ФССП (необязательно).

.PARAMETER Html
    Сохранить HTML-отчёт.

.PARAMETER OutDir
    Папка для отчётов. По умолчанию out рядом со скриптом.

.PARAMETER NoAuto
    Не ходить в сеть: только показать блоки ручной проверки.

.PARAMETER Json
    Вывести результат в JSON (для формы).

.EXAMPLE
    .\check.ps1 -Inn 031465587103

.EXAMPLE
    .\check.ps1 -Fio "Рождественский Владимир Анатольевич" -Birth 05.07.1967 -Html
#>
[CmdletBinding()]
param(
    [string]$Inn = '',
    [string]$Fio = '',
    [string]$Birth = '',
    [string]$Region = '',
    [switch]$Html,
    [string]$OutDir = '',
    [switch]$NoAuto,
    [switch]$Json,
    [switch]$NoOpen,
    [switch]$NoCache,
    [switch]$ClearCache,
    [switch]$DumpFssp
)

$ErrorActionPreference = 'Stop'

# Консоль в UTF-8: иначе кириллица в выводе поедет на PowerShell 5.1
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

$ScriptVersion = '3.1.0'

$scriptDir = $PSScriptRoot
if ([string]::IsNullOrEmpty($scriptDir)) {
    $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
}

# --- подключаем модули
$modules = @('core.ps1', 'requisites.ps1', 'resolve.ps1', 'cache.ps1', 'sources_auto.ps1', 'fedresurs.ps1', 'fns_registry.ps1', 'sources_manual.ps1', 'engine.ps1', 'report.ps1', 'pdf.ps1')
foreach ($m in $modules) {
    $p = Join-Path $scriptDir $m
    if (-not (Test-Path -LiteralPath $p)) {
        Write-Host ('Не найден модуль: ' + $m) -ForegroundColor Red
        Write-Host ('Искал в: ' + $scriptDir)
        exit 1
    }
    . $p
}

# --- кэш ФССП
if (Get-Command Set-CheckRuntime -ErrorAction SilentlyContinue) {
    Set-CheckRuntime -Root $scriptDir -UseCache (-not $NoCache)
}

# --- отладка ФССП
if ($DumpFssp -and (Get-Command Set-FsspDump -ErrorAction SilentlyContinue)) {
    Set-FsspDump -Root (Join-Path $scriptDir 'fssp_debug')
    if (-not $Json) {
        Write-Host ('  Отладка ФССП включена, ответы сохраняются в fssp_debug') -ForegroundColor Yellow
    }
}

if ($ClearCache) {
    if (Get-Command Clear-FsspCache -ErrorAction SilentlyContinue) {
        $ok = Clear-FsspCache -Root $scriptDir
        if (-not $Json) {
            if ($ok) { Write-Host '  Кэш ФССП очищен.' -ForegroundColor Green }
            else { Write-Host '  Кэш ФССП уже пуст.' -ForegroundColor DarkGray }
            Write-Host ''
        }
    }
    if (-not $Json) { exit 0 }
}

# --- разбираем ввод
$parts = @()
if (-not [string]::IsNullOrWhiteSpace($Fio)) {
    $parts = @($Fio.Trim() -split '\s+' | Where-Object { $_ -ne '' })
}

$person = @{
    last_name   = $(if ($parts.Count -ge 1) { $parts[0] } else { '' })
    first_name  = $(if ($parts.Count -ge 2) { $parts[1] } else { '' })
    middle_name = $(if ($parts.Count -ge 3) { ($parts[2..($parts.Count - 1)] -join ' ') } else { '' })
    birth_date  = ''
    inn         = $Inn.Trim()
    region_id   = $Region.Trim()
}

if (-not [string]::IsNullOrWhiteSpace($Birth)) {
    $bd = ConvertTo-DateRu $Birth
    if ([string]::IsNullOrEmpty($bd)) { $bd = $Birth.Trim() }
    $person['birth_date'] = $bd
}

# --- проверяем, что ввели хоть что-то
if ([string]::IsNullOrEmpty($person['inn']) -and [string]::IsNullOrEmpty($person['last_name'])) {
    if ($Json) {
        Write-Output (ConvertTo-Json -InputObject @{ error = 'Заполните ИНН или ФИО' } -Compress)
    } else {
        Write-Host ''
        Write-Host '  Нечего проверять: укажите ИНН или ФИО.' -ForegroundColor Yellow
        Write-Host ''
        Write-Host '  Примеры:'
        Write-Host '    .\check.ps1 -Inn 031465587103'
        Write-Host '    .\check.ps1 -Fio "Иванов Иван Иванович" -Birth 01.01.1990'
        Write-Host '    .\check.ps1 -Fio "Иванов Иван Иванович" -Birth 01.01.1990 -Inn 031465587103'
        Write-Host '    .\check.ps1 -Fio "Иванов Иван Иванович"'
        Write-Host ''
    }
    exit 1
}

# --- запуск проверки
if (-not $Json) {
    Write-Host ''
    Write-Host '  ПРОВЕРКА КОНТРАГЕНТА-ФИЗЛИЦА' -ForegroundColor White
    Write-Host '  ============================================================' -ForegroundColor DarkGray
    $who = Get-FullName $person
    if (-not [string]::IsNullOrEmpty($who)) { Write-Host ('  ФИО:            ' + $who) }
    if (-not [string]::IsNullOrEmpty($person['birth_date'])) { Write-Host ('  Дата рождения:  ' + $person['birth_date']) }
    if (-not [string]::IsNullOrEmpty($person['inn'])) { Write-Host ('  ИНН:            ' + $person['inn']) }
    Write-Host ''
    if ($NoAuto) {
        Write-Host '  Режим без сети: только ручные проверки' -ForegroundColor DarkGray
    } else {
        Write-Host '  Опрашиваю источники, это может занять до минуты...' -ForegroundColor DarkGray
    }
    Write-Host ''
}

$result = Invoke-ContractorCheck -Person $person -NoAuto:$NoAuto

# Если ФИО определили по ИНН - говорим об этом прямо: человек должен знать,
# что проверяли ФИО, которое вывела программа, а не он ввёл.
if (-not $Json -and $result.FioAuto) {
    Write-Host ('  ФИО определено по ИНН: ' + (Get-FullName $result.Person)) -ForegroundColor Cyan
    Write-Host '  Сверьте его: если ошибка в одной букве, проверка была по другому человеку.' -ForegroundColor DarkGray
    Write-Host ''
}

# --- JSON для формы
if ($Json) {
    $payload = [pscustomobject]@{
        risk        = $result.Risk.Risk
        score       = $result.Risk.Score
        threshold   = $result.Risk.Threshold
        reasons     = @($result.Risk.Reasons)
        elapsed     = $result.ElapsedSec
        mode        = $result.Mode
        mode_text   = (Get-CheckModeText $result.Mode)
        fio_auto    = $result.FioAuto
        fio_before  = $result.FioBefore
        resolved    = $(if ($result.Resolved -ne $null) {
                        [pscustomobject]@{
                            status = $result.Resolved.Status
                            fio    = $result.Resolved.Fio
                            detail = $result.Resolved.Detail
                        }
                      } else { $null })
        person      = $result.Person
        requisites  = [pscustomobject]@{
            has_alarm = $result.Requisites.HasAlarm
            warns     = @($result.Requisites.WarnChecks)
            checks    = @($result.Requisites.Checks)
        }
        results     = @($result.Results | Where-Object { -not (Test-SourceDisabled $_.Source) } | ForEach-Object {
            [pscustomobject]@{
                source   = $_.Source
                label    = (Get-SourceLabel $_.Source)
                status   = $_.Status
                detail   = $_.Detail
                critical = $_.Critical
                link     = $_.Link
                query    = $_.Query
                captcha_id = $(if ($_.Extra -ne $null -and $_.Extra.ContainsKey('CaptchaId')) { $_.Extra['CaptchaId'] } else { $null })
                image_b64  = $(if ($_.Extra -ne $null -and $_.Extra.ContainsKey('ImageB64')) { $_.Extra['ImageB64'] } else { $null })
                steps      = $(if ($_.Extra -ne $null -and $_.Extra.ContainsKey('Steps')) { $_.Extra['Steps'] } else { $null })
                note       = $(if ($_.Extra -ne $null -and $_.Extra.ContainsKey('Note')) { $_.Extra['Note'] } else { $null })
            }
        })
        summary     = @($result.Summary)
    }
    Write-Output (ConvertTo-Json -InputObject $payload -Depth 8 -Compress)
    exit 0
}

# --- консольный вывод
$riskColor = 'Green'
if ($result.Risk.Risk -eq 'СРЕДНИЙ') { $riskColor = 'Yellow' }
if ($result.Risk.Risk -eq 'ВЫСОКИЙ') { $riskColor = 'Red' }

Write-Host '  АВТОМАТИЧЕСКИЕ ПРОВЕРКИ' -ForegroundColor White
Write-Host '  ------------------------------------------------------------' -ForegroundColor DarkGray
foreach ($r in ($result.Results | Where-Object { $_.Status -ne 'manual' -and -not (Test-SourceDisabled $_.Source) })) {
    $label = Get-SourceLabel $r.Source
    $mark = '  '
    $color = 'Gray'
    switch ($r.Status) {
        'found'     { $mark = '!!'; $color = 'Red' }
        'not_found' { $mark = 'ok'; $color = 'Green' }
        'error'     { $mark = '--'; $color = 'DarkYellow' }
        'captcha'   { $mark = '??'; $color = 'Cyan' }
    }
    Write-Host ('  [' + $mark + '] ' + $label) -ForegroundColor $color
    $d = $r.Detail
    if ($d.Length -gt 100) { $d = $d.Substring(0, 100) + '...' }
    Write-Host ('       ' + $d) -ForegroundColor DarkGray
}

# Капчи: показываем код в консоли нельзя, но говорим что делать
$captchas = @($result.Results | Where-Object { $_.Status -eq 'captcha' -and -not (Test-SourceDisabled $_.Source) })
if ($captchas.Count -gt 0 -and -not $Json) {
    Write-Host ''
    Write-Host '  КАПЧА' -ForegroundColor Cyan
    Write-Host '  ------------------------------------------------------------' -ForegroundColor DarkGray
    Write-Host '  ФССП просит подтвердить, что запрос делает человек.' -ForegroundColor DarkGray
    Write-Host '  Пройдите проверку в веб-форме - там будет картинка:' -ForegroundColor DarkGray
    Write-Host '    .\launcher.ps1' -ForegroundColor Cyan
}

# Ручные проверки
$manual = @($result.Results | Where-Object { $_.Status -eq 'manual' -and -not (Test-SourceDisabled $_.Source) })
if ($manual.Count -gt 0) {
    Write-Host ''
    Write-Host '  ТРЕБУЕТСЯ РУЧНАЯ ПРОВЕРКА' -ForegroundColor Yellow
    Write-Host '  ------------------------------------------------------------' -ForegroundColor DarkGray
    foreach ($m in $manual) {
        $title = Get-SourceLabel $m.Source
        if ($m.Extra -ne $null -and $m.Extra.ContainsKey('Title')) { $title = [string]$m.Extra['Title'] }
        Write-Host ('  * ' + $title) -ForegroundColor Yellow
        if (-not [string]::IsNullOrEmpty($m.Link)) {
            Write-Host ('    ' + $m.Link) -ForegroundColor Cyan
        }
        if ($m.Extra -ne $null -and $m.Extra.ContainsKey('Steps')) {
            Write-Host ('    ' + [string]$m.Extra['Steps']) -ForegroundColor DarkGray
        }
        if (-not [string]::IsNullOrEmpty($m.Query)) {
            Write-Host ('    вставить: ' + $m.Query) -ForegroundColor DarkGray
        }
        Write-Host ''
    }
}

# Итог
Write-Host '  ------------------------------------------------------------' -ForegroundColor DarkGray
Write-Host ('  ИТОГ: риск ' + $result.Risk.Risk + ' · ' + $result.Risk.Score + '/' + $result.Risk.Threshold + ' баллов') -ForegroundColor $riskColor
foreach ($reason in $result.Risk.Reasons) {
    Write-Host ('    ' + $reason) -ForegroundColor DarkGray
}
if ($manual.Count -gt 0 -or @($result.Results | Where-Object { $_.Status -eq 'error' -and -not (Test-SourceDisabled $_.Source) }).Count -gt 0) {
    Write-Host ('  Не проверено автоматически: ' + ($manual.Count + @($result.Results | Where-Object { $_.Status -eq 'error' -and -not (Test-SourceDisabled $_.Source) }).Count) + ' источников') -ForegroundColor DarkGray
    Write-Host '  Эти источники не считаются «чистыми» - см. блоки выше.' -ForegroundColor DarkGray
}
Write-Host '  ============================================================' -ForegroundColor DarkGray
Write-Host ''

# --- HTML-отчёт
if ($Html -or -not [string]::IsNullOrEmpty($OutDir)) {
    if ([string]::IsNullOrEmpty($OutDir)) { $OutDir = Join-Path $scriptDir 'out' }
    if (-not (Test-Path -LiteralPath $OutDir)) {
        try { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null } catch { }
    }

    $who = Get-FullName $person
    if ([string]::IsNullOrEmpty($who)) { $who = $person['inn'] }
    $safeName = [regex]::Replace($who, '[\\/:*?"<>|]', '_')
    $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
    $fileName = 'Проверка_' + $safeName + '_' + $stamp + '.html'
    $outPath = Join-Path $OutDir $fileName

    try {
        [void](Save-HtmlReport -Result $result -OutputPath $outPath)
        Write-Host ('  HTML-отчёт: ' + $outPath) -ForegroundColor Green
        if (-not $NoOpen) {
            try { Start-Process $outPath } catch { }
        }
        Write-Host ''
    } catch {
        Write-Host ('  Не удалось сохранить отчёт: ' + $_.Exception.Message) -ForegroundColor Red
        Write-Host ''
    }
}

exit 0
