#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
root=$(mktemp -d)
trap 'rm -rf -- "$root"' EXIT
export TMPDIR="$root" PATH="$root:$PATH" LC_ALL=C.UTF-8
export ZABBIX_1C_TOPOLOGY_CACHE_DIR="$root/topology"
unset IS_WINDOWS
function powershell.exe { exit 99; }
function powershell { exit 99; }
export -f powershell.exe powershell
mkdir -p "$root"/zabbix/{locks,calls,excps}/rphost_1 "$root/zabbix/problem_log"
# Isolate platform detection and every external 1C or process query.
function find {
    if [[ $1 == /opt/1C/ ]]; then echo "$TMPDIR/rac"; else return 0; fi
}
function uname { echo Linux; }
function hostname { echo demo; }
function pgrep { echo '11 rphost -reghost demo -regport 1541'; }
function ps { printf '%s\n' 'ragent 10 5 ragent -debug' 'rphost 11 42 rphost' 'other 12 99 other'; }
function free { printf '     total used\nMem: 4000 12\n'; }
function date {
    if [[ $* == *%y%m%d%H* ]]; then echo 26123123; else command date "$@"; fi
}
function zabbix_get { echo 1; }
export -f find uname hostname pgrep ps free date zabbix_get
cat > "$root/rac" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$TMPDIR/requests"
case $1 in
    session) [[ ! -e $TMPDIR/session-fail ]] || exit 1
             [[ ! -e $TMPDIR/license-fail || $3 != --licenses ]] || exit 1
             if [[ $3 != --licenses ]]; then
                 printf 'session : s1\nsession-id : 10\ninfobase : def\nuser-name : demo\napp-id : 1CV8\nhibernate : no\nduration-current : 0\ndata-separation : 0\n\n'
             fi ;;
    cluster) [[ ! -e $TMPDIR/cluster-fail ]] || exit 1
             printf 'cluster : abc\nport : 1541\nname : Test Cluster\n\n' ;;
    server) echo 'agent-host : demo' ;;
    infobase) [[ ! -e $TMPDIR/fail ]] || exit 1
              printf 'infobase : def\nname : Demo "Q" \\ Test\n\n' ;;
    manager|process) [[ ! -e $TMPDIR/process-fail ]] || exit 1
                     exit 0 ;;
    *) exit 1 ;;
esac
STUB
chmod +x "$root/rac"
if [[ ${1-} == --baseline ]]; then
    mkdir "$root/original"
    for src in scripts/*.sh; do
        git show "7de4cb55266d5953cabb9bfce7a4f7088fc1388a:$src" > "$root/original/${src##*/}"
    done
    function original { OSTYPE=linux-gnu bash "$root/original/1c_work_server.sh" "$@"; }
    printf '00:01.123456-1000000,TLOCK,1,p=A,x=B,y=C\nText=,TLOCK,1\n' > "$root/zabbix/locks/rphost_1/26123123.log"
    printf '00:01.123456-0,EXCP,1,Descr=foo\nText=,EXCP,1\n' > "$root/zabbix/excps/rphost_1/26123123.log"
    original locks "$root" 20 | grep '^lock:'
    original excps "$root" | grep '^rphost:'
    original ram
    original memory | grep '^rphost:'
    exit 0
fi
function ws { OSTYPE=linux-gnu bash scripts/1c_work_server.sh "$@"; }
function expect {
    if ! grep -Fxq -- "$2" <<< "$1"; then
        printf 'Expected [%s], got [%s]\n' "$2" "$1" >&2
        exit 1
    fi
}
for script in scripts/*.sh; do bash -O extglob -n "$script"; done
log="$root/zabbix/locks/rphost_1/26123123.log"
expect "$(ws locks "$root" 20)" 'lock: 0'
printf '00:01.123456-1000000,TLOCK,1,p=A,x=B,y=C\n00:02.123456-2500000,TLOCK,1,p=A,x=B,y=D\nDescr=,TLOCK,1,TTIMEOUT,2,TDEADLOCK,\n' > "$log"
echo '00:01.000000-99999999,TLOCK,0' > "${log%/*}/27010100.log"
out=$(ws locks "$root" 20)
for line in 'lock: 2' 'wait: 2.500' 'timeout: 0' 'deadlock: 0'; do expect "$out" "$line"; done
[[ ! -e $root/requests ]]
# Threshold comparison is strict.
ws locks "$root" 2.5 >/dev/null
[[ ! -e $root/requests ]]
printf '00:03.000001-3,TTIMEOUT,1\n00:04.000001-4,TDEADLOCK,1\n' >> "$log"
out=$(ws locks "$root" 20)
expect "$out" 'timeout: 1'
expect "$out" 'deadlock: 1'
grep -Fxq 'server list --cluster=abc demo:1545' "$root/requests"
[[ -s $root/zabbix/problem_log/locks-26123123.tgz ]]
expect "$(ws dump_logs "$root/zabbix/locks" 26123123)" 1
expect "$(ws dump_logs "$root/zabbix/locks" invalid)" 2
tar tzf "$root/zabbix/problem_log/locks-26123123.tgz" | grep -Fxq './rphost_1/26123123.log'
printf '\xef\xbb\xbf00:00.000001-0,EXCP,1,Descr=,EXCP,\ncontinued,EXCP,\n' > "${log/locks/excps}"
# Execute the actual configured command, replacing the installation prefix only.
param=$(command grep -F 'UserParameter=1c.ws.excps[*],' configs/userparameter_1c-ws.conf)
cmd=${param#*,}
cmd=${cmd//$'\r'/}
cmd=${cmd#*/scripts/}
[[ $cmd == '1c_work_server.sh excps $1' ]]
read -r entry mode arg <<< "$cmd"
expect "$(bash "scripts/$entry" "$mode" "$root")" 'rphost: 1'
expect "$(ws excps "$root")" 'rmngr: 0'
echo '00:00.000001-1000000,CALL,1,p=Demo,Context=Sample,MemoryPeak=1,InBytes=0,OutBytes=0,CpuTime=0' > "${log/locks/calls}"
for mode in cpu lazy count duration dur_avg memory iobytes; do
    ws calls "$root" "$mode" 5 | grep -q 'Demo->Sample'
done
expect "$(ws ram)" 4000
out=$(ws memory)
expect "$out" 'ragent: 1 5120 1'
expect "$out" 'rphost: 1 43008 1'
expect "$(ws memory)" 'rphost: 1 43008 0'
bash scripts/1c_central_server.sh clusters 1545 | python -c 'import json,sys; assert json.load(sys.stdin)["data"][0]["{#CLSTR_NAME}"]=="Test Cluster"'
bash scripts/1c_central_server.sh infobases 0 1545 2 user "test word" | python -c 'import json,sys; assert json.load(sys.stdin)["data"][0]["{#IB_NAME}"]=="Demo \"Q\" \\ Test"'
expect "$(cat "$root/1c_infobase_cache")" "abc def"
touch "$root/fail"
if bash scripts/1c_central_server.sh infobases 0 1545 2 2>/dev/null; then exit 1; fi
expect "$(cat "$root/1c_infobase_cache")" "abc def"
echo 'demo:1546#other,1541,Demo;' > "$root/1c_clusters_cache_1546"
expect "$(bash scripts/1c_license_server.sh process abc rmngr 1545,1546 2)" 0
grep -Fxq 'manager list --cluster abc demo:1545' "$root/requests"
if bash scripts/1c_license_server.sh clusters 65536 2 2>/dev/null; then exit 1; fi
bash scripts/1c_central_server.sh sessions 1545 2 | grep '^CL#abc:1:'
bash scripts/1c_license_server.sh used 1545 2 | grep '^summary:'
touch "$root/license-fail"
if bash scripts/1c_license_server.sh used 1545 2 >/dev/null 2>&1; then exit 1; fi
touch "$root/session-fail"
if bash scripts/1c_central_server.sh sessions 1545 2 >/dev/null 2>&1; then exit 1; fi
if bash scripts/1c_license_server.sh used 1545 2 >/dev/null 2>&1; then exit 1; fi
touch "$root/process-fail"
if bash scripts/1c_license_server.sh process abc rmngr 1545 2 2>/dev/null; then exit 1; fi
touch "$root/cluster-fail"
command touch -t 202501010000 "$root/1c_clusters_cache_1545"
if ws locks "$root" 20 1545 2 >/dev/null 2>&1; then exit 1; fi
grep -q 'abc,1541,Test Cluster' "$root/1c_clusters_cache_1545"
expect "$(ws dump_logs "$root/zabbix/locks" 26123122)" 2
[[ ! -e $root/zabbix/problem_log/locks-26123122.tgz ]]
if ws calls "$root" count 0 2>/dev/null; then exit 1; fi
# No access to installed license tools or license files.
cat > "$root/ring" <<'STUB'
#!/usr/bin/env bash
case "$2" in
    list) echo '123-456 "789.lic"'
          echo 'additional text' ;;
    validate) [[ $4 == 123-456 ]] ;;
    *) exit 1 ;;
esac
STUB
chmod +x "$root/ring"
function grep {
    if [[ $1 == license-tools ]]; then echo "file: $TMPDIR/mock/tools/bin"; else command grep "$@"; fi
}
function ls { echo "$TMPDIR/ring"; }
export -f grep ls
# Override only the hard-coded configuration file in the disposable fixture.
mkdir "$root/bin"
cp scripts/1c_common_module.sh scripts/1c_license_files.sh "$root/bin/"
sed -i "s|/etc/1C/1CE/ring-commands.cfg|$root/ring-commands.cfg|" "$root/bin/1c_common_module.sh"
touch "$root/ring-commands.cfg"
bash "$root/bin/1c_license_files.sh" list | python -c 'import json,sys; assert json.load(sys.stdin)["data"]==[{"{#PIN}":"123","{#NUMBER}":"456","{#FILE}":"789.lic"}]'
expect "$(bash "$root/bin/1c_license_files.sh" check 123-456)" Ok
if bash "$root/bin/1c_license_files.sh" check unknown >/dev/null 2>&1; then exit 1; fi
echo 'PASS synthetic'
