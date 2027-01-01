# Модуль формирования HTML-отчёта.
# Главное отличие от консольного вывода: здесь у каждого непроверенного источника
# отдельный блок «требуется ручная проверка» со ссылкой, что вставить и на что
# смотреть. Мусорные длинные ссылки с закодированным ФИО не используем.

function ConvertTo-HtmlSafe {
    param([string]$Text)
    if ($null -eq $Text) { return '' }
    $s = [string]$Text
    $s = $s.Replace('&', '&amp;')
    $s = $s.Replace('<', '&lt;')
    $s = $s.Replace('>', '&gt;')
    $s = $s.Replace('"', '&quot;')
    return $s
}

function Get-ReportCss {
    return @'
:root{
  --navy-900:#0C2138; --navy-700:#1B3A5C; --navy-600:#2E5C8A;
  --blue-600:#256E9F; --blue-500:#2E7FB8; --blue-400:#4FA9D6; --blue-100:#E8F2F9;
  --ink:#16202B; --muted:#5E6E7E; --soft:#8A98A6;
  --line:#E3E9EF; --line-2:#EFF3F7; --bg:#F2F5F8;
  --ok:#1E9E6A; --warn:#D98324; --bad:#C8453B;
  --radius:14px; --radius-lg:18px;
  --font:"Segoe UI Variable Text","Segoe UI",Tahoma,"Helvetica Neue",sans-serif;
}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--ink);font-family:var(--font);font-size:14px;line-height:1.55;-webkit-font-smoothing:antialiased}
.sheet{max-width:980px;margin:0 auto;background:#fff;box-shadow:0 1px 0 var(--line)}
.letterhead{position:relative;display:flex;align-items:center;justify-content:space-between;gap:20px;padding:18px 26px;color:#fff;overflow:hidden;
  background:radial-gradient(700px 260px at 12% -40%, rgba(120,200,235,.55) 0%, rgba(120,200,235,0) 70%),
             radial-gradient(600px 300px at 92% 140%, rgba(9,41,68,.55) 0%, rgba(9,41,68,0) 70%),
             linear-gradient(150deg,#4CABDA 0%, #2E82BC 52%, #1B5B8A 100%);}
.letterhead::after{content:"";position:absolute;inset:0;pointer-events:none;
  background-image:linear-gradient(rgba(255,255,255,.06) 1px,transparent 1px),linear-gradient(90deg,rgba(255,255,255,.06) 1px,transparent 1px);
  background-size:52px 52px;
  -webkit-mask-image:linear-gradient(90deg,transparent,#000 30%,#000 70%,transparent);
  mask-image:linear-gradient(90deg,transparent,#000 30%,#000 70%,transparent);}
.lh-brand{position:relative;z-index:2;display:flex;align-items:center;gap:14px}
.lh-shield{width:46px;height:46px;border-radius:11px;background:rgba(255,255,255,.16);border:1px solid rgba(255,255,255,.28);display:grid;place-items:center;flex:none}
.lh-shield svg{width:30px;height:34px;display:block}
.lh-title{display:flex;flex-direction:column;line-height:1}
.lh-title .n{font-size:22px;font-weight:800;letter-spacing:.2px}
.lh-title .lp{font-size:22px;font-weight:800;letter-spacing:.2px;color:#A8DBF4}
.lh-sub{font-size:10px;font-weight:700;letter-spacing:1.8px;text-transform:uppercase;color:rgba(255,255,255,.8);margin-top:5px}
.lh-sub2{font-size:9px;font-weight:600;letter-spacing:1.4px;text-transform:uppercase;color:rgba(255,255,255,.6);margin-top:2px}
.lh-right{position:relative;z-index:2;display:flex;align-items:center;gap:14px}
.lh-meta{text-align:right;font-size:11.5px;color:rgba(255,255,255,.8);line-height:1.5}
.lh-meta b{display:block;font-size:12.5px;color:#fff;font-weight:700;letter-spacing:.2px}
.risk-pill{display:flex;align-items:center;gap:8px;padding:9px 16px;border-radius:999px;color:#fff;font-weight:800;letter-spacing:1.1px;text-transform:uppercase;
  font-size:12px;box-shadow:0 6px 18px -8px rgba(6,28,48,.55);white-space:nowrap}
.risk-pill i{width:8px;height:8px;border-radius:50%;background:rgba(255,255,255,.75)}
.risk-low i{background:#fff;box-shadow:0 0 0 3px rgba(255,255,255,.25)}
.risk-mid i{background:#fff;box-shadow:0 0 0 3px rgba(255,255,255,.25)}
.risk-high i{background:#fff;box-shadow:0 0 0 3px rgba(255,255,255,.25)}
.risk-pill.risk-low{background:linear-gradient(135deg,#25A05C,var(--ok))}
.risk-pill.risk-mid{background:linear-gradient(135deg,#D68A1B,var(--warn))}
.risk-pill.risk-high{background:linear-gradient(135deg,#DA3A3A,var(--bad))}
.wrap{max-width:980px;margin:24px auto 60px;padding:0 26px}
.card{background:#fff;border:1px solid var(--line);border-radius:var(--radius-lg);padding:22px 24px;margin-bottom:16px}
.card h2{font-size:16px;margin:0 0 14px;font-weight:700;letter-spacing:.2px;color:var(--navy-700)}
.card h3{font-size:14px;margin:18px 0 10px;font-weight:650;color:var(--muted);text-transform:uppercase;letter-spacing:.04em}
.risk{display:flex;align-items:center;gap:16px;flex-wrap:wrap}
.risk-badge{padding:10px 22px;border-radius:12px;color:#fff;font-weight:750;font-size:16px}
.risk-badge.low{background:linear-gradient(135deg,#25A05C,var(--ok))}
.risk-badge.mid{background:linear-gradient(135deg,#D68A1B,var(--warn))}
.risk-badge.high{background:linear-gradient(135deg,#DA3A3A,var(--bad))}
.risk-meta{font-size:14px;color:var(--ink);font-weight:600}
.person{display:grid;grid-template-columns:auto 1fr;gap:6px 18px;font-size:15px}
.person .k{color:var(--muted)}
table{width:100%;border-collapse:collapse;font-size:14px}
th,td{padding:10px 12px;text-align:left;border-bottom:1px solid var(--line-2);vertical-align:top}
tr th{background:#F2F6FB}
th{font-size:12px;text-transform:uppercase;letter-spacing:.04em;color:#486076;font-weight:700}
tbody tr:last-child td{border-bottom:none}
.pill{display:inline-block;padding:3px 12px;border-radius:20px;font-size:12px;font-weight:650;white-space:nowrap}
.pill.ok{background:#E6F5EC;color:var(--ok)}
.pill.bad{background:#FDECEC;color:var(--bad)}
.pill.warn{background:#FFF3E0;color:var(--warn)}
.pill.info{background:#EAF3F9;color:var(--blue-600)}
.pill.mut{background:#E7EEF5;color:#5A6E85}
.manual{border:1px solid #C9DBEA;background:#F4F9FD;border-radius:var(--radius);padding:16px 18px;margin-bottom:12px}
.manual .h{display:flex;align-items:center;gap:10px;flex-wrap:wrap;margin-bottom:8px}
.manual .name{font-weight:700;font-size:15px;color:#1B3A5C}
.manual .url{font-family:Consolas,'Cascadia Mono',monospace;font-size:13px;color:var(--blue-600);word-break:break-all;display:block;margin:4px 0}
.manual .row{font-size:14px;margin-top:6px}
.manual .row .lbl{color:var(--muted)}
.manual .query{background:#fff;border:1px solid var(--line);border-radius:7px;padding:5px 10px;font-family:Consolas,'Cascadia Mono',monospace;font-size:13px;display:inline-block;margin-top:3px}
.manual a.btn{display:inline-block;margin-top:10px;background:linear-gradient(135deg,var(--blue-600),#064154);color:#fff;text-decoration:none;padding:8px 16px;border-radius:9px;font-size:14px;font-weight:600}
.legal-txt p{margin:0 0 10px;font-size:13px;color:var(--ink);line-height:1.55}
.legal-txt p:last-child{margin-bottom:0}
.alert{border-radius:var(--radius);padding:14px 16px;margin-bottom:14px;font-size:14px;line-height:1.5}
.alert.err{background:#FDECEC;color:#8E1F1F;border:1px solid #F5C6C6}
.alert.warn{background:#FFF6E6;color:#7A4B00;border:1px solid #F3DBAC}
.alert ul{margin:8px 0 0;padding-left:20px}
.alert li{margin:3px 0}
.captcha{text-align:center;padding:14px;background:var(--bg);border:1px solid var(--line);border-radius:var(--radius);margin-top:10px}
.captcha img{border:1px solid #CBD9E6;border-radius:8px;max-width:100%}
.captcha .in{display:flex;gap:8px;justify-content:center;margin-top:10px;flex-wrap:wrap}
.captcha input{padding:9px 12px;border:1.5px solid var(--line);border-radius:9px;font-size:15px;width:160px}
.captcha button{background:var(--blue-600);color:#fff;border:0;border-radius:9px;padding:9px 20px;font-size:15px;font-weight:600;cursor:pointer}
.foot{font-size:12px;color:var(--muted);margin-top:20px;line-height:1.6}
.mono{font-family:Consolas,'Cascadia Mono',monospace}
@media(max-width:640px){
  .person{grid-template-columns:1fr}
  th,td{padding:7px 8px;font-size:13px}
  .wrap{padding:0 14px}
}
'@
}

function Get-StatusPill {
    param([string]$Status, [bool]$Critical = $false)
    switch ($Status) {
        'found'     { if ($Critical) { return '<span class="pill bad">НАЙДЕНО (критично)</span>' } return '<span class="pill bad">НАЙДЕНО</span>' }
        'not_found' { return '<span class="pill ok">не найдено</span>' }
        'manual'    { return '<span class="pill warn">ручная проверка</span>' }
        'captcha'   { return '<span class="pill info">нужна капча</span>' }
        'error'     { return '<span class="pill mut">источник недоступен</span>' }
        default     { return '<span class="pill mut">' + (ConvertTo-HtmlSafe $Status) + '</span>' }
    }
}

function Get-RiskBadgeClass {
    param([string]$Risk)
    if ($Risk -eq 'НИЗКИЙ') { return 'low' }
    if ($Risk -eq 'СРЕДНИЙ') { return 'mid' }
    return 'high'
}

function Get-BrandShield {
    <# Щит с галочкой - знак «Антириск». Рисуем в SVG, чтобы масштабировался
       и не зависел от внешних картинок (отчёт должен быть одним файлом). #>
    return @'
<svg class="shield" width="72" height="82" viewBox="0 0 72 82" xmlns="http://www.w3.org/2000/svg">
  <defs>
    <linearGradient id="sg" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0%" stop-color="#2E5C8A"/>
      <stop offset="100%" stop-color="#1B3A5C"/>
    </linearGradient>
  </defs>
  <path d="M36 2 L68 12 L68 42 C68 60 54 72 36 80 C18 72 4 60 4 42 L4 12 Z"
        fill="url(#sg)" stroke="#16304A" stroke-width="2"/>
  <path d="M36 8 L62 16 L62 42 C62 56 51 66 36 73 C21 66 10 56 10 42 L10 16 Z"
        fill="none" stroke="#7FA8CC" stroke-width="1.5" opacity="0.6"/>
  <path d="M22 40 L32 50 L50 30" fill="none" stroke="#FFFFFF" stroke-width="6"
        stroke-linecap="round" stroke-linejoin="round"/>
</svg>
'@
}

function New-HtmlReport {
    <# Собирает полный HTML-отчёт.
       Возвращает текст; запись файла - на вызывающей стороне. #>
    param($Result)

    $person = $Result.Person
    $risk = $Result.Risk
    $full = Get-FullName $person

    $inn = ''
    if ($person.ContainsKey('inn')) { $inn = [string]$person['inn'] }
    $birth = ''
    if ($person.ContainsKey('birth_date')) { $birth = [string]$person['birth_date'] }

    $modeText = Get-CheckModeText $Result.Mode

    $sb = New-Object System.Text.StringBuilder

    $ver = [string]$ScriptVersion

    [void]$sb.AppendLine('<!DOCTYPE html>')
    [void]$sb.AppendLine('<html lang="ru"><head><meta charset="utf-8">')
    [void]$sb.AppendLine('<meta name="viewport" content="width=device-width, initial-scale=1">')
    [void]$sb.AppendLine('<title>Проверка контрагента - ' + (ConvertTo-HtmlSafe $full) + '</title>')
    [void]$sb.AppendLine('<style>' + (Get-ReportCss) + '</style>')
    [void]$sb.AppendLine('</head><body>')

    # --- шапка (letterhead)
    $badgeClass = Get-RiskBadgeClass $risk.Risk
    [void]$sb.AppendLine('<div class="sheet">')
    [void]$sb.AppendLine('<div class="letterhead">')
    [void]$sb.AppendLine('  <div class="lh-brand">')
    [void]$sb.AppendLine('    <div class="lh-shield">' + (Get-BrandShield) + '</div>')
    [void]$sb.AppendLine('    <div class="lh-title">')
    [void]$sb.AppendLine('      <div><span class="n">АНТИРИСК</span></div>')
    [void]$sb.AppendLine('      <div class="lh-sub">ПРОВЕРКА КОНТРАГЕНТА</div>')
    [void]$sb.AppendLine('      <div class="lh-sub2">ФИЗИЧЕСКОЕ ЛИЦО</div>')
    [void]$sb.AppendLine('    </div>')
    [void]$sb.AppendLine('  </div>')
    [void]$sb.AppendLine('  <div class="lh-right">')
    if (-not [string]::IsNullOrEmpty($full)) {
        [void]$sb.AppendLine('    <div class="lh-meta"><b>' + (ConvertTo-HtmlSafe $full) + '</b>' +
            $(if (-not [string]::IsNullOrEmpty($birth)) { '<br>Дата рождения: ' + (ConvertTo-HtmlSafe $birth) } else { '' }) + '</div>')
    }
    [void]$sb.AppendLine('    <div class="risk-pill risk-' + $badgeClass + '"><i></i>Риск: ' + (ConvertTo-HtmlSafe $risk.Risk) + '</div>')
    [void]$sb.AppendLine('  </div>')
    [void]$sb.AppendLine('</div>')
    [void]$sb.AppendLine('<div class="wrap">')

    # --- итог (сводка в теле; риск уже показан в шапке-пилюле)
    [void]$sb.AppendLine('<div class="card">')
    [void]$sb.AppendLine('  <div class="risk">')
    [void]$sb.AppendLine('    <div class="risk-meta"><b>Баллы: ' + $risk.Score + ' из порога ' + $risk.Threshold + '</b>' +
        ' &middot; Проверено автоматически: ' + $risk.CheckedCount +
        ' &middot; Вручную: ' + $risk.ManualCount + '</div>')
    [void]$sb.AppendLine('  </div>')

    if ($risk.Reasons.Count -gt 0) {
        [void]$sb.AppendLine('  <div class="alert warn"><b>Почему такой уровень:</b><ul>')
        foreach ($r in $risk.Reasons) {
            [void]$sb.AppendLine('    <li>' + (ConvertTo-HtmlSafe $r) + '</li>')
        }
        [void]$sb.AppendLine('  </ul></div>')
    }
    [void]$sb.AppendLine('</div>')

    # --- кто проверялся
    [void]$sb.AppendLine('<div class="card">')
    [void]$sb.AppendLine('  <h2>Кого проверяли</h2>')
    [void]$sb.AppendLine('  <div class="person">')
    if (-not [string]::IsNullOrEmpty($full)) {
        $fioMark = ''
        if ($Result.FioAuto) {
            # Важно: ФИО не вводил человек, а мы его вычислили. Если ошиблись -
            # проверяли не того. Поэтому помечаем заметно.
            $fioMark = ' <span class="pill warn" title="ФИО определено по ИНН, а не введено вручную">определено по ИНН</span>'
        }
        [void]$sb.AppendLine('    <div class="k">ФИО</div><div><b>' + (ConvertTo-HtmlSafe $full) + '</b>' + $fioMark + '</div>')
    }
    if (-not [string]::IsNullOrEmpty($birth)) {
        [void]$sb.AppendLine('    <div class="k">Дата рождения</div><div>' + (ConvertTo-HtmlSafe $birth) + '</div>')
    }
    if (-not [string]::IsNullOrEmpty($inn)) {
        [void]$sb.AppendLine('    <div class="k">ИНН</div><div class="mono">' + (ConvertTo-HtmlSafe $inn) + '</div>')
    }
    [void]$sb.AppendLine('    <div class="k">Режим</div><div>' + (ConvertTo-HtmlSafe $modeText) + '</div>')
    [void]$sb.AppendLine('    <div class="k">Дата проверки</div><div>' + $Result.Started.ToString('dd.MM.yyyy HH:mm') + '</div>')
    [void]$sb.AppendLine('    <div class="k">Заняло</div><div>' + $Result.ElapsedSec + ' с</div>')
    [void]$sb.AppendLine('  </div>')
    [void]$sb.AppendLine('</div>')

    # --- Почему ФИО не определилось (если это так)
    $hasFio = -not [string]::IsNullOrEmpty($full)
    if (-not $hasFio -and $Result.Resolved -ne $null) {
        $rs = $Result.Resolved
        $why = [string]$rs.Detail
        if ([string]::IsNullOrEmpty($why)) { $why = 'причина не указана' }
        [void]$sb.AppendLine('<div class="card">')
        [void]$sb.AppendLine('  <div class="alert warn" style="margin-bottom:0">')
        [void]$sb.AppendLine('    <b>ФИО по ИНН определить не удалось</b>')
        [void]$sb.AppendLine('    <div style="margin-top:8px;font-size:14px">' + (ConvertTo-HtmlSafe $why) + '</div>')
        [void]$sb.AppendLine('    <div style="margin-top:10px;font-size:13px">')
        [void]$sb.AppendLine('      Источники, которым нужно ФИО (Росфинмониторинг, иноагенты, ФССП), остались непроверенными - см. блоки ниже.<br>')
        [void]$sb.AppendLine('      Проверить вручную: <a href="https://egrul.nalog.ru/index.html" target="_blank" rel="noopener">egrul.nalog.ru</a>')
        [void]$sb.AppendLine('    </div>')
        [void]$sb.AppendLine('  </div>')
        [void]$sb.AppendLine('</div>')
    }

    # --- ALARM по реквизитам
    if ($Result.Requisites -ne $null -and $Result.Requisites.HasAlarm) {
        [void]$sb.AppendLine('<div class="card">')
        [void]$sb.AppendLine('  <div class="alert err"><b>Проблемы с введёнными реквизитами</b><ul>')
        foreach ($w in $Result.Requisites.WarnChecks) {
            [void]$sb.AppendLine('    <li>' + (ConvertTo-HtmlSafe $w) + '</li>')
        }
        [void]$sb.AppendLine('  </ul>')
        [void]$sb.AppendLine('  <div style="margin-top:8px;font-size:13px">Результаты поиска по некорректным реквизитам могут быть недостоверны. Уровень риска поднят до ВЫСОКОГО.</div>')
        [void]$sb.AppendLine('  </div>')
        [void]$sb.AppendLine('</div>')
    }

    # --- капчи, если есть
    $captchas = @($Result.Results | Where-Object { $_.Status -eq 'captcha' -and -not (Test-SourceDisabled $_.Source) })
    if ($captchas.Count -gt 0) {
        [void]$sb.AppendLine('<div class="card">')
        [void]$sb.AppendLine('  <h2>Проверки, требующие капчи</h2>')
        [void]$sb.AppendLine('  <p style="font-size:14px;color:var(--muted);margin:0 0 10px">ФССП требует подтвердить, что запрос делает человек. Эти источники в отчёте не проверены — для полной картины пройдите их в веб-форме.</p>')
        foreach ($c in $captchas) {
            $title = Get-SourceLabel $c.Source
            $cid = ''
            $img = ''
            if ($c.Extra -ne $null -and $c.Extra.ContainsKey('CaptchaId')) { $cid = [string]$c.Extra['CaptchaId'] }
            if ($c.Extra -ne $null -and $c.Extra.ContainsKey('ImageB64')) { $img = [string]$c.Extra['ImageB64'] }
            [void]$sb.AppendLine('  <div class="captcha" data-captcha-id="' + (ConvertTo-HtmlSafe $cid) + '" data-source="' + (ConvertTo-HtmlSafe $c.Source) + '">')
            [void]$sb.AppendLine('    <div style="font-weight:600;margin-bottom:8px">' + (ConvertTo-HtmlSafe $title) + '</div>')
            if (-not [string]::IsNullOrEmpty($img)) {
                [void]$sb.AppendLine('    <img src="data:image/png;base64,' + $img + '" alt="капча">')
            }
            # В PDF поле ввода и кнопка бессмысленны: капчу решают в форме.
            # Поэтому отчёт говорит словами, что осталось ввести код.
            [void]$sb.AppendLine('    <div style="font-size:13px;color:#7A4B00;margin-top:10px">')
            [void]$sb.AppendLine('      Проверка не завершена: введите код в веб-форме и запустите заново.')
            [void]$sb.AppendLine('    </div>')
            [void]$sb.AppendLine('  </div>')
        }
        [void]$sb.AppendLine('</div>')
    }

    # --- автоматические проверки
    $autoResults = @($Result.Results | Where-Object { $_.Status -ne 'manual' -and -not (Test-SourceDisabled $_.Source) })
    if ($autoResults.Count -gt 0) {
        [void]$sb.AppendLine('<div class="card">')
        [void]$sb.AppendLine('  <h2>Автоматические проверки</h2>')
        [void]$sb.AppendLine('  <table><tr><th style="width:34%">Источник</th><th style="width:20%">Результат</th><th>Что найдено</th></tr>')
        foreach ($r in $autoResults) {
            $crit = $false
            if ($r.Critical) { $crit = $true }
            [void]$sb.AppendLine('    <tr>')
            [void]$sb.AppendLine('      <td><b>' + (ConvertTo-HtmlSafe (Get-SourceLabel $r.Source)) + '</b></td>')
            [void]$sb.AppendLine('      <td>' + (Get-StatusPill -Status $r.Status -Critical $crit) + '</td>')
            # Detail может содержать переводы строк (сводка ФССП) - в HTML это <br>
            $detailHtml = ConvertTo-HtmlSafe $r.Detail
            $detailHtml = $detailHtml.Replace("`r`n", '<br>').Replace("`n", '<br>')
            # Открываем ячейку «Что найдено»; если для источника есть таблица производств,
            # сворачиваемый блок «Подробно» добавляется ВНУТРИ ячейки, под сводным текстом.
            [void]$sb.AppendLine('      <td>' + $detailHtml)
            # Дополнительная пометка Федресурса (проверка-подтверждение) для банкротства:
            # если Федресурс не пропустил автоматически - предлагаем перепроверить по ссылке.
            if ($r.Source -eq 'bankruptcy' -and $r.Extra -ne $null -and $r.Extra.ContainsKey('FedresursConfirm')) {
                $fc = $r.Extra['FedresursConfirm']
                $blocked = ($fc -eq $null -or -not $fc.Confirmed)
                if ($blocked) {
                    $fLink = ''
                    if ($fc -ne $null -and $fc.PSObject.Properties.Name -contains 'Link') { $fLink = [string]$fc.Link }
                    if ([string]::IsNullOrEmpty($fLink)) { $fLink = $script:FedresursUrl }
                    [void]$sb.AppendLine('<div style="margin-top:8px;font-size:12px;color:#7A4B00">Федресурс автоматической проверке не поддался. При необходимости перепроверьте: <a href="' + (ConvertTo-HtmlSafe $fLink) + '" target="_blank" rel="noopener" style="color:#0F3460">Федресурс (по ИНН)</a></div>')
                }
            }
            if ($r.Source -eq 'fssp_debts' -and $r.Extra -ne $null -and $r.Extra.ContainsKey('Table') -and $r.Extra['Table'] -ne $null) {
                $fsspTable = $r.Extra['Table']
                $rows = @($fsspTable.Items)
                if ($rows.Count -gt 0) {
                    [void]$sb.AppendLine('        <div style="margin-top:12px;font-weight:700;font-size:13px;color:#1B3A5C">Исполнительные производства:</div>')
                    [void]$sb.AppendLine('        <table style="margin-top:6px;font-size:12px"><tr><th>№ ИП</th><th>Сумма</th><th>Основание окончания</th><th>Предмет исполнения</th></tr>')
                    foreach ($ip in $rows) {
                        [void]$sb.AppendLine('            <tr>')
                        [void]$sb.AppendLine('              <td>' + (ConvertTo-HtmlSafe $ip.Number) + '</td>')
                        [void]$sb.AppendLine('              <td>' + (ConvertTo-HtmlSafe (Format-FsspMoney $ip.Sum)) + '</td>')
                        [void]$sb.AppendLine('              <td>' + (ConvertTo-HtmlSafe $ip.Ending) + '</td>')
                        [void]$sb.AppendLine('              <td>' + (ConvertTo-HtmlSafe $ip.Type) + '</td>')
                        [void]$sb.AppendLine('            </tr>')
                    }
                    [void]$sb.AppendLine('        </table>')
                }
            }
            # Автопроверка арбитража: таблица дел
            if ($r.Source -eq 'arbitration' -and $r.Extra -ne $null -and $r.Extra.ContainsKey('Table') -and $r.Extra['Table'] -ne $null) {
                $arbTable = $r.Extra['Table']
                $arbRows = @($arbTable.Items)
                $arbSummary = ''
                if ($r.Extra.ContainsKey('Summary')) { $arbSummary = [string]$r.Extra['Summary'] }
                if ($arbRows.Count -gt 0) {
                    [void]$sb.AppendLine('        <div style="margin-top:12px;font-weight:700;font-size:13px;color:#1B3A5C">Арбитражные дела:</div>')
                    if (-not [string]::IsNullOrEmpty($arbSummary)) {
                        [void]$sb.AppendLine('        <div style="margin-top:4px;font-size:12px;color:#5A6E85">' + (ConvertTo-HtmlSafe $arbSummary) + '</div>')
                    }
                    [void]$sb.AppendLine('        <table style="margin-top:6px;font-size:12px"><tr><th>№ дела</th><th>Суд</th><th>Тип</th><th>Роль</th><th>Дата</th><th>Сумма иска</th><th>Статус</th></tr>')
                    foreach ($ar in $arbRows) {
                        $arbSumTxt = ''
                        if ($ar -ne $null -and $ar.PSObject.Properties.Name -contains 'Sum' -and [double]$ar.Sum -gt 0) {
                            try { $arbSumTxt = ([double]$ar.Sum).ToString('N0', [Globalization.CultureInfo]::GetCultureInfo('ru-RU')) + ' ₽' } catch { $arbSumTxt = [string]$ar.Sum }
                        }
                        if ([string]::IsNullOrEmpty($arbSumTxt)) { $arbSumTxt = '—' }
                        $arbStatusTxt = ''
                        if ($ar -ne $null -and $ar.PSObject.Properties.Name -contains 'Status') { $arbStatusTxt = [string]$ar.Status }
                        if ([string]::IsNullOrEmpty($arbStatusTxt)) { $arbStatusTxt = '—' }
                        [void]$sb.AppendLine('            <tr>')
                        [void]$sb.AppendLine('              <td>' + (ConvertTo-HtmlSafe $ar.Number) + '</td>')
                        [void]$sb.AppendLine('              <td>' + (ConvertTo-HtmlSafe $ar.Court) + '</td>')
                        [void]$sb.AppendLine('              <td>' + (ConvertTo-HtmlSafe $ar.Type) + '</td>')
                        [void]$sb.AppendLine('              <td>' + (ConvertTo-HtmlSafe $ar.Role) + '</td>')
                        [void]$sb.AppendLine('              <td>' + (ConvertTo-HtmlSafe $ar.Start) + '</td>')
                        [void]$sb.AppendLine('              <td>' + (ConvertTo-HtmlSafe $arbSumTxt) + '</td>')
                        [void]$sb.AppendLine('              <td>' + (ConvertTo-HtmlSafe $arbStatusTxt) + '</td>')
                        [void]$sb.AppendLine('            </tr>')
                    }
                    [void]$sb.AppendLine('        </table>')
                }
            }
            [void]$sb.AppendLine('      </td>')
            [void]$sb.AppendLine('    </tr>')
        }
        [void]$sb.AppendLine('  </table>')
        [void]$sb.AppendLine('</div>')
    }

    # --- ручные проверки: отдельные блоки
    $manualResults = @($Result.Results | Where-Object { $_.Status -eq 'manual' -and -not (Test-SourceDisabled $_.Source) })
    if ($manualResults.Count -gt 0) {
        [void]$sb.AppendLine('<div class="card">')
        [void]$sb.AppendLine('  <h2>Требуется ручная проверка</h2>')
        [void]$sb.AppendLine('  <p style="font-size:14px;color:var(--muted);margin:0 0 16px">Эти источники закрыты капчей или защитой от роботов. Откройте ссылку, вставьте данные и проверьте результат. Категория риска определяется пользователем самостоятельно после проверки.</p>')

        foreach ($m in $manualResults) {
            $steps = ''
            $note = ''
            $title = Get-SourceLabel $m.Source
            if ($m.Extra -ne $null) {
                if ($m.Extra.ContainsKey('Steps')) { $steps = [string]$m.Extra['Steps'] }
                if ($m.Extra.ContainsKey('Note')) { $note = [string]$m.Extra['Note'] }
                if ($m.Extra.ContainsKey('Title')) { $title = [string]$m.Extra['Title'] }
            }

            [void]$sb.AppendLine('  <div class="manual">')
            [void]$sb.AppendLine('    <div class="h"><span class="name">' + (ConvertTo-HtmlSafe $title) + '</span><span class="pill warn">требуется ручная проверка</span></div>')
            if (-not [string]::IsNullOrEmpty($m.Detail) -and $m.Detail -ne 'Требуется ручная проверка') {
                [void]$sb.AppendLine('    <div class="row" style="color:#7A4B00">' + (ConvertTo-HtmlSafe $m.Detail) + '</div>')
            }
            if (-not [string]::IsNullOrEmpty($steps)) {
                [void]$sb.AppendLine('    <div class="row"><span class="lbl">Как проверить:</span> ' + (ConvertTo-HtmlSafe $steps) + '</div>')
            }
            if (-not [string]::IsNullOrEmpty($m.Query)) {
                [void]$sb.AppendLine('    <div class="row"><span class="lbl">Что вставить:</span><br><span class="query">' + (ConvertTo-HtmlSafe $m.Query) + '</span></div>')
            }
            if (-not [string]::IsNullOrEmpty($note)) {
                [void]$sb.AppendLine('    <div class="row"><span class="lbl">На что смотреть:</span> ' + (ConvertTo-HtmlSafe $note) + '</div>')
            }
            if (-not [string]::IsNullOrEmpty($m.Link)) {
                [void]$sb.AppendLine('    <a class="btn" href="' + (ConvertTo-HtmlSafe $m.Link) + '" target="_blank" rel="noopener">Открыть источник</a>')
                [void]$sb.AppendLine('    <span class="url">' + (ConvertTo-HtmlSafe $m.Link) + '</span>')
            }

            # Альтернативная ссылка (есть у судов общей юрисдикции)
            $altUrl = ''
            $altTitle = ''
            if ($m.Extra -ne $null) {
                if ($m.Extra.ContainsKey('Url2')) { $altUrl = [string]$m.Extra['Url2'] }
                if ($m.Extra.ContainsKey('Url2Title')) { $altTitle = [string]$m.Extra['Url2Title'] }
            }
            if (-not [string]::IsNullOrEmpty($altUrl)) {
                if ([string]::IsNullOrEmpty($altTitle)) { $altTitle = 'Альтернативный источник' }
                [void]$sb.AppendLine('    <div style="margin-top:8px"><a class="btn ghost" style="background:#fff;color:#1B3A5C;border:1.5px solid var(--line);text-decoration:none;display:inline-block;padding:8px 16px;border-radius:8px;font-size:14px;font-weight:600" href="' + (ConvertTo-HtmlSafe $altUrl) + '" target="_blank" rel="noopener">' + (ConvertTo-HtmlSafe $altTitle) + '</a></div>')
                [void]$sb.AppendLine('    <span class="url">' + (ConvertTo-HtmlSafe $altUrl) + '</span>')
            }
            [void]$sb.AppendLine('  </div>')
        }
        [void]$sb.AppendLine('</div>')
    }

    # --- подробности по реквизитам
    if ($Result.Requisites -ne $null -and $Result.Requisites.Checks.Count -gt 0) {
        [void]$sb.AppendLine('<div class="card">')
        [void]$sb.AppendLine('  <h2>Проверка реквизитов</h2>')
        [void]$sb.AppendLine('  <table><tr><th style="width:34%">Что проверяли</th><th style="width:20%">Результат</th><th>Детали</th></tr>')
        foreach ($c in $Result.Requisites.Checks) {
            $cls = 'ok'
            if ($c.Status -eq 'warn') { $cls = 'bad' }
            elseif ($c.Status -eq 'info') { $cls = 'info' }
            [void]$sb.AppendLine('    <tr>')
            [void]$sb.AppendLine('      <td>' + (ConvertTo-HtmlSafe $c.Title) + '</td>')
            [void]$sb.AppendLine('      <td><span class="pill ' + $cls + '">' + (ConvertTo-HtmlSafe $c.Status) + '</span></td>')
            [void]$sb.AppendLine('      <td>' + (ConvertTo-HtmlSafe $c.Detail) + '</td>')
            [void]$sb.AppendLine('    </tr>')
        }
        [void]$sb.AppendLine('  </table>')
        [void]$sb.AppendLine('</div>')
    }

    # --- правовая информация (однострочное примечание)
    [void]$sb.AppendLine('<div class="card legal">')
    [void]$sb.AppendLine('  <div class="legal-txt">Программа «АНТИРИСК» &copy; Рождественский Владимир Анатольевич. Полная правовая информация — в запросной форме и в результатах проверки.</div>')
    [void]$sb.AppendLine('</div>')

    # --- подвал
    [void]$sb.AppendLine('<div class="foot">')
    [void]$sb.AppendLine('Отчёт по открытым источникам. Не является юридическим заключением: для юридически значимых решений сверяйтесь по первоисточникам.<br>')
    [void]$sb.AppendLine('Непроверенные вручную источники отмечены отдельно и не считаются «чистыми».<br>')
    [void]$sb.AppendLine('Сформировано: ' + (Get-Date).ToString('dd.MM.yyyy HH:mm') + $(if ([string]::IsNullOrWhiteSpace($ver)) { '' } else { ' &middot; версия ' + (ConvertTo-HtmlSafe $ver) }))
    [void]$sb.AppendLine('</div>')

    [void]$sb.AppendLine('</div>')   # /.wrap
    [void]$sb.AppendLine('</div>')   # /.sheet
    [void]$sb.AppendLine('</body></html>')

    return $sb.ToString()
}

function Save-HtmlReport {
    <# Записывает отчёт в файл. Кодировка UTF-8 с BOM: так PowerShell 5.1
       и браузер прочитают кириллицу одинаково правильно. #>
    param($Result, [string]$OutputPath)

    $html = New-HtmlReport -Result $Result
    $enc = New-Object System.Text.UTF8Encoding($true)
    [System.IO.File]::WriteAllText($OutputPath, $html, $enc)
    return $OutputPath
}
