$ErrorActionPreference = 'Continue'
"=== the real system opener with a URL that has & and a space in it (W10, D1, D12 shape)"
New-Item -Force 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' | Out-Null
Set-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' HideFirstRunExperience 1 -Type DWord
$srv = Start-Process node -ArgumentList '-e', '"require(''http'').createServer((q,r)=>{require(''fs'').appendFileSync(process.env.TEMP+''/hits.txt'',q.method+'' ''+q.url+'' UA=''+q.headers[''user-agent'']+''\n'');r.statusCode=404;r.end(''x'')}).listen(8765,''127.0.0.1'')"' -PassThru -WindowStyle Hidden
Start-Sleep 2
$t = Get-Date
rundll32 'url.dll,FileProtocolHandler' 'http://127.0.0.1:8765/oauth/device?user_code=FAKE-0001&next=a%20b'
foreach ($i in 1..60) { if (Test-Path "$env:TEMP\hits.txt") { break }; Start-Sleep -Milliseconds 500 }
"first hit after $([int]((Get-Date) - $t).TotalSeconds) s:"
Get-Content "$env:TEMP\hits.txt" -ErrorAction SilentlyContinue | Select-Object -First 2
Get-Process msedge -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
$srv | Stop-Process -Force -ErrorAction SilentlyContinue

"=== W3a as titled: the same user in a second logon session reads what the first stored"
$pw = 'Pr0be-' + [guid]::NewGuid().ToString('N').Substring(0, 14) + '!'
$sec = ConvertTo-SecureString $pw -AsPlainText -Force
New-LocalUser -Name gxyprobe -Password $sec -PasswordNeverExpires | Out-Null
Add-LocalGroupMember -Group Users -Member gxyprobe
$cred = [pscredential]::new("$env:COMPUTERNAME\gxyprobe", $sec)
icacls C:\probe /grant 'Users:(OI)(CI)RX' /T /Q | Out-Null
New-Item -ItemType Directory -Force C:\probe-out | Out-Null
icacls C:\probe-out /grant 'Users:(OI)(CI)F' /Q | Out-Null
$node = (Get-Command node).Source
"node at $node"
function AsProbe($tag, $a) {
  try {
    Start-Process $node -ArgumentList $a -Credential $cred -LoadUserProfile -WorkingDirectory C:\probe `
      -RedirectStandardOutput "C:\probe-out\$tag.txt" -RedirectStandardError "C:\probe-out\$tag.err" -Wait
  } catch { "${tag}: Start-Process failed: $_" }
  "${tag}: " + ((Get-Content "C:\probe-out\$tag.txt", "C:\probe-out\$tag.err" -ErrorAction SilentlyContinue) -join ' | ')
}
AsProbe s1 'k.mjs set gxy:probe fake-user tok-1'
AsProbe s2 'k.mjs get gxy:probe fake-user'
AsProbe s3 'k.mjs delete gxy:probe fake-user'
"as the runner's own user: " + (node C:\probe\k.mjs get gxy:probe fake-user)
Remove-LocalUser gxyprobe
