# Модуль сохранения отчёта в PDF.
#
# Как это работает: HTML-отчёт печатается в PDF тем же движком, что и в браузере.
# Отдельных библиотек не нужно - на Windows 10/11 всегда есть Microsoft Edge
# (он на движке Chromium), а у многих ещё и Chrome. Оба умеют печатать headless:
#
#   msedge.exe --headless --disable-gpu --no-pdf-header-footer
#              --print-to-pdf=<выход>.pdf <вход>.html
#
# Почему так, а не через библиотеку: не надо ничего устанавливать, и вёрстка
# получается ровно такая же, как в форме - один и тот же CSS.
#
# Если браузера нет вообще, возвращаем ошибку и говорим, что PDF недоступен.
# HTML-отчёт при этом сохраняется как раньше - он всегда работает.

$script:PdfBrowserPath = $null

function Get-PdfBrowser {
    <# Ищет браузер, способный печатать в PDF. Возвращает путь или $null.
       Порядок: Edge (есть на любой Windows 10/11) -> Chrome -> любой из PATH. #>
    param([switch]$ForceRefresh)

    if (-not $ForceRefresh -and -not [string]::IsNullOrEmpty($script:PdfBrowserPath)) {
        return $script:PdfBrowserPath
    }

    $candidates = New-Object System.Collections.ArrayList

    if ($env:OS -eq 'Windows_NT') {
        # Edge - стандартный браузер Windows, ставится вместе с системой
        [void]$candidates.Add((Join-Path $env:ProgramFiles 'Microsoft\Edge\Application\msedge.exe'))
        if (-not [string]::IsNullOrEmpty(${env:ProgramFiles(x86)})) {
            [void]$candidates.Add((Join-Path ${env:ProgramFiles(x86)} 'Microsoft\Edge\Application\msedge.exe'))
        }
        # Chrome - если установлен
        [void]$candidates.Add((Join-Path $env:ProgramFiles 'Google\Chrome\Application\chrome.exe'))
        if (-not [string]::IsNullOrEmpty(${env:ProgramFiles(x86)})) {
            [void]$candidates.Add((Join-Path ${env:ProgramFiles(x86)} 'Google\Chrome\Application\chrome.exe'))
        }
        if (-not [string]::IsNullOrEmpty($env:LOCALAPPDATA)) {
            [void]$candidates.Add((Join-Path $env:LOCALAPPDATA 'Google\Chrome\Application\chrome.exe'))
        }
    }

    foreach ($c in $candidates) {
        if ([string]::IsNullOrEmpty($c)) { continue }
        try {
            if (Test-Path -LiteralPath $c) {
                $script:PdfBrowserPath = $c
                return $c
            }
        } catch { }
    }

    # Последняя попытка: браузер в PATH (полезно для проверки вне Windows)
    foreach ($name in @('msedge', 'msedge.exe', 'chrome', 'chrome.exe', 'chromium', 'google-chrome')) {
        try {
            $cmd = Get-Command $name -ErrorAction SilentlyContinue
            if ($cmd -ne $null -and -not [string]::IsNullOrEmpty($cmd.Source)) {
                $script:PdfBrowserPath = $cmd.Source
                return $cmd.Source
            }
        } catch { }
    }

    return $null
}

function Test-PdfSupport {
    <# Есть ли чем печатать PDF. Возвращает объект: Ok, Browser, Error. #>
    $b = Get-PdfBrowser
    if ([string]::IsNullOrEmpty($b)) {
        return [pscustomobject]@{
            Ok      = $false
            Browser = ''
            Error   = 'Не найден браузер для печати PDF (нужен Microsoft Edge или Google Chrome)'
        }
    }
    return [pscustomobject]@{ Ok = $true; Browser = $b; Error = '' }
}

function Save-HtmlToPdf {
    <# Печатает HTML-файл в PDF через headless-браузер.
       Возвращает: Ok, Path, Error, Browser. #>
    param(
        [string]$HtmlPath,
        [string]$PdfPath,
        [int]$TimeoutSec = 60
    )

    $result = [pscustomobject]@{
        Ok      = $false
        Path    = ''
        Error   = ''
        Browser = ''
    }

    if (-not (Test-Path -LiteralPath $HtmlPath)) {
        $result.Error = 'HTML-файл не найден: ' + $HtmlPath
        return $result
    }

    $browser = Get-PdfBrowser
    if ([string]::IsNullOrEmpty($browser)) {
        $result.Error = 'Не найден браузер для печати PDF (нужен Microsoft Edge или Google Chrome)'
        return $result
    }
    $result.Browser = $browser

    # Убираем старый PDF, иначе браузер может не перезаписать
    try { if (Test-Path -LiteralPath $PdfPath) { Remove-Item -LiteralPath $PdfPath -Force } } catch { }

    # Путь к файлу для браузера: file:/// с прямыми слэшами
    $fileUri = 'file:///' + ($HtmlPath -replace '\\', '/')

    # Аргументы. Ключевое:
    #   --headless              без окна
    #   --no-pdf-header-footer  без колонтитулов «дата, url, страница»
    #   --print-to-pdf          куда писать
    $argList = @(
        '--headless',
        '--disable-gpu',
        '--no-first-run',
        '--no-pdf-header-footer',
        '--print-to-pdf-no-header'
    )
    # --no-sandbox нужен при запуске от имени администратора и в контейнерах.
    # На обычной Windows безвреден.
    if ($env:OS -ne 'Windows_NT') { $argList += '--no-sandbox' }
    $argList += ('--print-to-pdf=' + $PdfPath)
    $argList += $fileUri

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $browser
    # Каждый аргумент в кавычках: пути с пробелами иначе ломаются
    $quoted = @()
    foreach ($a in $argList) {
        $val = [string]$a
        if ($val -match '\s') { $val = '"' + $val + '"' }
        $quoted += $val
    }
    $psi.Arguments = ($quoted -join ' ')
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true

    $proc = $null
    try {
        $proc = [System.Diagnostics.Process]::Start($psi)
        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errTask = $proc.StandardError.ReadToEndAsync()
        $finished = $proc.WaitForExit($TimeoutSec * 1000)
        if (-not $finished) {
            try { $proc.Kill() } catch { }
            $result.Error = 'Браузер не успел напечатать PDF за ' + $TimeoutSec + ' с'
            return $result
        }
        try { [void]$outTask.Result } catch { }
        try { [void]$errTask.Result } catch { }
    } catch {
        $result.Error = 'Не удалось запустить браузер: ' + $_.Exception.Message
        return $result
    } finally {
        if ($proc -ne $null) { try { $proc.Dispose() } catch { } }
    }

    # Проверяем, что файл появился и он не пустой
    try {
        if (Test-Path -LiteralPath $PdfPath) {
            $len = (Get-Item -LiteralPath $PdfPath).Length
            if ($len -gt 500) {
                $result.Ok = $true
                $result.Path = $PdfPath
                return $result
            }
            $result.Error = 'PDF получился пустым (' + $len + ' байт)'
            return $result
        }
    } catch {
        $result.Error = 'Не удалось проверить PDF: ' + $_.Exception.Message
        return $result
    }

    $result.Error = 'Браузер не создал PDF-файл'
    return $result
}
