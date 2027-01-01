# Оркестратор проверки: запускает источники, считает риск, собирает результат.
# Перенесён с Python-версии (checker.py). Логика риска сохранена:
#   - любая критичная находка (115-ФЗ, иноагенты, розыск) -> ВЫСОКИЙ сразу;
#   - обычные находки копят баллы, порог даёт ВЫСОКИЙ;
#   - непроверенные источники не позволяют назвать риск низким.

# Источники, любая находка в которых сразу даёт ВЫСОКИЙ.
$script:CriticalSources = @('rosfinmonitoring', 'foreign_agent', 'fssp_wanted')

# Отключённые источники (заглушка). Код источников остаётся на месте, чтобы к ним
# можно было вернуться: чтобы включить снова - уберите ключ из списка.
# fssp_wanted (ФССП - розыск): поиск идёт только по ФИО, много однофамильцев -
# результат не выводим в отчёт и не учитываем в оценке риска.
$script:DisabledSources = @('fssp_wanted')

function Test-SourceDisabled {
    param([string]$Key)
    return ($script:DisabledSources -contains $Key)
}

# Баллы за обычные находки.
# ВАЖНО: сюда попадают только источники, которые МОГУТ вернуть статус 'found'.
# Арбитраж и суды общей юрисдикции всегда уходят в ручную проверку (status 'manual'),
# поэтому веса для них не имеют смысла: баллы никогда не начислятся.
# Если однажды появится автоматическая проверка арбитража - вес добавить здесь
# и перенести источник из sources_manual.ps1 в sources_auto.ps1.
$script:Weights = @{
    'fssp_debts'    = 3
    'bankruptcy'    = 3
    # Автопроверка арбитража: значимые дела (ответчик по банкротству/банкам/коллекторам)
    # помечаются Critical -> сразу ВЫСОКИЙ. Иные найденные дела дают баллы -> СРЕДНИЙ.
    # Вес 2: вместе с любой другой находкой даёт порог 4 (ВЫСОКИЙ), сам по себе - СРЕДНИЙ.
    'arbitration'   = 2
}

$script:HighThreshold = 4

# Корень для файла кэша ФССП и сам переключатель кэша.
# Задаются вызывающей стороной (launcher или check) через Set-CheckRuntime.
$script:CacheRoot = $null
if (-not (Get-Variable -Name CacheEnabled -Scope Script -ErrorAction SilentlyContinue)) {
    $script:CacheEnabled = $true
}

function Set-CheckRuntime {
    <# Настраивает окружение проверки: где лежит кэш, включён ли он.
       Вызывается из launcher.ps1 и check.ps1 при старте. #>
    param([string]$Root, [bool]$UseCache = $true)

    if (-not [string]::IsNullOrEmpty($Root)) { $script:CacheRoot = $Root }
    $script:CacheEnabled = $UseCache
}

$script:SourceLabels = @{
    'rosfinmonitoring' = 'Росфинмониторинг (115-ФЗ)'
    'foreign_agent'    = 'Иностранные агенты'
    'fssp_wanted'      = 'ФССП - розыск'
    'fssp_debts'       = 'ФССП - долги (ИП)'
    'bankruptcy'       = 'Банкротство'
    'arbitration'      = 'Арбитражные дела'
    'courts_common'    = 'Суды общей юрисдикции'
    'pledges'          = 'Залог движимого имущества'
    'egrul'            = 'ЕГРЮЛ / ЕГРИП'
    'disqualified'     = 'Реестр дисквалифицированных лиц (ФНС)'
    'restraint'        = 'Обеспечительные меры (ФНС)'
    'cbr_category'     = 'Категория риска ЦБ'
    'suppliers'        = 'Реестр недобросовестных поставщиков'
    'sanctions'        = 'Санкционные списки'
}

# Порядок блоков в отчёте: сначала автоматические, потом ручные.
$script:SourceOrder = @(
    'rosfinmonitoring',
    'foreign_agent',
    'fssp_debts',
    'fssp_wanted',
    'bankruptcy',
    'arbitration',
    'courts_common',
    'pledges',
    'suppliers',
    'cbr_category'
)

function Get-SourceLabel {
    param([string]$Key)
    if ($script:SourceLabels.ContainsKey($Key)) { return $script:SourceLabels[$Key] }
    return $Key
}

function Get-CheckMode {
    <# Режим описывает, ЧТО ЕСТЬ у нас на руках, а не ограничивает набор проверок.
       Поля комбинируются свободно: ИНН можно добавить к ФИО+дате, и наоборот.
       Режим нужен только для текста в отчёте.

       Возвращает одно из:
         inn        - только ИНН (ФИО попробуем определить)
         inn_fio    - ИНН + ФИО (без даты)
         birth      - ФИО + дата рождения (без ИНН)
         full       - ФИО + дата рождения + ИНН (максимум данных)
         fio        - только ФИО
         ''         - ничего не заполнено #>
    param($Person)

    $fio = Get-FullName $Person
    $inn = ''
    if ($Person.ContainsKey('inn')) { $inn = ([string]$Person['inn']).Trim() }
    $birth = ''
    if ($Person.ContainsKey('birth_date')) { $birth = ([string]$Person['birth_date']).Trim() }

    $hasInn   = -not [string]::IsNullOrEmpty($inn)
    $hasFio   = -not [string]::IsNullOrEmpty($fio)
    $hasBirth = -not [string]::IsNullOrEmpty($birth)

    if ($hasInn -and $hasFio -and $hasBirth) { return 'full' }
    if ($hasInn -and $hasFio) { return 'inn_fio' }
    if ($hasInn -and -not $hasFio) { return 'inn' }
    if ($hasFio -and $hasBirth) { return 'birth' }
    if ($hasFio) { return 'fio' }
    return ''
}

function Get-CheckModeText {
    <# Человеческое описание режима для отчёта. #>
    param([string]$Mode)
    switch ($Mode) {
        'inn'     { return 'по ИНН' }
        'inn_fio' { return 'ИНН + ФИО' }
        'birth'   { return 'ФИО + дата рождения' }
        'full'    { return 'ФИО + дата рождения + ИНН' }
        'fio'     { return 'только ФИО' }
        default   { return 'не указано' }
    }
}

function Invoke-AllSources {
    <# Запускает автоматические источники. Возвращает два набора:
       авто (реальные проверки) и ручные (требуют человека). #>
    param($Person)

    $mode = Get-CheckMode -Person $Person
    $full = Get-FullName $Person

    $auto = New-Object System.Collections.ArrayList
    $manual = New-Object System.Collections.ArrayList

    # --- Росфинмониторинг (критичный)
    if (-not [string]::IsNullOrEmpty($full)) {
        try {
            [void]$auto.Add((Test-Rosfinmonitoring -Person $Person))
        } catch {
            [void]$auto.Add((New-ManualResult -Key 'rosfinmonitoring' -Person $Person `
                -Reason ('Ошибка проверки: ' + $_.Exception.Message + '. Проверьте вручную')))
        }
    } else {
        # Без ФИО проверить нельзя. Источник не исчезает из отчёта, а честно
        # помечается: иначе создаётся ложное впечатление, что его проверили.
        [void]$auto.Add((New-ManualResult -Key 'rosfinmonitoring' -Person $Person `
            -Reason 'Нужно ФИО: по одному ИНН этот перечень не ищется'))
    }

    # --- Иноагенты (критичный)
    if (-not [string]::IsNullOrEmpty($full)) {
        try {
            [void]$auto.Add((Test-ForeignAgent -Person $Person))
        } catch {
            [void]$auto.Add((New-ManualResult -Key 'foreign_agent' -Person $Person `
                -Reason ('Ошибка проверки: ' + $_.Exception.Message + '. Проверьте вручную')))
        }
    } else {
        [void]$auto.Add((New-ManualResult -Key 'foreign_agent' -Person $Person `
            -Reason 'Нужно ФИО: по одному ИНН реестр не ищется'))
    }

    # --- Банкротство
    if (-not [string]::IsNullOrEmpty($full) -or $Person.ContainsKey('inn')) {
        $bkr = $null
        try {
            # Root нужен, чтобы модуль ЕФРСБ нашёл файл настроек подключения
            $bkr = Test-Bankruptcy -Person $Person -Root $script:CacheRoot
        } catch {
            $bkr = $null
        }
        # Если официальный ЕФРСБ не дал однозначного ответа (manual/error) -
        # резерв ЧЕКО. А также если ЕФРСБ ответил «чисто» из ТЕСТОВОГО контура
        # (demo): там только отладочные данные, реальной проверки не было,
        # поэтому при наличии ИНН даём ЧЕКО подхватить банкротство.
        $bkrNeedCheko = ($bkr -ne $null -and $bkr.Status -in @('manual', 'error'))
        if (-not $bkrNeedCheko -and $bkr -ne $null -and $bkr.Status -eq 'not_found') {
            $bkrMode = ''
            if ($bkr.Extra -ne $null -and $bkr.Extra.ContainsKey('Mode')) {
                $bkrMode = [string]$bkr.Extra['Mode']
            }
            if ($bkrMode -eq 'demo') { $bkrNeedCheko = $true }
        }
        $cheko = $null
        if ($bkrNeedCheko) { $cheko = Test-ChekoRegistries -Person $Person -Key 'bankruptcy' }
        if ($bkrNeedCheko -and $cheko -ne $null) {
            # ЧЕКО стал источником. Сохраняем пометку Федресурса-подтверждения из
            # предварительного результата, чтобы рендер показал ссылку на Федресурс.
            $fedrConfirm = $null
            if ($bkr -ne $null -and $bkr.Extra -ne $null -and $bkr.Extra.ContainsKey('FedresursConfirm')) {
                $fedrConfirm = $bkr.Extra['FedresursConfirm']
            }
            $bkr = $cheko
            if ($fedrConfirm -ne $null) {
                $mergedExtra = @{ FedresursConfirm = $fedrConfirm }
                if ($cheko.Extra -ne $null -and $cheko.Extra -is [hashtable]) {
                    foreach ($k in $cheko.Extra.Keys) { if (-not $mergedExtra.ContainsKey($k)) { $mergedExtra[$k] = $cheko.Extra[$k] } }
                }
                $bkr.Extra = $mergedExtra
            }
        }
        if ($bkr -eq $null) {
            $bkr = New-ManualResult -Key 'bankruptcy' -Person $Person -Reason 'Ошибка проверки банкротства'
        }
        [void]$auto.Add($bkr)
    }

    # --- Реестр дисквалифицированных лиц (ФНС). Ищет по ФИО, капчи нет.
    if (-not [string]::IsNullOrEmpty($full)) {
        $disq = $null
        try {
            $disq = Test-Disqualified -Person $Person
        } catch {
            $disq = New-ManualResult -Key 'disqualified' -Person $Person `
                -Reason ('Ошибка проверки РДЛ: ' + $_.Exception.Message)
        }
        # Если ФНС не дала результата (manual/error/капча) - резерв ЧЕКО.
        if ($disq.Status -in @('manual', 'error')) {
            $chekoDisq = Test-ChekoRegistries -Person $Person -Key 'disqualified'
            if ($chekoDisq -ne $null) { $disq = $chekoDisq }
        }
        [void]$auto.Add($disq)
    } else {
        [void]$auto.Add((New-ManualResult -Key 'disqualified' -Person $Person `
            -Reason 'Нужно ФИО: реестр дисквалифицированных ищется по ФИО'))
    }

    # --- Санкционные списки. Автоматически по ИНН через ЧЕКО (маркер на странице
    #     персоны). Официальные санкционные реестры доступны по-другому/платно;
    #     ЧЕКО даёт готовый маркер «Входит/Не входит в санкционные списки».
    $sanctionsInn = ''
    if ($Person.ContainsKey('inn')) {
        $d = ([string]$Person['inn']) -replace '[^\d]', ''
        if ($d.Length -eq 12) { $sanctionsInn = $d }
    }
    if (-not [string]::IsNullOrEmpty($sanctionsInn)) {
        $san = Test-ChekoRegistries -Person $Person -Key 'sanctions'
        if ($san -ne $null) { [void]$auto.Add($san) }
    }

    # --- Обеспечительные меры (ФНС). Только по ИНН, капчи нет.
    $hasInnForRom = $false
    if ($Person.ContainsKey('inn')) {
        $d = ([string]$Person['inn']) -replace '[^\d]', ''
        if ($d.Length -eq 10 -or $d.Length -eq 12) { $hasInnForRom = $true }
    }
    if ($hasInnForRom) {
        try {
            [void]$auto.Add((Test-RestraintMeasures -Person $Person))
        } catch {
            [void]$auto.Add((New-ManualResult -Key 'restraint' -Person $Person `
                -Reason ('Ошибка проверки обеспечительных мер: ' + $_.Exception.Message)))
        }
    } else {
        [void]$auto.Add((New-ManualResult -Key 'restraint' -Person $Person `
            -Reason 'Нужен ИНН: реестр обеспечительных мер не ищет по ФИО'))
    }

    # --- Арбитражные дела. Автопроверка через api-assist (arbitr_api), только если
    #     задан ключ. Найденные дела добавляются в авто-проверки и влияют на риск
    #     (ВЫСОКИЙ за ответчика по банкротству/искам банков и коллекторов, иначе
    #     СРЕДНИЙ). Без ключа арбитраж остаётся ручным блоком (ниже, в $manual).
    if (Get-Command Test-ArbitrApiAssist -ErrorAction SilentlyContinue) {
        $arbKey = ''
        if (Get-Command Read-FedresursConfig -ErrorAction SilentlyContinue) {
            $arbCfg = Read-FedresursConfig -Root $script:CacheRoot
            if ($arbCfg -ne $null -and -not [string]::IsNullOrWhiteSpace($arbCfg.ApiAssistKey)) { $arbKey = $arbCfg.ApiAssistKey }
        }
        if (-not [string]::IsNullOrEmpty($arbKey)) {
            $arb = $null
            try { $arb = Test-ArbitrApiAssist -Person $Person -Key $arbKey -Root $script:CacheRoot } catch { $arb = $null }
            if ($arb -ne $null -and $arb.Ok) {
                if ($arb.Found) {
                    $arbCritical = ($arb.Level -eq 'high')
                    $arbFioQuery = $full
                    $arbInn = ''; if ($Person.ContainsKey('inn')) { $arbInn = ([string]$Person['inn']).Trim() }
                    $r = New-SourceResult -Source 'arbitration' -Status 'found' -Critical $arbCritical `
                        -Detail $arb.Detail -Link $arb.Link -Query $(if($arbInn){$arbInn}else{$arbFioQuery}) `
                        -Extra @{ Mode = 'api_assist'; Summary = $arb.Summary; Table = $arb.Table }
                    [void]$auto.Add($r)
                } else {
                    [void]$auto.Add((New-SourceResult -Source 'arbitration' -Status 'not_found' `
                        -Detail $arb.Detail -Link $arb.Link -Query $(if($inn){$inn}else{$full})))
                }
            }
            # Уровень риска уже учтён через Critical для arbitration (см. Get-RiskScore)
        }
    }

    # --- ФССП: долги и розыск. Нужны ФИО и дата рождения.
    #
    # Идут ПОСЛЕДНИМИ намеренно. ФССП почти всегда требует капчу - то есть
    # остановку на ручной ввод. Пока человек вводит код, все остальные
    # источники уже отработали, и он видит почти полную картину.
    # Если бы ФССП шёл в середине, ожидание капчи блокировало бы остальное.
    $birth = ''
    if ($Person.ContainsKey('birth_date')) { $birth = ([string]$Person['birth_date']).Trim() }

    if (-not [string]::IsNullOrEmpty($full) -and -not [string]::IsNullOrEmpty($birth)) {
        $cacheKey = Get-PersonCacheKey -Person $Person

        # Сначала смотрим в кэш: повторную проверку того же человека
        # можно закрыть без капчи вообще.
        $fromCacheDebts = $null
        $fromCacheWanted = $null
        if ($script:CacheEnabled -and -not [string]::IsNullOrEmpty($cacheKey)) {
            $fsspCache = Read-FsspCache -Root $script:CacheRoot
            $fromCacheDebts = Get-FsspFromCache -Cache $fsspCache -Key $cacheKey -Source 'fssp_debts'
            if (-not (Test-SourceDisabled 'fssp_wanted')) {
                $fromCacheWanted = Get-FsspFromCache -Cache $fsspCache -Key $cacheKey -Source 'fssp_wanted'
            }
        }

        # --- Долги
        if ($fromCacheDebts -ne $null) {
            [void]$auto.Add($fromCacheDebts)
        } else {
            # Авто-путь через api-assist: если задан ключ, пробуем ФССП без капчи
            # по ФИО+дате. Если шлюз дал однозначный результат - берём его
            # (found/not_found). Если шлюз вернул manual (нет ключа/данных/сбой) -
            # идём на обычный путь с капчей.
            $fsspGwDone = $false
            if (Get-Command Test-FsspApiAssist -ErrorAction SilentlyContinue) {
                $fsspKey = ''
                if (Get-Command Read-FedresursConfig -ErrorAction SilentlyContinue) {
                    $fsspCfg = Read-FedresursConfig -Root $script:CacheRoot
                    if ($fsspCfg -ne $null -and -not [string]::IsNullOrWhiteSpace($fsspCfg.ApiAssistKey)) { $fsspKey = $fsspCfg.ApiAssistKey }
                }
                if (-not [string]::IsNullOrEmpty($fsspKey)) {
                    $gwRes = $null
                    try { $gwRes = Test-FsspApiAssist -Person $Person -Key $fsspKey -Root $script:CacheRoot } catch { $gwRes = $null }
                    if ($gwRes -ne $null -and ($gwRes.Status -eq 'found' -or $gwRes.Status -eq 'not_found')) {
                        [void]$auto.Add($gwRes)
                        Set-FsspToCache -Cache $fsspCache -Key $cacheKey -Result $gwRes
                        $fsspGwDone = $true
                    }
                }
            }
            if (-not $fsspGwDone) {
                try {
                    $r = Test-FsspDebts -Person $Person
                    [void]$auto.Add($r)
                    Set-FsspToCache -Cache $fsspCache -Key $cacheKey -Result $r
                } catch {
                    [void]$auto.Add((New-ManualResult -Key 'fssp_debts' -Person $Person `
                        -Reason ('Ошибка проверки ФССП: ' + $_.Exception.Message)))
                }
            }
        }

        # --- Если в долгах ФССП есть производства, оконченные по ст. 47,
        # это официально зафиксированный признак банкротства (в т.ч. ч.1 п.7 -
        # признание гражданина банкротом). Дорисовываем блок «Банкротство»,
        # чтобы он не оставался «не найдено» при факте банкротства в ФССП.
        $auto = Set-FsspBankruptcyMarker -Results $auto

        # --- Розыск (заглушка: источник отключён, см. $script:DisabledSources)
        if (-not (Test-SourceDisabled 'fssp_wanted')) {
        if ($fromCacheWanted -ne $null) {
            [void]$auto.Add($fromCacheWanted)
        } else {
            # Авто-путь через api-assist: розыск по ФИО (метод fssp_search_api).
            # Если шлюз дал результат - берём его. Иначе идём на обычный путь.
            $wantedGwDone = $false
            if (Get-Command Test-FsspWantedApiAssist -ErrorAction SilentlyContinue) {
                $wantedKey = ''
                if (Get-Command Read-FedresursConfig -ErrorAction SilentlyContinue) {
                    $wtdCfg = Read-FedresursConfig -Root $script:CacheRoot
                    if ($wtdCfg -ne $null -and -not [string]::IsNullOrWhiteSpace($wtdCfg.ApiAssistKey)) { $wantedKey = $wtdCfg.ApiAssistKey }
                }
                if (-not [string]::IsNullOrEmpty($wantedKey)) {
                    $gwWant = $null
                    try { $gwWant = Test-FsspWantedApiAssist -Person $Person -Key $wantedKey -Root $script:CacheRoot } catch { $gwWant = $null }
                    if ($gwWant -ne $null -and ($gwWant.Status -eq 'found' -or $gwWant.Status -eq 'not_found')) {
                        [void]$auto.Add($gwWant)
                        Set-FsspToCache -Cache $fsspCache -Key $cacheKey -Result $gwWant
                        $wantedGwDone = $true
                    }
                }
            }
            if (-not $wantedGwDone) {
                try {
                    $r = Test-FsspWanted -Person $Person
                    [void]$auto.Add($r)
                    Set-FsspToCache -Cache $fsspCache -Key $cacheKey -Result $r
                } catch {
                    [void]$auto.Add((New-ManualResult -Key 'fssp_wanted' -Person $Person `
                        -Reason ('Ошибка проверки ФССП: ' + $_.Exception.Message)))
                }
            }
        }
        }

        # Сохраняем кэш один раз после обоих запросов
        if ($script:CacheEnabled -and -not [string]::IsNullOrEmpty($cacheKey) -and $fsspCache -ne $null) {
            Save-FsspCache -Cache $fsspCache -Root $script:CacheRoot
        }
    } else {
        $reason = 'ФССП проверяет физлицо только с датой рождения'
        if ([string]::IsNullOrEmpty($full)) { $reason = 'Нет ФИО для проверки' }
        [void]$auto.Add((New-ManualResult -Key 'fssp_debts' -Person $Person -Reason $reason))
        if (-not (Test-SourceDisabled 'fssp_wanted')) {
            [void]$auto.Add((New-ManualResult -Key 'fssp_wanted' -Person $Person -Reason $reason))
        }
    }

    # --- Ручные источники: сюда попадают все, что нельзя проверить программно,
    #     и те, что вернули manual при попытке автоматической проверки.
    $autoKeys = @()
    foreach ($r in $auto) { $autoKeys += $r.Source }

    foreach ($key in (Get-AllManualKeys)) {
        if ($autoKeys -contains $key) { continue }   # уже есть результат
        [void]$manual.Add((New-ManualResult -Key $key -Person $Person))
    }

    return [pscustomobject]@{
        Auto   = $auto
        Manual = $manual
        Mode   = $mode
    }
}

function Get-RiskScore {
    <# Считает риск по найденным записям.
       Отдельно возвращает, сколько источников осталось непроверенными:
       если их много, риск нельзя назвать низким. #>
    param($Results)

    $critical = @()
    $found = @()
    $score = 0
    $manualCount = 0
    $errorCount = 0
    $checkedCount = 0

    foreach ($r in $Results) {
        if (Test-SourceDisabled $r.Source) { continue }
        if ($r.Status -eq 'found') {
            $found += $r
            if ($r.Critical) { $critical += $r }
            # Вес находки зависит от серьёзности, а не только от источника:
            # - ФССП-долги: критичные (кредит/арест/имущество) - 3 балла,
            #   некритичные (штрафы, мелкие взыскания) - 1 балл.
            # - Арбитраж: значимые (ответчик по банкротству/банкам/коллекторам)
            #   уже отмечены Critical и дают ВЫСОКИЙ сразу; незначимые дела
            #   баллов не дают (0) - их трактует человек при ручной перепроверке.
            $w = 1
            if ($script:Weights.ContainsKey($r.Source)) { $w = $script:Weights[$r.Source] }
            if ($r.Source -eq 'fssp_debts' -and -not $r.Critical) { $w = [Math]::Min($w, 1) }
            if ($r.Source -eq 'arbitration' -and -not $r.Critical) { $w = 0 }
            $score += $w
        }
        if ($r.Status -eq 'manual') { $manualCount++ }
        if ($r.Status -eq 'error') { $errorCount++ }
        if ($r.Status -eq 'found' -or $r.Status -eq 'not_found') { $checkedCount++ }
    }

    $risk = 'НИЗКИЙ'
    $reasons = @()

    if ($critical.Count -gt 0) {
        $risk = 'ВЫСОКИЙ'
        $reasons += 'критичная находка: ' + (($critical | ForEach-Object { Get-SourceLabel $_.Source }) -join ', ')
    } elseif ($score -ge $script:HighThreshold) {
        $risk = 'ВЫСОКИЙ'
        $reasons += 'сумма баллов ' + $score + ' при пороге ' + $script:HighThreshold
    } elseif ($score -gt 0) {
        # Есть находки, но ниже порога
        $risk = 'СРЕДНИЙ'
        $reasons += 'находки есть, но ниже порога (' + $score + ' из ' + $script:HighThreshold + ')'
    }

    # Риск считается ТОЛЬКО по автоматическим проверкам.
    # Ручные блоки (арбитраж, суды, ЦБ) на уровень риска не влияют: их результат
    # вносит человек, и он же сам решает, как это трактовать. Программа не должна
    # поднимать риск из-за того, что кто-то не успел пройтись по ссылкам.
    #
    # Но недоступность АВТОМАТИЧЕСКОГО источника - другое дело: это значит,
    # что проверка не выполнена по нашей вине, и молчать об этом нельзя.
    if ($risk -eq 'НИЗКИЙ' -and $errorCount -gt 0) {
        $errorSources = @($Results | Where-Object { $_.Status -eq 'error' })
        $risk = 'СРЕДНИЙ'
        $reasons += 'не удалось проверить автоматически: ' + (($errorSources | ForEach-Object { Get-SourceLabel $_.Source }) -join ', ')
    }

    return [pscustomobject]@{
        Risk         = $risk
        Score        = $score
        Threshold    = $script:HighThreshold
        Critical     = $critical
        Found        = $found
        ManualCount  = $manualCount
        ErrorCount   = $errorCount
        CheckedCount = $checkedCount
        Reasons      = $reasons
    }
}

function New-CheckSummary {
    <# Текстовая сводка для консоли и отчёта. #>
    param($Person, $Risk, $Results, $Requisites)

    $lines = New-Object System.Collections.ArrayList
    $full = Get-FullName $Person
    $mode = Get-CheckMode -Person $Person

    [void]$lines.Add('Режим проверки: ' + (Get-CheckModeText $mode))

    if ($Risk.Critical.Count -gt 0) {
        [void]$lines.Add('КРИТИЧНО:')
        foreach ($c in $Risk.Critical) {
            [void]$lines.Add('  - ' + (Get-SourceLabel $c.Source) + ': ' + $c.Detail)
        }
    }

    if ($Risk.Found.Count -gt 0) {
        $normal = @($Risk.Found | Where-Object { -not $_.Critical })
        if ($normal.Count -gt 0) {
            [void]$lines.Add('Найдено:')
            foreach ($f in $normal) {
                [void]$lines.Add('  - ' + (Get-SourceLabel $f.Source) + ': ' + $f.Detail)
            }
        }
    }

    $unchecked = @($Results | Where-Object { ($_.Status -eq 'manual' -or $_.Status -eq 'error') -and -not (Test-SourceDisabled $_.Source) })
    if ($unchecked.Count -gt 0) {
        [void]$lines.Add('Осталось проверить вручную: ' + $unchecked.Count)
        foreach ($u in $unchecked) {
            $mark = '  - '
            if ($u.Status -eq 'error') { $mark = '  ! ' }
            $title = Get-SourceLabel $u.Source
            [void]$lines.Add($mark + $title)
        }
    }

    return $lines
}

function Invoke-ContractorCheck {
    <# Главная точка входа: полная проверка по одному человеку.
       Возвращает готовую структуру результата для отчёта.

       Если ФИО не задано, а ИНН есть - пробуем определить ФИО по ИНН
       (это работает для ИП). Тогда проверка идёт по максимуму источников,
       а не только по тем, которым хватает ИНН. #>
    param(
        [hashtable]$Person,
        [switch]$NoAuto,
        [switch]$NoResolve
    )

    $started = Get-Date

    # 0. Определение ФИО по ИНН, если ФИО не задано
    $resolved = $null
    $fioAuto = $false
    $fioBefore = Get-FullName $Person

    if (-not $NoResolve -and [string]::IsNullOrEmpty($fioBefore)) {
        $innForResolve = ''
        if ($Person.ContainsKey('inn')) { $innForResolve = ([string]$Person['inn']).Trim() }
        if (-not [string]::IsNullOrEmpty($innForResolve)) {
            try {
                $resolved = Resolve-PersonFio -Inn $innForResolve
                $merged = Merge-ResolvedPerson -Person $Person -Resolved $resolved
                if ($merged.FioAuto) {
                    $Person = $merged.Person
                    $fioAuto = $true
                }
            } catch {
                # Не смогли определить - не беда, проверим по тем источникам, что умеют ИНН
                $resolved = [pscustomobject]@{
                    Status = 'error'
                    Fio    = ''
                    Detail = 'Не удалось определить ФИО: ' + $_.Exception.Message
                    Source = 'ЕГРЮЛ/ЕГРИП'
                    Inn    = $innForResolve
                }
            }
        }
    }

    # 1. Реквизиты
    $req = Invoke-RequisitesCheck -Person $Person

    # 2. Источники
    $bundle = $null
    if ($NoAuto) {
        $bundle = [pscustomobject]@{
            Auto   = @()
            Manual = @()
            Mode   = (Get-CheckMode $Person)
        }
        $manualOnly = New-Object System.Collections.ArrayList
        foreach ($key in (Get-AllManualKeys)) {
            [void]$manualOnly.Add((New-ManualResult -Key $key -Person $Person))
        }
        $bundle.Manual = $manualOnly
    } else {
        $bundle = Invoke-AllSources -Person $Person
    }

    # 3. Объединяем: сначала авто, потом ручные (если ключа ещё нет)
    $all = New-Object System.Collections.ArrayList
    $seen = @{}
    foreach ($r in $bundle.Auto) {
        [void]$all.Add($r)
        $seen[$r.Source] = $true
    }
    foreach ($r in $bundle.Manual) {
        if ($seen.ContainsKey($r.Source)) { continue }
        [void]$all.Add($r)
        $seen[$r.Source] = $true
    }

    # 4. Риск
    $risk = Get-RiskScore -Results $all

    # ALARM: если реквизиты некорректны, проверка недостоверна - риск ВЫСОКИЙ
    if ($req.HasAlarm) {
        $risk.Risk = 'ВЫСОКИЙ'
        $risk.Reasons += 'реквизиты некорректны - проверка недостоверна'
    }

    # 5. Сводка
    $summary = New-CheckSummary -Person $Person -Risk $risk -Results $all -Requisites $req

    $elapsed = (Get-Date) - $started

    return [pscustomobject]@{
        Person      = $Person
        Mode        = (Get-CheckMode $Person)
        Started     = $started
        ElapsedSec  = [Math]::Round($elapsed.TotalSeconds, 1)
        Requisites  = $req
        Results     = $all
        Risk        = $risk
        Summary     = $summary
        NeedCaptcha = @($all | Where-Object { $_.Status -eq 'captcha' })
        Resolved    = $resolved
        FioAuto     = $fioAuto
        FioBefore   = $fioBefore
    }
}