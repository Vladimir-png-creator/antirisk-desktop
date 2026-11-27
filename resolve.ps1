# Модуль: определение ФИО по ИНН.
#
# Зачем. Если человек дал только ИНН, половина источников (ФССП, иноагенты,
# Росфинмониторинг) работать не может: им нужно ФИО. Логично один раз выяснить
# ФИО по ИНН и дальше проверять по всем источникам.
#
# Важное ограничение, которое нельзя обойти кодом:
#   - ИНН из 10 цифр - это организация. ФИО физлица у него нет вообще.
#   - ИНН из 12 цифр - физлицо или ИП.
#   - ФИО индивидуального предпринимателя есть в открытом ЕГРИП.
#   - ФИО обычного физлица ФНС НЕ публикует: это персональные данные.
#
# Поэтому резолвинг работает только для ИП. Для остальных честно возвращаем
# "не удалось" с объяснением причины, а не делаем вид, что проверили.
#
# Правило безопасности: найденное ФИО не подставляется молча как факт.
# Ошибка в одном символе - и проверка пойдёт по другому человеку. Поэтому
# в отчёте оно помечается как "определено по ИНН", чтобы человек мог сверить.

$script:EgrulBase = 'https://egrul.nalog.ru'
# Корень сайта отдаёт 307-редирект на http://, и PowerShell на этом спотыкается.
# Поэтому везде ходим на конкретную страницу и на неё же шлём POST.
$script:EgrulPage = 'https://egrul.nalog.ru/index.html'
# Поиск идёт POST-ом на корень сайта (форма шлёт action="."), а не на /search-proc.json.
# Проверено вживую: POST / с полями query/page/pageSize/vyp3CaptchaToken -> {"t":"...","captchaRequired":false}
$script:EgrulResult = 'https://egrul.nalog.ru/search-result/'

function ConvertTo-TitleCaseFio {
    <# ЕГРЮЛ отдаёт ФИО ЗАГЛАВНЫМИ: "ГУБАНОВ ОЛЕГ ГЕННАДЬЕВИЧ".
       Приводим к обычному виду: "Губанов Олег Геннадьевич".
       Дефисные и составные части (Иванова-Петрова) тоже обрабатываем. #>
    param([string]$Fio)

    if ([string]::IsNullOrWhiteSpace($Fio)) { return '' }

    $parts = @($Fio.Trim() -split '\s+' | Where-Object { $_ -ne '' })
    $out = @()
    foreach ($p in $parts) {
        if ($p.Length -eq 0) { continue }
        # Обрабатываем части через дефис отдельно
        $sub = @()
        foreach ($chunk in ($p -split '-')) {
            if ($chunk.Length -eq 0) { $sub += ''; continue }
            $lower = $chunk.ToLower()
            $first = $lower.Substring(0, 1).ToUpper()
            if ($lower.Length -gt 1) { $sub += ($first + $lower.Substring(1)) }
            else { $sub += $first }
        }
        $out += ($sub -join '-')
    }
    return ($out -join ' ')
}

function Get-FioFromEgrul {
    <# Пробует получить ФИО по ИНН из официального ЕГРЮЛ/ЕГРИП.
       Схема: открыть главную (cookie) -> POST search-proc.json ->
       получить токен -> GET search-result/{token} -> разобрать JSON.
       Возвращает: Status (ok | not_ip | no_inn | error), Fio, Detail, Source, Inn. #>
    param([string]$Inn)

    $result = [pscustomobject]@{
        Status = 'no_inn'
        Fio    = ''
        Ogrnip = ''
        Detail = ''
        Source = 'ЕГРЮЛ/ЕГРИП'
        Inn    = $Inn
    }

    if ([string]::IsNullOrWhiteSpace($Inn)) {
        $result.Detail = 'ИНН не указан'
        return $result
    }

    $digits = ($Inn -replace '[^\d]', '')

    if ($digits.Length -eq 10) {
        $result.Status = 'not_ip'
        $result.Detail = 'ИНН из 10 цифр принадлежит организации - ФИО физлица у него нет'
        return $result
    }
    if ($digits.Length -ne 12) {
        $result.Status = 'error'
        $result.Detail = 'ИНН должен быть из 10 или 12 цифр'
        return $result
    }

    Wait-Polite
    $session = New-HttpSession
    if ($session -eq $null) {
        $result.Status = 'error'
        $result.Detail = 'Не удалось создать сессию для запроса к ЕГРЮЛ'
        return $result
    }

    # Шаг 1: главная страница - нужны cookie сессии
    $opened = Invoke-HttpGet -Url $script:EgrulPage -Session $session -TimeoutSec 20
    if (-not $opened.Ok) {
        $result.Status = 'error'
        # Показываем настоящую причину, а не общее «нет связи»:
        # по ней можно понять, что чинить - прокси, TLS или что-то ещё.
        $why = $opened.Error
        if ([string]::IsNullOrEmpty($why)) { $why = 'нет ответа' }
        if ($opened.StatusCode -gt 0) { $why = 'HTTP ' + $opened.StatusCode + ' - ' + $why }
        $result.Detail = 'ЕГРЮЛ недоступен: ' + $why
        return $result
    }

    # Шаг 2: поиск. POST на корень сайта - так делает сама форма ЕГРЮЛ.
    $body = ConvertTo-UrlEncoded @{
        query             = $digits
        page              = '1'
        pageSize          = '10'
        nameEq            = ''
        vyp3CaptchaToken  = ''
        region            = ''
    }
    # POST принимает только корень сайта; index.html на POST отвечает 405
    $search = Invoke-HttpPost -Url ($script:EgrulBase + '/') -Body $body -Session $session `
        -Headers @{ 'X-Requested-With' = 'XMLHttpRequest'; 'Referer' = $script:EgrulPage } `
        -TimeoutSec 25

    if (-not $search.Ok) {
        $result.Status = 'error'
        $why = $search.Error
        if ($search.StatusCode -gt 0) { $why = 'код ' + $search.StatusCode }
        $result.Detail = 'ЕГРЮЛ не принял поиск: ' + $why
        return $result
    }

    # В ответе приходит токен, по нему забираем результат
    $token = ''
    $captchaRequired = $false
    try {
        $parsed = ConvertFrom-Json -InputObject $search.Text -ErrorAction Stop
        if ($parsed.PSObject.Properties.Name -contains 't') { $token = [string]$parsed.t }
        if ($parsed.PSObject.Properties.Name -contains 'captchaRequired') {
            $captchaRequired = [bool]$parsed.captchaRequired
        }
    } catch { }

    if ([string]::IsNullOrEmpty($token)) {
        $result.Status = 'error'
        $result.Detail = 'ЕГРЮЛ не вернул токен результата - возможно, изменился формат ответа'
        return $result
    }
    if ($captchaRequired) {
        $result.Status = 'error'
        $result.Detail = 'ЕГРЮЛ запросил капчу - автоматически определить ФИО не выйдет. Проверьте на egrul.nalog.ru'
        return $result
    }

    # Шаг 3: результат поиска
    Wait-Polite
    $rowsResp = Invoke-HttpGet -Url ($script:EgrulResult + $token) -Session $session -TimeoutSec 25
    if (-not $rowsResp.Ok) {
        $result.Status = 'error'
        $why = $rowsResp.Error
        if ([string]::IsNullOrEmpty($why)) { $why = 'нет ответа' }
        if ($rowsResp.StatusCode -gt 0) { $why = 'HTTP ' + $rowsResp.StatusCode }
        $result.Detail = 'ЕГРЮЛ не отдал результат поиска: ' + $why
        return $result
    }

    $rows = @()
    try {
        $data = ConvertFrom-Json -InputObject $rowsResp.Text -ErrorAction Stop
        if ($data.PSObject.Properties.Name -contains 'rows' -and $data.rows -ne $null) {
            $rows = @($data.rows)
        }
    } catch {
        $result.Status = 'error'
        $result.Detail = 'Ответ ЕГРЮЛ не разобран'
        return $result
    }

    if ($rows.Count -eq 0) {
        $result.Status = 'not_ip'
        $result.Detail = 'По ИНН записей в ЕГРИП нет - вероятно, физлицо без статуса ИП. ФНС не публикует ФИО по таким ИНН'
        return $result
    }

    # Разбор записи. Живой ответ ЕГРЮЛ выглядит так:
    #   { "i":"463200754810", "k":"fl", "n":"ГУБАНОВ ОЛЕГ ГЕННАДЬЕВИЧ", "o":"315463200019469", ... }
    # где k - тип ("fl" - физлицо/ИП), n - ФИО ЗАГЛАВНЫМИ, o - ОГРНИП.
    $found = ''
    $foundOgrnip = ''
    foreach ($row in $rows) {
        $kind = ''
        if ($row.PSObject.Properties.Name -contains 'k') { $kind = [string]$row.k }
        $name = ''
        if ($row.PSObject.Properties.Name -contains 'n') { $name = [string]$row.n }
        if ([string]::IsNullOrEmpty($name)) { continue }

        # Нас интересуют только физлица (ИП). У организации в n будет название.
        if ($kind -ne '' -and $kind -ne 'fl') { continue }

        $clean = $name.Trim()
        $clean = $clean -replace '^\s*ИП\s+', ''
        $clean = ($clean -split ',')[0].Trim()

        # ФИО приходит заглавными - принимаем и заглавные, и обычные
        if ($clean -match '^[А-ЯЁA-Z][а-яёa-zА-ЯЁA-Z\-]+\s+[А-ЯЁA-Z][а-яёa-zА-ЯЁA-Z\-]+\s+[А-ЯЁA-Z][а-яёa-zА-ЯЁA-Z\-]+') {
            # Приводим к виду "Фамилия Имя Отчество", а не "ФАМИЛИЯ ИМЯ ОТЧЕСТВО"
            $found = ConvertTo-TitleCaseFio $clean
            if ($row.PSObject.Properties.Name -contains 'o') { $foundOgrnip = [string]$row.o }
            break
        }
    }

    if (-not [string]::IsNullOrEmpty($found)) {
        $result.Status = 'ok'
        $result.Fio = $found
        $result.Ogrnip = $foundOgrnip
        $result.Detail = 'ФИО определено по ИНН из ЕГРИП (запись ИП)'
        return $result
    }

    $result.Status = 'not_ip'
    $result.Detail = 'Запись по ИНН найдена, но ФИО в ней не опубликовано'
    return $result
}

function Get-FioFromCheko {
    <# Резервный источник: получает ФИО по ИНН из открытой выдачи ЧЕКО (checko.ru).
       Зачем: официальный ЕГРЮЛ/ЕГРИП публикует ФИО только для действующих ИП.
       А ЧЕКО агрегирует данные ЕГРЮЛ/ЕГРИП и видит также прошлые роли
       (ранее руководителем/участником), поэтому ФИО находится даже у тех,
       кто сейчас не ИП. Для 12-значного ИНН этот резерв часто срабатывает там,
       где ФНС ответила «ФИО не опубликовано».
       Не используем API-ключ: идём на публичный поиск /search?query=ИНН,
       как делает рабочая Python-версия, и берём самое частое ФИО из выдачи.
       Возвращает структуру как Get-FioFromEgrul: Status, Fio, Detail, Source, Inn. #>
    param([string]$Inn)

    $result = [pscustomobject]@{
        Status = 'no_inn'
        Fio    = ''
        Detail = ''
        Source = 'ЧЕКО (checko.ru)'
        Inn    = $Inn
    }

    if ([string]::IsNullOrWhiteSpace($Inn)) {
        $result.Detail = 'ИНН не указан'
        return $result
    }

    $digits = ($Inn -replace '[^\d]', '')

    if ($digits.Length -ne 12) {
        # ЧЕКО-поиск по ИНН организации (10 цифр) ФИО физлица не даёт.
        $result.Status = 'not_ip'
        $result.Detail = 'ЧЕКО-резерв применим только к ИНН физлица (12 цифр)'
        return $result
    }

    Wait-Polite
    # Канонический адрес персоны: https://checko.ru/person/<ИНН>. Поиск /search?
    # отдаёт 301-редирект на person, а .NET иногда на нём спотыкается. Идём сразу
    # на person - он отвечает 200 и содержит ФИО в <title>, meta description
    # и теле страницы, включая прошлые роли руководителя/участника.
    $url = 'https://checko.ru/person/' + $digits
    $r = Invoke-HttpGet -Url $url -TimeoutSec 20

    if (-not $r.Ok) {
        $result.Status = 'error'
        $why = $r.Error
        if ([string]::IsNullOrEmpty($why)) { $why = 'нет ответа' }
        $result.Detail = 'ЧЕКО недоступен: ' + $why
        return $result
    }
    if ([string]::IsNullOrWhiteSpace($r.Text)) {
        $result.Status = 'error'
        $result.Detail = 'ЧЕКО вернул пустую страницу'
        return $result
    }

    # Самый частый паттерн «Фамилия Имя Отчество» в выдаче — почти всегда ФИО
    # проверяемого человека (заглавными первыми буквами).
    $pat = [regex]'[А-ЯЁ][а-яё]+\s+[А-ЯЁ][а-яё]+\s+[А-ЯЁ][а-яё]+'
    $counts = @{}
    foreach ($m in $pat.Matches($r.Text)) {
        $name = $m.Value
        if ($counts.ContainsKey($name)) { $counts[$name]++ } else { $counts[$name] = 1 }
    }
    if ($counts.Count -eq 0) {
        $result.Status = 'not_found'
        $result.Detail = 'В выдаче ЧЕКО ФИО не найдено'
        return $result
    }

    $best = ''
    $bestN = 0
    foreach ($k in $counts.Keys) {
        if ([int]$counts[$k] -gt $bestN) { $bestN = [int]$counts[$k]; $best = $k }
    }
    if ([string]::IsNullOrEmpty($best)) {
        $result.Status = 'not_found'
        $result.Detail = 'В выдаче ЧЕКО ФИО не найдено'
        return $result
    }

    $result.Status = 'ok'
    $result.Fio = ConvertTo-TitleCaseFio $best
    $result.Detail = 'ФИО определено по ИНН через ЧЕКО (checko.ru) - резервный источник (включая прошлые роли руководителя/участника). ФИО помечено как автоопределённое - сверьте с документами'
    return $result
}

function Invoke-ChekoRegistries {
    <# Проверяет вхождение человека в открытые реестры по данным ЧЕКО (checko.ru).
       Зачем: официальные реестры (ЕФРСБ-банкротство, дисквалификация ФНС, санкции)
       закрыты капчей/защитой от роботов или не ищут по ИНН. ЧЕКО агрегирует их и
       на странице персоны /person/<ИНН> показывает готовые маркеры вида
       «Не входит в реестр банкротств / дисквалифицированных лиц / недобросовестных
       поставщиков / санкционные списки» — так же, как Python-версия (checko.py).
       Используется как РЕЗЕРВНЫЙ источник при недоступности официального.
       Возвращает hashtable {bankruptcy=bool, disqualified=bool, suppliers=bool,
       sanctions=bool} — только по тем реестрам, по которым ЧЕКО дал данные.
       True = входит в реестр, False = не входит. Если страницы не было / нет
       маркеров — возвращает пустой hashtable (все провалы безопасны). #>
    param([string]$Inn)

    $res = @{}
    if ([string]::IsNullOrWhiteSpace($Inn)) { return $res }
    $digits = ($Inn -replace '[^\d]', '')
    if ($digits.Length -ne 12) { return $res }  # ЧЕКО-person страницы у организаций нет

    Wait-Polite
    $url = 'https://checko.ru/person/' + $digits
    $r = Invoke-HttpGet -Url $url -TimeoutSec 20
    if (-not $r.Ok -or [string]::IsNullOrWhiteSpace($r.Text)) { return $res }

    $body = $r.Text
    # Защита от короткой/минимальной страницы ЧЕКО (rate-limit/бота): если тело
    # подозрительно мало (нет полноценного HTML-блока персоны с реестрами),
    # данные неполные - честно возвращаем пусто, не делая вид, что проверили.
    if ($body.Length -lt 3000) { return $res }

    # Хелпер безопасного среза контекста (не даёт Substring выйти за пределы).
    function Get-ChekoContext {
        param([int]$Index, [int]$Len)
        $start = [Math]::Max(0, $Index - 70)
        $end = [Math]::Min($body.Length, $Index + $Len)
        if ($start -ge $end) { return '' }
        return $body.Substring($start, $end - $start)
    }

    # Нормализация по образцу Python-версии: фраза «Входит/Не входит в …», в контексте
    # до 70 символов слева ищем отрицание «Не».
    $hit = [regex]::Match($body, 'реестр банкротств', 'IgnoreCase')
    if ($hit.Success) {
        $ctx = Get-ChekoContext -Index $hit.Index -Len $hit.Length
        $res['bankruptcy'] = -not [regex]::IsMatch($ctx, '(?i)Не\s+(?:входит|входил|является)')
    }

    foreach ($key in @('disqualified', 'suppliers', 'sanctions')) {
        $phrase = switch ($key) {
            'disqualified' { 'реестр дисквалифицированных лиц' }
            'suppliers'    { 'реестр недобросовестных поставщиков' }
            'sanctions'    { 'санкционные списки' }
        }
        $m = [regex]::Match($body, [regex]::Escape($phrase), 'IgnoreCase')
        if ($m.Success) {
            $ctx = Get-ChekoContext -Index $m.Index -Len $m.Length
            $res[$key] = -not ($ctx -match '(?i)Не\s+входит')
        }
    }

    return $res
}

function Resolve-PersonFio {
    <# Публичная обёртка: определяет ФИО по ИНН.
       Сначала официальный ЕГРЮЛ/ЕГРИП. Если тот не дал ФИО (например, физлицо
       не ИП и ФНС не публикует ФИО) - резервный источник ЧЕКО (checko.ru),
       который видит также прошлые роли. #>
    param([string]$Inn)

    $egrul = Get-FioFromEgrul -Inn $Inn
    if ($egrul.Status -eq 'ok' -and -not [string]::IsNullOrEmpty($egrul.Fio)) {
        return $egrul
    }

    # Резерв: ЧЕКО. Не зовём для организаций (ЕГРЮЛ уже объяснил это через not_ip).
    if ($egrul.Status -ne 'not_ip' -or $Inn -match '^\d{12}$') {
        $cheko = Get-FioFromCheko -Inn $Inn
        if ($cheko.Status -eq 'ok' -and -not [string]::IsNullOrEmpty($cheko.Fio)) {
            return $cheko
        }
    }

    # Ни один источник ФИО не дал - возвращаем результат ЕГРЮЛ (Status/D detail сохраняется).
    return $egrul
}

function Merge-ResolvedPerson {
    <# Дополняет человека найденным ФИО. Возвращает НОВЫЙ объект,
       исходный не меняем. Флаг FioAuto говорит, что ФИО пришло из ИНН. #>
    param($Person, $Resolved)

    $merged = @{}
    if ($Person -ne $null) {
        foreach ($k in $Person.Keys) { $merged[$k] = $Person[$k] }
    }

    $auto = $false
    $currentFio = Get-FullName $Person

    if ($Resolved -ne $null -and $Resolved.Status -eq 'ok' -and -not [string]::IsNullOrEmpty($Resolved.Fio)) {
        if ([string]::IsNullOrEmpty($currentFio)) {
            $parts = @($Resolved.Fio -split '\s+' | Where-Object { $_ -ne '' })
            if ($parts.Count -ge 1) { $merged['last_name'] = $parts[0] }
            if ($parts.Count -ge 2) { $merged['first_name'] = $parts[1] }
            if ($parts.Count -ge 3) { $merged['middle_name'] = ($parts[2..($parts.Count - 1)] -join ' ') }
            $auto = $true
        }
        # Если ФИО уже введено человеком - не трогаем: он знает лучше
    }

    return [pscustomobject]@{
        Person        = $merged
        FioAuto       = $auto
        Resolved      = $Resolved
        FioCurrent    = (Get-FullName $merged)
        FioManual     = $currentFio
    }
}
