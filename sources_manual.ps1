# Модуль: банкротство (авто + резерв) и источники, требующие ручной проверки.
#
# Про ручные источники. Половина реестров закрыта капчей или защитой от роботов,
# и обходить их не нужно. Но и молча пропускать нельзя: отчёт должен честно
# показывать, что именно осталось непроверенным, и давать ссылку на первоисточник.
# Поэтому для каждого такого источника отдаём блок со статусом manual:
# название, ссылка, что искать и на что смотреть.

# ---------------------------------------------------------------- Банкротство

$script:FedresursUrl = 'https://bankrot.fedresurs.ru/bankrupts'
$script:ChekoSearchUrl = 'https://checko.ru/search'
$script:EgrulUrl = 'https://egrul.nalog.ru/'

function Test-Bankruptcy {
    <# Проверка сведений о банкротстве.

       Приоритет пути (по договорённости):
       1) ЕСЛИ в fedresurs_config.json задан ключ api-assist (api_assist_key) -
          идём через платный шлюз (Test-FedresursApiAssist). Он обходит Qrator
          и даёт надёжный результат по ИНН/ФИО. Если шлюз вернул ответ - берём
          его (found=критично, not_found=не найдено). Если шлюз не сработал
          (нет ключа, лимит, сбой) - идём на обычный путь.
       2) Обычный путь: официальный API ЕФРСБ (fedresurs.ps1) по ИНН/ФИО,
          запасной (в engine.ps1) - ЧЕКО и признак ст.47 ФССП.
       3) Дополнительно - подтверждение публичным Федресурсом (без ключей). #>
    param($Person, [string]$Root = '')

    $full = Get-FullName $Person
    $inn = ''
    if ($Person.ContainsKey('inn')) { $inn = ([string]$Person['inn']).Trim() }

    # --- Путь 1: API-шлюз api-assist, если задан ключ
    $apiKey = ''
    if (Get-Command Read-FedresursConfig -ErrorAction SilentlyContinue) {
        $cfg = Read-FedresursConfig -Root $Root
        if ($cfg -ne $null -and -not [string]::IsNullOrWhiteSpace($cfg.ApiAssistKey)) {
            $apiKey = $cfg.ApiAssistKey
        }
    }

    if (-not [string]::IsNullOrEmpty($apiKey) -and (Get-Command Test-FedresursApiAssist -ErrorAction SilentlyContinue)) {
        $gw = Test-FedresursApiAssist -Person $Person -Key $apiKey -Root $Root
        if ($gw -ne $null -and $gw.Ok) {
            # Шлюз дал ответ - берём его (found=критично, not_found=не найдено).
            if ($gw.Found) {
                return New-SourceResult -Source 'bankruptcy' -Status 'found' -Critical $true `
                    -Detail $gw.Detail -Link $gw.Link -Query ($inn + ' / ' + $full) `
                    -Extra @{ Mode = $gw.Mode }
            } else {
                return New-SourceResult -Source 'bankruptcy' -Status 'not_found' `
                    -Detail $gw.Detail -Link $gw.Link -Query ($inn + ' / ' + $full) `
                    -Extra @{ Mode = $gw.Mode }
            }
        }
        # Шлюз не сработал (лимит/сбой) - молча идём на обычный путь.
    }

    # --- Путь 2 (обычный): официальный API ЕФРСБ (или manual, если модуля нет)
    $main = $null
    if (Get-Command Test-FedresursBankruptcy -ErrorAction SilentlyContinue) {
        $main = Test-FedresursBankruptcy -Person $Person -Root $Root
    } else {
        $full0 = Get-FullName $Person
        $inn0 = ''
        if ($Person.ContainsKey('inn')) { $inn0 = ([string]$Person['inn']).Trim() }
        $main = New-SourceResult -Source 'bankruptcy' -Status 'manual' `
            -Detail 'Модуль проверки ЕФРСБ не подключён. Проверьте вручную на Федресурсе' `
            -Link $script:FedresursUrl -Query ($inn0 + ' / ' + $full0)
    }

    # --- Дополнительное подтверждение публичным Федресурсом (без ключей)
    $confirm = $null
    if (Get-Command Test-FedresursConfirm -ErrorAction SilentlyContinue) {
        $confirm = Test-FedresursConfirm -Person $Person -Inn $inn
    }

    # Главный результат. Ref-объект, чтобы удобно дополнять Extra.
    $result = $main
    if ($result -eq $null) {
        $result = New-SourceResult -Source 'bankruptcy' -Status 'error' `
            -Detail 'Ошибка проверки банкротства' -Link $script:FedresursUrl -Query ($inn + ' / ' + $full)
    }

    # Пишем данные о подтверждении Федресурсом в Extra (для рендера пометки).
    if ($confirm -ne $null) {
        $extra = @{ FedresursConfirm = $confirm }
        # Сохраняем старые ключи Extra, если они были
        if ($result.Extra -ne $null -and $result.Extra -is [hashtable]) {
            foreach ($k in $result.Extra.Keys) { if (-not $extra.ContainsKey($k)) { $extra[$k] = $result.Extra[$k] } }
        }
        $result.Extra = $extra
    }

    # --- Учёт в риске по договорённой логике:
    # Если Федресурс подтвердил банкротство, а основной путь не дал «найдено» -
    # поднимаем результат до found+критический, чтобы риск учёл реальный факт.
    if ($confirm -ne $null -and $confirm.Confirmed -and $confirm.Found) {
        if ($main -eq $null -or $main.Status -ne 'found') {
            $result = New-SourceResult -Source 'bankruptcy' -Status 'found' -Critical $true `
                -Detail 'Сведения о банкротстве подтверждены данными Федресурса' `
                -Link $confirm.Link -Query ($inn + ' / ' + $full) `
                -Extra @{ FedresursConfirm = $confirm }
        } else {
            # Основной путь уже нашёл - к детали добавим подтверждение, риск уже учтён.
            if (-not [string]::IsNullOrEmpty($result.Detail)) {
                $result.Detail = $result.Detail + ' (подтверждено данными Федресурса)'
            }
        }
    }

    return $result
}

function Test-ArbitrApiAssist {
    <# Автоматическая проверка арбитражных дел через API-шлюз api-assist (arbitr_api).
       Стоит на kad.arbitr.ru: ищет дела, где человек участвует как ответчик/истец/
       третье лицо/другое. Шлюз обходит защиту kad.arbitr.ru и отдаёт чистый JSON.

       Используется, когда в fedresurs_config.json задан ключ api-assist (тот же,
       что и для шлюза банкротства). Без ключа арбитраж остаётся ручным блоком.

       Возвращает объект:
       { Ok, Found, Level, Detail, Link, Table, Summary, Error }
       - Ok=false        -> Error (нет ключа / лимит / ошибка шлюза) -> ручная проверка
       - Ok=true, Found  -> найдены дела. Level: 'high'|'mid'
       - Ok=true, !Found -> дел не найдено, not_found

       Риск (как согласовано): 
       - ВЫСОКИЙ если человек ответчик по банкротному делу ИЛИ по иску
         банка/фин.организации/коллектора.
       - СРЕДНИЙ если есть иные дела ответчиком/истцом, но без критичных.
       Детали (сумма/тип) подтягиваем только для критичных дел (топ-N). #>
    param($Person, [string]$Key = '', [string]$Root = '')

    $out = [pscustomobject]@{ Ok = $false; Found = $false; Level = 'mid'; Detail = ''; Link = 'https://kad.arbitr.ru/'; Table = $null; Summary = ''; Error = '' }
    if ([string]::IsNullOrWhiteSpace($Key)) { $out.Error = 'нет ключа api-assist'; return $out }

    $inn = ''
    $last = ''; $first = ''; $middle = ''
    if ($Person -ne $null) {
        if ($Person.ContainsKey('inn')) { $inn = ([string]$Person['inn']).Trim() -replace '[^\d]', '' }
        if ($Person.ContainsKey('last_name')) { $last = ([string]$Person['last_name']).Trim() }
        if ($Person.ContainsKey('first_name')) { $first = ([string]$Person['first_name']).Trim() }
        if ($Person.ContainsKey('middle_name')) { $middle = ([string]$Person['middle_name']).Trim() }
    }
    $fullName = ($last + ' ' + $first + ' ' + $middle).Trim()
    if ([string]::IsNullOrEmpty($inn) -and [string]::IsNullOrEmpty($fullName)) {
        $out.Error = 'нет ИНН или ФИО для поиска по арбитражу'
        return $out
    }

    Wait-Polite

    # Поиск дел: параметр Inn принимает и ИНН, и наименование/ФИО.
    $base = 'https://service.api-assist.com/parser/arbitr_api/search'
    $parts = New-Object System.Collections.ArrayList
    [void]$parts.Add('key=' + [System.Uri]::EscapeDataString($Key))
    [void]$parts.Add('Inn=' + [System.Uri]::EscapeDataString($(if($inn){$inn}else{$fullName})))
    $url = $base + '?' + ($parts -join '&')

    $resp = $null
    try { $resp = Invoke-HttpGet -Url $url -TimeoutSec 30 -Headers @{ 'Accept' = 'application/json' } }
    catch { $out.Error = 'Ошибка обращения к api-assist (арбитраж): ' + $_.Exception.Message; return $out }
    if ($resp -eq $null -or -not $resp.Ok) { $out.Error = 'api-assist (арбитраж) не ответил'; return $out }

    try { $data = ConvertFrom-Json -InputObject $resp.Text -ErrorAction Stop } catch { $out.Error = 'Ответ api-assist (арбитраж) не разобран'; return $out }

    if ($data.PSObject.Properties.Name -contains 'Success' -and [int]$data.Success -ne 1) {
        $out.Error = 'api-assist (арбитраж): запрос не выполнен'
        if ($data.PSObject.Properties.Name -contains 'error') { $out.Error += ': ' + [string]$data.error }
        return $out
    }
    if ($data.PSObject.Properties.Name -contains 'error' -and -not [string]::IsNullOrEmpty([string]$data.error)) {
        $out.Error = 'api-assist (арбитраж): ' + [string]$data.error
        return $out
    }

    $cases = @()
    if ($data.PSObject.Properties.Name -contains 'Cases' -and $data.Cases -ne $null) { $cases = @($data.Cases) }
    if ($cases.Count -eq 0) {
        $out.Ok = $true; $out.Found = $false
        $out.Detail = 'По арбитражным делам (kad.arbitr.ru) записей не найдено'
        return $out
    }

    # Порог даты: последние 3 года
    $cutoff = (Get-Date).AddYears(-3)

    # Классифицируем дела. Определяем роль человека в каждом.
    # Критичные (ВЫСОКИЙ): ответчик в банкротном деле ИЛИ ответчик по иску
    # банка/фин.организации/коллектора.
    $bankWords = 'банк|банк россии|коллект|втб|сбербан|альфа-банк|райффайзен|тинькофф|мкк|мфк|микрокредит|микрофинанс|кредит|газпромбанк|промсвязьбанк|россельхозбанк|хоум кредит|овк|поста банк'

    # Сводка по ролям за 3 года
    $cntResp3 = 0; $cntPl3 = 0; $cntOther3 = 0
    $criticalCases = New-Object System.Collections.ArrayList   # дела для детального разбора (суммы)
    $shownRows = New-Object System.Collections.ArrayList       # строки таблицы дел (номер, суд, тип, дата, роль)

    foreach ($c in $cases) {
        $startDate = ''
        if ($c.PSObject.Properties.Name -contains 'StartDate') { $startDate = [string]$c.StartDate }
        $in3years = $false
        $dt = $null
        if (-not [string]::IsNullOrEmpty($startDate)) {
            try {
                $dt = [datetime]::ParseExact($startDate, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
                if ($dt -ge $cutoff) { $in3years = $true }
            } catch { $in3years = $false }
        }

        $role = $null  # role: 'respondent'|'plaintiff'|'third'|'other'|'unknown'
        $isResp = Test-ArbitrPersonInRole -Case $c -Role 'Respondents' -Inn $inn -Name $fullName
        $isPl  = Test-ArbitrPersonInRole -Case $c -Role 'Plaintiffs' -Inn $inn -Name $fullName
        $isThird = Test-ArbitrPersonInRole -Case $c -Role 'Thirds' -Inn $inn -Name $fullName
        $isOther = Test-ArbitrPersonInRole -Case $c -Role 'Others' -Inn $inn -Name $fullName
        if ($isResp) { $role = 'respondent' } elseif ($isPl) { $role = 'plaintiff' } elseif ($isThird) { $role = 'third' } elseif ($isOther) { $role = 'other' }

        $caseType = ''; if ($c.PSObject.Properties.Name -contains 'CaseType') { $caseType = [string]$c.CaseType }
        $caseNum = ''; if ($c.PSObject.Properties.Name -contains 'CaseNumber') { $caseNum = [string]$c.CaseNumber }
        $court = ''; if ($c.PSObject.Properties.Name -contains 'Court') { $court = [string]$c.Court }

        # Критичные дела определяем в любом случае (банкротство ответчиком, иски банков/коллекторов):
        # банкротное дело значимо независимо от возраста.
        $isCritical = $false
        if ($role -eq 'respondent') {
            if ($caseType -eq 'Б') { $isCritical = $true }
            else {
                $plNames = @($c.Plaintiffs | ForEach-Object { if ($_ -ne $null -and $_.PSObject.Properties.Name -contains 'Name') { [string]$_.Name } })
                foreach ($pn in $plNames) {
                    if ($pn -match $bankWords) { $isCritical = $true; break }
                }
            }
        }
        if ($isCritical) { [void]$criticalCases.Add([pscustomobject]@{ CaseId = $c.CaseId; Number = $caseNum; Type = $caseType; Court = $court }) }

        # В сводку за 3 года попадают только дела последних 3 лет
        if (-not $in3years) { continue }

        switch ($role) {
            'respondent' { $cntResp3++ }
            'plaintiff'  { $cntPl3++ }
            default      { $cntOther3++ }
        }

        # Строка таблицы (только за 3 года)
        $roleTxt = switch ($role) { 'respondent' { 'Ответчик' } 'plaintiff' { 'Истец' } 'third' { 'Третье лицо' } 'other' { 'Другое' } default { '—' } }
        $caseTypeTxt = switch ($caseType) { 'Б' { 'Банкротство' } 'А' { 'Адм.' } 'Г' { 'Гражд.' } default { $caseType } }
        $caseIdV = ''; if ($c.PSObject.Properties.Name -contains 'CaseId') { $caseIdV = [string]$c.CaseId }
        [void]$shownRows.Add([pscustomobject]@{ CaseId = $caseIdV; Number = $caseNum; Court = $court; Type = $caseTypeTxt; Role = $roleTxt; Start = $startDate; Sum = 0; Status = '' })
    }

    $out.Ok = $true

    if ($cntResp3 -eq 0 -and $cntPl3 -eq 0 -and $cntOther3 -eq 0) {
        $out.Found = $false
        $out.Detail = 'По арбитражным делам (kad.arbitr.ru) за последние 3 года записей не найдено'
        return $out
    }

    $out.Found = $true
    $out.Table = @{ Items = @($shownRows) }
    # Дозаполняем строки таблицы деталями (статус дела и сумма исковых требований),
    # чтобы пользователь сразу видел серьёзность разбирательства. Детали тянем
    # по каждому делу из таблицы (с кэшем повторов), ограничением сверху, чтобы
    # не выжечь лимит api-assist на проверке с большим числом дел.
    $arbDetailLimit = 12
    $arbDetailDone = 0
    for ($ai = 0; $ai -lt @($shownRows).Count -and $arbDetailDone -lt $arbDetailLimit; $ai++) {
        $row = @($shownRows)[$ai]
        $cid = ''; if ($row -ne $null -and $row.PSObject.Properties.Name -contains 'CaseId') { $cid = [string]$row.CaseId }
        if ([string]::IsNullOrEmpty($cid)) { continue }
        $info = Get-ArbitrCaseInfo -Key $Key -CaseId $cid
        if ($info -ne $null) {
            if ($row.PSObject.Properties.Name -contains 'Status') { $row.Status = [string]$info.State }
            if ($row.PSObject.Properties.Name -contains 'Sum') { $row.Sum = $info.Sum }
            $arbDetailDone++
        }
    }
    $out.Summary = 'Автопроверка арбитража: ответчик за 3 года — ' + $cntResp3 + ', истец — ' + $cntPl3 + ', другое — ' + $cntOther3

    # Уровень риска
    if (@($criticalCases).Count -gt 0) {
        $out.Level = 'high'
        # Детали только для критичных (топ-N): сумма/тип иска
        $summText = ''
        $detCount = 0
        foreach ($cc in @($criticalCases)) {
            if ($detCount -ge 5) { break }   # не более 5 детальных запросов на проверку
            $det = Get-ArbitrCaseDetails -Key $Key -CaseId $cc.CaseId
            if ($det -ne $null) { $summText += $det }
            $detCount++
        }
        $out.Detail = 'Найдены значимые арбитражные дела (ответчик): банкротство и/или иски банков/коллекторов. Всего дел за 3 года: ' + ($cntResp3 + $cntPl3 + $cntOther3) + '. ' + $out.Summary + '.'
        if (-not [string]::IsNullOrEmpty($summText)) { $out.Detail += $summText }
    } else {
        $out.Level = 'mid'
        $out.Detail = 'Найдены арбитражные дела, но значимых (ответчик по банкротству / иски банков и коллекторов) нет. ' + $out.Summary + '. Требуется ручная перепроверка для определения уровня риска.'
    }

    return $out
}

function Test-ArbitrPersonInRole {
    <# Проверяет, встречается ли человек (по ИНН или ФИО) в конкретной роли дела. #>
    param($Case, [string]$Role, [string]$Inn, [string]$Name)
    if ($Case -eq $null -or -not $Case.PSObject.Properties.Name -contains $Role) { return $false }
    $list = @($Case.$Role)
    if ($list.Count -eq 0) { return $false }
    if (-not [string]::IsNullOrEmpty($Inn)) {
        foreach ($it in $list) {
            if ($it -ne $null -and $it.PSObject.Properties.Name -contains 'Inn' -and -not [string]::IsNullOrEmpty([string]$it.Inn)) {
                if (([string]$it.Inn -replace '[^\d]','') -eq $Inn) { return $true }
            }
        }
    }
    if (-not [string]::IsNullOrEmpty($Name)) {
        $needle = Get-NormalizedText $Name
        foreach ($it in $list) {
            if ($it -ne $null -and $it.PSObject.Properties.Name -contains 'Name') {
                $hay = Get-NormalizedText ([string]$it.Name)
                if (-not [string]::IsNullOrEmpty($hay) -and ($hay.Contains($needle) -or $needle.Contains($hay))) { return $true }
            }
        }
    }
    return $false
}

function Get-ArbitrCaseDetails {
    <# Тянет детали дела по ID: тип/сумма исков, статус. Возвращает строку или $null. #>
    param([string]$Key, [string]$CaseId)
    if ([string]::IsNullOrEmpty($CaseId)) { return $null }
    Wait-Polite
    $url = 'https://service.api-assist.com/parser/arbitr_api/details_by_id?key=' + [System.Uri]::EscapeDataString($Key) + '&CaseId=' + [System.Uri]::EscapeDataString($CaseId)
    try {
        $resp = Invoke-HttpGet -Url $url -TimeoutSec 20 -Headers @{ 'Accept' = 'application/json' }
        if ($resp -eq $null -or -not $resp.Ok) { return $null }
        $d = ConvertFrom-Json -InputObject $resp.Text -ErrorAction Stop
        if (-not ($d.PSObject.Properties.Name -contains 'Success') -or [int]$d.Success -ne 1) { return $null }
        if (-not ($d.PSObject.Properties.Name -contains 'Cases') -or @($d.Cases).Count -eq 0) { return $null }
        $c = @($d.Cases)[0]
        $num = ''; if ($c.PSObject.Properties.Name -contains 'CaseNumber') { $num = [string]$c.CaseNumber }
        $state = ''; if ($c.PSObject.Properties.Name -contains 'State') { $state = [string]$c.State }
        $sum = 0
        if ($c.PSObject.Properties.Name -contains 'CaseInstances') {
            foreach ($ci in @($c.CaseInstances)) {
                if ($ci -ne $null -and $ci.PSObject.Properties.Name -contains 'InstanceEvents') {
                    foreach ($ev in @($ci.InstanceEvents)) {
                        if ($ev -ne $null -and $ev.PSObject.Properties.Name -contains 'ClaimSum') {
                            $v = 0.0
                            $cs = ([string]$ev.ClaimSum).Trim()
                            if (-not [string]::IsNullOrEmpty($cs)) {
                                # Сумма приходит строкой вида «140680.88»; дробную часть
                                # парсим числом, а не целым (иначе сумма теряется).
                                $csN = [System.Text.RegularExpressions.Regex]::Replace($cs, '\s', '')
                                if ([double]::TryParse($csN, [System.Globalization.NumberStyles]::Any,
                                        [System.Globalization.CultureInfo]::InvariantCulture, [ref]$v)) {
                                    if ($v -gt $sum) { $sum = $v }
                                }
                            }
                        }
                    }
                }
            }
        }
        $s = ' Дело ' + $num
        if (-not [string]::IsNullOrEmpty($state)) { $s += ' (' + $state + ')' }
        if ($sum -gt 0) { $s += ', сумма исковых требований: ' + $sum + ' руб.' }
        return $s
    } catch { return $null }
}

function Get-ArbitrCaseInfo {
    <# Тянет детали дела по ID для таблицы «Подробно»: статус и сумму исковых
       требований. Возвращает объект { State, Sum } (поля могут быть пустыми).
       Используется для каждой строки таблицы арбитражных дел, чтобы пользователь
       сразу видел серьёзность разбирательства (статус + сумма), не заходя на сайт АС. #>
    param([string]$Key, [string]$CaseId)
    if ([string]::IsNullOrEmpty($CaseId)) { return [pscustomobject]@{ State = ''; Sum = 0 } }

    # Небольшой кэш вызовов внутри проверки: одинаковые дела не переспрашиваем.
    if ($null -ne $script:ArbitrCaseInfoCache -and $script:ArbitrCaseInfoCache.ContainsKey($CaseId)) {
        return $script:ArbitrCaseInfoCache[$CaseId]
    }

    Wait-Polite
    $url = 'https://service.api-assist.com/parser/arbitr_api/details_by_id?key=' + [System.Uri]::EscapeDataString($Key) + '&CaseId=' + [System.Uri]::EscapeDataString($CaseId)
    $info = [pscustomobject]@{ State = ''; Sum = 0 }

    try {
        $resp = Invoke-HttpGet -Url $url -TimeoutSec 20 -Headers @{ 'Accept' = 'application/json' }
        if ($resp -ne $null -and $resp.Ok) {
            $d = ConvertFrom-Json -InputObject $resp.Text -ErrorAction Stop
            if (($d.PSObject.Properties.Name -contains 'Success') -and [int]$d.Success -eq 1 -and
                ($d.PSObject.Properties.Name -contains 'Cases') -and @($d.Cases).Count -gt 0) {
                $c = @($d.Cases)[0]
                if ($c.PSObject.Properties.Name -contains 'State') { $info.State = [string]$c.State }
                if ($c.PSObject.Properties.Name -contains 'CaseInstances') {
                    foreach ($ci in @($c.CaseInstances)) {
                        if ($ci -ne $null -and $ci.PSObject.Properties.Name -contains 'InstanceEvents') {
                            foreach ($ev in @($ci.InstanceEvents)) {
                                if ($ev -ne $null -and $ev.PSObject.Properties.Name -contains 'ClaimSum') {
                                    $v = 0.0
                                    $cs = ([string]$ev.ClaimSum).Trim()
                                    if (-not [string]::IsNullOrEmpty($cs)) {
                                        $csN = [System.Text.RegularExpressions.Regex]::Replace($cs, '\s', '')
                                        if ([double]::TryParse($csN, [System.Globalization.NumberStyles]::Any,
                                                [System.Globalization.CultureInfo]::InvariantCulture, [ref]$v)) {
                                            if ($v -gt $info.Sum) { $info.Sum = $v }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    } catch { }

    # Кэшируем.
    if ($null -eq $script:ArbitrCaseInfoCache) { $script:ArbitrCaseInfoCache = @{} }
    $script:ArbitrCaseInfoCache[$CaseId] = $info
    return $info
}

# ---------------------------------------------------------------- ЧЕКО-резерв реестров

function Test-ChekoRegistries {
    <# Резервная проверка вхождения в открытые реестры (банкротство, дисквалификация,
       недобросовестные поставщики, санкционные списки) через ЧЕКО (checko.ru).
       Используется, когда официальный источник не дал однозначного результата
       (капча, недоступность, ошибка). Работает по ИНН (12 цифр): без ИНН ЧЕКО
       не даёт страницу персоны. Возвращает New-SourceResult или $null, если
       ЧЕКО не дал данных по ключу - тогда точного вывода нет. #>
    param($Person, [string]$Key)

    $inn = ''
    if ($Person.ContainsKey('inn')) { $inn = ([string]$Person['inn']).Trim() }
    $digits = ($inn -replace '[^\d]', '')
    if ($digits.Length -ne 12) { return $null }  # ЧЕКО-резерв только по ИНН физлица

    $regs = Invoke-ChekoRegistries -Inn $digits
    if ($regs -eq $null -or $regs.Count -eq 0) { return $null }

    # Возвращаем результат только для тех реестров, что попросил ключ.
    # True = входит (находка), False = не входит.
    # ВАЖНО: резерв ЧЕКО не видит срока/актуальности (дата окончания дисквалификации,
    # стадия банкротства), поэтому находка здесь НЕ критичная - она набирает баллы,
    # как основной путь банкротства в v14. Это позволяет не завышать риск по
    # маркеру, действительность которого мы не можем проверить датой.
    if ($regs.ContainsKey($Key)) {
        $label = Get-SourceLabel $Key
        if ($regs[$Key]) {
            # ВАЖНО: банкротство даёт ВЫСОКИЙ сразу (критичная находка) - решение
            # пользователя. Данные ЧЕКО считаем корректными, поэтому формулировка
            # обычная, как при подтверждённой находке, без упоминания агрегатора.
            $isCritical = ($Key -eq 'bankruptcy')
            if ($Key -eq 'bankruptcy') {
                $detail = 'Сведения о банкротстве найдены'
            } else {
                $detail = 'Сведения найдены: входит в ' + $label
            }
            return New-SourceResult -Source $Key -Status 'found' -Critical $isCritical `
                -Detail $detail `
                -Link ('https://checko.ru/person/' + $digits) -Query $digits
        }
        $detail = if ($Key -eq 'bankruptcy') { 'В реестре Банкротств записей не найдено' } else { ('Не входит в ' + $label) }
        return New-SourceResult -Source $Key -Status 'not_found' `
            -Detail $detail `
            -Link ('https://checko.ru/person/' + $digits) -Query $digits
    }
    return $null
}

# ---------------------------------------------------------------- ручные источники

function Get-ManualSource {
    <# Справочник источников, которые остаются ручными.
       Для каждого: что это, куда идти, что вписать, на что смотреть.
       Ссылки короткие: параметр с закодированным ФИО такие системы всё равно
       не подставляют в форму, а читать 200 символов процентов человек не может. #>
    param([string]$Key, $Person)

    $full = Get-FullName $Person
    $inn = ''
    if ($Person.ContainsKey('inn')) { $inn = ([string]$Person['inn']).Trim() }
    $birth = ''
    if ($Person.ContainsKey('birth_date')) { $birth = ([string]$Person['birth_date']).Trim() }

    $catalog = @{
        'bankruptcy' = @{
            Title = 'Банкротство (ЕФРСБ)'
            Url   = $script:FedresursUrl
            Steps = 'Вкладка «Должники» → тип «Физическое лицо» → вставить ФИО'
            Note  = 'Если тёзок много, уточните регион, затем сверьте дату рождения и ИНН'
            Query = $full
        }
        'arbitration' = @{
            Title = 'Арбитражные дела (kad.arbitr.ru)'
            Url   = 'https://kad.arbitr.ru/'
            Steps = 'В строку «Участник дела» вставить ФИО, нажать «Найти»'
            Note  = 'Смотрите и как истец, и как ответчик. Для ИП - отдельно по ИНН'
            Query = $(if ($inn) { $inn } else { $full })
        }
        'courts_common' = @{
            Title = 'Суды общей юрисдикции (ГАС «Правосудие»)'
            Url   = 'https://sudrf.ru/'
            # Вторая ссылка: агрегатор судебных решений. Часто работает стабильнее
            # и ищет по всей стране сразу, без выбора региона и суда.
            Url2      = 'https://xn--90afdbaav0bd1afy6eub5d.xn--p1ai/'
            Url2Title = 'Судебные решения.рф (агрегатор)'
            Steps = 'Раздел «Судебное делопроизводство» → поиск по ФИО'
            Note  = 'Требуется выбрать регион и суд. Гражданские и административные дела'
            Query = $full
        }
        'pledges' = @{
            Title = 'Залоги движимого имущества (реестр ФНП)'
            Url   = 'https://www.reestr-zalogov.ru/search/index'
            Steps = 'Поиск по залогодателю → «Физическое лицо» → вставить ФИО'
            Note  = 'Показывает заложенные машины, технику, оборудование'
            Query = $full
        }
        'disqualified' = @{
            Title = 'Реестр дисквалифицированных лиц (ФНС)'
            Url   = 'https://service.nalog.ru/disqualified.do'
            Steps = 'Ввести ФИО в поле поиска'
            Note  = 'Дисквалификация - запрет занимать руководящие должности'
            Query = $full
        }
        'restraint' = @{
            Title = 'Реестр обеспечительных мер (ФНС)'
            Url   = 'https://service.nalog.ru/rom/'
            Steps = 'Ввести ИНН налогоплательщика (10 или 12 цифр)'
            Note  = 'Арест имущества, приостановление операций по счетам - мера налогового органа'
            Query = $(if ($inn) { $inn } else { 'нужен ИНН' })
        }
        'suppliers' = @{
            Title = 'Реестр недобросовестных поставщиков'
            Url   = 'https://zakupki.gov.ru/epz/dishonestsupplier/search/results.html'
            Steps = 'В строку поиска вставить ИНН; по физлицу ищите по ФИО'
            Note  = 'Актуально, если человек или его организация работали по госзаказу'
            Query = $(if ($inn) { $inn } else { $full })
        }
        'cbr_category' = @{
            Title = 'Категория риска ЦБ (платформа ЗСК)'
            Url   = 'https://cbr.ru/counteraction_m_ter/platform_zsk/proverka-po-inn/'
            Steps = 'Ввести ИНН в форму проверки на странице ЦБ'
            Note  = 'Показывает уровень риска по методике 115-ФЗ. Нужен ИНН'
            Query = $(if ($inn) { $inn } else { 'нужен ИНН' })
        }
        'sanctions' = @{
            Title = 'Санкционные списки'
            Url   = 'https://www.fedsfm.ru/documents/terr-list'
            Steps = 'Найти ФИО в перечне на сайте Росфинмониторинга'
            Note  = 'Проверяется автоматически, но при недоступности источника - здесь'
            Query = $full
        }
        'rosfinmonitoring' = @{
            Title = 'Росфинмониторинг (115-ФЗ)'
            Url   = 'https://www.fedsfm.ru/documents/terr-list'
            Steps = 'В строку поиска перечня вставить ФИО заглавными буквами'
            Note  = 'Критичный источник. Не оставляйте непроверенным'
            Query = $full
        }
        'foreign_agent' = @{
            Title = 'Реестр иностранных агентов (Минюст)'
            Url   = 'https://minjust.gov.ru/ru/documents/7756/'
            Steps = 'Открыть реестр и найти ФИО в списке'
            Note  = 'Критичный источник'
            Query = $full
        }
        'fssp_debts' = @{
            Title = 'ФССП - исполнительные производства'
            Url   = 'https://fssp.gov.ru/iss/ip'
            Steps = 'Выбрать «Поиск физических лиц», вставить ФИО, дату рождения и регион'
            Note  = 'Территориальный орган можно выбрать «Все»'
            Query = $full
        }
        'fssp_wanted' = @{
            Title = 'ФССП - розыск должника'
            Url   = 'https://fssp.gov.ru/iss/ip'
            Steps = 'В том же поиске выбрать раздел «Розыск»'
            Note  = 'Критичный источник'
            Query = $full
        }
    }

    if ([string]::IsNullOrEmpty($Key)) { return $catalog }
    if (-not $catalog.ContainsKey($Key)) { return $null }
    return $catalog[$Key]
}

function New-ManualResult {
    <# Обёртка: делает результат-заглушку со статусом manual для источника. #>
    param([string]$Key, $Person, [string]$Reason = '')

    $src = Get-ManualSource -Key $Key -Person $Person
    if ($src -eq $null) {
        return New-SourceResult -Source $Key -Status 'manual' -Detail 'Требуется ручная проверка'
    }

    $detail = 'Требуется ручная проверка'
    if (-not [string]::IsNullOrEmpty($Reason)) { $detail = $Reason }

    $extra = @{ Steps = $src.Steps; Note = $src.Note; Title = $src.Title }
    # Вторая ссылка есть не у всех источников - добавляем, только если задана
    if ($src.ContainsKey('Url2') -and -not [string]::IsNullOrEmpty($src['Url2'])) {
        $extra['Url2'] = $src['Url2']
        $extra['Url2Title'] = $(if ($src.ContainsKey('Url2Title')) { $src['Url2Title'] } else { 'Альтернативный источник' })
    }

    return New-SourceResult -Source $Key -Status 'manual' -Detail $detail `
        -Link $src.Url -Query $src.Query -Extra $extra
}

function Get-ManualBlock {
    <# Готовит блок «требуется ручная проверка» для отчёта:
       заголовок, ссылка, что вставить, на что смотреть. #>
    param([string]$Key, $Person)

    $src = Get-ManualSource -Key $Key -Person $Person
    if ($src -eq $null) { return $null }

    $url2 = ''
    $url2Title = ''
    if ($src.ContainsKey('Url2')) { $url2 = [string]$src['Url2'] }
    if ($src.ContainsKey('Url2Title')) { $url2Title = [string]$src['Url2Title'] }

    return [pscustomobject]@{
        Key       = $Key
        Title     = $src.Title
        Url       = $src.Url
        Url2      = $url2
        Url2Title = $url2Title
        Steps     = $src.Steps
        Note      = $src.Note
        Query     = $src.Query
    }
}

function Get-AllManualKeys {
    <# Источники, которые показываем в блоке ручных проверок, в порядке вывода.

       В списке ТОЛЬКО те, что действительно нужно проверять руками:
         arbitration   - арбитражные дела
         courts_common - суды общей юрисдикции
         cbr_category  - категория риска ЦБ

       Убраны из ручной проверки:
         suppliers - реестр недобросовестных поставщиков: физлицо не бывает
                     поставщиком, там только ИП и юрлица. Каталог записи сохранён
                     на случай, если понадобится, но в отчёт не попадает.
         pledges   - залоги движимого имущества: на оценку риска не влияют,
                     в отчёте только создавали шум.
         disqualified - теперь проверяется автоматически (fns_registry.ps1)
         restraint    - теперь проверяется автоматически (fns_registry.ps1)
         bankruptcy   - теперь проверяется автоматически (fedresurs.ps1) #>
    return @(
        'arbitration',
        'courts_common',
        'cbr_category'
    )
}
