# Reads cloudflared's output line by line, echoes it to the window, and when the
# public trycloudflare URL appears, writes mesej_promosi.txt from mesej_template.txt.
$dir      = Split-Path -Parent $MyInvocation.MyCommand.Path
$template = Join-Path $dir 'mesej_template.txt'
$output   = Join-Path $dir 'mesej_promosi.txt'
$utf8     = New-Object System.Text.UTF8Encoding($true)

function Write-Promo([string]$link) {
    if (-not (Test-Path $template)) { Write-Host "mesej_template.txt not found."; return }
    $text = [IO.File]::ReadAllText($template, [Text.Encoding]::UTF8)
    [IO.File]::WriteAllText($output, $text.Replace('{LINK}', $link), $utf8)
}

# Until the tunnel is up, make sure an old link is never copied by mistake.
Write-Promo '(link belum siap - tunggu tunnel start)'

$done = $false
while ($null -ne ($line = [Console]::In.ReadLine())) {
    Write-Host $line
    if (-not $done -and $line -match 'https://[a-z0-9-]+\.trycloudflare\.com') {
        $url = $Matches[0]
        Write-Promo $url
        $done = $true
        Write-Host ''
        Write-Host "  >> mesej_promosi.txt dikemas kini dengan link: $url" -ForegroundColor Green
        Write-Host ''
    }
}
