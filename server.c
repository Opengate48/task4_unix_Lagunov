#define _POSIX_C_SOURCE 200809L
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/types.h>
#include <sys/stat.h>
#include <signal.h>
#include <errno.h>
#include <stdarg.h>
 
#define MAX_CLIENTS 256
#define BUF_SIZE 512
#define CONFIG_FILE "config"
//структура клиента: сокет; буфер для частичных чтений; длина валидных данных 
typedef struct {
    int fd;
    char buf[BUF_SIZE];
    int len;
} client_t;
//глобальное состояние сервера 
static client_t clients[MAX_CLIENTS];
static int client_count = 0;
static int server_fd = -1;
static long state = 0;        // накопленная сумма
static FILE *log_fp = NULL;
static volatile sig_atomic_t running = 1;      //флаг корректного завершения
//обработка сигналов для плавного завершения цикла poll
static void cleanup_and_exit(int sig) { (void)sig; running = 0; }
//утилитарный метод для логирования 
static void log_msg(const char *fmt, ...) {
    va_list args;
    va_start(args, fmt);
    vfprintf(log_fp, fmt, args);
    va_end(args);
    fflush(log_fp);
}
//доставание собранных (завершенных) строк из буфера, суммирование и ответ
static int parse_and_process(client_t *c) {
    char *newline;
    while ((newline = memchr(c->buf, '\n', c->len)) != NULL) {
        int line_len = newline - c->buf;
        char num_str[32];
        memcpy(num_str, c->buf, line_len);
        num_str[line_len] = '\0';
 
        long val = atol(num_str);
        state += val;
 
        char resp[64];
        int resp_len = snprintf(resp, sizeof(resp), "%ld\n", state);
        if (write(c->fd, resp, resp_len) < 0) {
            log_msg("WARN: send fail fd %d\n", c->fd);
            return -1;
        }
        log_msg("RECV: '%s' -> STATE: %ld -> SEND: '%s'\n", num_str, state, resp);
        //сдвиг оставшихся данных в начало буфера
        int remaining = c->len - (line_len + 1);
        memmove(c->buf, newline + 1, remaining);
        c->len = remaining;
    }
    return 0;
}
 
int main() {
    signal(SIGINT, cleanup_and_exit);
    signal(SIGTERM, cleanup_and_exit);
    //создание сокета
    char sock_path[256];
    FILE *cfg = fopen(CONFIG_FILE, "r");
    if (!cfg || !fgets(sock_path, sizeof(sock_path), cfg)) { perror("Config"); return 1; }
    fclose(cfg);
    sock_path[strcspn(sock_path, "\n")] = 0;
 
    unlink(sock_path);     //на всякий случай удаляем старый сокет
    server_fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (server_fd < 0) { perror("socket"); return 1; }
    fcntl(server_fd, F_SETFL, O_NONBLOCK);
 
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    size_t path_len = strlen(sock_path);
    if (path_len >= sizeof(addr.sun_path)) path_len = sizeof(addr.sun_path) - 1;
    memcpy(addr.sun_path, sock_path, path_len);
 
    if (bind(server_fd, (struct sockaddr*)&addr, sizeof(addr)) < 0) { perror("bind"); return 1; }
    if (listen(server_fd, 10) < 0) { perror("listen"); return 1; }
 
    log_fp = fopen("/tmp/brownian_server.log", "w");
    if (!log_fp) { perror("log"); return 1; }
    log_msg("SERVER: Started on %s\n", sock_path);
    //подготовка массива для poll: индекс 0 для сервера, остальные для клиентов
    struct pollfd fds[MAX_CLIENTS + 1];
    memset(fds, 0, sizeof(fds));
    fds[0].fd = server_fd;
    fds[0].events = POLLIN;
    //главный цикл событий
    while (running) {
        int ret = poll(fds, client_count + 1, -1);
        if (ret < 0) { if (errno == EINTR) continue; perror("poll"); break; }
        //обработка входящих подключений
        if (fds[0].revents & POLLIN) {
            struct sockaddr_un caddr;
            socklen_t alen = sizeof(caddr);
            int cfd = accept(server_fd, (struct sockaddr*)&caddr, &alen);
            if (cfd >= 0 && client_count < MAX_CLIENTS) {
                fcntl(cfd, F_SETFL, O_NONBLOCK);
                int idx = client_count++;
                clients[idx].fd = cfd;
                clients[idx].len = 0;
                fds[idx + 1].fd = cfd;
                fds[idx + 1].events = POLLIN;
                log_msg("CONNECT: fd=%d sbrk=%ld\n", cfd, (long)sbrk(0));     // логирование для анализа утечек
            } else if (cfd >= 0) { close(cfd); }     
        }
        //обработка данных и отключений клиентов
        for (int i = 0; i < client_count; i++) {
            if (fds[i + 1].revents & (POLLIN | POLLHUP | POLLERR)) {
                char tmp[128];
                ssize_t n = read(clients[i].fd, tmp, sizeof(tmp));
                if (n > 0) {
                    if (clients[i].len + n < BUF_SIZE) {
                    //подавление ложного warning от GCC на динамический индекс массива
                            #pragma GCC diagnostic push
                            #pragma GCC diagnostic ignored "-Warray-bounds"
                            memcpy(clients[i].buf + clients[i].len, tmp, n);
                            #pragma GCC diagnostic pop


                        clients[i].len += n;
                        parse_and_process(&clients[i]);       //парсинг накопленных данных
                    } else {
                        log_msg("ERR: buf overflow fd=%d\n", clients[i].fd);
                        close(clients[i].fd);
                        if (i != client_count - 1) {
                            clients[i] = clients[client_count - 1];
                            fds[i + 1] = fds[client_count];
                        }
                        client_count--; i--;
                    }
                } else {
                // клиент закрыл соединение/ошибка чтения
                    log_msg("DISCONNECT: fd=%d\n", clients[i].fd);
                    close(clients[i].fd);
                    if (i != client_count - 1) {
                        clients[i] = clients[client_count - 1];
                        fds[i + 1] = fds[client_count];
                    }
                    client_count--; i--;
                }
            }
        }
    }
 //в случае корректного завершения логируем финальное состояние и освобождаем ресурсы
    log_msg("FINAL_STATE: %ld\n", state);
    fclose(log_fp); close(server_fd); unlink(sock_path);
    return 0;
}

