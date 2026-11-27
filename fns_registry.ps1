# Модуль проверки по реестрам ФНС: дисквалифицированные лица и обеспечительные меры.
#
# Оба сервиса живут на service.nalog.ru и работают через одинаковую схему:
#   1. GET страницы сервиса - получаем cookie сессии
#   2. POST на <сервис>-proc.json с телом формы - получаем JSON
# Капчи нет, авторизации нет - это открытые данные ФНС.
#
# Проверено вживую 13.11.2026:
#   РДЛ: POST service.nalog.ru/disqualified-proc.json, тело query=<ФИО или ИНН>
#        -> {rowCount, data:[{ФИО, ДатаРожд, НаимОрг, Должность, ДисквСрок,
#                            ДатаНачДискв, ДатаКонДискв, КвалификацияТекст}]}
#   РОМ: POST service.nalog.ru/rom/search-proc.json, тело query=<ИНН>
#        -> {rowCount, data:[...]}, принимает ТОЛЬКО ИНН из 10 или 12 цифр
#
# РДЛ ищет и по ФИО, и по ИНН юрлица (наименованию). РОМ - только по ИНН.

$script:RdlPage = 'https://service.nalog.ru/disqualified.do'
$script:RdlApi = 'https://service.nalog.ru/disqualified-proc.json'
$script:RomPage = 'https://service.nalog.ru/rom/'
$script:RomApi = 'https://service.nalog.ru/rom/search-proc.json'

function Invoke-FnsSearch {
    <# Общая обёртка для сервисов ФНС на service.nalog.ru.
       Открывает страницу (cookie), затем POST на -*proc.json.
       Возвращает: Ok, Total, Items, Error. #>
    param(
        [string]$PageUrl,
        [string]$ApiUrl,
        [hashtable]$FormData,
        [string]$Referer,
        [int]$TimeoutSec = 25
    )

    $result = [pscustomobject]@{
        Ok    = $false
        Total = 0
        Items = @()
        Error = ''
    }

    $session = New-HttpSession
    if ($session -eq $null) {
        $result.Error = 'Не удалось создать сессию'
        return $result
    }

    # Шаг 1: страница сервиса - нужны cookie
    $opened = Invoke-HttpGet -Url $PageUrl -Session $session -TimeoutSec 20
    if (-not $opened.Ok) {
        $why = 'нет связи'
        if ($opened.StatusCode -gt 0) { $why = 'HTTP ' + $opened.StatusCode }
        elseif (-not [string]::IsNullOrEmpty($opened.Error)) { $why = $opened.Error }
        $result.Error = 'Сервис ФНС недоступен: ' + $why
        return $result
    }

    # Шаг 2: поиск
    $body = ConvertTo-UrlEncoded $FormData
    $ref = $(if ([string]::IsNullOrEmpty($Referer)) { $PageUrl } else { $Referer })
    $resp = Invoke-HttpPost -Url $ApiUrl -Body $body -Session $session `
        -Headers @{ 'X-Requested-With' = 'XMLHttpRequest'; 'Referer' = $ref } `
        -TimeoutSec $TimeoutSec

    if (-not $resp.Ok) {
        $why = $resp.Error
        if ([string]::IsNullOrEmpty($why)) { $why = 'HTTP ' + $resp.StatusCode }
        $result.Error = 'Поиск не выполнен: ' + $why
        return $result
    }

    $data = $null
    try {
        $data = ConvertFrom-Json -InputObject $resp.Text -ErrorAction Stop
    } catch {
        $result.Error = 'Ответ ФНС не разобран как JSON'
        return $result
    }

    # ФНС может вернуть ошибку валидации в 200-ответе
    if ($data.PSObject.Properties.Name -contains 'STATUS' -and [string]$data.STATUS -eq '400') {
        $msg = 'некорректный запрос'
        if ($data.PSObject.Properties.Name -contains 'ERRORS' -and $data.ERRORS -ne $null) {
            $first = @($data.ERRORS.PSObject.Properties)[0]
            if ($first -ne $null -and $first.Value -ne $null) {
                $msg = (@($first.Value) -join '; ')
            }
        }
        $result.Error = 'ФНС отклонил запрос: ' + $msg
        return $result
    }

    $total = 0
    if ($data.PSObject.Properties.Name -contains 'rowCount') { $total = [int]$data.rowCount }
    $items = @()
    if ($data.PSObject.Properties.Name -contains 'data' -and $data.data -ne $null) {
        $items = @($data.data)
    }

    $result.Ok = $true
    $result.Total = $total
    $result.Items = $items
    return $result
}

# ---------------------------------------------------------------- РДЛ

function Test-Disqualified {
    <# Проверка в реестре дисквалифицированных лиц ФНС.
       Ищет по ФИО физлица. Если у человека есть действующая дисквалификация -
       это критичный признак: он не вправе занимать руководящие должности. #>
    param($Person)

    $full = Get-FullName $Person
    if ([string]::IsNullOrEmpty($full)) {
        return New-SourceResult -Source 'disqualified' -Status 'error' `
            -Detail 'Нет ФИО для проверки в реестре дисквалифицированных лиц'
    }

    Wait-Polite

    $res = Invoke-FnsSearch -PageUrl $script:RdlPage -ApiUrl $script:RdlApi `
        -FormData @{ query = $full; page = '1'; pageSize = '10' }

    if (-not $res.Ok) {
        return New-SourceResult -Source 'disqualified' -Status 'manual' `
            -Detail ('РДЛ: ' + $res.Error + '. Проверьте вручную на service.nalog.ru') `
            -Link $script:RdlPage -Query $full
    }

    if ($res.Total -eq 0) {
        return New-SourceResult -Source 'disqualified' -Status 'not_found' `
            -Detail 'В реестре дисквалифицированных лиц не найден' `
            -Link $script:RdlPage -Query $full
    }

    # Есть записи. Сверяем ФИО целиком, чтобы не поймать однофамильцев.
    $needle = Get-NormalizedText $full
    $matches = @()
    foreach ($item in $res.Items) {
        $itemFio = ''
        if ($item.PSObject.Properties.Name -contains 'ФИО') { $itemFio = [string]$item.ФИО }
        if ([string]::IsNullOrEmpty($itemFio)) { continue }
        $hay = Get-NormalizedText $itemFio
        if ($hay -eq $needle -or $hay.Contains($needle) -or $needle.Contains($hay)) {
            $matches += $item
        }
    }

    if ($matches.Count -eq 0) {
        return New-SourceResult -Source 'disqualified' -Status 'not_found' `
            -Detail ('В реестре найдено записей по запросу: ' + $res.Total + ', но точного совпадения ФИО нет - это однофамильцы') `
            -Link $script:RdlPage -Query $full
    }

    # Разбираем первую запись: срок, организация, статья
    $m = $matches[0]
    $fio = [string]$m.ФИО
    $org = ''
    $dolzhnost = ''
    $srok = ''
    $dateEnd = ''
    $article = ''

    if ($m.PSObject.Properties.Name -contains 'НаимОрг') { $org = [string]$m.НаимОрг }
    if ($m.PSObject.Properties.Name -contains 'Должность') { $dolzhnost = [string]$m.Должность }
    if ($m.PSObject.Properties.Name -contains 'ДисквСрок') { $srok = [string]$m.ДисквСрок }
    if ($m.PSObject.Properties.Name -contains 'КвалификацияТекст') { $article = [string]$m.КвалификацияТекст }
    if ($m.PSObject.Properties.Name -contains 'ДатаКонДискв') {
        $d = ConvertTo-DateRu ([string]$m.ДатаКонДискв)
        if (-not [string]::IsNullOrEmpty($d)) { $dateEnd = $d }
    }

    # Действует ли дисквалификация сейчас
    $isActive = $false
    if (-not [string]::IsNullOrEmpty($dateEnd)) {
        $parsed = [datetime]::MinValue
        if ([datetime]::TryParseExact($dateEnd, 'dd.MM.yyyy', [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$parsed)) {
            $isActive = ($parsed -ge (Get-Date).Date)
        }
    }

    $lines = New-Object System.Collections.ArrayList
    [void]$lines.Add('Дисквалификация: ' + $fio)
    if (-not [string]::IsNullOrEmpty($org)) {
        $d = ''
        if (-not [string]::IsNullOrEmpty($dolzhnost)) { $d = ' (' + $dolzhnost + ')' }
        [void]$lines.Add('Организация: ' + $org + $d)
    }
    if (-not [string]::IsNullOrEmpty($srok)) { [void]$lines.Add('Срок: ' + $srok) }
    if (-not [string]::IsNullOrEmpty($article)) { [void]$lines.Add('Основание: ' + $article) }
    if (-not [string]::IsNullOrEmpty($dateEnd)) {
        if ($isActive) {
            [void]$lines.Add('Действует до: ' + $dateEnd + ' (ДЕЙСТВУЕТ)')
        } else {
            [void]$lines.Add('Закончилась: ' + $dateEnd)
        }
    }
    if ($matches.Count -gt 1) { [void]$lines.Add('Всего записей по этому ФИО: ' + $matches.Count) }

    return New-SourceResult -Source 'disqualified' -Status 'found' `
        -Critical $isActive `
        -Detail ($lines -join '; ') -Link $script:RdlPage -Query $full `
        -Extra @{ Count = $matches.Count; Active = $isActive; DateEnd = $dateEnd }
}

# ---------------------------------------------------------------- Обеспечительные меры

function Test-RestraintMeasures {
    <# Проверка в реестре обеспечительных мер ФНС.
       Это меры налогового органа (арест имущества, приостановление операций
       по счетам) - серьёзный признак при оценке риска.
       Ищет ТОЛЬКО по ИНН: сервис принимает 10 или 12 цифр, ФИО не понимает. #>
    param($Person)

    $inn = ''
    if ($Person.ContainsKey('inn')) { $inn = ([string]$Person['inn']).Trim() }
    $digits = ($inn -replace '[^\d]', '')

    $full = Get-FullName $Person

    if ([string]::IsNullOrEmpty($digits)) {
        return New-SourceResult -Source 'restraint' -Status 'manual' `
            -Detail 'Обеспечительные меры: нужен ИНН - сервис ФНС не ищет по ФИО' `
            -Link $script:RomPage -Query $full
    }
    if ($digits.Length -ne 10 -and $digits.Length -ne 12) {
        return New-SourceResult -Source 'restraint' -Status 'manual' `
            -Detail 'Обеспечительные меры: ИНН должен быть из 10 или 12 цифр' `
            -Link $script:RomPage -Query $inn
    }

    Wait-Polite

    $res = Invoke-FnsSearch -PageUrl $script:RomPage -ApiUrl $script:RomApi `
        -FormData @{ query = $digits; page = '1'; pageSize = '10' } -Referer $script:RomPage

    if (-not $res.Ok) {
        return New-SourceResult -Source 'restraint' -Status 'manual' `
            -Detail ('Обеспечительные меры: ' + $res.Error + '. Проверьте вручную на service.nalog.ru/rom') `
            -Link $script:RomPage -Query $inn
    }

    if ($res.Total -eq 0) {
        return New-SourceResult -Source 'restraint' -Status 'not_found' `
            -Detail 'В реестре обеспечительных мер записей нет' `
            -Link $script:RomPage -Query $inn
    }

    # Есть записи - собираем сведения по первой
    $m = $res.Items[0]
    $lines = New-Object System.Collections.ArrayList
    [void]$lines.Add('Обеспечительные меры найдены')

    # Поля могут называться по-разному; берём то, что есть
    foreach ($field in @('НаимОрг', 'НаименованиеОрг', 'Наименование', 'ФИО', 'ИНН', 'Инн')) {
        if ($m.PSObject.Properties.Name -contains $field) {
            $v = [string]$m.$field
            if (-not [string]::IsNullOrWhiteSpace($v)) {
                $label = $(if ($field -match 'Наим|Наимен') { 'Организация' } elseif ($field -match 'ФИО') { 'ФИО' } else { 'ИНН' })
                [void]$lines.Add($label + ': ' + $v.Trim())
            }
        }
    }
    foreach ($field in @('ДатаРеш', 'ДатаРешения', 'Дата', 'Решение')) {
        if ($m.PSObject.Properties.Name -contains $field) {
            $v = [string]$m.$field
            if (-not [string]::IsNullOrWhiteSpace($v)) {
                $d = ConvertTo-DateRu $v
                if ([string]::IsNullOrEmpty($d)) { $d = $v.Trim() }
                [void]$lines.Add('Решение о принятии мер: ' + $d)
                break
            }
        }
    }
    foreach ($field in @('НомРеш', 'НомерРешение', 'Номер')) {
        if ($m.PSObject.Properties.Name -contains $field) {
            $v = [string]$m.$field
            if (-not [string]::IsNullOrWhiteSpace($v)) { [void]$lines.Add('Номер решения: ' + $v.Trim()); break }
        }
    }

    if ($res.Total -gt 1) { [void]$lines.Add('Всего записей: ' + $res.Total) }

    return New-SourceResult -Source 'restraint' -Status 'found' -Critical $true `
        -Detail ($lines -join '; ') -Link $script:RomPage -Query $inn `
        -Extra @{ Count = $res.Total }
}
