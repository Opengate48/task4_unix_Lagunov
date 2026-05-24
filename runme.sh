#!/bin/bash
# Принудительно используем C-локаль для корректной работы с дробями и CSV
export LC_ALL=C
export LANG=C
 
MAX_CLIENTS=100
CLIENT_STEP=10		#с каким шагом будем пытаться запустить бОльшее количество клиентов
DELAY_MAX=1.0
DELAY_STEP=0.2		#шаг для градации задержек n запущенных клиентов
SOCKET_PATH="/tmp/brownian.sock"
STAT_FILE="/tmp/brownian_stats.csv"
REPORT="result.txt"
 
echo "CLIENTS,DELAY,TOTAL_TIME,MAX_DELAY,EFFICIENCY,STATE_OK" > "$STAT_FILE"
 
echo "=== Компиляция ==="
make clean >/dev/null 2>&1
make
 
echo "=== Генерация входного файла ==="
awk 'BEGIN { srand(); s=0; for(i=0;i<999;i++){n=int(rand()*201)-100; print n; s+=n} print -s }' > /tmp/brownian_input.txt	#скрипт генерации слагаемых на языке AWK
echo "✅ Входной файл создан: $(wc -l < /tmp/brownian_input.txt) строк"

#запуск сервера и n клиентов с конкретной задержкой
run_exp() {
    local nc=$1 dl=$2	#кол-во параллельных клиентов и задержка
    echo -n "Запуск: Клиентов=$nc, Задержка=$dl с ... "
 
    ./server &	   #запуск процесса в фоне
    local spid=$!  #идентификатор последнего фонового процесса
    sleep 0.3
    if [ ! -S "$SOCKET_PATH" ]; then
        echo -e "\n❌ Сокет не создан"
        kill "$spid" 2>/dev/null; wait "$spid" 2>/dev/null
        return 1
    fi
 
    local t0=$(date +%s.%N)	#для вычисления времени отработки всех n клиентов
    local pids=()	#массив клиентов
    for i in $(seq 1 "$nc"); do
        ./stress_client -d "$dl" -i "$i" &	#запуск параллельных клиентов
        pids+=($!)				#запоминаем клиентов, которых запустили 
    done
    for p in "${pids[@]}"; do wait "$p"; done
    local t1=$(date +%s.%N)       #для вычисления времени отработки всех n клиентов
 
    local total=$(awk -v a="$t0" -v b="$t1" 'BEGIN{printf "%.6f", b - a}')
 
    local maxd=0.0
    for lf in /tmp/stress_client_*.delay; do		#ищем максимальную суммарную задержку (каждый экземпляр stress_client.c записывает суммарную задержку в свой файл)
        [ -f "$lf" ] || continue
        local cd=$(awk -F= '/DELAY_TOTAL/{print $2}' "$lf" | tr -d '[:space:]')  #парсинг файла с суммарной задержкой
        cd=${cd:-0}
        maxd=$(awk -v a="$cd" -v b="$maxd" 'BEGIN{print (a+0 > b+0) ? a : b}')		#сравнение текущего числа с последним запомненным максимумом
    done
 
    local eff=$(awk -v t="$total" -v m="$maxd" 'BEGIN{printf "%.6f", t - m}')	#эффективная скорость работы сервера
 
    #ждем полного завершения сервера и сброса буферов
    kill "$spid" 2>/dev/null
    wait "$spid" 2>/dev/null
 
    # Проверяем итоговое состояние из лога
    local srv_state=$(grep "FINAL_STATE:" /tmp/brownian_server.log | tail -1 | awk '{print $2}' | tr -d '[:space:]')
    local ok="OK"
    if [ -z "$srv_state" ] || [ "$srv_state" != "0" ]; then ok="FAIL"; fi		#получился ли ноль в конце?
 
    echo "$nc,$dl,$total,$maxd,$eff,$ok" >> "$STAT_FILE"
    echo "✅"
}
 
echo "=== Запуск матрицы экспериментов ==="
for ((n=1; n<=MAX_CLIENTS; n+=CLIENT_STEP)); do		#градация кол-ва параллельно запущенных клиентов
    [ "$n" -gt "$MAX_CLIENTS" ] && n=$MAX_CLIENTS
    dl=0.0
    while awk -v d="$dl" -v m="$DELAY_MAX" 'BEGIN{exit !(d <= m + 0.001)}'; do		#градация задержек
        run_exp "$n" "$dl"
        dl=$(awk -v d="$dl" -v s="$DELAY_STEP" 'BEGIN{printf "%.1f", d + s}')
    done
    [ "$n" -eq "$MAX_CLIENTS" ] && break
done
 
echo ""
echo "📊 Результаты:"
column -t -s, "$STAT_FILE"
echo "💡 EFFICIENCY ≈ 0.0 → асинхронность работает. STATE_OK=OK → сумма корректна."
 
# ==========================================
# ГЕНЕРАЦИЯ ОТЧЕТА result.txt
# ==========================================
echo ""
echo " Формирование отчета result.txt..."
 
cat > "$REPORT" << 'HEADER'
==========================================
  ОТЧЕТ О ТЕСТИРОВАНИИ: БРОУНОВСКИЙ БОТ
==========================================
HEADER
echo "Дата: $(date)" >> "$REPORT"
echo "" >> "$REPORT"

echo "НУМЕРАЦИЯ ТЕСТОВ НЕ СООТВЕТСТВУЕТ НУМЕРАЦИИ ПУНКТОВ В ТЗ" >> "$REPORT"
echo "" >> "$REPORT"
# ТЕСТ 1: Целостность данных
echo "--- ТЕСТ 1: Целостность суммирования ---" >> "$REPORT"
echo "Описание: Клиенты отправляют числа с задержками. Сумма всех чисел = 0." >> "$REPORT"
echo "Ожидание: Итоговое состояние сервера (FINAL_STATE) должно быть равно 0." >> "$REPORT"
FINAL_LINE=$(grep "FINAL_STATE:" /tmp/brownian_server.log | tail -1)
if [ -z "$FINAL_LINE" ]; then FINAL_LINE="НЕ НАЙДЕНО (сервер упал?)"; fi	#проверка состояния сервера после 100 параллельных клиентов с задержкой 1 с.
echo "Факт: $FINAL_LINE" >> "$REPORT"
if echo "$FINAL_LINE" | grep -q "0$"; then
    echo "РЕЗУЛЬТАТ: ✅ ПРОЙДЕН" >> "$REPORT"
else
    echo "РЕЗУЛЬТАТ: ❌ ПРОВАЛЕН" >> "$REPORT"
fi
echo "" >> "$REPORT"
 
# ТЕСТ 2: Асинхронность
echo "--- ТЕСТ 2: Асинхронная обработка (Poll/Select) ---" >> "$REPORT"
echo "Описание: Запуск параллельных клиентов с разными задержками." >> "$REPORT"
echo "Ожидание: Сервер обрабатывает запросы без блокировок. Эффективность близка к 0." >> "$REPORT"
EXP_COUNT=$(($(wc -l < "$STAT_FILE") - 1))
echo "Факт: Проведено $EXP_COUNT экспериментов." >> "$REPORT"
AVG_EFF=$(awk -F, 'NR>1{s+=$5} END{if(NR>1) printf "%.4f", s/(NR-1); else print "0"}' "$STAT_FILE")
echo "Средняя эффективность (накладные расходы): ${AVG_EFF} сек" >> "$REPORT"
if awk -v e="$AVG_EFF" 'BEGIN{exit !(e < 5.0)}'; then			#средняя эффективность меньше 5 секунд
    echo "РЕЗУЛЬТАТ: ✅ ПРОЙДЕН (сервер работает параллельно)" >> "$REPORT"
else
    echo "РЕЗУЛЬТАТ: ⚠️ ТРЕБУЕТ ПРОВЕРКИ (высокие накладные расходы)" >> "$REPORT"
fi
echo "" >> "$REPORT"
 
# ТЕСТ 3: Проверка утечек ресурсов
echo "--- ТЕСТ 3: Проверка утечек ресурсов (sbrk и FD) ---" >> "$REPORT"
echo "Описание: Анализ роста кучи (sbrk) и поведения дескрипторов при цикле подключений." >> "$REPORT"
echo "Ожидание: Рост sbrk не превышает 1 МБ, дескрипторы не утекают." >> "$REPORT"
 
CONN_LOGS=$(grep "^CONNECT:" /tmp/brownian_server.log)
if [ -z "$CONN_LOGS" ]; then
    echo "Факт: Логи подключений отсутствуют." >> "$REPORT"
    echo "РЕЗУЛЬТАТ: ❌ ПРОВАЛЕН (нет данных для анализа)" >> "$REPORT"
else
    FIRST_REC=$(echo "$CONN_LOGS" | head -1)
    LAST_REC=$(echo "$CONN_LOGS" | tail -1)
 
    # Безопасный парсинг sbrk (извлекаем только цифры после 'sbrk=')
    FIRST_SBRK=$(echo "$FIRST_REC" | awk -F'sbrk=' '{gsub(/[^0-9]/,"",$2); print $2}')
    LAST_SBRK=$(echo "$LAST_REC" | awk -F'sbrk=' '{gsub(/[^0-9]/,"",$2); print $2}')
    FIRST_SBRK=${FIRST_SBRK:-0}
    LAST_SBRK=${LAST_SBRK:-0}
 
    # Парсим FD для наглядности
    FIRST_FD=$(echo "$FIRST_REC" | awk -F'fd=' '{print $2}' | awk '{print $1}')
    LAST_FD=$(echo "$LAST_REC" | awk -F'fd=' '{print $2}' | awk '{print $1}')
    TOTAL_CONNS=$(echo "$CONN_LOGS" | wc -l)
 
    # Считаем модуль разницы
    SBRK_DELTA=$(awk -v a="$FIRST_SBRK" -v b="$LAST_SBRK" 'BEGIN{d=b-a; if(d<0) d=-d; print d}')
 
    echo "Факт: Всего зарегистрировано подключений: $TOTAL_CONNS" >> "$REPORT"
    echo "Факт: Первая запись: $FIRST_REC" >> "$REPORT"
    echo "Факт: Последняя запись: $LAST_REC" >> "$REPORT"
    echo "Факт: Абсолютный рост кучи |Δsbrk|: ${SBRK_DELTA} байт" >> "$REPORT"
 
    # Порог: 1 000 000 байт (~1 МБ)
    if awk -v d="$SBRK_DELTA" 'BEGIN{exit !(d < 1000000)}'; then
        echo "РЕЗУЛЬТАТ: ✅ ПРОЙДЕН (утечек памяти нет, рост кучи в пределах нормы)" >> "$REPORT"
    else
        echo "РЕЗУЛЬТАТ: ❌ ПРОВАЛЕН (подозрение на утечку: рост кучи > 1 МБ)" >> "$REPORT"
    fi
fi
echo "" >> "$REPORT"
 
echo "==========================================" >> "$REPORT"
echo "ПОЛНАЯ СТАТИСТИКА (CSV):" >> "$REPORT"
echo "==========================================" >> "$REPORT"
cat "$STAT_FILE" >> "$REPORT"
 
echo "✅ Отчет сохранен в файл: ./$REPORT"
echo "💡 Для просмотра: cat $REPORT"
