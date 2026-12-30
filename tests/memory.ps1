$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$helper = Join-Path $root '1c_memory.ps1'
try {
    [void][IO.Directory]::CreateDirectory((Join-Path $root 'MemoryState'))
    $body = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot '..\scripts\1c_memory.ps1')
    if (-not $body.Contains('Get-CimInstance Win32_Process')) { throw 'Unexpected helper' }
    $body = $body.Replace('Get-CimInstance Win32_Process','Get-SyntheticProcess Win32_Process')
    $body = $body.Replace('Global\Zabbix1CMemoryPID', [guid]::NewGuid().ToString())
    Set-Content -LiteralPath $helper -Value $body -Encoding UTF8
    function Get-SyntheticProcess {
        [pscustomobject]@{Name='ragent.exe';WorkingSetSize=50;ProcessId=7;CommandLine='ragent -debug'}
        foreach ($id in $fixtureIds) {
            [pscustomobject]@{Name='rphost.exe';WorkingSetSize=100;ProcessId=$id;CommandLine=''}
        }
    }
    $fixtureIds = @(21,3)
    $out = @(& $helper)
    if ($out -notcontains 'ragent: 1 50 1' -or $out -notcontains 'rphost: 2 200 0') {throw ($out -join ";")}
    $fixtureIds = @(3,21)
    if ((& $helper) -notcontains 'rphost: 2 200 0') {throw 'order'}
    $fixtureIds = @(3,22)
    if ((& $helper) -notcontains 'rphost: 2 200 1') {throw 'changed'}
    if ((& $helper -NoState) -notcontains 'rphost: 2 200 0') {throw 'stateless'}
    'PASS memory'
} finally {
    if (Test-Path -LiteralPath $root) {Remove-Item -LiteralPath $root -Recurse -Force}
}
