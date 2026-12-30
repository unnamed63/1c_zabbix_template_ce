#!/bin/bash
#
# Мониторинг 1С Предприятия 8.3 (рабочий сервер)
#
# (c) 2019-2023, Алексей Ю. Федотов
#
# Email: fedotov@kaminsoft.ru
#

if [[ ${1-} == memory && ( ${OSTYPE-} == msys* || ${OSTYPE-} == cygwin ) ]]; then
    dir=${0//\\//}
    if [[ $dir == */* ]]; then dir=${dir%/*}; else dir=.; fi
    helper=$(cygpath -aw "$dir/1c_memory.ps1") || exit 1
    exec powershell.exe -NoProfile -NonInteractive -File "$helper"
fi

WORK_DIR=$(dirname "${0}" | sed -r 's/\\/\//g; s/^(.{1}):/\/\1/')

# Включить опцию extglob если отключена (используется в 1c_common_module.sh)
shopt -q extglob || shopt -s extglob

source "${WORK_DIR}/1c_common_module.sh" 2>/dev/null || { echo "ОШИБКА: Не найден файл 1c_common_module.sh!" ; exit 1; }

# Коды завершения процедуры архивирования файлов технологического журнала
export DUMP_CODE_0=0   # Архивированение файлов ТЖ выполнено успешно
export DUMP_CODE_1=1   # Файл архива ТЖ уже существует
export DUMP_CODE_2=2   # При архивировании файлов ТЖ возникли ошибки
export DUMP_CODE_3=3   # Не удалось выполнить архивирование ТЖ на удаленом сервере

function check_log_dir {
    [[ ! -d "${1}/zabbix/${2}" ]] && error "Неверно задан каталог технологического журнала!"
}

function read_hour {
    local files=( "${LOG_DIR}"/"$1"_*/"${LOG_FILE}.log" )
    [[ -e ${files[0]} ]] || return 0
    LC_ALL=C sed -s '1s/^\xef\xbb\xbf//;s/\r$//' -- "${files[@]}"
}

function get_calls_info {

    MODE=${1}

    [[ -n ${2} ]] && TOP_LIMIT=${2} || TOP_LIMIT=25

    [[ $TOP_LIMIT =~ ^[1-9][0-9]*$ ]] || error "$ERROR_UNKNOWN_PARAM"
    case ${MODE} in
        count) echo "Кол-во | Длит-ть,с | СрДл-ть,мс | Контекст";;
        cpu) echo "Процессор,с (%) | Длит-ть,с | Кол-во | СрДл-ть,мс | Контекст";;
        duration) echo "Длительность,с (%) | Кол-во | СрДл-ть,мс | Процессор | Контекст";;
        lazy) echo "Длит-ть,с | Кол-во | СрДл-ть,мс | Процессор | Контекст";;
        dur_avg) echo "СрДл-ть,с | Длит-ть,с | Кол-во | Процессор | Контекст";;
        memory) echo "Память,МБ | СрДл-ть,мс | СрПр-ор,мс | Кол-во | Контекст";;
        iobytes) echo "Объем IO,МБ | Длит-ть,с | Процессор | Кол-во | Контекст";;
        *) error "${ERROR_UNKNOWN_PARAM}" ;;
    esac

    put_brack_line

    read_hour rphost | awk '/^[0-9]{2}:[0-9]{2}[.][0-9]{6}-[0-9]+,CALL,.*,(Context|Module)=/' | \
	sed -re 's/,Module=(.*),Method=/,Context=ОбщийМодуль.ФоновыйВызов : ОбщийМодуль.\1.Модуль./' | \
        sed -re "s/[0-9]+:[0-9]+.[0-9]+-//; s/,Method=[^,]+//; s/,[a-zA-Z:]+=/,/g" | \
        awk -F, -v mode="${MODE}" '{ if ($4) {count[$4"->"$5]+=1; durations[$4"->"$5]+=$1; \
            cpus[$4"->"$5]+=$9; iobytes[$4"->"$5]+=$7+$8; duration[$4]+=$1; cpu[$4]+=$9; \
            if ( mempeak[$4"->"$5] < $6 ) { mempeak[$4"->"$5]=$6; } } } \
        END { for ( i in count ) { group=substr(i,1,index(i,"->")-1); \
            if ( mode == "count" ) { printf "%6d | %9.2f | %10.2f | %s\n", count[i], \
                durations[i]/1000000, durations[i]/count[i]/1000, i } \
            else if ( mode == "cpu" ) { printf "%8.2f (%4.1f) | %9.2f | %6d | %10.2f | %s\n", \
                cpus[i]/1000000, (cpu[group] ? cpus[i]/cpu[group]*100 : 0), durations[i]/1000000, count[i], durations[i]/count[i]/1000, i }  \
            else if ( mode == "lazy" ) { printf "%f@%9.2f | %6d | %10.2f | %9.2f | %s\n", \
                (cpus[i] ? durations[i]/cpus[i] : 0), durations[i]/1000000, count[i], durations[i]/count[i]/1000, cpus[i]/1000000, i }  \
            else if ( mode == "dur_avg" ) { printf "%9.2f | %9.2f | %6d | %9.2f | %s\n", \
                durations[i]/count[i]/1000000, durations[i]/1000000, count[i], cpus[i]/1000000, i }  \
            else if ( mode == "duration" ) { printf "%11.2f (%4.1f) | %6d | %10.2f | %9.2f | %s\n", \
                durations[i]/1000000, (duration[group] ? durations[i]/duration[group]*100 : 0), count[i], durations[i]/count[i]/1000, cpus[i]/1000000, i } \
            else if ( mode == "memory" ) { printf "%9.2f | %10.2f | %10.2f | %6d | %s\n", \
                mempeak[i]/1024/1024, durations[i]/count[i]/1000, cpus[i]/count[i]/1000, count[i], i } \
            else if ( mode == "iobytes" ) { printf "%11.2f | %9.2f | %9.2f | %6d | %s\n", \
                iobytes[i]/1024/1024, durations[i]/1000000, cpus[i]/1000000, count[i], i } \
            } }' | \
        LC_ALL=C sort -rn | sed -n "1,${TOP_LIMIT}p" | awk -v mode="${MODE}" -F"@" '{ if ( mode == "lazy" ) { print $2 } else { print $0 } }'
}


function get_locks_info {

    STORE_PERIOD=30 # Срок хранения архивов ТЖ, содержащих информацию о проблемах - 30 дней

    WAIT_LIMIT=${1:-20}   # Порог ожидания на блокировке, сек (по умолчанию 20)

    function save_logs {
        if [[ ${1,,} == "${HOSTNAME,,}" || ${1,,} == "${HOSTNAME,,}."* ]]; then
            DUMP_RESULT=$(dump_logs "${LOG_DIR}" "${LOG_FILE}")
        else
            DUMP_RESULT=$(zabbix_get -s "${1}" -k "1c.ws.dump_logs[\"${LOG_DIR}\",\"${LOG_FILE}\"]" 2>/dev/null)
            [[ ! $DUMP_RESULT =~ ^[012]$ || ${DUMP_RESULT} == "${DUMP_CODE_2}" ]] && DUMP_RESULT=${DUMP_CODE_3}
        fi

        [[ ${DUMP_RESULT} -gt 1 ]] && DUMP_TEXT="ОШИБКА: не удалось сохранить файлы технологического журнала!" ||
            DUMP_TEXT="Файлы технологического журнала сохранены (${LOG_DIR%/*}/problem_log/${LOG_DIR##*/}-${LOG_FILE}.tgz)"

        [[ -n ${DUMP_RESULT} ]] && echo "[${1} (${DUMP_RESULT})] ${DUMP_TEXT}" && unset DUMP_RESULT
    }

    local summary
    summary=$(read_hour rphost | LC_ALL=C awk -F, -v lts="${WAIT_LIMIT}" '
        $1 ~ /^[0-9]{2}:[0-9]{2}[.][0-9]{6}-[0-9]+$/ {
            if ($2 == "TDEADLOCK") dl++
            else if ($2 == "TTIMEOUT") to++
            else if ($2 == "TLOCK") {
                locks++
                sub(/^.*-/, "", $1)
                if ($1+0 > lw) lw=$1+0
                sub(/^[^=]*=/, "", $4)
                sub(/^[^=]*=/, "", $6)
                key=$4"->"$6
                if ($1+0 > lws[key]+0) lws[key]=$1+0
            }
        }
        END {
            printf "lock: %d\ntimeout: %d\ndeadlock: %d\nwait: %.3f\n", locks, to, dl, lw/1000000
            if (lw > 0) {
                printf "Ожидания на блокировках (максимум за час, порог %s сек):\n", lts
                n=asorti(lws, sorted, "@val_num_desc")
                for (j=1; j<=n && j<=10; j++)
                    printf "> %s - %.3f сек.\n", sorted[j], lws[sorted[j]]/1000000
            }
        }') || error "Ошибка чтения блокировок"
    printf '%s\n' "$summary"
    readarray -t RESULT <<< "$summary"
    TO_CNT=${RESULT[1]#*: }
    DL_CNT=${RESULT[2]#*: }
    WT_MAX=${RESULT[3]#*: }

    PROBLEM=$(LC_ALL=C awk -v to="${TO_CNT:-0}" -v dl="${DL_CNT:-0}" -v wmax="${WT_MAX:-0}" \
                    -v lts="${WAIT_LIMIT:-0}" \
        'BEGIN { print ( to+0 > 0 || dl+0 > 0 || wmax+0 > lts+0 ) ? 1 : 0 }')

    SRV_LIST=()

    if [[ "${PROBLEM}" == 1 ]]; then

        shift; make_ras_params "${@}"

        check_clusters_cache

        for CURRENT_HOST in $( pop_clusters_list ); do
            CLSTR_LIST=${CURRENT_HOST#*#}
            for CURR_CLSTR in ${CLSTR_LIST//;/ }; do
                SRV_LIST+=( $(timeout -k 1s -s HUP "${RAS_TIMEOUT}" rac server list --cluster="${CURR_CLSTR%%,*}" \
                    ${RAS_USER:+"--cluster-user=$RAS_USER"} ${RAS_PASSWORD:+"--cluster-pwd=$RAS_PASSWORD"} "${CURRENT_HOST%#*}" 2>/dev/null| grep agent-host | sort -u | \
                    sed -r "s/.*: (.*)$/\1/; s/\"//g") )
            done
        done

    fi

    [[ ${#SRV_LIST[@]} -gt 0 ]] || return 0
    export -f dump_logs
    execute_tasks save_logs $(echo "${SRV_LIST[@]}" | perl -pe 's/ /\n/g' | sort -u)

    find "${LOG_DIR%/*}/problem_log/" -mtime +${STORE_PERIOD} -name "*.tgz" -delete 2>/dev/null
}

function get_excps_info {

    for PROCESS in "${PROCESS_NAMES[@]}"; do
        EXCP_COUNT=$(read_hour "$PROCESS" | awk '/^[0-9]{2}:[0-9]{2}[.][0-9]{6}-[0-9]+,EXCP,/ {n++} END {print n+0}') || error "Ошибка чтения EXCP"
        echo "${PROCESS}: $([[ -n ${EXCP_COUNT} ]] && echo "${EXCP_COUNT}" || echo 0)"
    done
}

function get_memory_counts {

    local state_tmp
    RPHOST_PID_HASH="${TMPDIR}/1c_rphost_pid_hash"
    state_tmp=$(mktemp "$RPHOST_PID_HASH.XXXXXXXX") || return 1
    PROC_REGEX="$(echo "${PROCESS_NAMES[*]}" | sed 's/ /|/g')"

    if [[ -z "${IS_WINDOWS}" ]]; then
        PROC_PIDS="$( pgrep -d, "${PROC_REGEX}" )"
        ps -hwwp "${PROC_PIDS:-1}" -o comm,pid,rss,cmd -k pid |
            sed -re 's/^([^ ]+) +([0-9]+) +([0-9]+) +/\1,\2,\3,/'
    else
        # wmic заменён на PowerShell: вывод сразу в формате caption,pid,workingsetsize,commandline
        powershell -NoProfile -Command "Get-CimInstance Win32_Process -Filter \"Name LIKE 'ragent%' OR Name LIKE 'rmngr%' OR Name LIKE 'rphost%'\" | ForEach-Object { \"\$(\$_.Name),\$(\$_.ProcessId),\$(\$_.WorkingSetSize),\$(\$_.CommandLine)\" }" 2>/dev/null
    fi | awk -F, -v state_file="$state_tmp" -v proc_regex="${PROC_REGEX}" -v mem_in_kb="${IS_WINDOWS:-1024}" -v pid_hash="$( cat "${RPHOST_PID_HASH}" 2>/dev/null )" \
        'BEGIN { split(proc_regex, proc_names, "|"); proc_regex="^(" proc_regex ")([.]exe)?,[0-9]+,[0-9]+" }
        $0 ~ proc_regex {
            proc_name=gensub(/[.].+/,"","g",$1)
            if (proc_name=="ragent" && $4 ~ /(\/|-)debug(\s|$)/) debug=1
            proc_pids[proc_name][$2]
            proc[proc_name,"memory"]+=$3
            } END {
                for ( i in proc_names ) {
                    proc_flag=""; pid_list=""; proc_name=proc_names[i]
                    switch (proc_name) {
                        case "ragent":
                            proc_flag=debug+0
                            break
                        case "rphost":
                            if ( length(proc_pids[proc_name]) > 0 ) {
                                n=asorti(proc_pids[proc_name], pids, "@ind_num_asc")
                                for (j=1; j<=n; j++) pid_list=pid_list?pid_list","pids[j]:pids[j]
                            }
                            hash_command="echo "pid_list" | md5sum | sed \"s/ .*//\""
                            (hash_command | getline new_hash) > 0
                            close(hash_command)
                            if ( pid_hash == new_hash ) { proc_flag=0 } else { proc_flag=1 }
                            print new_hash > state_file
                            break
                    }
                    print proc_name":",length(proc_pids[proc_name]),proc[proc_name,"memory"]*mem_in_kb,proc_flag
                }
            }'
    if [[ -s $state_tmp ]]; then
        mv -f -- "$state_tmp" "$RPHOST_PID_HASH" || return 1
    else
        rm -f -- "$state_tmp"
        return 1
    fi

}

# Архивирование файлов ТЖ с именем ${2} из каталога ${1} в problem_log
function dump_logs {
    [[ $1 == */zabbix/locks && $2 =~ ^[0-9]{8}$ ]] || { echo "$DUMP_CODE_2"; return; }

    local target="${1%/*}/problem_log/${1##*/}-${2}.tgz" tmp
    if [[ -f $target ]]; then
        DUMP_RESULT=$DUMP_CODE_1
    elif tmp=$(mktemp "$target.XXXXXXXX"); then
        if (cd -- "$1" && tar czf - ./rphost_*/"$2".log) > "$tmp" 2>/dev/null &&
           mv -f -- "$tmp" "$target"; then
            DUMP_RESULT=$DUMP_CODE_0
        else
            rm -f -- "$tmp"
            DUMP_RESULT=$DUMP_CODE_2
        fi
    else
        DUMP_RESULT=$DUMP_CODE_2
    fi
    echo "${DUMP_RESULT}"

}

function get_physical_memory {
    if [[ -z "${IS_WINDOWS}" ]]; then
        LC_ALL=C free -b | grep -m1 "^Mem:" | awk '{ print $2 }'
    else
        # wmic заменён на PowerShell
        powershell -NoProfile -Command "(Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory"
    fi
}

function get_available_perfomance {

    check_clusters_cache

    execute_tasks get_processes_perfomance $( pop_clusters_list ) | grep -i "${HOSTNAME}" |
        awk -F: '{ apc+=1; aps+=$2 } END { if ( apc > 0) { print aps/apc } else { print "0" } } '

}

case ${1} in
    calls | locks | excps) set -o pipefail; check_log_dir "${2}" "${1}";
        LOG_FILE=$(date --date="last hour" "+%y%m%d%H") || error "$ERROR_UNKNOWN_PARAM"
        export LOG_FILE;
        export LOG_DIR="${2%/}/zabbix/${1}" ;;&
    excps|memory) PROCESS_NAMES=(ragent rmngr rphost) ;;&
    calls) shift 2; get_calls_info "${@}" ;;
    locks) shift 2; get_locks_info "${@}" ;;
    excps) shift 2; get_excps_info "${@}" ;;
    memory) get_memory_counts ;;
    ram) get_physical_memory ;;
    dump_logs) shift; dump_logs "${@}" ;;
    perfomance) shift; make_ras_params "${@}"; get_available_perfomance ;;
    *) error "${ERROR_UNKNOWN_MODE}" ;;
esac
