$ErrorActionPreference = 'Continue'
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
