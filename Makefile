CC = gcc
CFLAGS = -Wall -Wextra -std=c11 -O2 -D_GNU_SOURCE
TARGETS = server stress_client
 
all: $(TARGETS)
 
server: server.c
	$(CC) $(CFLAGS) -o $@ $<
 
stress_client: stress_client.c
	$(CC) $(CFLAGS) -o $@ $< -lrt
 
clean:
	rm -f $(TARGETS) /tmp/brownian_server.log /tmp/stress_client_*.delay /tmp/brownian_input.txt result.txt
 
.PHONY: all clean

