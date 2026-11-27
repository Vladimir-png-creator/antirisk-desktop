# Модуль формальных проверок реквизитов: контрольные суммы ИНН/ОГРН и гигиена ФИО.
# Перенесён с Python-версии (requisites.py), логика сохранена.

function Test-InnChecksum {
    <# Контрольная сумма ИНН. 10 знаков - юрлицо, 12 - физлицо/ИП. #>
    param([string]$Inn)

    if ([string]::IsNullOrWhiteSpace($Inn)) { return $false }
    $digits = ($Inn -replace '[^\d]', '')
    if ($digits -ne $Inn.Trim()) { return $false }

    if ($digits.Length -eq 10) {
        $w = @(2, 4, 10, 3, 5, 9, 4, 6, 8)
        $s = 0
        for ($i = 0; $i -lt 9; $i++) { $s += [int]::Parse([string]$digits[$i]) * $w[$i] }
        $c = ($s % 11) % 10
        return ($c -eq [int]::Parse([string]$digits[9]))
    }

    if ($digits.Length -eq 12) {
        $w1 = @(7, 2, 4, 10, 3, 5, 9, 4, 6, 8)
        $s1 = 0
        for ($i = 0; $i -lt 10; $i++) { $s1 += [int]::Parse([string]$digits[$i]) * $w1[$i] }
        $c1 = ($s1 % 11) % 10

        $w2 = @(3, 7, 2, 4, 10, 3, 5, 9, 4, 6, 8)
        $s2 = 0
        for ($i = 0; $i -lt 11; $i++) { $s2 += [int]::Parse([string]$digits[$i]) * $w2[$i] }
        $c2 = ($s2 % 11) % 10

        return (($c1 -eq [int]::Parse([string]$digits[10])) -and ($c2 -eq [int]::Parse([string]$digits[11])))
    }

    return $false
}

function Test-OgrnChecksum {
    <# ОГРН (13 знаков, юрлицо) и ОГРНИП (15 знаков, ИП).
       Последняя цифра - остаток от деления предыдущих на 11, взятый по модулю 10. #>
    param([string]$Ogrn)

    if ([string]::IsNullOrWhiteSpace($Ogrn)) { return $false }
    $digits = ($Ogrn -replace '[^\d]', '')
    if ($digits -ne $Ogrn.Trim()) { return $false }

    if ($digits.Length -eq 13) {
        $body = $digits.Substring(0, 12)
        $big = [decimal]$body
        $control = [int](($big % 11) % 10)
        return ($control -eq [int]::Parse([string]$digits[12]))
    }

    if ($digits.Length -eq 15) {
        # Для ОГРНИП делитель другой: 13, а не 11.
        $body = $digits.Substring(0, 14)
        $big = [decimal]$body
        $control = [int](($big % 13) % 10)
        return ($control -eq [int]::Parse([string]$digits[14]))
    }

    return $false
}

function Test-FioHygiene {
    <# Формальные признаки проблем в ФИО: спецсимволы, повторы, латиница,
       неполнота. Возвращает список находок.
       Стоп-словарь из внутренних «Критериев ФЛ» здесь не применяем: он привязан
       к базам конкретной организации и в открытой проверке даст ложные срабатывания. #>
    param([string]$Fio)

    $findings = New-Object System.Collections.ArrayList
    if ([string]::IsNullOrWhiteSpace($Fio)) { return $findings }

    $raw = ([regex]::Replace($Fio, '\s+', ' ')).Trim()
    $upper = $raw.ToUpper()

    # Спецсимволы - обычно мусор в данных
    $badChars = '*@#$%^&()=+/\|<>[]{}~`"№'
    $found = @()
    foreach ($ch in $badChars.ToCharArray()) {
        if ($raw.Contains([string]$ch)) { $found += $ch }
    }
    if ($found.Count -gt 0) {
        [void]$findings.Add([pscustomobject]@{
            Code    = 'FIO2'
            Title   = 'Спецсимволы в ФИО'
            Level   = 'warn'
            Detail  = 'Найдены спецсимволы (' + ($found -join ' ') + ') - вероятно, опечатка или мусор'
        })
    }

    $parts = @($upper.Split(' ') | Where-Object { $_ -ne '' })

    # Повторяющиеся части (Иванов Иванов). Инициалы не считаем.
    if ($parts.Count -ge 2) {
        $significant = @($parts | Where-Object { $_.Trim('.').Length -gt 1 })
        $uniq = @($significant | Select-Object -Unique)
        if ($uniq.Count -lt $significant.Count) {
            [void]$findings.Add([pscustomobject]@{
                Code    = 'FIO3'
                Title   = 'Повторяющиеся части ФИО'
                Level   = 'warn'
                Detail  = 'Одна из частей ФИО повторяется'
            })
        }
    }

    # Одиночный символ - инициал
    $short = @($parts | Where-Object { $_.Length -eq 1 })
    if ($short.Count -gt 0) {
        [void]$findings.Add([pscustomobject]@{
            Code    = 'FIO4'
            Title   = 'Одиночный символ в ФИО'
            Level   = 'info'
            Detail  = 'Есть сокращение (например, инициал): ' + ($short -join ', ')
        })
    }

    # Неполнота
    if ($parts.Count -eq 0) {
        [void]$findings.Add([pscustomobject]@{
            Code = 'FIO5'; Title = 'Неполное ФИО'; Level = 'warn'; Detail = 'ФИО не заполнено'
        })
    } elseif ($parts.Count -eq 1) {
        [void]$findings.Add([pscustomobject]@{
            Code = 'FIO5'; Title = 'Неполное ФИО'; Level = 'warn'
            Detail = 'Указана только одна часть - сложно однозначно сверить с реестрами'
        })
    } elseif ($parts.Count -eq 2) {
        [void]$findings.Add([pscustomobject]@{
            Code = 'FIO5'; Title = 'Неполное ФИО'; Level = 'info'
            Detail = 'Отчество отсутствует - сверка с реестрами будет неполной'
        })
    }

    # Латиница или цифры
    if ($raw -match '[A-Za-z0-9]') {
        [void]$findings.Add([pscustomobject]@{
            Code = 'FIO6'; Title = 'Латиница или цифры в ФИО'; Level = 'warn'
            Detail = 'Поиск в реестрах может не найти - лучше вводить ФИО кириллицей'
        })
    }

    return $findings
}

function Invoke-RequisitesCheck {
    <# Полная проверка введённых реквизитов. Возвращает структуру для отчёта. #>
    param($Person)

    $checks = New-Object System.Collections.ArrayList
    $warnChecks = New-Object System.Collections.ArrayList

    $inn = ''
    if ($Person -ne $null -and $Person.ContainsKey('inn')) { $inn = [string]$Person['inn'] }
    $inn = $inn.Trim()

    $fio = Get-FullName $Person

    # ИНН
    if (-not [string]::IsNullOrEmpty($inn)) {
        $ok = Test-InnChecksum $inn
        $digits = ($inn -replace '[^\d]', '')
        $kind = ''
        if ($digits.Length -eq 10) { $kind = ' (организация)' }
        elseif ($digits.Length -eq 12) { $kind = ' (ИП или физлицо)' }

        $detail = 'ИНН корректен' + $kind
        if (-not $ok) {
            # Частая путаница: в поле ИНН вводят ОГРН или ОГРНИП.
            if (($digits.Length -eq 13 -or $digits.Length -eq 15) -and (Test-OgrnChecksum $digits)) {
                $what = 'ОГРН'
                if ($digits.Length -eq 15) { $what = 'ОГРНИП' }
                $detail = 'Похоже, введён ' + $what + ' (15 цифр - это ОГРНИП, 13 - ОГРН), а не ИНН. ИНН физлица - 12 цифр'
            } elseif ($digits.Length -eq 13) {
                $detail = 'В поле ИНН введён ОГРН: у ИНН физлица 12 цифр, у организации 10'
            } elseif ($digits.Length -eq 15) {
                $detail = 'В поле ИНН введён ОГРНИП: у ИНН физлица 12 цифр, у организации 10'
            } else {
                $detail = 'Неверная контрольная сумма или некорректный ИНН'
            }
        }

        [void]$checks.Add([pscustomobject]@{
            Code   = 'INN'
            Title  = 'Контрольная сумма ИНН'
            Status = $(if ($ok) { 'ok' } else { 'warn' })
            Detail = $detail
            Value  = $inn
        })
        if (-not $ok) { [void]$warnChecks.Add('ИНН не проходит проверку: ' + $detail) }
    }

    # ОГРН / ОГРНИП, если передан
    $ogrn = ''
    if ($Person -ne $null -and $Person.ContainsKey('ogrn')) { $ogrn = [string]$Person['ogrn'] }
    $ogrn = $ogrn.Trim()
    if (-not [string]::IsNullOrEmpty($ogrn)) {
        $ok = Test-OgrnChecksum $ogrn
        [void]$checks.Add([pscustomobject]@{
            Code   = 'OGRN'
            Title  = 'Контрольная сумма ОГРН'
            Status = $(if ($ok) { 'ok' } else { 'warn' })
            Detail = $(if ($ok) { 'ОГРН корректен' } else { 'Неверная контрольная сумма или некорректный ОГРН' })
            Value  = $ogrn
        })
        if (-not $ok) { [void]$warnChecks.Add('ОГРН не проходит проверку контрольной суммы') }
    }

    # ФИО
    if (-not [string]::IsNullOrEmpty($fio)) {
        $findings = Test-FioHygiene -Fio $fio
        foreach ($f in $findings) {
            [void]$checks.Add([pscustomobject]@{
                Code   = $f.Code
                Title  = $f.Title
                Status = $f.Level
                Detail = $f.Detail
                Value  = $fio
            })
            if ($f.Level -eq 'warn') { [void]$warnChecks.Add($f.Title + ': ' + $f.Detail) }
        }
    }

    # Дата рождения, если задана: проверяем формат и разумность
    $birth = ''
    if ($Person -ne $null -and $Person.ContainsKey('birth_date')) { $birth = [string]$Person['birth_date'] }
    $birth = $birth.Trim()
    if (-not [string]::IsNullOrEmpty($birth)) {
        $norm = ConvertTo-DateRu $birth
        if ([string]::IsNullOrEmpty($norm)) {
            [void]$checks.Add([pscustomobject]@{
                Code = 'BIRTH'; Title = 'Дата рождения'; Status = 'warn'
                Detail = 'Дату не удалось разобрать - нужен формат дд.мм.гггг'; Value = $birth
            })
            [void]$warnChecks.Add('Дата рождения в нераспознанном формате')
        } else {
            $dt = [datetime]::MinValue
            $okDate = [datetime]::TryParseExact($norm, 'dd.MM.yyyy', [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$dt)
            $status = 'ok'
            $detail = 'Дата корректна'
            if (-not $okDate) {
                # Формат верный, но такой даты не существует (32.13.1990)
                $status = 'warn'
                $detail = 'Такой даты не существует - проверьте число и месяц'
            } elseif ($dt -gt (Get-Date)) {
                $status = 'warn'
                $detail = 'Дата рождения в будущем'
            } elseif ($dt -lt (Get-Date).AddYears(-120)) {
                $status = 'warn'
                $detail = 'Дата слишком давняя - проверьте год'
            }
            [void]$checks.Add([pscustomobject]@{
                Code = 'BIRTH'; Title = 'Дата рождения'; Status = $status
                Detail = $detail; Value = $norm
            })
            if ($status -eq 'warn') { [void]$warnChecks.Add($detail) }
        }
    }

    return [pscustomobject]@{
        Checks     = $checks
        WarnChecks = $warnChecks
        HasAlarm   = ($warnChecks.Count -gt 0)
    }
}
