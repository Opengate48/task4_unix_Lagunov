#define _POSIX_C_SOURCE 200809L
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <time.h>
#include <getopt.h>
 
#define CONFIG_FILE "config"
 
int main(int argc, char *argv[]) {
    //валидация и парсинг аргументов командной строки
    double delay_sec = 0.0;
    int cid = -1;
    int opt;
 
    while ((opt = getopt(argc, argv, "d:i:")) != -1) {
        switch (opt) {
            case 'd': delay_sec = atof(optarg); break;
            case 'i': cid = atoi(optarg); break;
            default:
                fprintf(stderr, "Usage: %s -d <delay> -i <id>\n", argv[0]);
                return 1;
        }
    }
 
    if (cid < 0 || delay_sec < 0.0) {
        fprintf(stderr, "Usage: %s -d <delay> -i <id>\n", argv[0]);
        return 1;
    }
 
    char dlog[64];

    snprintf(dlog, sizeof(dlog), "/tmp/stress_client_%d.delay", cid);
    //инициализация генератора случайных чисел для уникальной инициализации пауз (задержек)
    srand(time(NULL) ^ (cid * 7919));
    //чтение пути сокета из config
    char sock_path[256];
    FILE *cfg = fopen(CONFIG_FILE, "r");
    if (!cfg || !fgets(sock_path, sizeof(sock_path), cfg)) { perror("config"); return 1; }
    fclose(cfg);
    sock_path[strcspn(sock_path, "\n")] = 0;
    //создание UNIX-сокета, безопасное заполнение адреса 
    int sock = socket(AF_UNIX, SOCK_STREAM, 0);
    if (sock < 0) { perror("socket"); return 1; }
 
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    size_t pl = strlen(sock_path);
    if (pl >= sizeof(addr.sun_path)) pl = sizeof(addr.sun_path) - 1;
    memcpy(addr.sun_path, sock_path, pl);
 
    if (connect(sock, (struct sockaddr*)&addr, sizeof(addr)) < 0) { perror("connect"); return 1; }
    //открытие общего входного файла
    int fd_in = open("/tmp/brownian_input.txt", O_RDONLY);
    if (fd_in < 0) { perror("open input"); return 1; }
    //подготовка буферов и генератора задержек
    char line[64]; int llen = 0;
    int bc = 0, nd = (rand() % 255) + 1; //случайный порог байтов перед задержкой
    double tdel = 0.0;
    char b;
    //побайтовое чтение + эмуляция задержек
    while (read(fd_in, &b, 1) == 1) {
        line[llen++] = b;
        bc++;
        //usleep каждые nd байтов при ненулевой задержке
        if (bc >= nd && delay_sec > 0.0) {
            usleep((useconds_t)(delay_sec * 1000000));
            tdel += delay_sec;                        //накопление суммарной задержки
            bc = 0; nd = (rand() % 255) + 1;          //генерация нового случайного порога
        }
        //если получили полную строку (встретили перенос строки), то отправляем
        if (b == '\n') {
            line[llen] = '\0';
            if (write(sock, line, llen) < 0) break;
            llen = 0;
            char resp[32]; int r = read(sock, resp, sizeof(resp)-1);
            if (r > 0) resp[r] = '\0';
        }
    }
    close(fd_in);
    //финальная проверка: отправка нулевого слагаемого
    const char *chk = "0\n";
    if (write(sock, chk, 2) < 0) { perror("write check"); }
    char fres[32]; int r = read(sock, fres, sizeof(fres)-1);
    fres[r > 0 ? r : 0] = '\0';
    long fst = atol(fres);
    //запись метрик в лог клиента, завершение
    FILE *dl = fopen(dlog, "w");
    if (dl) { fprintf(dl, "DELAY_TOTAL=%.6f\nFINAL_STATE=%ld\n", tdel, fst); fclose(dl); }
    close(sock);
    return (fst == 0) ? 0 : 1;
}

