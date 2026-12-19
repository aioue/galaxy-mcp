$ErrorActionPreference = 'Continue'
"=== default terminal"
Get-ItemProperty 'HKCU:\Console\%%Startup' -ErrorAction SilentlyContinue | Format-List Delegation* | Out-String
"Windows Terminal: " + ((Get-AppxPackage Microsoft.WindowsTerminal -ErrorAction SilentlyContinue).Version)
"node: " + (node --version) + "  pwsh: " + $PSVersionTable.PSVersion + "  powershell: " + (powershell -NoProfile -Command '$PSVersionTable.PSVersion.ToString()')

"=== a console forced into conhost: its own window, found and focused?"
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$ws = New-Object -ComObject WScript.Shell
$js = "process.on('SIGINT',()=>{require('fs').writeFileSync(process.env.TEMP+'/sigint2.txt','got SIGINT');process.exit(130)});console.log('waiting');setInterval(()=>{},1000)"
$p = Start-Process conhost.exe -ArgumentList ('node -e "' + $js + '"') -PassThru
Start-Sleep 3; $p.Refresh()
"conhost window handle: $($p.MainWindowHandle)  title: $($p.MainWindowTitle)"
"AppActivate(conhost pid): " + $ws.AppActivate($p.Id)
Start-Sleep 1; [System.Windows.Forms.SendKeys]::SendWait("^c"); Start-Sleep 2
"node in conhost got Ctrl-C from SendKeys: " + (Get-Content "$env:TEMP\sigint2.txt" -ErrorAction SilentlyContinue)
$b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
New-Item -ItemType Directory -Force shots | Out-Null
try { $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height; [System.Drawing.Graphics]::FromImage($bmp).CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size); $bmp.Save("$PWD\shots\conhost.png") } catch { "screenshot failed: $_" }
Get-Process conhost, node -ErrorAction SilentlyContinue | Where-Object { $_.Id -eq $p.Id } | Stop-Process -Force -ErrorAction SilentlyContinue

"=== ConPTY (node-pty): Ctrl-C, a raw prompt, redraws; no window, no focus"
Push-Location C:\probe
node pty.mjs 2>&1
Pop-Location

"=== W3a as titled: the same user in a second logon session reads what the first stored"
$pw = 'Pr0be-' + [guid]::NewGuid().ToString('N').Substring(0, 14) + '!'
net user gxyprobe $pw /add 2>&1 | Out-Null
$cred = [pscredential]::new('gxyprobe', (ConvertTo-SecureString $pw -AsPlainText -Force))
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
net user gxyprobe /delete 2>&1 | Out-Null
