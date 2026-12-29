// Stands in for a long, lossy link: passes UDP both ways between a viewer on this Mac and a sender elsewhere.
// cc -O2 far.c -o far && ./far HOST PORT ROUND_TRIP_MS LOSS_PERCENT JITTER_MS [order] [mbps N]
// Loss and jitter apply to each packet, each way. Jitter shuffles packets unless "order" is given. "mbps" limits the way here.
#include <arpa/inet.h>
#include <netdb.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>
#include <pthread/qos.h>
typedef struct { double due; int n; unsigned char b[2048]; } P;
typedef struct { P **h; int n, cap; pthread_mutex_t m; int in, out; struct sockaddr_in to; int ready, here; double last, busy; long got, lost, full, refused; unsigned long long first, top; } Way;
static double trip, loss, jit, mbps; static int order; static Way way[2];
static double now(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6; }
static void put(Way *w, P *p) { if (w->n == w->cap) w->h = realloc(w->h, (w->cap = w->cap ? w->cap * 2 : 1024) * sizeof(P *)); int i = w->n++; while (i && w->h[(i - 1) / 2]->due > p->due) { w->h[i] = w->h[(i - 1) / 2]; i = (i - 1) / 2; } w->h[i] = p; }
static P *take(Way *w) { P *r = w->h[0], *l = w->h[--w->n]; int i = 0; for (;;) { int c = 2 * i + 1; if (c >= w->n) break; if (c + 1 < w->n && w->h[c + 1]->due < w->h[c]->due) c++; if (w->h[c]->due >= l->due) break; w->h[i] = w->h[c]; i = c; } if (w->n) w->h[i] = l; return r; }
static void *reader(void *a) { Way *w = a; pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
  for (;;) { P *p = malloc(sizeof *p); struct sockaddr_in f; socklen_t l = sizeof f; p->n = (int)recvfrom(w->in, p->b, sizeof p->b, 0, (void *)&f, &l); if (p->n <= 0) { free(p); continue; }
    if (!w->here) { way[1].to = f; way[1].ready = 1; } // the viewer's address
    w->got++; double t = now(); if (p->n > 9 && p->b[0] == 3) { unsigned long long n = 0; for (int i = 1; i < 9; i++) n = n << 8 | p->b[i]; if (!w->first || n + 100000 < w->top) { w->first = n; w->top = n; w->got = 1; } if (n > w->top) w->top = n; } /* packet numbers show what went missing before here */ if (drand48() * 100 < loss) { w->lost++; free(p); continue; }
    if (w->here && mbps > 0) { if (w->busy < t) w->busy = t; if (w->busy - t > 100) { w->full++; free(p); continue; } w->busy += p->n / (mbps * 125); t = w->busy; } // a queue of 100 ms
    p->due = t + trip / 2 + (drand48() * 2 - 1) * jit; if (order && p->due < w->last) p->due = w->last; w->last = p->due;
    pthread_mutex_lock(&w->m); put(w, p); pthread_mutex_unlock(&w->m); } }
static void *writer(void *a) { Way *w = a; pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
  for (;;) { pthread_mutex_lock(&w->m); P *p = w->n && w->h[0]->due <= now() ? take(w) : NULL; pthread_mutex_unlock(&w->m);
    if (!p) { usleep(150); continue; } if (w->ready && sendto(w->out, p->b, p->n, 0, (void *)&w->to, sizeof w->to) < 0) w->refused++; free(p); } }
int main(int c, char **v) {
  if (c < 6) return 1; trip = atof(v[3]); loss = atof(v[4]); jit = atof(v[5]); for (int i = 6; i < c; i++) { if (!strcmp(v[i], "order")) order = 1; if (!strcmp(v[i], "mbps") && i + 1 < c) mbps = atof(v[i + 1]); }
  srand48(time(0)); struct addrinfo h = {.ai_family = AF_INET, .ai_socktype = SOCK_DGRAM}, *l; if (getaddrinfo(v[1], v[2], &h, &l)) return 1;
  int here = socket(AF_INET, SOCK_DGRAM, 0), there = socket(AF_INET, SOCK_DGRAM, 0), big = 4 << 20; setsockopt(here, SOL_SOCKET, SO_RCVBUF, &big, 4); setsockopt(there, SOL_SOCKET, SO_RCVBUF, &big, 4); setsockopt(here, SOL_SOCKET, SO_SNDBUF, &big, 4);
  struct sockaddr_in me = {.sin_family = AF_INET, .sin_port = htons(61003), .sin_addr.s_addr = htonl(INADDR_LOOPBACK)}; if (bind(here, (void *)&me, sizeof me)) return 1;
  way[0] = (Way){.in = here, .out = there, .to = *(struct sockaddr_in *)l->ai_addr, .ready = 1}; way[1] = (Way){.in = there, .out = here, .here = 1};
  struct sockaddr_in any = {.sin_family = AF_INET}; bind(there, (void *)&any, sizeof any);
  for (int i = 0; i < 2; i++) { pthread_mutex_init(&way[i].m, 0); pthread_t t; pthread_create(&t, 0, reader, &way[i]); pthread_create(&t, 0, writer, &way[i]); }
  for (;;) { sleep(1); FILE *f = fopen("/dev/stderr", "w"); if (f) { fprintf(f, "to sender %ld, lost %ld; to viewer %ld, lost %ld, didn't fit %ld, refused %ld, already missing %lld\n", way[0].got, way[0].lost, way[1].got, way[1].lost, way[1].full, way[1].refused, (long long)(way[1].top - way[1].first + 1) - way[1].got); fclose(f); } }
}
