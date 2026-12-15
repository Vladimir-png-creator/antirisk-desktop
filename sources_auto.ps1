# Модуль автоматических источников: Росфинмониторинг (115-ФЗ), иноагенты, ФССП.
# Перенесён с Python-версии (rosfinmonitoring.py, foreign_agent.py, fssp.py).
#
# Каждая функция возвращает объект:
#   Source - имя источника (ключ)
#   Status - found | not_found | error | manual | captcha
#   Detail - текст для отчёта
#   Critical - влияет ли находка на риск как критичная
#   Link - ссылка на первоисточник (для ручных и при ошибке)
#   Query - что искали (для отчёта)

function New-SourceResult {
    param(
        [string]$Source,
        [string]$Status = 'error',
        [string]$Detail = '',
        [bool]$Critical = $false,
        [string]$Link = '',
        [string]$Query = '',
        [hashtable]$Extra = @{}
    )
    $obj = [pscustomobject]@{
        Source   = $Source
        Status   = $Status
        Detail   = $Detail
        Critical = $Critical
        Link     = $Link
        Query    = $Query
        Extra    = $Extra
    }
    return $obj
}

# ---------------------------------------------------------------- Росфинмониторинг

$script:FedsfmListUrl = 'https://www.fedsfm.ru/documents/terr-list'
$script:FedsfmSearchUrl = 'https://www.fedsfm.ru/TerroristSearch'

function Invoke-RosfinSearch {
    <# Поиск в перечне по 115-ФЗ.
       Формат такой же, как в Python-версии: POST JSON с rowIndex/pageLength/searchText.
       ФИО в перечне записаны заглавными, поэтому ищем в верхнем регистре. #>
    param([string]$Query)

    $body = ConvertTo-JsonCompact @{
        rowIndex   = 0
        pageLength = 50
        searchText = $Query
    }

    $headers = @{
        'X-Requested-With' = 'XMLHttpRequest'
        'Accept'           = 'application/json, text/javascript, */*; q=0.01'
    }

    $session = New-HttpSession
    # Сначала открываем страницу перечня: сервис ожидает cookie сессии.
    if ($session -ne $null) { [void](Invoke-HttpGet -Url $script:FedsfmListUrl -Session $session -TimeoutSec 15) }

    return (Invoke-HttpPost -Url $script:FedsfmSearchUrl -Body $body -ContentType 'application/json' `
        -Headers $headers -Session $session -TimeoutSec 20)
}

function Get-Rosfin {   # alias для удобства
    param([string]$Query)
    return (Invoke-RosfinSearch -Query $Query)
}

function Test-Rosfinmonitoring {
    <# Проверка по перечню Росфинмониторинга (115-ФЗ). Критичный источник. #>
    param($Person)

    $last = ''
    if ($Person.ContainsKey('last_name')) { $last = ([string]$Person['last_name']).Trim() }
    $full = Get-FullName $Person

    if ([string]::IsNullOrEmpty($full)) {
        return New-SourceResult -Source 'rosfinmonitoring' -Status 'error' -Detail 'Нет ФИО для проверки'
    }

    # Ищем по фамилии - надёжнее, чем по полному ФИО с отчеством.
    $query = $last.ToUpper()
    if ([string]::IsNullOrEmpty($query)) { $query = $full.ToUpper() }

    Wait-Polite
    $resp = Invoke-RosfinSearch -Query $query

    if (-not $resp.Ok) {
        $hint = 'Росфинмониторинг недоступен'
        if ($resp.StatusCode -gt 0) { $hint += ' (код ' + $resp.StatusCode + ')' }
        return New-SourceResult -Source 'rosfinmonitoring' -Status 'error' `
            -Detail ($hint + '. Проверьте вручную на fedsfm.ru') `
            -Link $script:FedsfmListUrl -Query $full
    }

    $data = $null
    try { $data = ConvertFrom-Json -InputObject $resp.Text -ErrorAction Stop } catch {
        return New-SourceResult -Source 'rosfinmonitoring' -Status 'error' `
            -Detail 'Ответ Росфинмониторинга не разобран. Проверьте вручную на fedsfm.ru' `
            -Link $script:FedsfmListUrl -Query $full
    }

    $rows = @()
    if ($data.PSObject.Properties.Name -contains 'data' -and $data.data -ne $null) {
        $rows = @($data.data)
    }
    $total = 0
    if ($data.PSObject.Properties.Name -contains 'recordsFiltered' -and $data.recordsFiltered -ne $null) {
        $total = [int]$data.recordsFiltered
    }

    if ($total -eq 0 -and $rows.Count -eq 0) {
        return New-SourceResult -Source 'rosfinmonitoring' -Status 'not_found' `
            -Detail 'В перечне Росфинмониторинга (115-ФЗ) записей не найдено' -Query $full
    }

    # Есть совпадения. Для точности сверяем ФИО целиком, а не только фамилию.
    $needle = Get-NormalizedText $full
    $hits = @()
    foreach ($row in $rows) {
        $rowName = ''
        if ($row.PSObject.Properties.Name -contains 'FullName') { $rowName = [string]$row.FullName }
        if ([string]::IsNullOrEmpty($rowName)) { continue }
        $hay = Get-NormalizedText $rowName
        # Совпадение считаем точным, если нормализованное ФИО входит целиком
        if ($hay.Contains($needle) -or $needle.Contains($hay)) { $hits += $rowName }
    }

    if ($hits.Count -gt 0) {
        $shown = @($hits | Select-Object -First 3)
        return New-SourceResult -Source 'rosfinmonitoring' -Status 'found' -Critical $true `
            -Detail ('Найдено в перечне Росфинмониторинга (115-ФЗ): ' + ($shown -join '; ')) `
            -Link $script:FedsfmListUrl -Query $full `
            -Extra @{ Count = $hits.Count }
    }

    # Записи по фамилии есть, но ФИО не совпало - это однофамильцы.
    $rowCount = $rows.Count
    return New-SourceResult -Source 'rosfinmonitoring' -Status 'not_found' `
        -Detail ('По фамилии найдено записей: ' + $total + ', но полного совпадения ФИО нет - это однофамильцы') `
        -Link $script:FedsfmListUrl -Query $full
}

# ---------------------------------------------------------------- Иностранные агенты

$script:MinjustBase = 'https://reestrs.minjust.gov.ru'
$script:AgentsRegistryId = '39b95df9-9a68-6b6d-e1e3-e6388507067e'

function Test-ForeignAgent {
    <# Поиск в реестре иностранных агентов Минюста. Критичный источник.
       REST: POST /rest/registry/{id}/values с телом {offset, limit, search}. #>
    param($Person)

    $last = ''
    if ($Person.ContainsKey('last_name')) { $last = ([string]$Person['last_name']).Trim() }
    $full = Get-FullName $Person

    if ([string]::IsNullOrEmpty($last)) {
        return New-SourceResult -Source 'foreign_agent' -Status 'error' -Detail 'Нет фамилии для проверки'
    }

    $url = $script:MinjustBase + '/rest/registry/' + $script:AgentsRegistryId + '/values'
    $body = ConvertTo-JsonCompact @{ offset = 0; limit = 200; search = $last.ToLower() }

    Wait-Polite
    $session = New-HttpSession
    $resp = Invoke-HttpPost -Url $url -Body $body -ContentType 'application/json' -Session $session -TimeoutSec 20

    if (-not $resp.Ok) {
        $hint = 'Реестр иноагентов недоступен'
        if ($resp.StatusCode -gt 0) { $hint += ' (код ' + $resp.StatusCode + ')' }
        return New-SourceResult -Source 'foreign_agent' -Status 'error' `
            -Detail ($hint + '. Проверьте вручную на reestrs.minjust.gov.ru') `
            -Link 'https://minjust.gov.ru/ru/documents/7756/' -Query $full
    }

    $data = $null
    try { $data = ConvertFrom-Json -InputObject $resp.Text -ErrorAction Stop } catch {
        return New-SourceResult -Source 'foreign_agent' -Status 'error' `
            -Detail 'Ответ реестра иноагентов не разобран. Проверьте вручную' `
            -Link 'https://minjust.gov.ru/ru/documents/7756/' -Query $full
    }

    $values = @()
    if ($data.PSObject.Properties.Name -contains 'values' -and $data.values -ne $null) {
        $values = @($data.values)
    }

    # Сверяем полное ФИО, а не только фамилию: иначе поймаем всех однофамильцев.
    $needle = Get-NormalizedText $full
    $matches = @()
    foreach ($v in $values) {
        $raw = ''
        if ($v.PSObject.Properties.Name -contains 'field_2_s') { $raw = [string]$v.field_2_s }
        if ([string]::IsNullOrEmpty($raw)) { continue }
        $hay = Get-NormalizedText $raw
        if ($hay.Contains($needle)) {
            $basis = ''
            $date = ''
            if ($v.PSObject.Properties.Name -contains 'field_3_s') { $basis = [string]$v.field_3_s }
            if ($v.PSObject.Properties.Name -contains 'field_4_dt') { $date = [string]$v.field_4_dt }
            $matches += [pscustomobject]@{ Name = $raw; Basis = $basis; Date = (ConvertTo-DateRu $date) }
        }
    }

    if ($matches.Count -gt 0) {
        $m0 = $matches[0]
        $detail = 'Найдено в реестре иностранных агентов: ' + $m0.Name
        if (-not [string]::IsNullOrEmpty($m0.Date)) { $detail += ' (дата включения ' + $m0.Date + ')' }
        return New-SourceResult -Source 'foreign_agent' -Status 'found' -Critical $true `
            -Detail $detail -Link 'https://minjust.gov.ru/ru/documents/7756/' -Query $full `
            -Extra @{ Count = $matches.Count }
    }

    return New-SourceResult -Source 'foreign_agent' -Status 'not_found' `
        -Detail 'В реестре иностранных агентов записей не найдено' `
        -Link 'https://minjust.gov.ru/ru/documents/7756/' -Query $full
}

# ---------------------------------------------------------------- ФССП

$script:FsspAjaxUrl = 'https://is-go.fssp.gov.ru/ajax_search'

# Нерешённые капчи: id -> запись с сессией и параметрами.
# Нужны, чтобы продолжить поиск после ввода кода, не теряя cookie.
#
# Хранилище ограничено и по количеству, и по времени жизни:
#   - не больше 10 записей: капча нужна на минуты, не на дни;
#   - запись старше 15 минут считается брошенной и удаляется.
# Без этого словарь рос бы бесконечно: человек получил капчу, закрыл вкладку
# и не ввёл код - запись с сессией и картинкой осталась бы в памяти навсегда.
$script:FsspCaptchas = @{}
$script:FsspCaptchaTtlMinutes = 15
$script:FsspCaptchaMaxCount = 10

# Отладка: сохранять сырые ответы ФССП в файлы.
# Нужно, чтобы понять реальную структуру выдачи - без этого приходится гадать.
# Включается ключом -DumpFssp у launcher.ps1 или check.ps1.
$script:FsspDumpEnabled = $false
$script:FsspDumpRoot = ''

function Set-FsspDump {
    <# Включает или выключает сохранение сырых ответов ФССП.
       Пустой Root - выключить. #>
    param([string]$Root)

    if ([string]::IsNullOrEmpty($Root)) {
        $script:FsspDumpEnabled = $false
        $script:FsspDumpRoot = ''
    } else {
        $script:FsspDumpEnabled = $true
        $script:FsspDumpRoot = $Root
    }
}

function Save-FsspDump {
    <# Сохраняет сырой ответ ФССП в файл для разбора.
       Пишем и тело ответа, и распакованный HTML - чтобы видеть структуру целиком.
       Персональные данные: в ответе есть ФИО и суммы, файл только для отладки,
       после разбора его надо удалить. #>
    param([string]$Stage, [string]$RawText, [string]$Data, [string]$Source)

    if (-not $script:FsspDumpEnabled) { return }
    if ([string]::IsNullOrEmpty($script:FsspDumpRoot)) { return }

    try {
        if (-not (Test-Path -LiteralPath $script:FsspDumpRoot)) {
            New-Item -ItemType Directory -Path $script:FsspDumpRoot -Force | Out-Null
        }

        $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss-fff')
        $safeSource = [regex]::Replace([string]$Source, '[^\w\-]', '_')
        $base = Join-Path $script:FsspDumpRoot ('fssp_' + $stamp + '_' + $safeSource + '_' + $Stage)

        $enc = New-Object System.Text.UTF8Encoding($true)

        # 1. Сырой ответ как пришёл (формат ({"data":"..."}))
        if (-not [string]::IsNullOrEmpty($RawText)) {
            [System.IO.File]::WriteAllText($base + '_raw.txt', $RawText, $enc)
        }

        # 2. Распакованный HTML - самое важное для разбора структуры
        if (-not [string]::IsNullOrEmpty($Data)) {
            $html = $Data
            # Оборачиваем в минимальный документ, чтобы открывался в браузере
            $wrapped = '<!DOCTYPE html><html><head><meta charset="utf-8">' +
                       '<title>ФССП ' + $Stage + '</title></head><body>' +
                       $html + '</body></html>'
            [System.IO.File]::WriteAllText($base + '_data.html', $wrapped, $enc)
        }

        Write-Host ('   [отладка] ответ ФССП сохранён: ' + (Split-Path -Leaf $base) + '_*') -ForegroundColor DarkGray
    } catch {
        Write-Host ('   [отладка] не удалось сохранить ответ ФССП: ' + $_.Exception.Message) -ForegroundColor Yellow
    }
}

function Remove-StaleCaptchas {
    <# Вычищает брошенные капчи: просроченные по времени и лишние по количеству.
       Вызывается перед добавлением новой записи. #>
    $now = Get-Date

    # 1. По времени
    foreach ($id in @($script:FsspCaptchas.Keys)) {
        $entry = $script:FsspCaptchas[$id]
        $created = $null
        if ($entry -ne $null -and $entry.ContainsKey('Created')) { $created = $entry['Created'] }

        if ($created -eq $null) {
            # Запись без метки времени - от старых версий, удаляем
            [void]$script:FsspCaptchas.Remove($id)
            continue
        }
        if (($now - $created).TotalMinutes -gt $script:FsspCaptchaTtlMinutes) {
            [void]$script:FsspCaptchas.Remove($id)
        }
    }

    # 2. По количеству: удаляем самые старые
    if ($script:FsspCaptchas.Count -ge $script:FsspCaptchaMaxCount) {
        $ordered = @($script:FsspCaptchas.Keys | Sort-Object {
            $e = $script:FsspCaptchas[$_]
            if ($e -ne $null -and $e.ContainsKey('Created')) { $e['Created'] } else { [datetime]::MinValue }
        })
        $excess = $script:FsspCaptchas.Count - $script:FsspCaptchaMaxCount + 1
        for ($i = 0; $i -lt $excess -and $i -lt $ordered.Count; $i++) {
            [void]$script:FsspCaptchas.Remove($ordered[$i])
        }
    }
}

function Get-FsspParams {
    <# Параметры поиска для ФССП. variant 1 - долги (ИП), 2 - розыск. #>
    param($Person, [int]$Variant)

    $region = ''
    if ($Person.ContainsKey('region_id')) { $region = [string]$Person['region_id'] }
    if ($region -eq '-1') { $region = '' }

    $params = @{
        'is[last_name]'   = [string]$Person['last_name']
        'is[first_name]'  = [string]$Person['first_name']
        'is[patronymic]'  = [string]$Person['middle_name']
        'is[date]'        = [string]$Person['birth_date']
        'is[address]'     = ''
        'is[inn]'         = $(if ($Person.ContainsKey('inn')) { [string]$Person['inn'] } else { '' })
        'is[ip_number]'   = ''
        'is[region_id][0]' = $region
        'is[extended]'    = '1'
        'is[variant]'     = [string]$Variant
        'nocache'         = '1'
    }
    return $params
}

function Get-FsspCaptchaFromHtml {
    <# Из HTML-фрагмента достаёт картинку капчи (base64) и code_id. #>
    param([string]$Html)

    $img = ''
    $codeId = ''
    if ([string]::IsNullOrEmpty($Html)) { return @{ Image = ''; CodeId = '' } }

    $mImg = [regex]::Match($Html, 'data:image/png;base64,([^"]+)')
    if ($mImg.Success) { $img = $mImg.Groups[1].Value }

    $mCode = [regex]::Match($Html, 'name="code_id"\s+value="([^"]+)"')
    if ($mCode.Success) { $codeId = $mCode.Groups[1].Value }

    return @{ Image = $img; CodeId = $codeId }
}

function ConvertFrom-FsspResponse {
    <# Ответ ФССП приходит в виде ({"data":"...","err":"","e":""}); - разбираем. #>
    param([string]$Text)

    if ([string]::IsNullOrEmpty($Text)) { return @{ Data = ''; Parsed = $false } }

    $m = [regex]::Match($Text, '(?s)\(\{(.*)\}\)\s*;?\s*$')
    if ($m.Success) {
        try {
            $obj = ConvertFrom-Json -InputObject ('{' + $m.Groups[1].Value + '}') -ErrorAction Stop
            if ($obj.PSObject.Properties.Name -contains 'data') {
                return @{ Data = [string]$obj.data; Parsed = $true }
            }
        } catch { }
    }
    return @{ Data = $Text; Parsed = $false }
}

function ConvertFrom-FsspTable {
    <# Разбирает таблицу производств из ответа ФССП.

       Реальная структура (проверено на живом ответе 12.11.2026):
         8 колонок: Должник | ИП (номер, дата) | Реквизиты документа |
                    Дата и причина окончания | Сервис |
                    Предмет исполнения, сумма | Отдел | Пристав
       Строки с class="region-title" - заголовки регионов, пропускаем.
       Сумма лежит в конце колонки «Предмет исполнения» в виде
       «... Сумма долга: 16072.31 руб.»

       Возвращает объект: Total, Sum, Items (список производств), ByType, ByEnding. #>
    param([string]$Html)

    $result = [pscustomobject]@{
        Total    = 0
        Sum      = 0
        Items    = @()
        ByType   = @{}
        ByEnding = @{}
        Parsed   = $false
    }

    if ([string]::IsNullOrEmpty($Html)) { return $result }

    # Берём только содержимое таблицы
    $tableMatch = [regex]::Match($Html, '(?s)<table.*?</table>')
    if (-not $tableMatch.Success) { return $result }
    $table = $tableMatch.Value

    # Разбиваем на строки
    $rowMatches = [regex]::Matches($table, '(?s)<tr([^>]*)>(.*?)</tr>')
    if ($rowMatches.Count -eq 0) { return $result }

    $items = New-Object System.Collections.ArrayList
    $byType = @{}
    $byEnding = @{}
    $totalSum = 0.0

    foreach ($rowMatch in $rowMatches) {
        $rowAttrs = $rowMatch.Groups[1].Value
        # Заголовки регионов пропускаем - в них нет данных производства
        if ($rowAttrs -match 'region-title') { continue }

        $rowHtml = $rowMatch.Groups[2].Value
        $cellMatches = [regex]::Matches($rowHtml, '(?s)<td[^>]*>(.*?)</td>')
        if ($cellMatches.Count -lt 6) { continue }

        $cells = @()
        foreach ($c in $cellMatches) { $cells += $c.Groups[1].Value }

        # Чистим ячейку от тегов, сохраняя текст
        $cleanCell = {
            param([string]$x)
            $t = [regex]::Replace($x, '(?i)<br\s*/?>', ' ')
            $t = [regex]::Replace($t, '<[^>]+>', ' ')
            $t = $t.Replace('&nbsp;', ' ').Replace('&amp;', '&')
            $t = [regex]::Replace($t, '\s+', ' ')
            return $t.Trim()
        }

        $ipText      = & $cleanCell $cells[1]
        $docText     = & $cleanCell $cells[2]
        $endingText  = & $cleanCell $cells[3]
        $predmetText = & $cleanCell $cells[5]

        if ([string]::IsNullOrWhiteSpace($ipText)) { continue }

        # --- Сумма: «Сумма долга: 16072.31 руб.»
        $sum = 0.0
        $sumMatch = [regex]::Match($predmetText, 'Сумма долга:\s*([\d\s]+[.,]?\d*)\s*руб')
        if ($sumMatch.Success) {
            $raw = $sumMatch.Groups[1].Value
            $raw = [regex]::Replace($raw, '\s', '')
            $raw = $raw.Replace(',', '.')
            $parsed = 0.0
            if ([double]::TryParse($raw, [System.Globalization.NumberStyles]::Any,
                    [System.Globalization.CultureInfo]::InvariantCulture, [ref]$parsed)) {
                $sum = $parsed
            }
        }

        # Тип взыскания: всё до «Сумма долга:»
        $type = [regex]::Replace($predmetText, 'Сумма долга:.*', '').Trim()

        # Основание окончания: убираем дату, оставляем «ст. 46 ч. 1 п. 3»
        $ending = [regex]::Replace($endingText, '^\d{2}\.\d{2}\.\d{4}\s*', '').Trim()
        if ([string]::IsNullOrWhiteSpace($ending)) { $ending = 'действует' }

        # Номер производства: до слова «от»
        $number = $ipText
        $numMatch = [regex]::Match($ipText, '^([\d/\-]+-ИП)')
        if ($numMatch.Success) { $number = $numMatch.Groups[1].Value }

        $item = [pscustomobject]@{
            Number   = $number
            IpText   = $ipText
            Document = $docText
            Ending   = $ending
            Type     = $type
            Sum      = $sum
            Order    = $cells[7]
        }
        [void]$items.Add($item)

        $totalSum += $sum
        if (-not [string]::IsNullOrEmpty($type)) {
            if ($byType.ContainsKey($type)) { $byType[$type] = $byType[$type] + 1 } else { $byType[$type] = 1 }
        }
        if (-not [string]::IsNullOrEmpty($ending)) {
            if ($byEnding.ContainsKey($ending)) { $byEnding[$ending] = $byEnding[$ending] + 1 } else { $byEnding[$ending] = 1 }
        }
    }

    $result.Total = $items.Count
    $result.Sum = [Math]::Round($totalSum, 2)
    $result.Items = $items.ToArray()
    $result.ByType = $byType
    $result.ByEnding = $byEnding
    $result.Parsed = ($items.Count -gt 0)
    return $result
}

function Format-FsspMoney {
    <# Сумма в виде «86 032,44 ₽». #>
    param([double]$Value)
    $ci = New-Object System.Globalization.CultureInfo('ru-RU')
    return $Value.ToString('N2', $ci) + ' ₽'
}

function New-FsspSummaryDetail {
    <# Текстовая сводка по производствам ФССП для карточки результата.
       Показывает то, что ФССП реально отдаёт: количество, сумму, разбивку
       по типам взыскания и по основаниям окончания. #>
    param($Table)

    if ($Table -eq $null -or -not $Table.Parsed) { return '' }

    $lines = New-Object System.Collections.ArrayList
    # Подсказка о возможной связи с банкротством: если среди производств есть
    # оконченные по ст. 47 ФЗ-229 (в т.ч. ч.1 п.7 — признание гражданина
    # банкротом), ставим заметный маркер в начало сводки.
    $hasBankruptcy = $false
    foreach ($it in $Table.Items) {
        if ($it.Ending -match 'ст\.\s*47') { $hasBankruptcy = $true; break }
    }
    if ($hasBankruptcy) {
        [void]$lines.Add('⚠ ВНИМАНИЕ: есть производства, оконченные по ст. 47 — возможно, в связи с банкротством. Проверьте блок «Банкротство».')
    }
    [void]$lines.Add('Найдено производств: ' + $Table.Total)
    [void]$lines.Add('Общая сумма непогашенной задолженности: ' + (Format-FsspMoney $Table.Sum))

    # Действующие против оконченных
    $active = 0
    $closed = 0
    foreach ($it in $Table.Items) {
        if ($it.Ending -eq 'действует') { $active++ } else { $closed++ }
    }
    if ($active -gt 0) { [void]$lines.Add('Действующих: ' + $active) }
    if ($closed -gt 0) { [void]$lines.Add('Оконченных: ' + $closed) }

    # По типам взыскания
    if ($Table.ByType.Count -gt 0) {
        [void]$lines.Add('По типам взыскания:')
        foreach ($k in ($Table.ByType.Keys | Sort-Object)) {
            [void]$lines.Add('  • ' + $k + ' — ' + $Table.ByType[$k])
        }
    }

    # По основаниям окончания
    if ($Table.ByEnding.Count -gt 0) {
        [void]$lines.Add('По основаниям окончания:')
        foreach ($k in ($Table.ByEnding.Keys | Sort-Object)) {
            [void]$lines.Add('  • ' + $k + ' — ' + $Table.ByEnding[$k])
        }
    }

    return ($lines -join "`n")
}

function Get-FsspVerdict {
    <# По тексту ответа определяет статус: капча, ничего не найдено, есть записи, ошибка. #>
    param([string]$Data)

    $lower = ''
    if (-not [string]::IsNullOrEmpty($Data)) { $lower = $Data.ToLower() }

    if ($lower.Contains('неверн') -and $lower.Contains('код')) {
        return 'captcha_error'
    }
    if ($lower.Contains('captcha') -or $lower.Contains('введите код с картинки')) {
        return 'captcha'
    }
    if ($lower.Contains('выберите дату рождения') -or $lower.Contains('заполните фамилию') -or $lower.Contains('заполните имя')) {
        return 'need_data'
    }
    if ($lower.Contains('не найдено') -or $lower.Contains('ничего не найдено') -or $lower.Contains('empty')) {
        return 'not_found'
    }
    # Признаки таблицы с результатами
    if ($lower.Contains('<tr') -or $lower.Contains('должник') -or $lower.Contains('взыскател')) {
        return 'found'
    }
    if ($lower.Contains('error') -or $lower.Contains('ошибка')) {
        return 'error'
    }
    return 'unknown'
}

function Test-FsspDebtsCritical {
    <# Определяет, есть ли среди производств по долгам (variant 1) критичные типы
       взыскания: кредитные платежи, арест, имущественные взыскания.
       Розыск (variant 2) критичен и без этой проверки - она нужна только для долгов. #>
    param($Table)

    $keywords = @('кредит', 'арест', 'имуществен')

    if ($Table -eq $null -or -not $Table.Parsed) { return $false }
    foreach ($item in $Table.Items) {
        $t = ([string]$item.Type).ToLower()
        foreach ($kw in $keywords) {
            if ($t.Contains($kw)) { return $true }
        }
    }
    return $false
}

function Test-FsspTableBankruptcy {
    <# Есть ли среди производств ФССП производства, оконченные по ст. 47
       ФЗ-229 «Об исполнительном производстве». В т.ч. по ч.1 п.7 - признание
       гражданина банкротом. Если такие есть - это официально зафиксированный
       признак возможного банкротства, и его нужно отразить в блоке «Банкротство». #>
    param($Table)

    if ($Table -eq $null -or -not $Table.Parsed -or $Table.Items -eq $null) { return $false }
    foreach ($item in $Table.Items) {
        $e = ([string]$item.Ending).ToLower()
        if ($e -match 'ст\.?\s*47') { return $true }
    }
    return $false
}

function Set-FsspBankruptcyMarker {
    <# Если в долгах ФССП есть производства, оконченные по ст. 47 ФЗ-229
       (в т.ч. по ч.1 п.7 - признание гражданина банкротом), это официально
       зафиксированный признак банкротства. Дорисовываем блок «Банкротство»,
       чтобы он не оставался «не найдено» при факте банкротства в ФССП.
       Работает со списком результатов (ArrayList/массив). Возвращает списком
       (New-ArrayList), чтобы сохранить интерфейс добавления. #>
    param($Results)

    $arr = New-Object System.Collections.ArrayList
    foreach ($r in $Results) { [void]$arr.Add($r) }

    # Находим ФССП-долги
    $fsspDebtsRes = $null
    foreach ($item in $arr) { if ($item.Source -eq 'fssp_debts') { $fsspDebtsRes = $item; break } }

    if ($fsspDebtsRes -ne $null -and $fsspDebtsRes.Status -eq 'found' -and
        $fsspDebtsRes.Extra -ne $null -and $fsspDebtsRes.Extra.ContainsKey('Table') -and
        $fsspDebtsRes.Extra['Table'] -ne $null -and
        (Test-FsspTableBankruptcy -Table $fsspDebtsRes.Extra['Table'])) {

        $bkrFound = $false
        foreach ($item in $arr) {
            if ($item.Source -eq 'bankruptcy') {
                $item.Status   = 'found'
                $item.Critical = $true
                $marker = 'По данным ФССП имеются исполнительные производства, оконченные по ст. 47 ФЗ-229 (в т.ч. признание гражданина банкротом).'
                if ([string]::IsNullOrEmpty($item.Detail)) {
                    $item.Detail = $marker
                } elseif ($item.Detail -notmatch 'ст\.\s*47') {
                    $item.Detail = $marker + ' ' + $item.Detail
                }
                if ($item.Extra -eq $null) { $item.Extra = @{} }
                $item.Extra['FsspBankruptcy'] = $true
                $bkrFound = $true
                break
            }
        }
        if (-not $bkrFound) {
            # Банкротство не проверялось - добавляем запись
            [void]$arr.Add((New-SourceResult -Source 'bankruptcy' -Status 'found' -Critical $true `
                -Detail 'По данным ФССП имеются исполнительные производства, оконченные по ст. 47 ФЗ-229 (признак банкротства).' `
                -Extra @{ FsspBankruptcy = $true }))
        }
    }

    # Оборачиваем запятой: иначе PowerShell развернёт список в массив фиксированной
    # длины, и вызывающая сторона не сможет дальше делать .Add() (Collection was of
    # a fixed size).
    return ,$arr
}

function Start-FsspSearch {
    <# Запускает поиск. При капче возвращает статус captcha с картинкой
       и id, по которому потом можно продолжить. #>
    param($Person, [int]$Variant, [string]$SourceName)

    $full = Get-FullName $Person
    $params = Get-FsspParams -Person $Person -Variant $Variant

    # ФССП для физлица требует дату рождения. Без неё сразу отправляем в ручную проверку.
    $birth = ''
    if ($Person.ContainsKey('birth_date')) { $birth = [string]$Person['birth_date'] }
    if ([string]::IsNullOrEmpty($birth)) {
        return New-SourceResult -Source $SourceName -Status 'manual' `
            -Detail 'ФССП: для поиска физического лица нужна дата рождения. Укажите её или проверьте вручную' `
            -Link 'https://fssp.gov.ru/iss/ip' -Query $full
    }

    Wait-Polite
    $session = New-HttpSession
    if ($session -eq $null) {
        return New-SourceResult -Source $SourceName -Status 'error' -Detail 'Не удалось создать сессию для ФССП'
    }

    $body = ConvertTo-UrlEncoded $params
    $resp = Invoke-HttpPost -Url $script:FsspAjaxUrl -Body $body `
        -ContentType 'application/x-www-form-urlencoded; charset=UTF-8' `
        -Headers @{ 'X-Requested-With' = 'XMLHttpRequest' } `
        -Session $session -TimeoutSec 25

    if (-not $resp.Ok) {
        $hint = 'ФССП недоступен'
        if ($resp.StatusCode -gt 0) { $hint += ' (код ' + $resp.StatusCode + ')' }
        return New-SourceResult -Source $SourceName -Status 'error' `
            -Detail ($hint + '. Проверьте вручную на fssp.gov.ru') `
            -Link 'https://fssp.gov.ru/iss/ip' -Query $full
    }

    $parsed = ConvertFrom-FsspResponse -Text $resp.Text
    $verdict = Get-FsspVerdict -Data $parsed.Data

    # Отладка: сохраняем ответ ДО любой обработки
    Save-FsspDump -Stage 'search' -RawText $resp.Text -Data $parsed.Data -Source $SourceName

    if ($verdict -eq 'captcha') {
        $cap = Get-FsspCaptchaFromHtml -Html $parsed.Data
        if (-not [string]::IsNullOrEmpty($cap.Image) -and -not [string]::IsNullOrEmpty($cap.CodeId)) {
            # Перед добавлением вычищаем брошенные капчи
            Remove-StaleCaptchas

            $captchaId = [guid]::NewGuid().ToString('N')
            $script:FsspCaptchas[$captchaId] = @{
                Session   = $session
                Params    = $params
                Variant   = $Variant
                CodeId    = $cap.CodeId
                Image     = $cap.Image
                Source    = $SourceName
                Retries   = 0
                Created   = (Get-Date)
            }
            return New-SourceResult -Source $SourceName -Status 'captcha' `
                -Detail 'Требуется ввести код с картинки' -Query $full `
                -Extra @{ CaptchaId = $captchaId; ImageB64 = $cap.Image }
        }
        return New-SourceResult -Source $SourceName -Status 'manual' `
            -Detail 'ФССП требует капчу, картинку получить не удалось. Проверьте вручную' `
            -Link 'https://fssp.gov.ru/iss/ip' -Query $full
    }

    if ($verdict -eq 'not_found') {
        return New-SourceResult -Source $SourceName -Status 'not_found' `
            -Detail 'По данным ФССП записей не найдено' -Link 'https://fssp.gov.ru/iss/ip' -Query $full
    }

    if ($verdict -eq 'need_data') {
        return New-SourceResult -Source $SourceName -Status 'manual' `
            -Detail 'ФССП: не хватает данных для поиска. Проверьте вручную' `
            -Link 'https://fssp.gov.ru/iss/ip' -Query $full
    }

    if ($verdict -eq 'found') {
        # Разбираем таблицу и показываем сводку, а не обрезанный текст инструкции
        $table = ConvertFrom-FsspTable -Html $parsed.Data
        $summary = New-FsspSummaryDetail -Table $table

        $detail = ''
        if (-not [string]::IsNullOrEmpty($summary)) {
            $detail = 'ФССП: ' + $summary
        } else {
            # Таблица не разобралась - честно говорим, что смотреть на сайте
            $plain = Remove-HtmlTags $parsed.Data
            if ($plain.Length -gt 200) { $plain = $plain.Substring(0, 200) + '...' }
            $detail = 'ФССП: найдены записи. ' + $plain
        }

        # Долги (variant 1) критичны только если среди производств есть
        # критичные типы взыскания (кредитные платежи, арест, имущественные взыскания).
        # Розыск (variant 2) критичен всегда.
        $isCritical = ($Variant -eq 2)
        if ($Variant -eq 1) { $isCritical = Test-FsspDebtsCritical -Table $table }

        return New-SourceResult -Source $SourceName -Status 'found' -Critical $isCritical `
            -Detail $detail -Link 'https://fssp.gov.ru/iss/ip' -Query $full `
            -Extra @{ Count = $table.Total; Sum = $table.Sum; Table = $table }
    }

    return New-SourceResult -Source $SourceName -Status 'manual' `
        -Detail 'ФССП вернул неожиданный ответ. Проверьте вручную' `
        -Link 'https://fssp.gov.ru/iss/ip' -Query $full
}

function Test-FsspDebts {
    <# Долги по исполнительным производствам (variant 1). #>
    param($Person)
    return (Start-FsspSearch -Person $Person -Variant 1 -SourceName 'fssp_debts')
}

function Test-FsspWanted {
    <# Розыск должника (variant 2). Критичный источник. #>
    param($Person)
    return (Start-FsspSearch -Person $Person -Variant 2 -SourceName 'fssp_wanted')
}

function Resolve-FsspCaptcha {
    <# Продолжает поиск после ввода кода. При неверном коде запись сохраняется,
       чтобы можно было ввести код ещё раз. #>
    param([string]$CaptchaId, [string]$Code)

    if (-not $script:FsspCaptchas.ContainsKey($CaptchaId)) {
        return New-SourceResult -Source 'fssp_debts' -Status 'error' `
            -Detail 'Сессия капчи истекла. Повторите проверку'
    }

    $entry = $script:FsspCaptchas[$CaptchaId]

    $getParams = @{}
    foreach ($k in $entry.Params.Keys) { $getParams[$k] = $entry.Params[$k] }
    $getParams['code_id'] = $entry.CodeId
    $getParams['code'] = $Code

    $query = ConvertTo-UrlEncoded $getParams
    $url = $script:FsspAjaxUrl + '?' + $query

    $resp = $null
    # ФССП медленно отвечает на объёмный поиск долгов: три попытки с большим таймаутом.
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        $resp = Invoke-HttpGet -Url $url -Session $entry.Session -TimeoutSec 45 `
            -Headers @{ 'X-Requested-With' = 'XMLHttpRequest' }
        if ($resp.Ok) { break }
        if ($attempt -lt 3) { Start-Sleep -Seconds 3 }
    }

    if ($resp -eq $null -or -not $resp.Ok) {
        $script:FsspCaptchas.Remove($CaptchaId)
        $msg = 'Ошибка отправки кода капчи'
        if ($resp -ne $null -and -not [string]::IsNullOrEmpty($resp.Error)) { $msg += ': ' + $resp.Error }
        return New-SourceResult -Source $entry.Source -Status 'error' -Detail $msg
    }

    $parsed = ConvertFrom-FsspResponse -Text $resp.Text
    $verdict = Get-FsspVerdict -Data $parsed.Data

    # Отладка: это тот самый ответ, где должны быть данные производств
    Save-FsspDump -Stage 'after-captcha' -RawText $resp.Text -Data $parsed.Data -Source $entry.Source

    if ($verdict -eq 'captcha_error' -or $verdict -eq 'captcha') {
        # Код неверный - оставляем запись, отдаём ту же картинку для повтора.
        $entry.Retries = [int]$entry.Retries + 1
        $script:FsspCaptchas[$CaptchaId] = $entry
        $detail = 'Неверный код капчи, попробуйте ещё раз'
        if ($verdict -eq 'captcha_error') { $detail = 'Неверный код капчи, попробуйте ещё раз' }
        return New-SourceResult -Source $entry.Source -Status 'captcha' -Detail $detail `
            -Extra @{ CaptchaId = $CaptchaId; ImageB64 = $entry.Image; Retry = $true }
    }

    $script:FsspCaptchas.Remove($CaptchaId)

    if ($verdict -eq 'not_found') {
        return New-SourceResult -Source $entry.Source -Status 'not_found' `
            -Detail 'По данным ФССП записей не найдено' -Link 'https://fssp.gov.ru/iss/ip'
    }
    if ($verdict -eq 'found') {
        $table = ConvertFrom-FsspTable -Html $parsed.Data
        $summary = New-FsspSummaryDetail -Table $table

        $detail = ''
        if (-not [string]::IsNullOrEmpty($summary)) {
            $detail = 'ФССП: ' + $summary
        } else {
            $plain = Remove-HtmlTags $parsed.Data
            if ($plain.Length -gt 200) { $plain = $plain.Substring(0, 200) + '...' }
            $detail = 'ФССП: найдены записи. ' + $plain
        }

        # Долги (variant 1) критичны только если среди производств есть
        # критичные типы взыскания (кредитные платежи, арест, имущественные взыскания).
        # Розыск (variant 2) критичен всегда.
        $isCritical = ($entry.Variant -eq 2)
        if ($entry.Variant -eq 1) { $isCritical = Test-FsspDebtsCritical -Table $table }

        return New-SourceResult -Source $entry.Source -Status 'found' -Critical $isCritical `
            -Detail $detail -Link 'https://fssp.gov.ru/iss/ip' `
            -Extra @{ Count = $table.Total; Sum = $table.Sum; Table = $table }
    }

    return New-SourceResult -Source $entry.Source -Status 'manual' `
        -Detail 'ФССП вернул неожиданный ответ после ввода капчи. Проверьте вручную' `
        -Link 'https://fssp.gov.ru/iss/ip'
}

function Test-FsspApiAssist {
    <# Автоматическая проверка исполнительных производств ФССП через API-шлюз
       api-assist (fssp_api). Шлюз обходит капчу ФССП и отдаёт JSON по
       ФИО + дате рождения.

       Используется, когда задан ключ api-assist (тот же, что для банкротства/арбитража)
       И у человека есть дата рождения. Без ключа или без даты ФССП остаётся
       на текущем пути (с капчей/ручной проверкой).

       Возвращает New-SourceResult для 'fssp_debts':
       - found: есть производства; в Extra.Table - таблица (как у обычной ФССП,
                та же структура Number/Sum/Ending/Type), чтобы ст.47-маркер
                банкротства и рендер таблицы работали как раньше.
       - not_found: производств нет.
       - manual/error: шлюз не сработал/нет данных - вызывающая сторона решит,
         оставить ли это или пойти по обычному пути. #>
    param($Person, [string]$Key = '', [string]$Root = '')

    # Нужны ФИО и дата рождения (обязательные для шлюза).
    $last = ''; $first = ''; $middle = ''; $dob = ''
    if ($Person -ne $null) {
        if ($Person.ContainsKey('last_name')) { $last = ([string]$Person['last_name']).Trim() }
        if ($Person.ContainsKey('first_name')) { $first = ([string]$Person['first_name']).Trim() }
        if ($Person.ContainsKey('middle_name')) { $middle = ([string]$Person['middle_name']).Trim() }
        if ($Person.ContainsKey('birth_date')) { $dob = ([string]$Person['birth_date']).Trim() }
    }

    if ([string]::IsNullOrEmpty($last) -or [string]::IsNullOrEmpty($first) -or [string]::IsNullOrEmpty($dob)) {
        return New-SourceResult -Source 'fssp_debts' -Status 'manual' `
            -Detail 'Для авто-проверки ФССП через api-assist нужны ФИО и дата рождения' `
            -Link 'https://fssp.gov.ru/iss/ip' -Query ($last + ' ' + $first + ' ' + $middle)
    }
    if ([string]::IsNullOrWhiteSpace($Key)) {
        return New-SourceResult -Source 'fssp_debts' -Status 'manual' `
            -Detail 'Не задан ключ api-assist для авто-проверки ФССП' `
            -Link 'https://fssp.gov.ru/iss/ip' -Query ($last + ' ' + $first + ' ' + $middle)
    }

    Wait-Polite

    # Дату приводим к YYYY-MM-DD (шлюз понимает dd.mm.YYYY и YYYY-mm-dd).
    $dobParam = $dob
    if ($dob -match '^(\d{1,2})\.(\d{1,2})\.(\d{4})$') { $dobParam = $matches[3] + '-' + $matches[2].PadLeft(2,'0') + '-' + $matches[1].PadLeft(2,'0') }

    $base = 'https://service.api-assist.com/parser/fssp_api/search_fiz'
    $parts = New-Object System.Collections.ArrayList
    [void]$parts.Add('key=' + [System.Uri]::EscapeDataString($Key))
    [void]$parts.Add('lastName=' + [System.Uri]::EscapeDataString($last))
    [void]$parts.Add('firstName=' + [System.Uri]::EscapeDataString($first))
    if (-not [string]::IsNullOrEmpty($middle)) { [void]$parts.Add('patronymic=' + [System.Uri]::EscapeDataString($middle)) }
    [void]$parts.Add('dob=' + [System.Uri]::EscapeDataString($dobParam))
    $url = $base + '?' + ($parts -join '&')

    $resp = $null
    try { $resp = Invoke-HttpGet -Url $url -TimeoutSec 30 -Headers @{ 'Accept' = 'application/json' } }
    catch {
        return New-SourceResult -Source 'fssp_debts' -Status 'manual' `
            -Detail 'Ошибка обращения к api-assist (ФССП): ' + $_.Exception.Message `
            -Link 'https://fssp.gov.ru/iss/ip' -Query ($last + ' ' + $first)
    }
    if ($resp -eq $null -or -not $resp.Ok) {
        return New-SourceResult -Source 'fssp_debts' -Status 'manual' `
            -Detail 'api-assist (ФССП) не ответил на запрос' -Link 'https://fssp.gov.ru/iss/ip' -Query ($last + ' ' + $first)
    }

    try { $data = ConvertFrom-Json -InputObject $resp.Text -ErrorAction Stop } catch {
        return New-SourceResult -Source 'fssp_debts' -Status 'manual' `
            -Detail 'Ответ api-assist (ФССП) не разобран' -Link 'https://fssp.gov.ru/iss/ip' -Query ($last + ' ' + $first)
    }

    if ($data.PSObject.Properties.Name -contains 'done' -and [int]$data.done -ne 1) {
        $err = 'api-assist (ФССП): запрос не выполнен'
        if ($data.PSObject.Properties.Name -contains 'error' -and -not [string]::IsNullOrEmpty([string]$data.error)) { $err += ': ' + [string]$data.error }
        return New-SourceResult -Source 'fssp_debts' -Status 'manual' `
            -Detail $err -Link 'https://fssp.gov.ru/iss/ip' -Query ($last + ' ' + $first)
    }
    if ($data.PSObject.Properties.Name -contains 'error' -and -not [string]::IsNullOrEmpty([string]$data.error)) {
        return New-SourceResult -Source 'fssp_debts' -Status 'manual' `
            -Detail ('api-assist (ФССП): ' + [string]$data.error) -Link 'https://fssp.gov.ru/iss/ip' -Query ($last + ' ' + $first)
    }

    $productions = @()
    if ($data.PSObject.Properties.Name -contains 'result' -and $data.result -ne $null) { $productions = @($data.result) }

    # Фильтр по точному ФИО и дате рождения (чтобы отсечь однофамильцев)
    $needle = Get-NormalizedText ($last + ' ' + $first + ' ' + $middle)
    $dobNorm = ($dobParam -replace '[^\d]', '')
    $matched = New-Object System.Collections.ArrayList
    $sumTotal = 0.0
    foreach ($p in $productions) {
        $dName = ''
        if ($p.PSObject.Properties.Name -contains 'debtor_name') { $dName = [string]$p.debtor_name }
        $dDob = ''
        if ($p.PSObject.Properties.Name -contains 'debtor_dob') { $dDob = ([string]$p.debtor_dob) -replace '[^\d]', '' }
        $nameOk = $false
        if (-not [string]::IsNullOrEmpty($dName)) {
            $dh = Get-NormalizedText $dName
            $nameOk = ($dh.Contains($needle) -or $needle.Contains($dh))
        }
        $dobOk = ($dDob -eq $dobNorm)
        if ($nameOk -and $dobOk) { [void]$matched.Add($p) }
    }

    if (@($matched).Count -eq 0) {
        return New-SourceResult -Source 'fssp_debts' -Status 'not_found' `
            -Detail 'В ФССП исполнительных производств не найдено (api-assist)' `
            -Link 'https://fssp.gov.ru/iss/ip' -Query ($last + ' ' + $first + ' ' + $dob)
    }

    # Строим таблицу в формате обычной ФССП (Number/Sum/Ending/Type) для рендера и ст.47.
    $items = New-Object System.Collections.ArrayList
    $byEnding = @{}
    foreach ($p in $matched) {
        $num = ''; if ($p.PSObject.Properties.Name -contains 'process_title') { $num = [string]$p.process_title }
        $ending = ''; if ($p.PSObject.Properties.Name -contains 'stop_reason') { $ending = [string]$p.stop_reason }
        $type = ''
        $sum = 0.0
        if ($p.PSObject.Properties.Name -contains 'subjects') {
            foreach ($s in @($p.subjects)) {
                if ($s -eq $null -or -not $s.PSObject.Properties.Name -contains 'title') { continue }
                $st = ([string]$s.title).Trim()
                # Сумма долга - отдельная подпись, кладём в сумму.
                if ($st -match 'Сумма долга' -and $s.PSObject.Properties.Name -contains 'sum') {
                    try {
                        $sumStr = (([string]$s.sum) -replace '[^\d\.]','').Trim('.')
                        if (-not [string]::IsNullOrEmpty($sumStr)) { $sum = [double]::Parse($sumStr, [Globalization.CultureInfo]::InvariantCulture) }
                    } catch { $sum = 0.0 }
                }
                # Предмет исполнения - первая не-служебная подпись (не «Сумма долга»,
                # «Остаток долга…», «Исполнительский сбор/пошлина»). document_type при
                # этом - это реквизиты документа (судебный приказ и т.п.), не предмет.
                if ([string]::IsNullOrEmpty($type) -and
                    $st -notmatch 'Сумма долга' -and
                    $st -notmatch 'Остаток долга' -and
                    $st -notmatch 'Исполнительск\S+ сбор' -and
                    $st -notmatch 'Исполнительская пошлина') {
                    $type = $st
                }
            }
        }
        $sumTotal += $sum
        if (-not [string]::IsNullOrEmpty($ending)) {
            $keyIdx = ($byEnding.Keys | Where-Object { $_ -eq $ending } | Select-Object -First 1)
            if ($null -eq $keyIdx) { $byEnding[$ending] = 1 } else { $byEnding[$ending] = [int]$byEnding[$ending] + 1 }
        }
        [void]$items.Add([pscustomobject]@{ Number = $num; Sum = $sum; Ending = $ending; Type = $type })
    }

    $table = [pscustomobject]@{
        Total = @($matched).Count
        Sum   = $sumTotal
        Items = @($items)
        ByType = @{}
        ByEnding = $byEnding
        Parsed = $true
    }

    $detail = 'В ФССП найдено исполнительных производств: ' + @($matched).Count + ', общая сумма: ' + (Format-FsspMoney $table.Sum) + ' (api-assist)'

    # Критичность: долги по ФССП критичны, если среди производств есть критичные
    # типы взыскания (кредитные платежи, арест, имущественные взыскания) - то же,
    # что делает обычный путь (Test-FsspDebtsCritical). Тогда риск сразу ВЫСОКИЙ.
    $isCritical = Test-FsspDebtsCritical -Table $table

    return New-SourceResult -Source 'fssp_debts' -Status 'found' -Critical $isCritical `
        -Detail $detail -Link 'https://fssp.gov.ru/iss/ip' -Query ($last + ' ' + $first + ' ' + $dob) `
        -Extra @{ Count = @($matched).Count; Sum = $sumTotal; Table = $table; Mode = 'api_assist'; Source = 'api_assist' }
}

function Test-FsspWantedApiAssist {
    <# Автоматическая проверка розыска должника ФССП через API-шлюз api-assist
       (fssp_search_api). Отдельный метод реестра розыска: ищет по ФИО.

       Используется, когда задан ключ api-assist. Без ключа розыск остаётся
       на обычном пути (капча/ручная проверка). Возвращает New-SourceResult
       для 'fssp_wanted':
       - found: найден в розыске (критичный источник)
       - not_found: в розыске не найден
       - manual/error: шлюз не сработал/нет данных. #>
    param($Person, [string]$Key = '', [string]$Root = '')

    $last = ''; $first = ''; $middle = ''
    if ($Person -ne $null) {
        if ($Person.ContainsKey('last_name')) { $last = ([string]$Person['last_name']).Trim() }
        if ($Person.ContainsKey('first_name')) { $first = ([string]$Person['first_name']).Trim() }
        if ($Person.ContainsKey('middle_name')) { $middle = ([string]$Person['middle_name']).Trim() }
    }

    if ([string]::IsNullOrEmpty($last) -or [string]::IsNullOrEmpty($first)) {
        return New-SourceResult -Source 'fssp_wanted' -Status 'manual' `
            -Detail 'Для авто-проверки розыска ФССП нужны ФИО' -Link 'https://fssp.gov.ru/iss/ip' -Query ($last + ' ' + $first)
    }
    if ([string]::IsNullOrWhiteSpace($Key)) {
        return New-SourceResult -Source 'fssp_wanted' -Status 'manual' `
            -Detail 'Не задан ключ api-assist для авто-проверки розыска' -Link 'https://fssp.gov.ru/iss/ip' -Query ($last + ' ' + $first)
    }

    Wait-Polite

    $url = 'https://service.api-assist.com/parser/fssp_search_api/?key=' + [System.Uri]::EscapeDataString($Key) +
           '&lastName=' + [System.Uri]::EscapeDataString($last) +
           '&firstName=' + [System.Uri]::EscapeDataString($first)
    if (-not [string]::IsNullOrEmpty($middle)) { $url += '&patronymic=' + [System.Uri]::EscapeDataString($middle) }

    $resp = $null
    try { $resp = Invoke-HttpGet -Url $url -TimeoutSec 30 -Headers @{ 'Accept' = 'application/json' } }
    catch {
        return New-SourceResult -Source 'fssp_wanted' -Status 'manual' `
            -Detail 'Ошибка обращения к api-assist (розыск): ' + $_.Exception.Message -Link 'https://fssp.gov.ru/iss/ip' -Query ($last + ' ' + $first)
    }
    if ($resp -eq $null -or -not $resp.Ok) {
        return New-SourceResult -Source 'fssp_wanted' -Status 'manual' `
            -Detail 'api-assist (розыск) не ответил' -Link 'https://fssp.gov.ru/iss/ip' -Query ($last + ' ' + $first)
    }

    try { $data = ConvertFrom-Json -InputObject $resp.Text -ErrorAction Stop } catch {
        return New-SourceResult -Source 'fssp_wanted' -Status 'manual' `
            -Detail 'Ответ api-assist (розыск) не разобран' -Link 'https://fssp.gov.ru/iss/ip' -Query ($last + ' ' + $first)
    }

    if ($data.PSObject.Properties.Name -contains 'success' -and [int]$data.success -ne 1) {
        $err = 'api-assist (розыск): запрос не выполнен'
        if ($data.PSObject.Properties.Name -contains 'error') { $err += ': ' + [string]$data.error }
        return New-SourceResult -Source 'fssp_wanted' -Status 'manual' -Detail $err -Link 'https://fssp.gov.ru/iss/ip' -Query ($last + ' ' + $first)
    }
    if ($data.PSObject.Properties.Name -contains 'error' -and -not [string]::IsNullOrEmpty([string]$data.error)) {
        return New-SourceResult -Source 'fssp_wanted' -Status 'manual' `
            -Detail ('api-assist (розыск): ' + [string]$data.error) -Link 'https://fssp.gov.ru/iss/ip' -Query ($last + ' ' + $first)
    }

    $records = @()
    if ($data.PSObject.Properties.Name -contains 'result' -and $data.result -ne $null) { $records = @($data.result) }

    # Фильтр по точному ФИО (отсекаем однофамильцев)
    $needle = Get-NormalizedText ($last + ' ' + $first + ' ' + $middle)
    $matched = @()
    foreach ($rc in $records) {
        $dName = ''
        if ($rc.PSObject.Properties.Name -contains 'debtor_name') { $dName = [string]$rc.debtor_name }
        if ([string]::IsNullOrEmpty($dName)) { continue }
        $dh = Get-NormalizedText $dName
        if ($dh.Contains($needle) -or $needle.Contains($dh)) { $matched += $rc }
    }

    $total = @($matched).Count
    $totalAll = 0
    if ($data.PSObject.Properties.Name -contains 'total_rows_count') { [int]::TryParse([string]$data.total_rows_count, [ref]$totalAll) | Out-Null }

    if ($total -eq 0) {
        $detail = 'В розыске ФССП должник не найден'
        if ($totalAll -gt 0) { $detail = 'В розыске ФССП найдено записей по запросу: ' + $totalAll + ', но точного совпадения нет - это однофамильцы' }
        return New-SourceResult -Source 'fssp_wanted' -Status 'not_found' `
            -Detail $detail -Link 'https://fssp.gov.ru/iss/ip' -Query ($last + ' ' + $first)
    }

    $names = @($matched | ForEach-Object { if ($_.PSObject.Properties.Name -contains 'search_title') { [string]$_.search_title } })
    $detail = 'Должник найден в розыске ФССП (api-assist). Найдено записей: ' + $total + '. ' + ($names -join '; ')

    return New-SourceResult -Source 'fssp_wanted' -Status 'found' -Critical $true `
        -Detail $detail -Link 'https://fssp.gov.ru/iss/ip' -Query ($last + ' ' + $first) `
        -Extra @{ Mode = 'api_assist'; Count = $total }
}
