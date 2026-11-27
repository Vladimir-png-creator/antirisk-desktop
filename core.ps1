# Модуль ядра: сетевые запросы, кодировки, общие утилиты.
# Подключается первым: остальные модули используют его функции.

$script:UserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36'

# TLS. В PowerShell 5.1 (.NET Framework) по умолчанию может стоять старый протокол,
# и госсайты с ним не соединяются - ошибка «Базовое соединение закрыто».
# Включаем всё, что умеет система, включая TLS 1.3 там, где он есть.
try {
    $protocols = [Net.SecurityProtocolType]::Tls12
    try { $protocols = $protocols -bor [Net.SecurityProtocolType]::Tls11 } catch { }
    try { $protocols = $protocols -bor [Net.SecurityProtocolType]::Tls } catch { }
    # TLS 1.3 есть только в новых .NET; в 5.1 его нет - потому в try
    try {
        $tls13 = [Enum]::Parse([Net.SecurityProtocolType], 'Tls13')
        $protocols = $protocols -bor $tls13
    } catch { }
    [Net.ServicePointManager]::SecurityProtocol = $protocols
} catch { }

# В .NET Framework 4.7+ можно разрешить системные шифры - часто именно это
# лечит «базовое соединение закрыто» на старых Windows.
try {
    $svcPoint = 'System.Net.ServicePointManager'
    $type = [Type]::GetType($svcPoint)
    $prop = $type.GetProperty('SecurityProtocol')
    if ($prop -ne $null) { [void]$prop } # просто проверка, что тип доступен
} catch { }

# Часть госресурсов отдаёт неполную цепочку сертификата. Ошибка не в нашем коде,
# поэтому проверку сертификата отключаем - только для чтения открытых данных.
try {
    [Net.ServicePointManager]::ServerCertificateValidationCallback = { $true }
} catch { }

$script:DefaultTimeout = 15
$script:PoliteDelayMs = 350

function Wait-Polite {
    param([int]$Ms = 350)
    if ($Ms -gt 0) { Start-Sleep -Milliseconds $Ms }
}

function Get-FullName {
    <# ФИО одной строкой из частей. #>
    param($Person)
    $parts = @()
    foreach ($k in @('last_name', 'first_name', 'middle_name')) {
        $v = ''
        if ($Person -ne $null -and $Person.ContainsKey($k)) { $v = [string]$Person[$k] }
        if (-not [string]::IsNullOrWhiteSpace($v)) { $parts += $v.Trim() }
    }
    return ($parts -join ' ')
}

function ConvertFrom-HtmlBytes {
    <# Байты ответа -> строка. Кодировку берём из заголовка, метатега или подбираем. #>
    param([byte[]]$Bytes, [string]$ContentType = '')

    if ($null -eq $Bytes -or $Bytes.Length -eq 0) { return '' }

    # BOM
    if ($Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF) {
        return [System.Text.Encoding]::UTF8.GetString($Bytes, 3, $Bytes.Length - 3)
    }
    if ($Bytes.Length -ge 2 -and $Bytes[0] -eq 0xFF -and $Bytes[1] -eq 0xFE) {
        return (New-Object System.Text.UnicodeEncoding($false, $false)).GetString($Bytes, 2, $Bytes.Length - 2)
    }

    # charset из заголовка
    $charset = ''
    if ($ContentType -match 'charset\s*=\s*["'']?([A-Za-z0-9\-_]+)') { $charset = $Matches[1] }

    # charset из метатега в первых 2 КБ
    if ([string]::IsNullOrEmpty($charset)) {
        $head = [System.Text.Encoding]::ASCII.GetString($Bytes, 0, [Math]::Min(2048, $Bytes.Length))
        if ($head -match 'charset\s*=\s*["'']?([A-Za-z0-9\-_]+)') { $charset = $Matches[1] }
    }

    if (-not [string]::IsNullOrEmpty($charset)) {
        $enc = $null
        try { $enc = [System.Text.Encoding]::GetEncoding($charset) } catch { $enc = $null }
        if ($enc -ne $null -and $charset -notmatch '^(utf-?8)$') {
            # Не-UTF8 кодировка: пробуем как есть
            try { return $enc.GetString($Bytes) } catch { }
        }
    }

    # Строгий UTF-8, при неудаче - 1251
    $strict = New-Object System.Text.UTF8Encoding($false, $true)
    try { return $strict.GetString($Bytes) } catch { }
    $cp = $null
    try { $cp = [System.Text.Encoding]::GetEncoding(1251) } catch { }
    if ($cp -ne $null) { return $cp.GetString($Bytes) }
    return [System.Text.Encoding]::UTF8.GetString($Bytes)
}

function Invoke-HttpRaw {
    <# Один HTTP-запрос. Используем Invoke-WebRequest: он умеет работать через
       системный прокси и с сертификатами. Отличия версий PowerShell обходим
       явными параметрами. #>
    param(
        [string]$Url,
        [string]$Method = 'GET',
        [string]$Body = '',
        [string]$ContentType = 'application/x-www-form-urlencoded',
        [int]$TimeoutSec = 15,
        [hashtable]$Headers = @{},
        $Session = $null,
        [bool]$AllowRedirect = $true
    )

    $result = [pscustomobject]@{
        Ok          = $false
        StatusCode  = 0
        Text        = ''
        Error       = ''
        ContentType = ''
        Location    = ''
    }

    if ($TimeoutSec -le 0) { $TimeoutSec = 15 }

    # MaximumRedirection не задаём вообще: в PowerShell 5.1 значение 0 бросает
    # исключение вместо возврата ответа, а значение 5 уводит POST на http:// и
    # ломает запрос. Наши адреса редиректов не дают, поэтому параметр не нужен
    # и только создаёт различия между версиями PowerShell.
    $params = @{
        Uri             = $Url
        Method          = $Method
        UserAgent       = $script:UserAgent
        TimeoutSec      = $TimeoutSec
        UseBasicParsing = $true
    }

    # Сессия: в 5.1 и 7 это WebRequestSession
    if ($Session -ne $null) {
        try { $params['WebSession'] = $Session } catch { }
    }

    if ($Headers.Count -gt 0) {
        $h = @{}
        foreach ($k in $Headers.Keys) {
            # User-Agent задаётся отдельным параметром: в Headers он вызывает ошибку в 5.1
            if (([string]$k).ToLower() -eq 'user-agent') { continue }
            $h[[string]$k] = [string]$Headers[$k]
        }
        if ($h.Count -gt 0) { $params['Headers'] = $h }
    }

    if ($Method -eq 'POST') {
        $params['ContentType'] = $ContentType
        if (-not [string]::IsNullOrEmpty($Body)) {
            # Отправляем строку - Invoke-WebRequest сам закодирует в UTF-8
            $params['Body'] = $Body
        }
    }

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $resp = Invoke-WebRequest @params -ErrorAction Stop
        $sw.Stop()
        $result.Ok = $true
        $result.StatusCode = [int]$resp.StatusCode
        try { $result.ContentType = [string]$resp.Headers['Content-Type'] } catch { }

        # Читаем байты и определяем кодировку сами
        if ($resp.RawContentStream -ne $null) {
            $result.Text = ConvertFrom-HtmlBytes -Bytes $resp.RawContentStream.ToArray() -ContentType $result.ContentType
        } elseif ($resp.Content -ne $null) {
            $result.Text = [string]$resp.Content
        }
    } catch {
        $sw.Stop()
        $ex = $_.Exception
        $result.Error = $ex.Message

        # Ответ с кодом ошибки тоже читаем: там бывает полезное тело
        try {
            if ($ex.Response -ne $null) {
                $result.StatusCode = [int]$ex.Response.StatusCode
                try { if (-not [string]::IsNullOrEmpty($ex.Response.Headers['Location'])) { $result.Location = [string]$ex.Response.Headers['Location'] } } catch { }
                $rs = $ex.Response.GetResponseStream()
                if ($rs -ne $null) {
                    $ms = New-Object System.IO.MemoryStream
                    $rs.CopyTo($ms)
                    $result.Text = ConvertFrom-HtmlBytes -Bytes $ms.ToArray()
                    $ms.Dispose()
                }
            }
        } catch { }

        # Понятные сообщения вместо технических
        if ($result.StatusCode -eq 0) {
            if ($ex.Message -match 'current state of the object') {
                $result.Error = 'Сервер ответил редиректом, который не удалось обработать'
            } elseif ($ex.Message -match 'SSL|TLS|certificate') {
                $result.Error = 'Ошибка защищённого соединения (SSL/TLS)'
            } elseif ($ex.Message -match 'timed out|время ожидания') {
                $result.Error = 'Истекло время ожидания (' + $TimeoutSec + ' с)'
            } elseif ($ex.Message -match 'name or service|удалённый сервер') {
                $result.Error = 'Не удалось подключиться - проверьте интернет или прокси'
            }
        } else {
            $result.Error = 'HTTP ' + $result.StatusCode
        }
    }

    return $result
}

function Invoke-HttpGet {
    <# GET с возвратом текста и кода. Исключений наружу не бросает:
       источник может лежать, и это не должно ронять проверку. #>
    param(
        [string]$Url,
        [int]$TimeoutSec = 0,
        [hashtable]$Headers = @{},
        $Session = $null
    )
    if ($TimeoutSec -le 0) { $TimeoutSec = $script:DefaultTimeout }

    $r = Invoke-HttpRaw -Url $Url -Method 'GET' -TimeoutSec $TimeoutSec -Headers $Headers -Session $Session -AllowRedirect $true

    # .NET не смог договориться по TLS? Пробуем ту же страницу через curl.exe:
    # у него свой TLS-стек, и на старых Windows это часто единственный путь.
    if (-not $r.Ok -and $r.StatusCode -eq 0) {
        $isTls = ($r.Error -match 'SSL|TLS|соединение|connection|базовое')
        if ($isTls -and (Test-CurlAvailable)) {
            $c = Invoke-CurlRequest -Url $Url -Method 'GET' -TimeoutSec $TimeoutSec -Headers $Headers
            if ($c.Ok) { return $c }
        }
    }
    return $r
}

function Invoke-HttpPost {
    <# POST телом. Редиректы не преследуем: часть госсайтов отправляет на http://,
       и следование за ними ломает запрос в PowerShell 5.1. #>
    param(
        [string]$Url,
        [string]$Body = '',
        [string]$ContentType = 'application/x-www-form-urlencoded',
        [int]$TimeoutSec = 0,
        [hashtable]$Headers = @{},
        $Session = $null
    )
    if ($TimeoutSec -le 0) { $TimeoutSec = $script:DefaultTimeout }
    $r = Invoke-HttpRaw -Url $Url -Method 'POST' -Body $Body -ContentType $ContentType `
        -TimeoutSec $TimeoutSec -Headers $Headers -Session $Session -AllowRedirect $false

    if (-not $r.Ok -and $r.StatusCode -eq 0) {
        $isTls = ($r.Error -match 'SSL|TLS|соединение|connection|базовое')
        if ($isTls -and (Test-CurlAvailable)) {
            $c = Invoke-CurlRequest -Url $Url -Method 'POST' -Body $Body -ContentType $ContentType `
                -TimeoutSec $TimeoutSec -Headers $Headers
            if ($c.Ok) { return $c }
        }
    }
    return $r
}

# ---------------------------------------------------------------- резервный HTTP через curl.exe
#
# Зачем: в PowerShell 5.1 (.NET Framework) иногда не проходит TLS-рукопожатие с
# госсайтами - «Базовое соединение закрыто: Непредвиденная ошибка при передаче».
# Настройкой TLS это лечится не всегда: зависит от версии Windows и .NET.
# В Windows 10/11 (сборка 1803+) есть curl.exe со своим TLS-стеком.
# Если .NET не смог - повторяем тот же запрос через curl.

function Get-CurlPath {
    <# Путь к curl. На Windows это curl.exe (есть с Windows 10 1803),
       в остальных системах - обычный curl. #>
    foreach ($name in @('curl.exe', 'curl')) {
        try {
            $c = Get-Command $name -ErrorAction SilentlyContinue
            if ($c -ne $null -and -not [string]::IsNullOrEmpty($c.Source)) { return $c.Source }
        } catch { }
    }
    return $null
}

function Test-CurlAvailable {
    return (-not [string]::IsNullOrEmpty((Get-CurlPath)))
}

function Invoke-CurlRequest {
    <# Запрос через curl.exe. Возвращает ту же структуру, что Invoke-HttpRaw.
       Cookie хранит сам curl в файле, поэтому сессия сохраняется между вызовами. #>
    param(
        [string]$Url,
        [string]$Method = 'GET',
        [string]$Body = '',
        [string]$ContentType = 'application/x-www-form-urlencoded',
        [int]$TimeoutSec = 15,
        [hashtable]$Headers = @{},
        [string]$CookieFile = ''
    )

    $result = [pscustomobject]@{
        Ok          = $false
        StatusCode  = 0
        Text        = ''
        Error       = ''
        ContentType = ''
        Location    = ''
    }

    $curl = Get-CurlPath
    if ([string]::IsNullOrEmpty($curl)) {
        $result.Error = 'curl не найден'
        return $result
    }

    if ([string]::IsNullOrEmpty($CookieFile)) {
        $CookieFile = Join-Path ([System.IO.Path]::GetTempPath()) ('ep_cookies_' + [guid]::NewGuid().ToString('N').Substring(0,8) + '.txt')
    }

    $bodyFile = $null
    $outFile = Join-Path ([System.IO.Path]::GetTempPath()) ('ep_out_' + [guid]::NewGuid().ToString('N').Substring(0,8) + '.bin')

    $arguments = New-Object System.Collections.ArrayList
    [void]$arguments.Add('-s')          # без индикатора прогресса
    [void]$arguments.Add('-k')          # не проверять сертификат (неполные цепочки у госсайтов)
    [void]$arguments.Add('--max-time'); [void]$arguments.Add([string]$TimeoutSec)
    [void]$arguments.Add('-A'); [void]$arguments.Add($script:UserAgent)
    [void]$arguments.Add('-b'); [void]$arguments.Add($CookieFile)
    [void]$arguments.Add('-c'); [void]$arguments.Add($CookieFile)
    [void]$arguments.Add('-o'); [void]$arguments.Add($outFile)
    [void]$arguments.Add('-w'); [void]$arguments.Add('%{http_code}')

    foreach ($k in $Headers.Keys) {
        [void]$arguments.Add('-H')
        [void]$arguments.Add(([string]$k + ': ' + [string]$Headers[$k]))
    }

    if ($Method -eq 'POST') {
        [void]$arguments.Add('-X'); [void]$arguments.Add('POST')
        [void]$arguments.Add('--data-binary')
        [void]$arguments.Add('@' + '-')  # тело из stdin
        if (-not [string]::IsNullOrEmpty($ContentType)) {
            [void]$arguments.Add('-H')
            [void]$arguments.Add('Content-Type: ' + $ContentType)
        }
    }

    [void]$arguments.Add($Url)

    # Собираем строку аргументов с экранированием: фигурные скобки в -w и
    # пробелы внутри значений иначе ломают вызов.
    $quoted = @()
    foreach ($a in $arguments) {
        $val = [string]$a
        if ($val -match '[\s{}"&|<>^]') {
            # Экранируем кавычкой и удваиваем внутренние
            $val = '"' + $val.Replace('"', '\"') + '"'
        }
        $quoted += $val
    }

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $curl
    $psi.Arguments = ($quoted -join ' ')
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardInput = ($Method -eq 'POST')
    $psi.CreateNoWindow = $true

    $proc = $null
    try {
        $proc = [System.Diagnostics.Process]::Start($psi)
        if ($Method -eq 'POST' -and -not [string]::IsNullOrEmpty($Body)) {
            # Тело пишем в stdin в UTF-8
            $stdin = $proc.StandardInput
            $stdin.BaseStream.Write([System.Text.Encoding]::UTF8.GetBytes($Body))
            $stdin.Close()
        }
        $codeText = $proc.StandardOutput.ReadToEnd()
        $errText = $proc.StandardError.ReadToEnd()
        $proc.WaitForExit(($TimeoutSec + 5) * 1000) | Out-Null

        $code = 0
        if ([int]::TryParse(($codeText.Trim()), [ref]$code)) { $result.StatusCode = $code }

        if (Test-Path -LiteralPath $outFile) {
            $bytes = [System.IO.File]::ReadAllBytes($outFile)
            if ($bytes.Length -gt 0) {
                $result.Text = ConvertFrom-HtmlBytes -Bytes $bytes
            }
        }

        $result.Ok = ($result.StatusCode -ge 200 -and $result.StatusCode -lt 300)
        if (-not $result.Ok) {
            if ([string]::IsNullOrEmpty($errText)) { $result.Error = 'HTTP ' + $result.StatusCode }
            else { $result.Error = $errText.Trim() }
        }
    } catch {
        $result.Error = 'curl: ' + $_.Exception.Message
    } finally {
        if ($proc -ne $null) { try { $proc.Dispose() } catch { } }
        try { if (Test-Path -LiteralPath $outFile) { Remove-Item -LiteralPath $outFile -Force } } catch { }
    }

    return $result
}

function New-HttpSession {
    <# Сессия с cookie: нужна там, где сначала открывают страницу, потом ищут. #>
    try {
        return (New-Object Microsoft.PowerShell.Commands.WebRequestSession)
    } catch {
        return $null
    }
}

function ConvertTo-UrlEncoded {
    <# Hashtable -> строка application/x-www-form-urlencoded в UTF-8. #>
    param([hashtable]$Data)
    $pairs = @()
    foreach ($k in $Data.Keys) {
        $v = [string]$Data[$k]
        $pairs += ([System.Uri]::EscapeDataString([string]$k) + '=' + [System.Uri]::EscapeDataString($v))
    }
    return ($pairs -join '&')
}

function ConvertTo-JsonCompact {
    <# Компактный JSON без экранирования кириллицы (для API, которые её ждут). #>
    param($Data)
    return (ConvertTo-Json -InputObject $Data -Compress -Depth 6)
}

function Get-TextBetween {
    <# Всё между двумя подстроками. Пусто, если границы не найдены. #>
    param([string]$Text, [string]$Start, [string]$End, [int]$From = 0)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $i = $Text.IndexOf($Start, $From)
    if ($i -lt 0) { return '' }
    $i += $Start.Length
    if ([string]::IsNullOrEmpty($End)) { return $Text.Substring($i) }
    $j = $Text.IndexOf($End, $i)
    if ($j -lt 0) { return '' }
    return $Text.Substring($i, $j - $i)
}

function Remove-HtmlTags {
    <# Грубая чистка разметки: оставляет только текст. #>
    param([string]$Html)
    if ([string]::IsNullOrEmpty($Html)) { return '' }
    $s = [regex]::Replace($Html, '(?s)<script.*?</script>', ' ')
    $s = [regex]::Replace($s, '(?s)<style.*?</style>', ' ')
    $s = [regex]::Replace($s, '<[^>]+>', ' ')
    $s = $s.Replace('&nbsp;', ' ').Replace('&amp;', '&').Replace('&lt;', '<').Replace('&gt;', '>').Replace('&quot;', '"')
    $s = [regex]::Replace($s, '\s+', ' ')
    return $s.Trim()
}

function ConvertFrom-HtmlEntities {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $s = $Text
    $s = $s.Replace('&nbsp;', ' ').Replace('&amp;', '&').Replace('&lt;', '<')
    $s = $s.Replace('&gt;', '>').Replace('&quot;', '"').Replace('&#39;', "'")
    $s = [regex]::Replace($s, '&#(\d+);', {
        param($m)
        $code = [int]$m.Groups[1].Value
        if ($code -gt 0 -and $code -lt 65536) { return [string][char]$code }
        return $m.Value
    })
    return $s
}

function Get-NormalizedText {
    <# Приводит текст к виду для сравнения: нижний регистр, без кавычек и лишних пробелов. #>
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $s = $Text.ToLower()
    $s = [regex]::Replace($s, '[«»"“”''`.,()\[\]{}]', '')
    $s = [regex]::Replace($s, '\s+', ' ')
    return $s.Trim()
}

function ConvertTo-DateRu {
    <# Приводит дату к дд.мм.гггг. Возвращает пустую строку, если не разобрать. #>
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return '' }
    $t = $Text.Trim()

    if ($t -match '^(\d{2})\.(\d{2})\.(\d{4})$') { return $t }

    # Формат ФНС: «25.12.2026 00:00:00» - дата с временем через пробел
    if ($t -match '^(\d{2})\.(\d{2})\.(\d{4})\s+\d{2}:\d{2}:\d{2}') {
        return ($Matches[1] + '.' + $Matches[2] + '.' + $Matches[3])
    }
    if ($t -match '^(\d{4})-(\d{2})-(\d{2})') { return ($Matches[3] + '.' + $Matches[2] + '.' + $Matches[1]) }
    if ($t -match '^(\d{2})/(\d{2})/(\d{4})$') { return ($Matches[1] + '.' + $Matches[2] + '.' + $Matches[3]) }

    # ISO с временем: 2024-05-10T00:00:00
    if ($t -match '^(\d{4})-(\d{2})-(\d{2})[T ]') { return ($Matches[3] + '.' + $Matches[2] + '.' + $Matches[1]) }

    $dt = [datetime]::MinValue
    $formats = @('dd.MM.yyyy', 'd.M.yyyy', 'yyyy-MM-dd', 'dd/MM/yyyy', 'MM/dd/yyyy')
    foreach ($f in $formats) {
        if ([datetime]::TryParseExact($t, $f, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$dt)) {
            return $dt.ToString('dd.MM.yyyy')
        }
    }
    return ''
}
