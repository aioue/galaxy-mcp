# The rig's Windows cases with the built gxy on a windows-latest runner: ConPTY (node-pty) for the
# console cases, SendKeys into a real console window, Edge as the default browser, and a second
# logon session. Throwaway probe.
$ErrorActionPreference = 'Continue'
$Repo = $env:GITHUB_WORKSPACE
$Cli = "$Repo\typescript\packages\galaxy-cli"
$Gxy = "$Cli\dist\gxy.js"
$Node = (Get-Command node).Source
$P = "$Repo\.github\probe2"
$TOK_A = 'fake-smoke-token-A-0123456789abcdef'
New-Item -ItemType Directory -Force C:\probe\shots, C:\probe\cfg | Out-Null
Copy-Item "$P\drive.mjs", "$P\wrap.mjs" C:\probe\
$env:NO_COLOR = '1'; $env:GXY_NO_PROGRESS = '1'
Remove-Item Env:GXY_NO_KEYRING -ErrorAction SilentlyContinue

function Check($name, $ok, $obs = '') { if ($ok) { "  CHECK PASS: $name $obs" } else { "  CHECK FAIL: $name $obs" } }
function Fresh { $d = "C:\probe\cfg\" + [guid]::NewGuid().ToString('N').Substring(0, 8); $env:GXY_CONFIG_DIR = $d; $d }
function Shot($name) {
  Add-Type -AssemblyName System.Windows.Forms, System.Drawing
  $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
  $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
  [System.Drawing.Graphics]::FromImage($bmp).CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size)
  $bmp.Save("C:\probe\shots\$name.png")
}
function Drive($spec) {
  $json = $spec | ConvertTo-Json -Compress -Depth 5
  $r = & $Node C:\probe\drive.mjs $json | ConvertFrom-Json
  Write-Host "  exit=$($r.exit) elapsed=$($r.elapsed) frames=$($r.frames -join ',')"
  Write-Host ("  log: " + ($r.log -join ' | '))
  Write-Host ("  screen: " + ($r.plain -replace "`r", '' -replace "`n", ' / '))
  return $r
}
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class GxyCred {
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  struct CREDENTIAL {
    public uint Flags; public uint Type; public string TargetName; public string Comment;
    public System.Runtime.InteropServices.ComTypes.FILETIME LastWritten;
    public uint CredentialBlobSize; public IntPtr CredentialBlob; public uint Persist;
    public uint AttributeCount; public IntPtr Attributes; public string TargetAlias; public string UserName;
  }
  [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  static extern bool CredReadW(string target, uint type, uint flags, out IntPtr credential);
  [DllImport("advapi32.dll")]
  static extern void CredFree(IntPtr credential);
  public static string Read(string target) {
    IntPtr p;
    if (!CredReadW(target, 1, 0, out p)) return null;
    try {
      CREDENTIAL c = (CREDENTIAL)Marshal.PtrToStructure(p, typeof(CREDENTIAL));
      return Marshal.PtrToStringUni(c.CredentialBlob, (int)c.CredentialBlobSize / 2) + " (persist=" + c.Persist + ")";
    } finally { CredFree(p); }
  }
}
'@
function Cred($user) { [GxyCred]::Read("$user.gxy:$Url") }

# ---- the fake Galaxy ---------------------------------------------------------------------------
$fake = Start-Process $Node -ArgumentList @("`"$P\fake-galaxy-server.mjs`"", '--interval', '1', '--approve-on-visit', '--approve-delay', '2', "`"$Cli\test\support\fake-galaxy.ts`"", "${TOK_A}:fake-user") `
  -RedirectStandardOutput C:\probe\fake.json -RedirectStandardError C:\probe\fake.err -WindowStyle Hidden -PassThru
for ($i = 0; $i -lt 50 -and -not (Get-Content C:\probe\fake.json -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Milliseconds 200 }
$f = Get-Content C:\probe\fake.json | ConvertFrom-Json
$Url = $f.baseUrl; $Ctl = $f.ctlUrl
"fake Galaxy at $Url; node $(& $Node --version); conhost default terminal: $((Get-ItemProperty 'HKCU:\Console\%%Startup' -ErrorAction SilentlyContinue).DelegationTerminal)"
function Visits($since) { (Invoke-RestMethod "$Ctl/requests?since=$since") | Where-Object { $_.path -eq '/oauth/device' -and $_.method -eq 'GET' } | ForEach-Object { $_.userAgent } }
function NReq { @(Invoke-RestMethod "$Ctl/requests").Count }
function ExpireAll { foreach ($c in @((Invoke-RestMethod "$Ctl/pending").pending)) { Invoke-RestMethod -Method Post "$Ctl/expire?code=$c" | Out-Null } }

"=================== W1 (pipe, Credential Manager)"
$cfg = Fresh
$o = $TOK_A | & $Node $Gxy auth login --host $Url --with-token 2>&1
Check 'login exit 0' ($LASTEXITCODE -eq 0)
Check 'Credential Manager has it' ((Cred 'fake-user') -like "$TOK_A*") (Cred 'fake-user')

"=================== W3a: the same user in a NEW logon session reads it (S4U scheduled task)"
$cmd = "@echo off`r`nset GXY_CONFIG_DIR=$cfg`r`nset NO_COLOR=1`r`nwhoami /logonid > C:\probe\s4u.txt`r`n`"$Node`" `"$Gxy`" auth token >> C:\probe\s4u.txt 2>&1`r`necho exit=%ERRORLEVEL% >> C:\probe\s4u.txt`r`n"
Set-Content C:\probe\s4u.cmd $cmd -Encoding ascii
"this session's logon id: $(whoami /logonid)"
$pr = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType S4U -RunLevel Highest
Register-ScheduledTask -TaskName gxyprobe-s4u -Action (New-ScheduledTaskAction -Execute cmd.exe -Argument '/c C:\probe\s4u.cmd') -Principal $pr -Force | Out-Null
Start-ScheduledTask gxyprobe-s4u
for ($i = 0; $i -lt 180 -and -not (Select-String -Path C:\probe\s4u.txt -Pattern 'exit=' -Quiet -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Milliseconds 500 }
'  S4U task (same user, new non-interactive logon session): ' + ((Get-Content C:\probe\s4u.txt -ErrorAction SilentlyContinue) -join ' / ')

"=================== W3a: a second user, two separate interactive logon sessions (Start-Process -Credential)"
$pw = 'Gxy-probe-' + [guid]::NewGuid().ToString('N').Substring(0, 12) + '!A1'
$sec = ConvertTo-SecureString $pw -AsPlainText -Force
New-LocalUser -Name gxyprobe -Password $sec -PasswordNeverExpires | Out-Null
Add-LocalGroupMember -Group Users -Member gxyprobe -ErrorAction SilentlyContinue
$cred = New-Object System.Management.Automation.PSCredential ("$env:COMPUTERNAME\gxyprobe", $sec)
New-Item -ItemType Directory -Force C:\probe\w3a | Out-Null
icacls C:\probe /grant 'Everyone:(OI)(CI)F' /Q | Out-Null
$t = Get-Date
icacls $Repo /grant 'Everyone:(OI)(CI)RX' /Q | Out-Null
"  (granted read on the checkout in $([int]((Get-Date) - $t).TotalSeconds) s)"
Set-Content C:\probe\w3a\tok.txt $TOK_A -Encoding ascii -NoNewline
foreach ($step in @('login', 'token')) {
  $gx = if ($step -eq 'login') { "auth login --host $Url --with-token < C:\probe\w3a\tok.txt" } else { 'auth token' }
  $c = "@echo off`r`nset GXY_CONFIG_DIR=%LOCALAPPDATA%\gxy-probe`r`nset NO_COLOR=1`r`nwhoami > C:\probe\w3a\$step.txt`r`nwhoami /logonid >> C:\probe\w3a\$step.txt`r`n`"$Node`" `"$Gxy`" $gx >> C:\probe\w3a\$step.txt 2>&1`r`necho exit=%ERRORLEVEL% >> C:\probe\w3a\$step.txt`r`n"
  Set-Content "C:\probe\w3a\$step.cmd" $c -Encoding ascii
  $tn = "gxyprobe-$step"
  Register-ScheduledTask -TaskName $tn -Action (New-ScheduledTaskAction -Execute cmd.exe -Argument "/c C:\probe\w3a\$step.cmd") -User "$env:COMPUTERNAME\gxyprobe" -Password $pw -RunLevel Limited -Force | Out-Null
  Start-ScheduledTask $tn
  for ($i = 0; $i -lt 120 -and -not (Select-String -Path "C:\probe\w3a\$step.txt" -Pattern 'exit=' -Quiet -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Milliseconds 500 }
  "  task state: " + (Get-ScheduledTask $tn).State + "; last result: " + (Get-ScheduledTaskInfo $tn).LastTaskResult
  "  $step : " + ((Get-Content "C:\probe\w3a\$step.txt" -ErrorAction SilentlyContinue) -join ' / ')
}

"=================== W5a: Ctrl-C (a 0x03 on the pseudo console) at the raw --with-token prompt"
$cfg = Fresh
$r = Drive @{ cmd = $Node; args = @($Gxy, 'auth', 'login', '--host', $Url, '--with-token'); steps = @(@{ wait = 'Paste your Galaxy API key' }, @{ sleep = 300 }, @{ send = 'fake-part' }, @{ sleep = 300 }, @{ send = "`u{3}" }); timeout = 30 }
Check 'exit 130' ($r.exit -eq 130)
Check 'no hosts.yml' (-not (Test-Path "$cfg\hosts.yml"))

"=================== W8: a key typed at the prompt with a backspace: no echo, stored as meant; and 2>file gives 64"
Invoke-RestMethod -Method Post "$Ctl/quit" -ErrorAction SilentlyContinue | Out-Null
& $Node $Gxy auth logout --host $Url 2>&1 | Out-Null
$fake = Start-Process $Node -ArgumentList @("`"$P\fake-galaxy-server.mjs`"", '--interval', '1', '--approve-on-visit', '--approve-delay', '2', "`"$Cli\test\support\fake-galaxy.ts`"", "${TOK_A}:fake-user") `
  -RedirectStandardOutput C:\probe\fake2.json -RedirectStandardError C:\probe\fake2.err -WindowStyle Hidden -PassThru
for ($i = 0; $i -lt 50 -and -not (Get-Content C:\probe\fake2.json -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Milliseconds 200 }
$f = Get-Content C:\probe\fake2.json | ConvertFrom-Json
$Url = $f.baseUrl; $Ctl = $f.ctlUrl
$cfg = Fresh
$r = Drive @{ cmd = $Node; args = @($Gxy, 'auth', 'login', '--host', $Url, '--with-token'); steps = @(@{ wait = 'Paste your Galaxy API key' }, @{ sleep = 300 }, @{ send = 'fake-smoke-token-A-0123456789abX' }, @{ send = "`u{7f}" }, @{ send = "cdef`r" }); timeout = 30 }
Check 'exit 0' ($r.exit -eq 0)
Check 'never echoed' (-not ($r.plain -match 'fake-smoke'))
Check 'stored as meant' ((Cred 'fake-user') -like "$TOK_A*") (Cred 'fake-user')
$cfg = Fresh
$r = Drive @{ cmd = 'cmd.exe'; args = @('/c', $Node, $Gxy, 'auth', 'login', '--host', $Url, '--with-token', '2>C:\probe\w8.err'); steps = @(@{ sleep = 3000 }); timeout = 20 }
Check '2>file: exit 64' ($r.exit -eq 64) ("stderr file: " + (Get-Content C:\probe\w8.err -Raw))

"=================== W5b / D10: Ctrl-C (0x03 on the pseudo console) during the device wait"
$cfg = Fresh
$r = Drive @{ cmd = $Node; args = @($Gxy, 'auth', 'login', '--host', $Url, '--no-browser'); env = @{ GXY_NO_KEYRING = '1' }; steps = @(@{ wait = 'Waiting for approval' }, @{ sleep = 500 }, @{ send = "`u{3}" }); timeout = 30 }
Check 'exit 130' ($r.exit -eq 130)
Check 'says Cancelled.' ($r.plain -match 'Cancelled\.')

ExpireAll
"=================== GO4: the approval countdown on a pseudo console is redrawn in place (CI and GXY_NO_PROGRESS unset)"
$cfg = Fresh
$r = Drive @{ cmd = $Node; args = @($Gxy, 'auth', 'login', '--host', $Url, '--no-browser'); env = @{ GXY_NO_KEYRING = '1' }; unsetEnv = @('CI', 'GXY_NO_PROGRESS'); steps = @(@{ wait = 'Waiting for approval' }, @{ sleep = 5500 }, @{ post = "$Ctl/approve" }); timeout = 40 }
Check 'exit 0' ($r.exit -eq 0)
Check '3+ distinct frames' ($r.frames.Count -ge 3) ($r.frames -join ',')
"  raw start: $($r.raw)"

"=================== D1 / W10: Enter opens the default browser (Edge), which visits the approval page"
New-Item -Force 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' | Out-Null
Set-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' HideFirstRunExperience 1 -Type DWord
"  https handler: " + (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\Shell\Associations\UrlAssociations\http\UserChoice' -ErrorAction SilentlyContinue).ProgId
foreach ($v in @('D1', 'D12')) {
  ExpireAll
  $cfg = Fresh
  $n0 = NReq
  $e = @{ GXY_NO_KEYRING = '1' }
  if ($v -eq 'D12') { $e.BROWSER = 'cmd /c exit 1' }
  $r = Drive @{ cmd = $Node; args = @($Gxy, 'auth', 'login', '--host', $Url); env = $e; unsetEnv = @(if ($v -eq 'D1') { 'BROWSER' }); steps = @(@{ wait = 'Press Enter to open' }, @{ sleep = 500 }, @{ send = "`r" }); timeout = 60 }
  Shot "$v-edge"
  $hits = Visits $n0
  "  $v visits to /oauth/device: $($hits -join ' | ')"
  Check "$v exit 0" ($r.exit -eq 0)
  Check "$v Edge visited the approval page" ([bool]($hits -match 'Edg/'))
  Check "$v no 'Could not open a browser'" (-not ($r.plain -match 'Could not open a browser'))
  Get-Process msedge -ErrorAction SilentlyContinue | Stop-Process -Force
}

"=================== W5e / D10 by real keypress: SendKeys ^c into a console window of its own"
Add-Type -AssemblyName System.Windows.Forms
foreach ($v in @('W5e', 'D10key')) {
  $cfg = Fresh
  Remove-Item "C:\probe\$v.rc" -ErrorAction SilentlyContinue
  $a = if ($v -eq 'W5e') { @('auth', 'login', '--host', $Url, '--with-token') } else { @('auth', 'login', '--host', $Url, '--no-browser') }
  if ($v -eq 'D10key') { $env:GXY_NO_KEYRING = '1' }
  $w = Start-Process $Node -ArgumentList (@('C:\probe\wrap.mjs', "C:\probe\$v.rc", "`"$Gxy`"") + $a) -PassThru
  Start-Sleep 5
  Shot "$v-before"
  if ($v -eq 'W5e') { [System.Windows.Forms.SendKeys]::SendWait('fake-part'); Start-Sleep -Milliseconds 300 }
  [System.Windows.Forms.SendKeys]::SendWait('^c')
  for ($i = 0; $i -lt 20 -and -not (Test-Path "C:\probe\$v.rc"); $i++) { Start-Sleep -Milliseconds 250 }
  Shot "$v-after"
  $rc = Get-Content "C:\probe\$v.rc" -ErrorAction SilentlyContinue
  Check "$v exit 130 from a real keypress" ($rc -match 'exit=130') $rc
  Remove-Item Env:GXY_NO_KEYRING -ErrorAction SilentlyContinue
  Stop-Process -Id $w.Id -ErrorAction SilentlyContinue
}
