# Модуль проверки банкротства через официальный REST API ЕФРСБ (Федресурс).
#
# Заменяет прежнюю заглушку «проверьте вручную»: у ЕФРСБ есть документированный
# API со спецификацией v1.7.3. Поиск должников - GET /v1/bankrupts, поддерживает
# параметры Inn, Name, Birthdate, Snils, Ogrnip. Это ровно то, что просил заказчик:
# «находит по ИНН или ФИО».
#
# Как устроена авторизация:
#   1. POST /v1/auth с логином и паролем -> JWT-токен, живёт 8 часов.
#   2. Дальше каждый запрос с заголовком Authorization: Bearer <токен>.
#
# Два контура:
#   - тестовый: bank-publications-demo.fedresurs.ru, открытые креды из спецификации
#     (demowebuser / Ax!761BN). На нём есть данные, но старые - для отладки.
#   - продуктивный: bank-publications-prod.fedresurs.ru, логин и пароль выдаются
#     при подключении к сервису. Без них API отвечает 403.
#
# Поэтому модуль работает в двух режимах:
#   - есть креды (заданы в настройках) -> реальная проверка;
#   - нет кредов -> честно сообщаем «требуется подключение» и даём ссылку на сайт.
#
# Настройка кредов. Хранятся в файле fedresurs_config.json рядом с программой
# (не в коде и не в git), права только для владельца. Формат:
#   { "login": "...", "password": "...", "use_demo": false }
# Пароль в открытом виде на диске - компромисс: иначе пришлось бы каждый раз
# вводить вручную. Файл лежит рядом с программой, а не в общих папках.

$script:FedresursDemoUrl = 'https://bank-publications-demo.fedresurs.ru'
$script:FedresursProdUrl = 'https://bank-publications-prod.fedresurs.ru'
$script:FedresursConfigFile = 'fedresurs_config.json'

# Креды тестового контура из официальной спецификации ЕФРСБ (раздел 1.3).
# Они публичные, это не секрет - на них работают все примеры из документации.
$script:FedresursDemoLogin = 'demowebuser'
$script:FedresursDemoPassword = 'Ax!761BN'

# Кэш токена в памяти процесса: живёт 8 часов, повторно не запрашиваем
$script:FedresursToken = $null
$script:FedresursTokenExpires = $null
$script:FedresursBaseUrl = $null

function Get-FedresursConfigPath {
    param([string]$Root)
    if ([string]::IsNullOrEmpty($Root)) {
        $Root = $PSScriptRoot
        if ([string]::IsNullOrEmpty($Root)) { $Root = (Get-Location).Path }
    }
    return (Join-Path $Root $script:FedresursConfigFile)
}

function Read-FedresursConfig {
    <# Читает настройки подключения к ЕФРСБ. Файла нет - возвращает $null.
       Поле api_assist_key опционально: задано - включён API-шлюз api-assist
       для банкротства без капчи. Логин/пароль для шлюза не требуются. #>
    param([string]$Root)

    $path = Get-FedresursConfigPath -Root $Root
    if (-not (Test-Path -LiteralPath $path)) { return $null }

    try {
        $raw = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
        if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
        $cfg = ConvertFrom-Json -InputObject $raw -ErrorAction Stop
        if ($cfg -eq $null) { return $null }

        $login = ''
        $password = ''
        $useDemo = $false
        $apiAssistKey = ''
        if ($cfg.PSObject.Properties.Name -contains 'login') { $login = [string]$cfg.login }
        if ($cfg.PSObject.Properties.Name -contains 'password') { $password = [string]$cfg.password }
        if ($cfg.PSObject.Properties.Name -contains 'use_demo') { $useDemo = [bool]$cfg.use_demo }
        if ($cfg.PSObject.Properties.Name -contains 'api_assist_key') { $apiAssistKey = ([string]$cfg.api_assist_key).Trim() }

        # Для обычного пути ЕФРСБ нужен логин+пароль; только для шлюза достаточно ключа.
        if ([string]::IsNullOrEmpty($login) -and [string]::IsNullOrEmpty($password) -and [string]::IsNullOrEmpty($apiAssistKey)) {
            return $null
        }

        return [pscustomobject]@{
            Login        = $login
            Password     = $password
            UseDemo      = $useDemo
            ApiAssistKey = $apiAssistKey
        }
    } catch {
        return $null
    }
}

function Save-FedresursConfig {
    <# Сохраняет настройки подключения. Права - только владельцу.
       ApiAssistKey опционален. #>
    param([string]$Root, [string]$Login, [string]$Password, [bool]$UseDemo = $false, [string]$ApiAssistKey = '', [switch]$AllowDemo)

    if ([string]::IsNullOrEmpty($Login) -and [string]::IsNullOrEmpty($Password) -and [string]::IsNullOrEmpty($ApiAssistKey)) {
        throw 'Нужны логин и пароль ИЛИ ключ api-assist'
    }

    $path = Get-FedresursConfigPath -Root $Root
    try {
        $payload = [pscustomobject]@{
            login         = $Login
            password      = $Password
            use_demo      = $UseDemo
            api_assist_key = $ApiAssistKey
        }
        $json = ConvertTo-Json -InputObject $payload -Depth 4
        [System.IO.File]::WriteAllText($path, $json, (New-Object System.Text.UTF8Encoding($false)))

        try {
            if ($env:OS -eq 'Windows_NT') {
                $acl = Get-Acl -LiteralPath $path
                $acl.SetAccessRuleProtection($true, $false)
                $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
                $rule = New-Object System.Security.AccessControl.FileSystemAccessRule($me, 'FullControl', 'Allow')
                $acl.SetAccessRule($rule)
                Set-Acl -LiteralPath $path -AclObject $acl
            } else {
                [System.IO.File]::SetUnixFileMode($path, [System.IO.UnixFileMode]'UserRead, UserWrite')
            }
        } catch { }

        return $path
    } catch {
        throw ('Не удалось сохранить настройки: ' + $_.Exception.Message)
    }
}

function Get-FedresursBaseUrl {
    param([string]$Root)

    # 1. Если уже определили в этом процессе - возвращаем
    if (-not [string]::IsNullOrEmpty($script:FedresursBaseUrl)) { return $script:FedresursBaseUrl }

    # 2. Смотрим настройки: тестовый или продуктивный контур
    $cfg = Read-FedresursConfig -Root $Root
    if ($cfg -ne $null -and $cfg.UseDemo) {
        return $script:FedresursDemoUrl
    }
    if ($cfg -ne $null) {
        return $script:FedresursProdUrl
    }
    return $null
}

function Connect-Fedresurs {
    <# Получает JWT-токен. Возвращает объект: Ok, Token, Error, Mode (demo/prod). #>
    param([string]$Root)

    $result = [pscustomobject]@{
        Ok    = $false
        Token = ''
        Error = ''
        Mode  = ''
        Base  = ''
    }

    # Токен ещё жив - переиспользуем
    if (-not [string]::IsNullOrEmpty($script:FedresursToken) -and
        $script:FedresursTokenExpires -ne $null -and
        (Get-Date) -lt $script:FedresursTokenExpires) {
        $result.Ok = $true
        $result.Token = $script:FedresursToken
        $result.Base = $script:FedresursBaseUrl
        $result.Mode = $(if ($script:FedresursBaseUrl -eq $script:FedresursDemoUrl) { 'demo' } else { 'prod' })
        return $result
    }

    # Определяем, куда и с какими кредами идти
    $cfg = Read-FedresursConfig -Root $Root
    $login = ''
    $password = ''
    $base = ''
    $mode = ''

    if ($cfg -ne $null -and $cfg.UseDemo) {
        # Тестовый контур: креды из спецификации, но можно и свои
        $login = $cfg.Login
        $password = $cfg.Password
        $base = $script:FedresursDemoUrl
        $mode = 'demo'
    } elseif ($cfg -ne $null) {
        $login = $cfg.Login
        $password = $cfg.Password
        $base = $script:FedresursProdUrl
        $mode = 'prod'
    } else {
        # Настроек нет - пробуем тестовый контур, чтобы проверить работоспособность
        $login = $script:FedresursDemoLogin
        $password = $script:FedresursDemoPassword
        $base = $script:FedresursDemoUrl
        $mode = 'demo'
    }

    $body = ConvertTo-JsonCompact @{ login = $login; password = $password }
    $resp = Invoke-HttpPost -Url ($base + '/v1/auth') -Body $body -ContentType 'application/json' -TimeoutSec 25

    if (-not $resp.Ok) {
        if ($resp.StatusCode -eq 403 -or $resp.StatusCode -eq 401) {
            $result.Error = 'Доступ к API ЕФРСБ не разрешён (код ' + $resp.StatusCode + ')'
        } else {
            $why = $resp.Error
            if ([string]::IsNullOrEmpty($why)) { $why = 'код ' + $resp.StatusCode }
            $result.Error = 'Не удалось авторизоваться в ЕФРСБ: ' + $why
        }
        $result.Mode = $mode
        $result.Base = $base
        return $result
    }

    $jwt = ''
    try {
        $parsed = ConvertFrom-Json -InputObject $resp.Text -ErrorAction Stop
        if ($parsed.PSObject.Properties.Name -contains 'jwt') { $jwt = [string]$parsed.jwt }
    } catch { }

    if ([string]::IsNullOrEmpty($jwt)) {
        $result.Error = 'ЕФРСБ не вернул токен - возможно, изменился формат ответа'
        $result.Mode = $mode
        $result.Base = $base
        return $result
    }

    # Токен живёт 8 часов; берём с запасом 7 часов
    $script:FedresursToken = $jwt
    $script:FedresursTokenExpires = (Get-Date).AddHours(7)
    $script:FedresursBaseUrl = $base

    $result.Ok = $true
    $result.Token = $jwt
    $result.Base = $base
    $result.Mode = $mode
    return $result
}

function Search-FedresursBankrupts {
    <# Поиск должника по ИНН, ФИО или СНИЛС.
       Возвращает: Ok, Total, Items, Error, Mode. #>
    param(
        [string]$Inn = '',
        [string]$Name = '',
        [string]$Birthdate = '',
        [string]$Snils = '',
        [string]$Root = '',
        [int]$Limit = 10
    )

    $result = [pscustomobject]@{
        Ok    = $false
        Total = 0
        Items = @()
        Error = ''
        Mode  = ''
    }

    # Нужен хотя бы один идентификатор
    if ([string]::IsNullOrEmpty($Inn) -and [string]::IsNullOrEmpty($Name) -and [string]::IsNullOrEmpty($Snils)) {
        $result.Error = 'Нужен ИНН, ФИО или СНИЛС для поиска'
        return $result
    }

    $auth = Connect-Fedresurs -Root $Root
    $result.Mode = $auth.Mode
    if (-not $auth.Ok) {
        $result.Error = $auth.Error
        return $result
    }

    # Собираем строку запроса. Type=Person обязателен, иначе API вернёт ошибку.
    $query = New-Object System.Collections.ArrayList
    [void]$query.Add('Type=Person')
    [void]$query.Add('Offset=0')
    [void]$query.Add('Limit=' + $Limit)

    if (-not [string]::IsNullOrEmpty($Inn)) {
        $digits = ($Inn -replace '[^\d]', '')
        [void]$query.Add('Inn=' + [System.Uri]::EscapeDataString($digits))
    }
    if (-not [string]::IsNullOrEmpty($Name)) {
        [void]$query.Add('Name=' + [System.Uri]::EscapeDataString($Name))
    }
    if (-not [string]::IsNullOrEmpty($Birthdate)) {
        [void]$query.Add('Birthdate=' + [System.Uri]::EscapeDataString($Birthdate))
    }
    if (-not [string]::IsNullOrEmpty($Snils)) {
        [void]$query.Add('Snils=' + [System.Uri]::EscapeDataString(($Snils -replace '[^\d]', '')))
    }

    $url = $auth.Base + '/v1/bankrupts?' + ($query -join '&')
    $headers = @{ 'Authorization' = 'Bearer ' + $auth.Token }
    $resp = Invoke-HttpGet -Url $url -Headers $headers -TimeoutSec 30

    if (-not $resp.Ok) {
        $why = $resp.Error
        if ([string]::IsNullOrEmpty($why)) { $why = 'код ' + $resp.StatusCode }
        $result.Error = 'ЕФРСБ не ответил на поиск: ' + $why
        return $result
    }

    try {
        $data = ConvertFrom-Json -InputObject $resp.Text -ErrorAction Stop
    } catch {
        $result.Error = 'Ответ ЕФРСБ не разобран'
        return $result
    }

    $total = 0
    if ($data.PSObject.Properties.Name -contains 'total') { $total = [int]$data.total }

    $items = @()
    if ($data.PSObject.Properties.Name -contains 'pageData' -and $data.pageData -ne $null) {
        $items = @($data.pageData)
    }

    $result.Ok = $true
    $result.Total = $total
    $result.Items = $items
    return $result
}

function Get-BankruptPersonName {
    <# ФИО из записи должника ЕФРСБ: собираем из lastName/firstName/middleName. #>
    param($Item)

    if ($Item -eq $null) { return '' }
    if (-not ($Item.PSObject.Properties.Name -contains 'data')) { return '' }
    $d = $Item.data
    if ($d -eq $null) { return '' }

    $parts = @()
    foreach ($f in @('lastName', 'firstName', 'middleName')) {
        if ($d.PSObject.Properties.Name -contains $f) {
            $v = [string]$d.$f
            if (-not [string]::IsNullOrWhiteSpace($v)) { $parts += $v.Trim() }
        }
    }
    return ($parts -join ' ')
}

function Test-FedresursBankruptcy {
    <# Проверка банкротства физлица через официальный API ЕФРСБ.
       Заменяет прежнюю заглушку: ищет по ИНН, а если ИНН нет - по ФИО. #>
    param($Person, [string]$Root = '')

    $full = Get-FullName $Person
    $inn = ''
    if ($Person.ContainsKey('inn')) { $inn = ([string]$Person['inn']).Trim() }
    $birth = ''
    if ($Person.ContainsKey('birth_date')) { $birth = ([string]$Person['birth_date']).Trim() }

    if ([string]::IsNullOrEmpty($full) -and [string]::IsNullOrEmpty($inn)) {
        return New-SourceResult -Source 'bankruptcy' -Status 'error' `
            -Detail 'Нет данных для проверки банкротства'
    }

    Wait-Polite

    # Ищем по ИНН, если есть; иначе по ФИО
    $res = $null
    $howSearched = ''
    if (-not [string]::IsNullOrEmpty($inn)) {
        $res = Search-FedresursBankrupts -Inn $inn -Root $Root -Limit 10
        $howSearched = 'по ИНН ' + $inn
    } else {
        $res = Search-FedresursBankrupts -Name $full -Root $Root -Limit 10
        $howSearched = 'по ФИО'
    }

    if (-not $res.Ok) {
        # Не смогли проверить: нет доступа, нет связи, ошибка API.
        # Честно уводим в ручную проверку с объяснением причины.
        $why = $res.Error
        if ([string]::IsNullOrEmpty($why)) { $why = 'причина не указана' }

        return New-SourceResult -Source 'bankruptcy' -Status 'manual' `
            -Detail ('ЕФРСБ: ' + $why + '. Проверьте вручную на Федресурсе') `
            -Link $script:FedresursUrl -Query ($inn + ' / ' + $full)
    }

    # Ответ получен. Ищем точное совпадение, чтобы не поймать однофамильцев.
    $matches = @()
    foreach ($item in $res.Items) {
        $itemInn = ''
        if ($item.PSObject.Properties.Name -contains 'data' -and $item.data -ne $null) {
            if ($item.data.PSObject.Properties.Name -contains 'inn') { $itemInn = [string]$item.data.inn }
        }

        $isMatch = $false
        if (-not [string]::IsNullOrEmpty($inn)) {
            # Искали по ИНН: совпадение ИНН - точное попадание
            $isMatch = ($itemInn -eq ($inn -replace '[^\d]', ''))
        } else {
            # Искали по ФИО: сверяем нормализованное ФИО
            $itemName = Get-BankruptPersonName -Item $item
            $needle = Get-NormalizedText $full
            $hay = Get-NormalizedText $itemName
            $isMatch = ($hay.Contains($needle) -or $needle.Contains($hay))
        }

        if ($isMatch) { $matches += $item }
    }

    $modeText = ''
    if ($res.Mode -eq 'demo') { $modeText = ' (тестовый контур)' }

    if ($matches.Count -gt 0) {
        $first = $matches[0]
        $name = Get-BankruptPersonName -Item $first
        $dateModif = ''
        if ($first.PSObject.Properties.Name -contains 'dateLastModif') {
            $d = ConvertTo-DateRu ([string]$first.dateLastModif)
            if (-not [string]::IsNullOrEmpty($d)) { $dateModif = ', карточка изменена ' + $d }
        }

        $detail = 'Сведения о банкротстве в ЕФРСБ найдены: ' + $name + $dateModif + $modeText
        if ($matches.Count -gt 1) { $detail += '. Всего совпадений: ' + $matches.Count }

        return New-SourceResult -Source 'bankruptcy' -Status 'found' -Critical $true `
            -Detail $detail -Link $script:FedresursUrl -Query ($inn + ' / ' + $full) `
            -Extra @{ Count = $matches.Count; Guid = [string]$first.guid; Mode = $res.Mode }
    }

    # Записи по запросу есть, но точного совпадения нет - однофамильцы
    $detail = 'В ЕФРСБ записей о банкротстве не найдено'
    if ($res.Total -gt 0) {
        $detail = 'В ЕФРСБ найдено записей по запросу: ' + $res.Total + ', но точного совпадения нет - это однофамильцы'
    }
    $detail += $modeText

    return New-SourceResult -Source 'bankruptcy' -Status 'not_found' `
        -Detail $detail -Link $script:FedresursUrl -Query ($inn + ' / ' + $full) `
        -Extra @{ Mode = $res.Mode }
}

function Test-FedresursConfirm {
    <# Дополнительная проверка банкротства через публичный сайт Федресурса
       (bankrot.fedresurs.ru) по ИНН/ФИО, БЕЗ авторизации и ключей.

       Зачем: официальный API ЕФРСБ (fedresurs.ps1 / Test-FedresursBankruptcy)
       требует логин/пароль и может не дать ответа (нет кредов, 403, demo-контур).
       Публичный сайт отдаёт карточку должника всем без ключей - но защищён
       Qrator, поэтому скриптовый запрос часто ловит капчу/SPA-оболочку.

       Функция тихая (исключений наружу не бросает) и возвращает:
       {
         Status : 'ok' | 'manual',
         Found  : $true | $false   (если Status=ok: есть ли банкротство по ИНН),
         Detail : текст для отчёта,
         Link   : ссылка на Федресурс с уже подставленным ИНН,
         Confirmed : $true | $false  (Status=ok и запрос действительно вернул данные)
       }
       Если Федресурс не дал данных (капча/SPA/ошибка/таймаут) - Status='manual',
       Found=$false, Confirmed=$false: программе это НЕ ломает проверку, а лишь
       подсказывает «можно перепроверить по ссылке». #>
    param($Person, [string]$Inn = '')

    $out = [pscustomobject]@{ Status = 'manual'; Found = $false; Detail = ''; Link = ''; Confirmed = $false }

    $full = ''
    if ($Person -ne $null) { $full = Get-FullName $Person }
    if ([string]::IsNullOrEmpty($full) -and $Person -ne $null -and $Person.ContainsKey('inn')) {
        $full = ([string]$Person['inn']).Trim()
    }
    $digits = ($Inn -replace '[^\d]', '')

    # Ссылка с уже подставленным ИНН (для ручного перехода): ищем по ИНН.
    # Федресурс ищет и по ИНН в поле поиска сайта.
    $baseLink = 'https://bankrot.fedresurs.ru/search?query=' + [System.Uri]::EscapeDataString($digits)
    $out.Link = $baseLink
    if ([string]::IsNullOrEmpty($digits)) {
        $out.Detail = 'Для проверки на Федресурсе нужен ИНН'
        return $out
    }

    Wait-Polite

    # Тихий запрос к публичному Федресурсу. Любая ошибка => manual, без падения.
    $resp = $null
    try {
        $ua = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36'
        $resp = Invoke-HttpGet -Url $baseLink -TimeoutSec 20 -Headers @{ 'User-Agent' = $ua; 'Accept' = 'text/html,application/xhtml+xml,*/*' }
    } catch {
        $out.Detail = 'Федресурс не ответил на проверку'
        return $out
    }

    # Qrator / капча / SPA-оболочка: данных нет. Это НЕ результат "не найдено",
    # а невозможность проверить - ведём к ручному переходу по ссылке.
    $body = ''
    if ($resp -ne $null -and $resp.Ok -and -not [string]::IsNullOrEmpty($resp.Text)) { $body = [string]$resp.Text }
    $looksBlocked = ($resp -eq $null -or -not $resp.Ok -or $resp.StatusCode -in @(401, 403, 429) -or
                     $body -match 'qauth_|captcha|Are you a human|__qrator|g-recaptcha|hCaptcha|DataDome' -or
                     $body -notmatch 'банкрот|банкротство|bankrupt|должник')

    if ($looksBlocked) {
        # Не смогли проверить автоматически - предложим ручной переход по ссылке.
        $out.Detail = 'Федресурс не пропустил автоматическую проверку. При необходимости перепроверьте через Федресурс по ссылке'
        return $out
    }

    # Дошли сюда - Федресурс ответил данными (капчи нет).
    # Честно определяем: есть ли в ответе признаки банкротства по этому ИНН.
    $out.Confirmed = $true
    $out.Status = 'ok'
    $needle = $digits
    $found = $body -match ($needle -replace '([\\\.\+\*\?\[\^\]\$\(\)\{\}\=\!\<\>\|\:\-])', '\$1')
    $byBankrupt = $body -match 'банкрот|банкротство|несостоятельн|процедура банкротства'
    # «Найдено» только если в ответе есть и ИНН, и явный признак банкротства,
    # либо явная формулировка отсутствия (чтобы не гадать по однофамильцам).
    if ($body -match 'записей не найдено|ничего не найдено|не найдено|0 результат|по запросу ничего') {
        $out.Found = $false
    } elseif ($found -and $byBankrupt) {
        $out.Found = $true
    } else {
        $out.Found = $false
    }
    return $out
}

function Test-FedresursApiAssist {
    <# Проверка банкротства через платный API-шлюз api-assist (service.api-assist.com).
       Шлюз сам обходит Qrator-капчу на bankrot.fedresurs.ru и отдаёт чистый JSON.

       Используется, когда в fedresurs_config.json задан ключ (api_assist_key).
       Ищет должника по ИНН (fizCode) или по ФИО. Возвращает объект результата:

       { Ok, Found, Total, Items, Detail, Link, Error, Mode }
       - Ok=true,  найден  -> Found=true,  Detail с ФИО/данными
       - Ok=true,  не найден -> Found=false, Detail «не найдено»
       - Ok=false           -> Error (нет ключа / лимит / ошибка шлюза)

       Функция тихая: исключений наружу не бросает, сетевые сбои и лимиты
       глотает и возвращает Ok=false, чтобы Test-Bankruptcy мог пойти по
       текущему (официальному) пути. #>
    param($Person, [string]$Key = '', [string]$Root = '')

    $out = [pscustomobject]@{ Ok = $false; Found = $false; Total = 0; Items = @(); Detail = ''; Link = ''; Error = ''; Mode = 'api_assist' }

    if ([string]::IsNullOrWhiteSpace($Key)) {
        $out.Error = 'нет ключа api-assist'
        return $out
    }

    # Парсим ФИО и ИНН из объекта человека
    $inn = ''
    $last = ''; $first = ''; $middle = ''
    if ($Person -ne $null) {
        if ($Person.ContainsKey('inn')) { $inn = ([string]$Person['inn']).Trim() -replace '[^\d]', '' }
        if ($Person.ContainsKey('last_name')) { $last = ([string]$Person['last_name']).Trim() }
        if ($Person.ContainsKey('first_name')) { $first = ([string]$Person['first_name']).Trim() }
        if ($Person.ContainsKey('middle_name')) { $middle = ([string]$Person['middle_name']).Trim() }
    }

    if ([string]::IsNullOrEmpty($inn) -and [string]::IsNullOrEmpty($last) -and [string]::IsNullOrEmpty($first)) {
        $out.Error = 'нет ИНН или ФИО для поиска по api-assist'
        return $out
    }

    Wait-Polite

    # Строим URL. По ИНН ищем через fizCode, иначе по ФИО.
    $base = 'https://service.api-assist.com/parser/fedresurs_api/search_fiz'
    $parts = New-Object System.Collections.ArrayList
    [void]$parts.Add('key=' + [System.Uri]::EscapeDataString($Key))
    if (-not [string]::IsNullOrEmpty($inn)) {
        [void]$parts.Add('fizCode=' + $inn)
    } else {
        if (-not [string]::IsNullOrEmpty($last)) { [void]$parts.Add('lastName=' + [System.Uri]::EscapeDataString($last)) }
        if (-not [string]::IsNullOrEmpty($first)) { [void]$parts.Add('firstName=' + [System.Uri]::EscapeDataString($first)) }
        if (-not [string]::IsNullOrEmpty($middle)) { [void]$parts.Add('patronymic=' + [System.Uri]::EscapeDataString($middle)) }
    }
    $url = $base + '?' + ($parts -join '&')

    $link = 'https://bankrot.fedresurs.ru/'
    $out.Link = $link

    # Вызов шлюза. Любой сбой -> Ok=false.
    $resp = $null
    try {
        $resp = Invoke-HttpGet -Url $url -TimeoutSec 30 -Headers @{ 'Accept' = 'application/json' }
    } catch {
        $out.Error = 'Ошибка обращения к api-assist: ' + $_.Exception.Message
        return $out
    }

    if ($resp -eq $null -or -not $resp.Ok) {
        $out.Error = 'api-assist не ответил на запрос'
        return $out
    }

    # Разбор JSON. Явные ошибки шлюза (лимиты, неверный ключ) -> Ok=false.
    try {
        $data = ConvertFrom-Json -InputObject $resp.Text -ErrorAction Stop
    } catch {
        $out.Error = 'Ответ api-assist не разобран'
        return $out
    }

    # success=0 или поле error -> не удалось (не расходует наш результат)
    if ($data.PSObject.Properties.Name -contains 'success' -and [int]$data.success -ne 1) {
        $out.Error = 'api-assist: запрос не выполнен'
        if ($data.PSObject.Properties.Name -contains 'error' -and -not [string]::IsNullOrEmpty($data.error)) {
            $out.Error = 'api-assist: ' + [string]$data.error
        }
        return $out
    }
    if ($data.PSObject.Properties.Name -contains 'error' -and -not [string]::IsNullOrEmpty([string]$data.error)) {
        $out.Error = 'api-assist: ' + [string]$data.error
        return $out
    }

    $total = 0
    if ($data.PSObject.Properties.Name -contains 'total_count') {
        $p = 0
        if ([int]::TryParse([string]$data.total_count, [ref]$p)) { $total = $p }
    }

    $items = @()
    if ($data.PSObject.Properties.Name -contains 'records' -and $data.records -ne $null) {
        $items = @($data.records)
    }

    $out.Total = $total
    $out.Items = $items

    # Матчинг: точное совпадение по ИНН или по ФИО (чтобы не поймать однофамильцев).
    $match = $null
    if ($items.Count -gt 0) {
        if (-not [string]::IsNullOrEmpty($inn)) {
            # Искали по ИНН: совпадение ИНН-поля = точное попадание
            foreach ($it in $items) {
                $itInn = ''
                if ($it.PSObject.Properties.Name -contains 'inn') { $itInn = ([string]$it.inn -replace '[^\d]', '') }
                if (-not [string]::IsNullOrEmpty($itInn) -and $itInn -eq $inn) { $match = $it; break }
            }
        } else {
            # Искали по ФИО: сверяем нормализованное ФИО из поля debtor
            $needle = Get-NormalizedText ($last + ' ' + $first + ' ' + $middle)
            foreach ($it in $items) {
                $debtor = ''
                if ($it.PSObject.Properties.Name -contains 'debtor') { $debtor = [string]$it.debtor }
                if ([string]::IsNullOrEmpty($debtor)) { continue }
                $hay = Get-NormalizedText $debtor
                if ($hay.Contains($needle) -or $needle.Contains($hay)) { $match = $it; break }
            }
        }
    }

    $out.Ok = $true

    if ($match -ne $null) {
        $name = [string]$match.debtor
        $detail = 'Сведения о банкротстве в ЕФРСБ найдены: ' + $name + ' (api-assist)'
        if ($total -gt 1) { $detail += '. Всего записей по запросу: ' + $total }
        $out.Found = $true
        $out.Detail = $detail
        return $out
    }

    # Записи есть, но точного совпадения нет - однофамильцы, либо просто не найден.
    $detail = 'В ЕФРСБ записей о банкротстве не найдено'
    if ($total -gt 0) {
        $detail = 'В ЕФРСБ найдено записей по запросу: ' + $total + ', но точного совпадения нет - это однофамильцы'
    }
    $out.Detail = $detail
    return $out
}
