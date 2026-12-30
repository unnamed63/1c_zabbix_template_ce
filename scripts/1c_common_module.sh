#!/bin/bash
#
# Мониторинг 1С Предприятия 8.3 (общие переменные и функции)
#
# (c) 2019-2023, Алексей Ю. Федотов
#
# Email: fedotov@kaminsoft.ru
#

# Вывести сообщение об ошибке переданное в аргументе и выйти с кодом 1
function error {
    echo "ОШИБКА: ${1}" >&2 ; exit 1
}

# Системный пользователь для запуска сервера 1С Предприятия
export USR1CV8="usr1cv8"

# Тип операционной системы GNU/Linux или MS Windows
[[ "$(uname -s)" != "Linux" ]] && { IS_WINDOWS=1; export IS_WINDOWS; }

# Имя сервера, используемое в кластере 1С Предприятия
[[ -z ${IS_WINDOWS} ]] && HOSTNAME=$(hostname -s) || HOSTNAME=$(hostname)
export HOSTNAME

# Добавление пути к бинарным файлам 1С Предприятия в переменную PATH
RAC_PATH="$( find /opt/1C/ /opt/1cv8/ /c/Program\ Files*/1cv8/ -regextype awk -regex ".*/rac([.]exe)?" -name "rac*" -print -quit  2>/dev/null )"

if [[ -n ${RAC_PATH} ]]; then
    export PATH="${PATH}:${RAC_PATH%/*}"
else
    error "Не найдена платформа 1С Предприятия!"
fi

# Проверить инициализацию переменной TMPDIR
[[ -z ${TMPDIR} ]] && export TMPDIR="/tmp"

# Файл списка кластеров
umask 077
export CLSTR_CACHE="${TMPDIR}/1c_clusters_cache"

# Параметры взаимодействия с сервисом RAS
RAS_PORTS="1545"
RAS_TIMEOUT="1.5"
RAS_USER=""
RAS_PASSWORD=""

# Максимальное число параллельных потоков (половина от числа ядер ЦПУ)
MAX_THREADS=$(( $(nproc) / 2 ))
(( MAX_THREADS > 0 )) || MAX_THREADS=1

# Общие для всех скриптов тексты ошибок
export ERROR_UNKNOWN_MODE="Неизвестный режим работы скрипта!"
export ERROR_UNKNOWN_PARAM="Неизвестный параметр для данного режима работы скрипта!"

# Файл списка информационных баз
export IB_CACHE=${TMPDIR}/1c_infobase_cache

# Вывести разделительную строку длинной ${1} из символов ${2}
# По-умолчанию раделительная строка - это 80 символов "-"
function put_brack_line {
    [[ -n ${1} ]] && LIMIT=${1} || LIMIT=80
    [[ -n ${2} ]] && CHAR=${2} || CHAR="-"

    printf "%*s\n" "${LIMIT}" "${CHAR}" | sed "s/ /${CHAR}/g"
}

# Выполнить серию команд ${1} с параметром, являющимся элементом массива ${@}, следующим за ${1}
function execute_tasks {
    [[ ${#@} -le 1 ]] && return 0 # Если список задач пуст, то выходим
    TASK_CMD=${1}
    shift
    export -f "${TASK_CMD?}"
    # The callers below already run in a pipeline. Avoid xargs and bash for one token.
    if [[ $# -eq 1 && $1 != *[[:space:]]* && ( $TASK_CMD == get_clusters_sessions || $TASK_CMD == get_processes_perfomance ) ]]; then
        "$TASK_CMD" "$1"
        return $?
    fi
    printf '%s\0' "$@" | xargs -0 -P"${MAX_THREADS}" -n1 bash -c ' "$0" "$1" ' "$TASK_CMD"
}

# Проверить наличие ring license и вернуть путь до ring
function check_ring_license {
    [[ -z ${IS_WINDOWS} ]] && RING_CONF="/etc/1C/1CE/ring-commands.cfg" ||
         RING_CONF="/C/ProgramData/1C/1CE/ring-commands.cfg"
    [[ ! -f ${RING_CONF} ]] &&  error "Не установлена утилита ring!"
    LIC_TOOL=$(grep license-tools "${RING_CONF}" | sed -r 's/.+file: //; s/\\/\//g; s/^(.{1}):/\/\1/')

    [[ -z ${LIC_TOOL} ]] && error "Не установлена утилита license-tools!"

    ls "${LIC_TOOL%\/*\/*}"/*ring*/ring*
}

# Установить параметры взаимодействия с сервисом RAS
#  Метод устанавливает значения, указанные в параметрах:
#  * ${1} - номер порта RAS
#  * ${2} - максимальное время ожидания ответа RAS
#  * ${3} - пользователь администратор кластрера
#  * ${4} - пароль пользователя администратора кластера
function make_ras_params {

    [[ -n ${1} ]] && RAS_PORTS=${1}

    [[ -n ${2} ]] && RAS_TIMEOUT=${2}

    RAS_USER=$3
    RAS_PASSWORD=$4

    [[ $RAS_PORTS =~ ^[0-9]{1,5}(,[0-9]{1,5})*$ ]] || error "$ERROR_UNKNOWN_PARAM"
    local port
    for port in ${RAS_PORTS//,/ }; do
        (( 10#$port >= 1 && 10#$port <= 65535 )) || error "$ERROR_UNKNOWN_PARAM"
    done
    [[ $RAS_TIMEOUT =~ ^[0-9]+([.][0-9]+)?$ && $RAS_TIMEOUT =~ [1-9] ]] || error "$ERROR_UNKNOWN_PARAM"
    export RAS_PORTS RAS_TIMEOUT RAS_USER RAS_PASSWORD

}

# Сохранить список UUID кластеров во временный файл
function push_clusters_uuid {
    CURR_CLSTR=$( set -o pipefail; timeout -k 1s -s HUP "${RAS_TIMEOUT}" rac cluster list "${1%%:*}:${RAS_PORT}" 2>/dev/null |
        awk -v FS=' +: +' '/^($|cluster|name|port)/ { if ($1){ sub(/^[^:]*: +/,""); print $0 } else {print "==="} }' |
        awk -v FS='\n' -v RS='={3}\n' -v OFS=',' -v ORS=';' '$1=$1' ) || return 1

    [[ -n ${CURR_CLSTR} ]] || return 1
    printf '%s\n' "${1%%:*}:${RAS_PORT}#${CURR_CLSTR}" | sed 's/,;/;/g'
}

# Сохранить список кластеров во временный файл
function push_clusters_list {

    local tmp
    tmp=$(mktemp "${CACHE_FILENAME}.XXXXXXXX") || return 1
    if (set -o pipefail
        execute_tasks push_clusters_uuid "$@" |
            if [[ -z ${IS_WINDOWS} ]]; then cat; else iconv -f CP866 -t UTF-8; fi >| "$tmp"
    ) && [[ -s $tmp ]] && mv -f -- "$tmp" "$CACHE_FILENAME"; then
        return 0
    fi
    rm -f -- "$tmp"
    error "Не удалось обновить кэш кластеров RAS"
}

# Вывести список кластеров из временных файлов:
#  - если в первом параметре указано self, то выводится только список кластеров текущего сервера
function pop_clusters_list {

    local port
    local -a files=()
    for port in ${RAS_PORTS//,/ }; do
        [[ -s ${CLSTR_CACHE}_$port ]] || error "Нет кэша кластеров RAS $port"
        files+=("${CLSTR_CACHE}_$port")
    done
    if [[ ${1-} == self ]]; then
        awk -F: -v host="$HOSTNAME" 'tolower($1)==tolower(host) || index(tolower($1),tolower(host)".")==1' "${files[@]}"
    else
        cat -- "${files[@]}"
    fi | sed 's/ /<sp>/g; s/"//g'
}

# Вывести список кластеров в формате json:
#  - если в первом параметре указано self, то выводится только список кластеров текущего сервера
function get_clusters_list {

    local clusters
    clusters=$(pop_clusters_list "$1") || return 1
    printf '%s' "$clusters" | awk -F, -v RS=";\n?" -v ORS="" 'BEGIN {print "{\"data\":[" }
        { sub("^[^#]*#",""); for (i=4;i<=NF;i++) $3=$3","$i; gsub(/\\/, "\\\\\\\\", $3); print (NR!=1?",":"")"{\"{#CLSTR_UUID}\":\""$1"\",\"{#CLSTR_NAME}\":\""$3"\"}" }
        END {ORS="\n"; print "]}" }' | sed 's/<sp>/ /g'

}

# Select native queries only when the isolated configuration is explicitly installed.
function use_native_1c_wmi {
    [[ -n ${ZABBIX_1C_WMI_CONFIG-} || -e "$WORK_DIR/native-1c-wmi.conf" ]]
}

function native_1c_wmi {
    local exe="${ZABBIX_1C_AGENT2_EXE:-C:/Program Files/Zabbix Agent 2/zabbix_agent2.exe}"
    local config="${ZABBIX_1C_WMI_CONFIG:-$WORK_DIR/native-1c-wmi.conf}"
    [[ -x $exe && -f $config && -r $config ]] || return 1
    config=$(cygpath -am "$config") || return 1
    local filter
    case "$1" in
        managers) filter="Name LIKE 'rphost%'" ;;
        directories) filter="Name='ragent.exe'" ;;
        *) return 2 ;;
    esac
    # Keep command lines inside the pipe. Return only normalized manager endpoints or data directories.
    (
        set -o pipefail
        MSYS2_ARG_CONV_EXCL='*' "$exe" -c "$config" -t "wmi.getall[root\cimv2,\"SELECT Name,CommandLine FROM Win32_Process WHERE $filter\"]" 2>/dev/null |
        /usr/bin/perl -MJSON::PP -e '
            use strict;
            use warnings;
            my $mode = shift;
            local $/;
            my $raw = <STDIN>;
            die "WMI result unavailable\n" unless defined($raw) && $raw =~ /\[s\|(\[.*\])\]\s*\z/s;
            my $rows = eval { decode_json($1) };
            die "Invalid WMI response\n" unless ref($rows) eq "ARRAY" && @$rows;
            my (%hosts, %dirs);
            for my $row (@$rows) {
                my $cmd = $row->{CommandLine};
                die "Missing process arguments\n" unless defined($cmd) && length($cmd);
                if ($mode eq "managers") {
                    my ($host) = $cmd =~ /(?:^|\s)-reghost\s+"?([a-z0-9._-]+)"?(?=\s|$)/i;
                    my ($port) = $cmd =~ /(?:^|\s)-regport\s+"?([0-9]{1,5})"?(?=\s|$)/i;
                    die "Invalid 1C manager endpoint\n" unless defined($host) && defined($port) && $port>0 && $port<=65535;
                    $hosts{$host}{$port}=1;
                } else {
                    my ($quoted,$bare) = $cmd =~ /(?:^|\s)-d\s+(?:"([^"]+)"|([^"\s]+))/i;
                    my $dir = defined($quoted) ? $quoted : $bare;
                    die "Invalid 1C data directory\n" unless defined($dir) && $dir =~ m{^[a-z]:[\\/]}i && $dir !~ /[\x00-\x1f]/;
                    $dir =~ s{\\}{/}g;
                    $dir =~ s{^([a-z]):}{/$1}i;
                    $dir =~ s{/+$}{};
                    die "Empty data directory\n" if length($dir)<3;
                    $dirs{$dir}=1;
                }
            }
            binmode STDOUT, ":encoding(UTF-8)";
            for my $host (sort keys %hosts) {print "$host:",join("|",sort keys %{$hosts{$host}}),"\n";}
            for my $dir (sort keys %dirs) {print "$dir\n";}
        ' "$1"
    )
}

# Проверить актуальность файла списка кластеров
function check_clusters_cache {

    # Получим список менеджеров кластеров, в которых участвует данный сервер, следующего вида:
    #   <имя_сервера>:<номер_порта_0>[|<номер_порта_1>[|..<номер_порта_N>]]
    local manager_cache="${ZABBIX_1C_TOPOLOGY_CACHE_DIR:-${WORK_DIR}/ClusterTopology}/managers.txt"
    local now cached_time cache_ok=0 line tmp snapshot port
    local -a cached_managers=()
    # Coalesce adjacent Windows checks; lost/missing cluster caches force a live query.
    if [[ -n ${IS_WINDOWS} && ${1-} != lost && -r "$manager_cache" ]]; then
        printf -v now '%(%s)T' -1
        mapfile -t cached_managers < "$manager_cache"
        cached_time=${cached_managers[0]-}
        if [[ $cached_time =~ ^[0-9]{1,10}$ && ${#cached_managers[@]} -gt 1 ]] &&
           (( now >= 10#$cached_time && now - 10#$cached_time < 60 )); then
            cache_ok=1
            for line in "${cached_managers[@]:1}"; do
                [[ $line =~ ^[a-zA-Z0-9._-]+:[0-9]+(\|[0-9]+)*$ ]] || cache_ok=0
            done
            for port in ${RAS_PORTS//,/ }; do
                [[ -s "${CLSTR_CACHE}_${port}" ]] || cache_ok=0
            done
        fi
    fi
    if (( cache_ok )); then
        RMNGR_LIST=("${cached_managers[@]:1}")
    elif [[ -n ${IS_WINDOWS} ]]; then
        if use_native_1c_wmi; then
            snapshot=$(native_1c_wmi managers) || error "Failed to query rphost via Zabbix Agent 2"
        else
            snapshot=$(set -o pipefail; powershell.exe -NoProfile -NonInteractive -Command "Get-CimInstance Win32_Process -Filter \"Name LIKE 'rphost%'\" -ErrorAction Stop | Select-Object -ExpandProperty CommandLine" |
                grep rphost |
                sed -r 's/.*-regport ([^ ]+).*/\0|\1/; s/.*-reghost ([^ ]+).*\|/\1:/' | sort -u |
                awk -F: '{ if ( clstr_list[$1]== "" ) { clstr_list[$1]=$2 }
                    else { clstr_list[$1]=clstr_list[$1]"|"$2 } }
                    END { for ( i in clstr_list ) { print i":"clstr_list[i]} }') || error "Failed to query rphost cluster managers"
        fi
        [[ -n $snapshot ]] || error "Empty rphost cluster manager list"
        mapfile -t RMNGR_LIST <<< "$snapshot"
        cache_ok=1
        for line in "${RMNGR_LIST[@]}"; do
            [[ $line =~ ^[a-zA-Z0-9._-]+:[0-9]+(\|[0-9]+)*$ ]] || cache_ok=0
        done
        if (( cache_ok )) && [[ -d ${manager_cache%/*} ]]; then
            printf -v now '%(%s)T' -1
            tmp="$manager_cache.$BASHPID.$RANDOM.tmp"
            if ! { printf '%s\n' "$now" "${RMNGR_LIST[@]}" >| "$tmp" && mv -f -- "$tmp" "$manager_cache"; }; then
                rm -f -- "$tmp"
            fi
        fi
    else
        readarray -t RMNGR_LIST < <( pgrep -ax rphost |
        sed -r 's/.*-regport ([^ ]+).*/\0|\1/; s/.*-reghost ([^ ]+).*\|/\1:/' | sort -u |
        awk -F: '{ if ( clstr_list[$1]== "" ) { clstr_list[$1]=$2 } \
            else { clstr_list[$1]=clstr_list[$1]"|"$2 } } \
            END { for ( i in clstr_list ) { print i":"clstr_list[i]} }' )
    fi

    # Сравниваем имена менеджеров и возраст файла отдельно для каждого порта.
    [[ ${#RMNGR_LIST[@]} -gt 0 ]] || error "Нет менеджеров кластера"
    local managers expected
    expected=$(printf '%s\n' "${RMNGR_LIST[@]%%:*}" | LC_ALL=C sort)
    for RAS_PORT in ${RAS_PORTS//,/ }; do
        CACHE_FILENAME="${CLSTR_CACHE}_${RAS_PORT}"
        export RAS_PORT CACHE_FILENAME
        if [[ -s $CACHE_FILENAME && ${1-} != lost &&
              $(date -r "$CACHE_FILENAME" "+%s") -ge $(date -d "last hour" "+%s") ]]; then
            managers=$(cut -d: -f1 "$CACHE_FILENAME" | LC_ALL=C sort)
            if [[ $managers == "$expected" ]]; then
                continue
            fi
        fi
        push_clusters_list "${RMNGR_LIST[@]}" || error "Не удалось обновить кэш RAS"
    done
}

# Доступная производительность процессов рабочих серверов
# Выводит список:
#   <имя_хоста>:<средняя_производительность>
function get_processes_perfomance {

    CLSTR_LIST=${1#*#}

    for CURR_CLSTR in ${CLSTR_LIST//;/ }; do
        timeout -k 1s -s HUP "${RAS_TIMEOUT}" rac process list "--cluster=${CURR_CLSTR%%,*}" \
            ${RAS_USER:+"--cluster-user=$RAS_USER"} ${RAS_PASSWORD:+"--cluster-pwd=$RAS_PASSWORD"} "${1%#*}" 2>/dev/null | \
            awk '/^(host|available-perfomance|$)/' | perl -pe "s/.*: ([^.]+).*\n/\1:/" | \
            awk -F: '{ apc[$1]+=1; aps[$1]+=$2 } END { for (i in apc) { print i":"aps[i]/apc[i] } }'
    done

}

# Получить каталоги серверов 1С
function get_server_directory {
    if [ -z "${IS_WINDOWS}" ]; then
        pgrep -a ragent | sed -r 's/.*-d ([^ ]+).*/\1/'
    elif use_native_1c_wmi; then
        native_1c_wmi directories
        return $?
    else
        powershell -NoProfile -Command "Get-CimInstance Win32_Process -Filter \"Name='ragent.exe'\" | Select-Object -ExpandProperty CommandLine" | \
            grep ragent | sed -re 's/.*-d "([^"]+).*/\1/; s/^/\//; s/\\/\//g; s/://'
    fi | sed -re 's/(.*)[/]$/\1/' | sort -u | grep -v "^$"
    #TODO: Возможно имеет смысл задавать значение SRV1CV8_DATA в случае если его не удалось определить из строки запуска
    # т.е. в списке значений будет пресутствовать пустая строка
    # - для Linux, пустую строку можно заменить значением полученным в результате работы похжей команды
    #   $(awk -v uid="^$(awk '/Uid/ {print $2}' /proc/"$(pgrep ragent)"/status 2>/dev/null)$" -F: \
    #     '$3 ~ uid {print $6}' /etc/passwd)/.1cv8/1C/1cv8"
    #   ВАЖНО: однако следует учитывать имено pid процесса ragent-а у которого не указан каталог сервера!
    # - для Windows, остуствие указанного каталога сервера возможно толькопри ручном запуске ragent
}

# Cписок информационных баз в виде json + файл кэша (идентификаторы: кластер, информационная база)
# Список кластеров берется из файла кэша кластеров 1c_clusters_cache
#  - если в первом параметре указано self, то выводится только список информационных баз текущего сервера
function get_infobases_list {

    local servers tmp
    servers=$(pop_clusters_list "$1") || return 1
    tmp=$(mktemp "${IB_CACHE}.XXXXXXXX") || return 1

    local -a SERVERS_LIST=()
    if [[ -n $servers ]]; then
        readarray -t SERVERS_LIST <<< "$servers"
    fi
    BASE_INFO='{"data":[ '
    local MAX_THREADS=1
    if ! BASE_INFO+="$(export IB_CACHE="$tmp"; execute_tasks get_clusters_infobases "${SERVERS_LIST[@]}")" ||
       ! mv -f -- "$tmp" "$IB_CACHE"; then
        rm -f -- "$tmp"
        error "Ошибка обнаружения информационных баз"
    fi
    printf '%s\n' "${BASE_INFO%, } ]}" | sed 's/<sp>/ /g'
}

# Список информационных баз кластеров, указанного в ${1} сервера 1С, в формате json
# В параметр ${1} передается строка вида:
#   [<имя_сервера>:]<идентификатор_кластера>,<порт_rmngr>,<имя_кластера>;[<идентификатор_кластера>,<порт_rmngr>,<имя_кластера>;[...]]
# где
#  <имя_сервера> - необязательный параметр, указывает адрес сервера 1С (не указывается, если требуется получить список с текущего сервера)
#  <идентификатор_кластера> - идентификатор (UUID) кластера
#  <порт_rmngr> - порт на котором работает процесс rmngr данного кластера
#  <имя_кластера> - имя кластера
# комбинация <идентификатор_кластера>,<порт_rmngr>,<имя_кластера>; может встречаться в строке столько раз, 
#  сколько имеется кластеров на указанном (<имя_сервера>) сервере 1С Предприятия
function get_clusters_infobases {
    
    RMNGR_HOST=${1%%#*}
    CLUSTERS_LIST=${1#*#}

    for CURRENT_CLUSTER in ${CLUSTERS_LIST//;/ }; do
        local rows
        rows=$( set -o pipefail; timeout -k 1s -s HUP "${RAS_TIMEOUT}" rac infobase summary list \
            --cluster "${CURRENT_CLUSTER%%,*}" ${RAS_USER:+"--cluster-user=$RAS_USER"} ${RAS_PASSWORD:+"--cluster-pwd=$RAS_PASSWORD"} "${RMNGR_HOST}" 2>/dev/null |
            if [[ -z ${IS_WINDOWS} ]]; then cat; else iconv -f CP866 -t UTF-8; fi |
            awk -v FS=' +: +' '/^(infobase|name|)(\s|$)/ { if ( $2 ) { sub(/^[^:]*: +/,""); print $0 } else { print "===" } }' |
                awk -v FS='\n' -v RS='={3}\n' -v OFS='|' '$1=$1' | sed 's/|$//' ) || return 1
        [[ -n $rows ]] || continue
        readarray -t BASE_LIST <<< "$rows"
        for CURRENT_BASE in "${BASE_LIST[@]}"; do
            CURRENT_BASE=${CURRENT_BASE//\\/\\\\}
            CURRENT_BASE=${CURRENT_BASE//\"/\\\"}
            local cluster_name=${CURRENT_CLUSTER#*,}
            cluster_name=${cluster_name#*,}
            cluster_name=${cluster_name//\\/\\\\}
            printf '%s' "{ \"{#CLSTR_UUID}\":\"${CURRENT_CLUSTER%%,*}\",\"{#CLSTR_NAME}\":\"${cluster_name}\",\"{#IB_UUID}\":\"${CURRENT_BASE%%|*}\",\"{#IB_NAME}\":\"${CURRENT_BASE#*|}\" }, "
            echo "${CURRENT_CLUSTER%%,*} ${CURRENT_BASE%%|*}" >> "${IB_CACHE}" || return 1
        done
    done
}

# Список сеансов кластера, указанного в параметрах:
#   - ${1} - имя сервера 1С
#   - ${2} - UUID кластера
#   - ${3} - необязательный, если принимает значение "license", то выводится информация
#       только о сеансах, потребляющих клиентскую лицензию
function get_sessions_list {

    SERVER_NAME=${1}
    CLUSTER_UUID=${2}

    SESSION_FORMAT="session:session-id:infobase:user-name:app-id:hibernate:duration-current:data-separation"
    LICENSE_FORMAT="session:full-name:rmngr-address"

    local -
    set -o pipefail
    timeout -k 1s -s HUP "${RAS_TIMEOUT}" rac session list --cluster="${CLUSTER_UUID}" \
        ${RAS_USER:+"--cluster-user=$RAS_USER"} ${RAS_PASSWORD:+"--cluster-pwd=$RAS_PASSWORD"} "${SERVER_NAME}" 2>/dev/null | if [[ -z ${IS_WINDOWS} ]]; then cat; else iconv -f CP866 -t UTF-8; fi |
        awk -v FS=' +: +' -v format=${SESSION_FORMAT} \
        'BEGIN { print "FMT#"format"\n" } ( $0 ~ "^("gensub(":","|","g",format)"|)($| )" ) { if ( $1 == "app-id" ) {
            switch ($2) {
                case "WebClient": print "wc"; break;
                case /1CV8/: print "cl"; break;
                case "BackgroundJob": print "bg"; break;
                case "WSConnection": print "ws"; break;
                case "HTTPServiceConnection": print "hs"; break; 
                default: print $2; }
        } else { if ($1 == "user-name" && $2 == "" ) { print "empty" } else { print $2; } } }' |
        awk -F':' -v RS='' -v OFS=':' '$1=$1' | ( if [[ ${3} != "license" ]]; then cat; else
            local licenses
            licenses=$(timeout -k 1s -s HUP "${RAS_TIMEOUT}" rac session list --licenses --cluster="${CLUSTER_UUID}" \
                ${RAS_USER:+"--cluster-user=$RAS_USER"} ${RAS_PASSWORD:+"--cluster-pwd=$RAS_PASSWORD"} "${SERVER_NAME}" 2>/dev/null |
                awk -v FS=' +: +' -v format="${LICENSE_FORMAT}" '( $0 ~ "^("gensub(":","|","g",format)"|)($| )" ) { 
                    if ( $1 == "full-name" ) { value=gensub("[^\"].*/", "", "g", $2) } else { value=$2 }; print value||(!$1)?value:"n/a" }' |
                awk -v RS='' -v OFS=':' '$1=$1' ) || exit 1
            awk -F':' -v OFS=":" -v format="${LICENSE_FORMAT#*:}" 'ARGIND==1 && NF{licenses[$1]=gensub("^[^:]+(:|$)","","g",$0); next}
                ARGIND==2 && ($1 in licenses || $0 ~ "^FMT#") { if ( $0 ~ "^FMT#" ) { print $0,format } else { print $0,licenses[$1] } }' <(printf '%s\n' "$licenses") - ; fi )

}

export -f get_sessions_list
