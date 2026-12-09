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

       Основной путь - официальный API ЕФРСБ (fedresurs.ps1): ищет по ИНН/ФИО.
       Запасной (в engine.ps1) - ЧЕКО и признак ст.47 ФССП. Эти пути уже дают
       честный результат и влияют на риск.

       Дополнительно здесь же делается «подтверждение через публичный Федресурс»
       (bankrot.fedresurs.ru) БЕЗ ключей: если Федресурс пропустил без капчи и
       подтвердил банкротство, это добавляется к результату. Если основной путь
       не дал ответа, а Федресурс подтвердил банкротство - результат поднимается
       в found+критический, чтобы риск его учёл. Функция тихая: если Федресурс
       не пропустил (капча/SPA), ничего не ломает - просто оставляет пометку
       «можно перепроверить по ссылке». #>
    param($Person, [string]$Root = '')

    # --- Основной путь: официальный API ЕФРСБ (или статус manual, если модуля нет)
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
        $inn = ''
        if ($Person.ContainsKey('inn')) { $inn = ([string]$Person['inn']).Trim() }
        $confirm = Test-FedresursConfirm -Person $Person -Inn $inn
    }

    # Главный результат. Ref-объект, чтобы удобно дополнять Extra.
    $result = $main
    if ($result -eq $null) {
        $full = Get-FullName $Person
        $inn = ''
        if ($Person.ContainsKey('inn')) { $inn = ([string]$Person['inn']).Trim() }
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
            $full = Get-FullName $Person
            $inn = ''
            if ($Person.ContainsKey('inn')) { $inn = ([string]$Person['inn']).Trim() }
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
