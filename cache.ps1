# Модуль кэша результатов ФССП.
#
# Зачем. ФССП требует капчу на каждый запрос, а капча - это ручной ввод.
# Если одного человека проверяют повторно (например, уточняют данные или
# возвращаются к контрагенту через неделю), вводить код заново бессмысленно:
# сведения в реестре меняются не мгновенно.
#
# Что храним. Только результаты ФССП: наличие долгов и розыска, текст для отчёта.
# Остальные источники не кэшируются - они отвечают без капчи, и их выгоднее
# спросить заново, чтобы не показывать устаревшие данные.
#
# Ключ кэша - человек: ФИО + дата рождения. ИНН в ключ не входит: ФССП ищет
# по ФИО и дате, а один и тот же человек может быть проверен с ИНН и без.
#
# Персональные данные. Кэш лежит в файле рядом с программой и содержит ФИО.
# Поэтому:
#   - срок жизни ограничен (по умолчанию 24 часа, как договорились);
#   - файл с правами только для текущего пользователя (где система это умеет);
#   - старые записи вычищаются при каждом обращении, чтобы не копить;
#   - кэш можно отключить флагом -NoCache или очистить вручную.

$script:CacheFile = 'fssp_cache.json'
$script:CacheTtlHours = 24
$script:CacheEnabled = $true
# Версия схемы/логики ФССП в кэше. Поднимается при изменении разбора ФССП
# (например, как при смене колонки на «предмет исполнения»). При изменении
# версии весь старый кэш становится недействительным - проверки ФССП проходят
# заново, и старые (неверно разобранные) записи не показываются.
$script:CacheSchemaVersion = 3

function Get-CachePath {
    <# Путь к файлу кэша: рядом с программой. #>
    param([string]$Root)

    if ([string]::IsNullOrEmpty($Root)) {
        $Root = $PSScriptRoot
        if ([string]::IsNullOrEmpty($Root)) { $Root = (Get-Location).Path }
    }
    return (Join-Path $Root $script:CacheFile)
}

function Get-PersonCacheKey {
    <# Ключ кэша по человеку: ФИО + дата рождения, нормализованные.
       ИНН намеренно не входит - ФССП по нему не ищет. #>
    param($Person)

    $full = Get-FullName $Person
    $birth = ''
    if ($Person.ContainsKey('birth_date')) { $birth = ([string]$Person['birth_date']).Trim() }

    if ([string]::IsNullOrEmpty($full) -or [string]::IsNullOrEmpty($birth)) {
        return $null
    }

    $norm = (Get-NormalizedText $full) + '|' + $birth
    return $norm
}

function Read-FsspCache {
    <# Читает кэш с диска. Возвращает hashtable: ключ -> запись.
       Битый файл не роняет программу - просто начинаем с пустого кэша. #>
    param([string]$Root)

    $path = Get-CachePath -Root $Root
    $cache = @{}

    if (-not (Test-Path -LiteralPath $path)) { return $cache }

    try {
        $raw = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
        if ([string]::IsNullOrWhiteSpace($raw)) { return $cache }

        $data = ConvertFrom-Json -InputObject $raw -ErrorAction Stop
        if ($data -eq $null) { return $cache }

        # Формат: { "записи": { "ключ": { ... } }, "версия": 1 }
        # Схема версии: если файл был сохранён другой версией логики ФССП,
        # весь кэш считаем устаревшим и начинаем заново (старые записи могли
        # быть разобраны иначе, им нельзя доверять).
        if ($data.PSObject.Properties.Name -contains 'version') {
            $fileVersion = 0
            [int]::TryParse([string]$data.version, [ref]$fileVersion) | Out-Null
            if ($fileVersion -ne $script:CacheSchemaVersion) { return $cache }
        } else {
            return $cache
        }

        $entries = $null
        if ($data.PSObject.Properties.Name -contains 'records') { $entries = $data.records }
        elseif ($data.PSObject.Properties.Name -contains 'записи') { $entries = $data.записи }

        if ($entries -eq $null) { return $cache }

        foreach ($prop in $entries.PSObject.Properties) {
            $cache[$prop.Name] = $prop.Value
        }
    } catch {
        # Повреждённый кэш - не повод падать. Начинаем заново.
        return @{}
    }

    return $cache
}

function Save-FsspCache {
    <# Записывает кэш на диск, предварительно вычистив просроченные записи.
       Кодировка UTF-8 без BOM: файл читает только программа. #>
    param([hashtable]$Cache, [string]$Root)

    $path = Get-CachePath -Root $Root
    $now = Get-Date

    # Чистим просроченное и битое
    $clean = @{}
    foreach ($key in @($Cache.Keys)) {
        $entry = $Cache[$key]
        if ($entry -eq $null) { continue }

        $savedAt = $null
        try {
            if ($entry.PSObject.Properties.Name -contains 'saved_at') {
                $savedAt = [datetime]::Parse([string]$entry.saved_at, [System.Globalization.CultureInfo]::InvariantCulture)
            }
        } catch { $savedAt = $null }

        if ($savedAt -eq $null) { continue }
        if (($now - $savedAt).TotalHours -gt $script:CacheTtlHours) { continue }

        $clean[$key] = $entry
    }

    try {
        $payload = [pscustomobject]@{
            version   = $script:CacheSchemaVersion
            ttl_hours = $script:CacheTtlHours
            records   = $clean
        }
        $json = ConvertTo-Json -InputObject $payload -Depth 8
        $enc = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText($path, $json, $enc)

        # Права только для владельца - где система это поддерживает
        try {
            if ($env:OS -eq 'Windows_NT') {
                $acl = Get-Acl -LiteralPath $path
                $acl.SetAccessRuleProtection($true, $false)
                $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
                $rule = New-Object System.Security.AccessControl.FileSystemAccessRule(
                    $me, 'FullControl', 'Allow')
                $acl.SetAccessRule($rule)
                Set-Acl -LiteralPath $path -AclObject $acl
            } else {
                [System.IO.File]::SetUnixFileMode($path, [System.IO.UnixFileMode]'UserRead, UserWrite')
            }
        } catch { }
    } catch {
        # Не смогли записать кэш - не беда, работаем без него
    }
}

function Get-FsspFromCache {
    <# Возвращает закэшированный результат ФССП для источника или $null.
       Проверяет срок жизни записи. #>
    param([hashtable]$Cache, [string]$Key, [string]$Source)

    if (-not $script:CacheEnabled) { return $null }
    if ([string]::IsNullOrEmpty($Key)) { return $null }
    if ($Cache -eq $null -or -not $Cache.ContainsKey($Key)) { return $null }

    $entry = $Cache[$Key]
    if ($entry -eq $null) { return $null }

    # Срок жизни
    $savedAt = $null
    try {
        if ($entry.PSObject.Properties.Name -contains 'saved_at') {
            $savedAt = [datetime]::Parse([string]$entry.saved_at, [System.Globalization.CultureInfo]::InvariantCulture)
        }
    } catch { $savedAt = $null }

    if ($savedAt -eq $null) { return $null }
    if (((Get-Date) - $savedAt).TotalHours -gt $script:CacheTtlHours) { return $null }

    # Ищем результат нужного источника
    if (-not ($entry.PSObject.Properties.Name -contains 'sources')) { return $null }
    $sources = $entry.sources
    if ($sources -eq $null -or -not ($sources.PSObject.Properties.Name -contains $Source)) { return $null }

    $stored = $sources.$Source
    if ($stored -eq $null) { return $null }

    # Кэшируем ТОЛЬКО окончательные результаты. Капчу и ошибки не кэшируем:
    # их надо получать заново, иначе программа будет вечно показывать «недоступен».
    $status = ''
    if ($stored.PSObject.Properties.Name -contains 'status') { $status = [string]$stored.status }
    if ($status -ne 'found' -and $status -ne 'not_found') { return $null }

    $detail = ''
    if ($stored.PSObject.Properties.Name -contains 'detail') { $detail = [string]$stored.detail }

    $ageHours = [Math]::Round(((Get-Date) - $savedAt).TotalHours, 1)

    # Восстанавливаем таблицу производств (если она была сохранена) — чтобы
    # у результата из кэша кнопка «Подробно» и развёрнутый список работали.
    $extra = @{ FromCache = $true; CachedAt = $savedAt.ToString('yyyy-MM-ddTHH:mm:ss'); AgeHours = $ageHours }
    if ($stored.PSObject.Properties.Name -contains 'table' -and $stored.table -ne $null) {
        $tc = $stored.table
        $items = @()
        if ($tc.PSObject.Properties.Name -contains 'Items') { $items = @($tc.Items) }
        $extra['Table'] = [pscustomobject]@{
            Total = $(if ($tc.PSObject.Properties.Name -contains 'Total') { $tc.Total } else { @($items).Count })
            Sum   = $(if ($tc.PSObject.Properties.Name -contains 'Sum') { $tc.Sum } else { 0.0 })
            Items = $items
            Parsed = $true
        }
    }

    # Критичность результата из кэша. Розыск критичен всегда. Для долгов
    # критичность пересчитываем по сохранённой таблице производств (кредит/
    # арест/имущество), чтобы новый скоринг из кэша работал так же, как при
    # живой проверке. Если таблицы нет - считаем некритичным (безопасно: не
    # завышаем).
    $crit = ($status -eq 'found' -and $Source -eq 'fssp_wanted')
    if ($status -eq 'found' -and $Source -eq 'fssp_debts') {
        $critTbl = $null
        if ($extra.ContainsKey('Table') -and $extra['Table'] -ne $null) { $critTbl = $extra['Table'] }
        if (Get-Command Test-FsspDebtsCritical -ErrorAction SilentlyContinue) {
            $crit = (Test-FsspDebtsCritical -Table $critTbl)
        }
    }

    return (New-SourceResult -Source $Source -Status $status `
        -Detail ($detail + ' (из кэша, сохранено ' + $savedAt.ToString('dd.MM HH:mm') + ')') `
        -Critical $crit `
        -Link 'https://fssp.gov.ru/iss/ip' `
        -Extra $extra)
}

function Set-FsspToCache {
    <# Кладёт результат ФССП в кэш. Сохраняются только окончательные статусы. #>
    param([hashtable]$Cache, [string]$Key, $Result)

    if (-not $script:CacheEnabled) { return }
    if ([string]::IsNullOrEmpty($Key)) { return }
    if ($Result -eq $null) { return }

    # Капчу и ошибки не кэшируем
    if ($Result.Status -ne 'found' -and $Result.Status -ne 'not_found') { return }

    if (-not $Cache.ContainsKey($Key)) {
        $Cache[$Key] = [pscustomobject]@{
            saved_at = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ss')
            person   = ''
            sources  = [pscustomobject]@{}
        }
    }

    $entry = $Cache[$Key]

    if (-not ($entry.PSObject.Properties.Name -contains 'sources') -or $entry.sources -eq $null) {
        $entry | Add-Member -NotePropertyName 'sources' -NotePropertyValue ([pscustomobject]@{}) -Force
    }

    $stored = [pscustomobject]@{
        status = $Result.Status
        detail = $Result.Detail
    }

    # Сохраняем таблицу производств (если есть) — чтобы при чтении из кэша
    # кнопка «Подробно» и развёрнутый список работали так же, как при живой проверке.
    $tableCopy = $null
    if ($Result.Extra -ne $null -and $Result.Extra.ContainsKey('Table') -and $Result.Extra['Table'] -ne $null) {
        $t = $Result.Extra['Table']
        $rows = @()
        if ($t.PSObject.Properties.Name -contains 'Items') { $rows = @($t.Items) }
        $rowList = New-Object System.Collections.ArrayList
        foreach ($ip in $rows) {
            $num = ''; $sum = 0.0; $ending = ''; $type = ''
            if ($ip.PSObject.Properties.Name -contains 'Number') { $num = [string]$ip.Number }
            if ($ip.PSObject.Properties.Name -contains 'Sum') { try { $sum = [double]$ip.Sum } catch { $sum = 0.0 } }
            if ($ip.PSObject.Properties.Name -contains 'Ending') { $ending = [string]$ip.Ending }
            if ($ip.PSObject.Properties.Name -contains 'Type') { $type = [string]$ip.Type }
            [void]$rowList.Add([pscustomobject]@{ Number = $num; Sum = $sum; Ending = $ending; Type = $type })
        }
        $tableCopy = [pscustomobject]@{
            Total  = $(if ($t.PSObject.Properties.Name -contains 'Total') { $t.Total } else { @($rows).Count })
            Sum    = $(if ($t.PSObject.Properties.Name -contains 'Sum') { $t.Sum } else { 0.0 })
            Items  = @($rowList)
            Parsed = $true
        }
    }

    $entry.sources | Add-Member -NotePropertyName $Result.Source -NotePropertyValue $stored -Force
    if ($tableCopy -ne $null) {
        $entry.sources.$($Result.Source) | Add-Member -NotePropertyName 'table' -NotePropertyValue $tableCopy -Force
    }
    $entry.saved_at = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ss')
    $Cache[$Key] = $entry
}

function Clear-FsspCache {
    <# Удаляет файл кэша целиком. #>
    param([string]$Root)

    $path = Get-CachePath -Root $Root
    if (Test-Path -LiteralPath $path) {
        try { Remove-Item -LiteralPath $path -Force; return $true } catch { return $false }
    }
    return $false
}

function Get-FsspCacheInfo {
    <# Сведения о кэше для отчёта: сколько записей, когда обновлялся. #>
    param([string]$Root)

    $path = Get-CachePath -Root $Root
    $info = [pscustomobject]@{
        Enabled  = $script:CacheEnabled
        Path     = $path
        Exists   = (Test-Path -LiteralPath $path)
        Records  = 0
        Size     = 0
        Modified = $null
    }

    if ($info.Exists) {
        $cache = Read-FsspCache -Root $Root
        $info.Records = $cache.Count
        try {
            $item = Get-Item -LiteralPath $path
            $info.Size = $item.Length
            $info.Modified = $item.LastWriteTime
        } catch { }
    }

    return $info
}
