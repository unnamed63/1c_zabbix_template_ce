param([switch]$NoState)
$ErrorActionPreference='Stop'
function Format-MemoryRows($processes,[int]$changed) {
 foreach($name in 'ragent','rmngr','rphost'){
  $rows=@($processes|Where-Object {$_.Name -ieq "$name.exe"})
  [uint64]$bytes=0
  foreach($p in $rows){$bytes += [uint64]$p.WorkingSetSize}
  $count=$rows.Count
  if($name -eq 'ragent'){
   $debug=[int](@($rows|Where-Object {$_.CommandLine -match '(?i)(?:/|-)debug(?:\s|$)'}).Count -gt 0)
   "$($name): $count $bytes $debug"
  }elseif($name -eq 'rphost'){"$($name): $count $bytes $changed"}
  else{"$($name): $count $bytes"}
 }
}
function Get-MemoryProcesses {
 @(Get-CimInstance Win32_Process -Filter "Name='ragent.exe' OR Name='rmngr.exe' OR Name='rphost.exe'" -ErrorAction Stop)
}
function Get-PidSignature($processes){
 (($processes|Where-Object Name -ieq 'rphost.exe'|ForEach-Object {[uint32]$_.ProcessId}|Sort-Object -Unique) -join ',')
}
if($NoState){Format-MemoryRows (Get-MemoryProcesses) 0;return}
$state=Join-Path $PSScriptRoot 'MemoryState\pid-list.txt'
$mutex=[Threading.Mutex]::new($false,'Global\Zabbix1CMemoryPID')
$locked=$false
try {
 try{$locked=$mutex.WaitOne(1500)}catch [Threading.AbandonedMutexException]{$locked=$true}
 if(!$locked){throw 'Memory sample is already running'}
 $processes=Get-MemoryProcesses
 $signature=Get-PidSignature $processes
 $changed=0
 if([IO.File]::Exists($state) -and [IO.File]::ReadAllText($state) -ne $signature){$changed=1}
 $tmp="$state.$PID.tmp"
 [IO.File]::WriteAllText($tmp,$signature,[Text.Encoding]::ASCII)
 if([IO.File]::Exists($state)){[IO.File]::Replace($tmp,$state,"$state.previous")}else{[IO.File]::Move($tmp,$state)}
 Format-MemoryRows $processes $changed
}finally{
 if($locked){$mutex.ReleaseMutex()}
 $mutex.Dispose()
}
