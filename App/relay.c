/* Native loopback SOCKS5 CONNECT + SagerNet UDP-over-TCP version 1.
 * Only the paired USB forwarder/local apps can reach this listener.
 * No private iOS APIs, VPN entitlements, or third-party libraries.
 */
#define _POSIX_C_SOURCE 200809L
#ifdef __APPLE__
#define _DARWIN_C_SOURCE
#endif
#include "relay.h"
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#define MAX_CLIENTS 64
#define MAX_UDP 64
#define UDP_IDLE 180000
#define IO_TIMEOUT 15000
#define TCP_IDLE 300000
#define MAGIC "sp.udp-over-tcp.arpa"

static _Atomic unsigned long generation=0;
static unsigned long next_generation=0;
static _Atomic unsigned clients=0;
static _Atomic uint64_t tcp_bytes=0, udp_sent=0, udp_received=0;
static pthread_t listener_thread;
static int listener_joinable=0;

typedef struct { int fd; unsigned long gen; } job;
typedef struct { char host[256]; uint16_t port; } destination;
typedef struct {
    int fd; destination dest; struct sockaddr_storage peer;
    socklen_t peerlen; int64_t last;
} udp_endpoint;
static int64_t now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC,&ts);
    return (int64_t)ts.tv_sec*1000+ts.tv_nsec/1000000;
}
static int alive(unsigned long gen) { return gen && atomic_load(&generation)==gen; }
static int prepare(int fd) {
    int f=fcntl(fd,F_GETFL);
    if(f<0 || fcntl(fd,F_SETFL,f|O_NONBLOCK)<0) return -1;
    fcntl(fd,F_SETFD,FD_CLOEXEC);
#ifdef SO_NOSIGPIPE
    int yes=1; setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&yes,sizeof(yes));
#endif
    return 0;
}
static void low_latency(int fd) { int yes=1; setsockopt(fd,IPPROTO_TCP,TCP_NODELAY,&yes,sizeof(yes)); }
static ssize_t safe_send(int fd,const void *buf,size_t n) {
#ifdef MSG_NOSIGNAL
    return send(fd,buf,n,MSG_NOSIGNAL);
#else
    return send(fd,buf,n,0);
#endif
}
static int wait_io(int fd,short events,unsigned long gen,int64_t deadline) {
    while(alive(gen) && now_ms()<deadline) {
        struct pollfd p={fd,events,0};
        int n=poll(&p,1,200);
        if(n>0) return (p.revents&(events|POLLHUP|POLLERR))?0:-1;
        if(n<0 && errno!=EINTR) return -1;
    }
    return -1;
}
static int exact(int fd,void *data,size_t size,unsigned long gen) {
    unsigned char *p=data;
    int64_t deadline=now_ms()+IO_TIMEOUT;
    while(size && alive(gen)) {
        if(wait_io(fd,POLLIN,gen,deadline)<0) return -1;
        ssize_t n=recv(fd,p,size,0);
        if(n>0) {p+=n;size-=n;}
        else if(n==0 || (errno!=EAGAIN && errno!=EWOULDBLOCK && errno!=EINTR)) return -1;
    }
    return size?-1:0;
}
static int write_all(int fd,const void *data,size_t size,unsigned long gen) {
    const unsigned char *p=data;
    int64_t deadline=now_ms()+IO_TIMEOUT;
    while(size && alive(gen)) {
        if(wait_io(fd,POLLOUT,gen,deadline)<0) return -1;
        ssize_t n=safe_send(fd,p,size);
        if(n>0) {p+=n;size-=n;}
        else if(n==0 || (errno!=EAGAIN && errno!=EWOULDBLOCK && errno!=EINTR)) return -1;
    }
    return size?-1:0;
}
static int read_dest(int fd,unsigned char type,int uot,destination *d,unsigned long gen) {
    unsigned char a[16],size,port[2];
    if(type==(uot?0:1)) {
        if(exact(fd,a,4,gen)<0 || !inet_ntop(AF_INET,a,d->host,sizeof(d->host))) return -1;
    } else if(type==(uot?1:4)) {
        if(exact(fd,a,16,gen)<0 || !inet_ntop(AF_INET6,a,d->host,sizeof(d->host))) return -1;
    } else if(type==(uot?2:3)) {
        if(exact(fd,&size,1,gen)<0 || !size || exact(fd,d->host,size,gen)<0) return -1;
        /* Refuse embedded NUL and non-ASCII domain bytes. */
        for(unsigned i=0;i<size;i++) if((unsigned char)d->host[i]<33 || (unsigned char)d->host[i]>126) return -1;
        d->host[size]=0;
    } else return -1;
    if(exact(fd,port,2,gen)<0) return -1;
    d->port=(uint16_t)(((unsigned)port[0]<<8)|port[1]);
    return 0;
}
static int connect_to(const destination *d,int type,unsigned long gen,
                      struct sockaddr_storage *peer,socklen_t *peerlen) {
    if(!d->port || !alive(gen)) return -1;
    struct addrinfo hints={0},*list=NULL;
    char service[6]; snprintf(service,sizeof(service),"%u",d->port);
    hints.ai_family=AF_UNSPEC; hints.ai_socktype=type;
    if(getaddrinfo(d->host,service,&hints,&list)) return -1;
    int fd=-1;
    int64_t deadline=now_ms()+IO_TIMEOUT;
    for(struct addrinfo *a=list;a && alive(gen);a=a->ai_next) {
        if(now_ms()>=deadline) break;
        fd=socket(a->ai_family,a->ai_socktype,a->ai_protocol);
        if(fd<0) continue;
        if(prepare(fd)<0) {close(fd);fd=-1;continue;}
        if(type==SOCK_STREAM) low_latency(fd);
        int rc=connect(fd,a->ai_addr,a->ai_addrlen);
        if(rc<0 && errno==EINPROGRESS && wait_io(fd,POLLOUT,gen,deadline)==0) {
            int e=0; socklen_t len=sizeof(e);
            if(getsockopt(fd,SOL_SOCKET,SO_ERROR,&e,&len)==0 && !e) rc=0;
        }
        if(!rc && alive(gen)) {
            if(peer && peerlen) {
                *peerlen=sizeof(*peer);
                if(getpeername(fd,(struct sockaddr *)peer,peerlen)<0) {close(fd);fd=-1;continue;}
            }
            break;
        }
        close(fd);fd=-1;
    }
    freeaddrinfo(list);
    return fd;
}
static int reply(int fd,unsigned char code,unsigned long gen) {
    unsigned char msg[10]={5,code,0,1,0,0,0,0,0,0};
    return write_all(fd,msg,sizeof(msg),gen);
}
/* Two independently buffered directions preserve half-closes and backpressure. */
typedef struct { unsigned char data[65536]; size_t from,to; int eof,closed; } direction;
static void tcp_relay(int client,int remote,unsigned long gen) {
    direction *d=calloc(2,sizeof(*d));
    if(!d) return;
    int fds[2]={client,remote};
    int64_t activity=now_ms();
    while(alive(gen) && now_ms()-activity<TCP_IDLE) {
        for(int i=0;i<2;i++) {
            if(d[i].from==d[i].to) {
                d[i].from=d[i].to=0;
                if(d[i].eof && !d[i].closed) {
                    shutdown(fds[1-i],SHUT_WR); d[i].closed=1;
                }
            }
        }
        if(d[0].closed && d[1].closed) break;
        struct pollfd p[2];
        for(int i=0;i<2;i++) {
            p[i]=(struct pollfd){fds[i],0,0};
            if(!d[i].eof && d[i].to==0) p[i].events|=POLLIN;
            if(d[1-i].from<d[1-i].to) p[i].events|=POLLOUT;
            if(!p[i].events) p[i].fd=-1;
        }
        int n=poll(p,2,200);
        if(n<0 && errno==EINTR) continue;
        if(n<0) break;
        for(int i=0;i<2;i++) {
            if(p[i].revents&(POLLERR|POLLNVAL)) goto done;
            if((p[i].revents&(POLLOUT|POLLHUP)) && d[1-i].from<d[1-i].to) {
                direction *b=&d[1-i];
                ssize_t w=safe_send(fds[i],b->data+b->from,b->to-b->from);
                if(w>0) {b->from+=(size_t)w;atomic_fetch_add(&tcp_bytes,(uint64_t)w);activity=now_ms();}
                else if(w==0 || (errno!=EAGAIN && errno!=EWOULDBLOCK && errno!=EINTR)) goto done;
            }
            if((p[i].revents&(POLLIN|POLLHUP)) && !d[i].eof && d[i].to==0) {
                ssize_t r=recv(fds[i],d[i].data,sizeof(d[i].data),0);
                if(r>0) {d[i].to=(size_t)r;activity=now_ms();}
                else if(r==0) d[i].eof=1;
                else if(errno!=EAGAIN && errno!=EWOULDBLOCK && errno!=EINTR) goto done;
            }
        }
    }
done:
    free(d);
}
static int udp_reply(int client,udp_endpoint *e,const unsigned char *data,size_t n,unsigned long gen) {
    unsigned char header[21]; size_t length;
    uint16_t port;
    if(e->peer.ss_family==AF_INET) {
        struct sockaddr_in *a=(struct sockaddr_in *)&e->peer;
        header[0]=0;memcpy(header+1,&a->sin_addr,4);port=ntohs(a->sin_port);length=5;
    } else if(e->peer.ss_family==AF_INET6) {
        struct sockaddr_in6 *a=(struct sockaddr_in6 *)&e->peer;
        header[0]=1;memcpy(header+1,&a->sin6_addr,16);port=ntohs(a->sin6_port);length=17;
    } else return -1;
    header[length++]=(unsigned char)(port>>8);header[length++]=(unsigned char)port;
    header[length++]=(unsigned char)(n>>8);header[length++]=(unsigned char)n;
    return write_all(client,header,length,gen)==0 && write_all(client,data,n,gen)==0 ? 0 : -1;
}
static void udp_relay(int fd,unsigned long gen) {
    udp_endpoint *ep=calloc(MAX_UDP,sizeof(*ep));
    unsigned char *data=malloc(65535);
    if(!ep || !data) {free(ep);free(data);return;}
    for(int i=0;i<MAX_UDP;i++) ep[i].fd=-1;
    while(alive(gen)) {
        struct pollfd p[MAX_UDP+1]; p[0]=(struct pollfd){fd,POLLIN,0};
        int64_t now=now_ms();
        for(int i=0;i<MAX_UDP;i++) {
            if(ep[i].fd>=0 && now-ep[i].last>UDP_IDLE) {close(ep[i].fd);ep[i].fd=-1;}
            p[i+1]=(struct pollfd){ep[i].fd,POLLIN,0};
        }
        int rc=poll(p,MAX_UDP+1,200);
        if(rc<0 && errno==EINTR) continue;
        if(rc<0 || (p[0].revents&(POLLERR|POLLNVAL))) break;
        /* Consume remote responses BEFORE handling new destinations which can replace slots. */
        for(int i=0;i<MAX_UDP;i++) {
            if(ep[i].fd<0) continue;
            if(p[i+1].revents&POLLIN) {
                ssize_t n=recv(ep[i].fd,data,65535,0);
                if(n>=0) {
                    if(udp_reply(fd,&ep[i],data,(size_t)n,gen)<0) goto done;
                    ep[i].last=now_ms();atomic_fetch_add(&udp_received,1);
                } else if(errno!=EAGAIN && errno!=EWOULDBLOCK && errno!=EINTR) {
                    close(ep[i].fd);ep[i].fd=-1;
                }
            }
            if(ep[i].fd>=0 && (p[i+1].revents&(POLLERR|POLLHUP|POLLNVAL))) {close(ep[i].fd);ep[i].fd=-1;}
        }
        if(p[0].revents&(POLLIN|POLLHUP)) {
            unsigned char type,len[2];destination dest={0};
            if(exact(fd,&type,1,gen)<0 || read_dest(fd,type,1,&dest,gen)<0 || exact(fd,len,2,gen)<0) break;
            size_t size=((unsigned)len[0]<<8)|len[1];
            if(exact(fd,data,size,gen)<0) break;
            if(size>65507 || !dest.port) continue;
            int match=-1,free_slot=-1,oldest=0;
            for(int i=0;i<MAX_UDP;i++) {
                if(ep[i].fd<0) {if(free_slot<0) free_slot=i;continue;}
                if(ep[i].last<ep[oldest].last) oldest=i;
                if(ep[i].dest.port==dest.port && strcmp(ep[i].dest.host,dest.host)==0) {match=i;break;}
            }
            if(match<0) {
                match=free_slot>=0?free_slot:oldest;
                if(ep[match].fd>=0) close(ep[match].fd);
                ep[match].fd=connect_to(&dest,SOCK_DGRAM,gen,&ep[match].peer,&ep[match].peerlen);
                if(ep[match].fd<0) continue;
                ep[match].dest=dest;
            }
            ep[match].last=now_ms();
            ssize_t n=safe_send(ep[match].fd,data,size);
            if(n==(ssize_t)size) atomic_fetch_add(&udp_sent,1);
            else if(n<0 && errno!=EAGAIN && errno!=EWOULDBLOCK && errno!=EINTR) {close(ep[match].fd);ep[match].fd=-1;}
        }
    }
done:
    for(int i=0;i<MAX_UDP;i++) if(ep[i].fd>=0) close(ep[i].fd);
    free(data);free(ep);
}
static void *client_main(void *arg) {
    job j=*(job *)arg; free(arg);
    int fd=j.fd; unsigned long gen=j.gen;
    unsigned char greet[2],methods[255],req[4];
    destination dest={0};
    if(exact(fd,greet,2,gen)<0 || greet[0]!=5 || exact(fd,methods,greet[1],gen)<0) goto done;
    unsigned char selection[2]={5,255};
    for(unsigned i=0;i<greet[1];i++) if(methods[i]==0) selection[1]=0;
    if(write_all(fd,selection,2,gen)<0 || selection[1]) goto done;
    if(exact(fd,req,4,gen)<0 || req[0]!=5 || req[2]!=0) goto done;
    if(req[1]!=1) {reply(fd,7,gen);goto done;}
    if(read_dest(fd,req[3],0,&dest,gen)<0) {reply(fd,8,gen);goto done;}
    if(!strcasecmp(dest.host,MAGIC)) {
        if(reply(fd,0,gen)==0) udp_relay(fd,gen);
    } else {
        int remote=connect_to(&dest,SOCK_STREAM,gen,NULL,NULL);
        if(remote<0) {reply(fd,5,gen);goto done;}
        if(reply(fd,0,gen)==0) tcp_relay(fd,remote,gen);
        close(remote);
    }
done:
    close(fd); atomic_fetch_sub(&clients,1); return NULL;
}
static void *listen_main(void *arg) {
    job j=*(job *)arg;free(arg);
    while(alive(j.gen)) {
        struct pollfd p={j.fd,POLLIN,0};
        int n=poll(&p,1,200);
        if(n<0 && errno==EINTR) continue;
        if(n<0 || (p.revents&(POLLERR|POLLNVAL|POLLHUP))) break;
        if(!(p.revents&POLLIN)) continue;
        int c=accept(j.fd,NULL,NULL);
        if(c<0) continue;
        if(!alive(j.gen) || atomic_load(&clients)>=MAX_CLIENTS || prepare(c)<0) {close(c);continue;}
        low_latency(c);
        job *w=malloc(sizeof(*w));if(!w) {close(c);continue;}
        *w=(job){c,j.gen};atomic_fetch_add(&clients,1);
        pthread_t t;
        pthread_attr_t attr; pthread_attr_init(&attr);
        pthread_attr_setdetachstate(&attr,PTHREAD_CREATE_DETACHED);
        int err=pthread_create(&t,&attr,client_main,w);
        pthread_attr_destroy(&attr);
        if(err) {free(w);close(c);atomic_fetch_sub(&clients,1);}
    }
    if(alive(j.gen)) atomic_store(&generation,0);
    close(j.fd);return NULL;
}
int bridge_start(uint16_t port) {
    if(bridge_running()) return EALREADY;
    if(listener_joinable) {pthread_join(listener_thread,NULL);listener_joinable=0;}
    if(!port) return EINVAL;
    int fd=socket(AF_INET,SOCK_STREAM,0);
    if(fd<0) return errno;
    int yes=1;setsockopt(fd,SOL_SOCKET,SO_REUSEADDR,&yes,sizeof(yes));
    struct sockaddr_in a={0};
#ifdef __APPLE__
    a.sin_len=sizeof(a);
#endif
    a.sin_family=AF_INET;a.sin_port=htons(port);a.sin_addr.s_addr=htonl(INADDR_LOOPBACK);
    if(prepare(fd)<0 || bind(fd,(struct sockaddr *)&a,sizeof(a))<0 || listen(fd,64)<0) {
        int e=errno;close(fd);return e;
    }
    job *j=malloc(sizeof(*j));if(!j) {close(fd);return ENOMEM;}
    unsigned long gen=++next_generation;
    if(!gen) gen=++next_generation;
    *j=(job){fd,gen};
    atomic_store(&generation,gen);
    int e=pthread_create(&listener_thread,NULL,listen_main,j);
    if(e) {atomic_store(&generation,0);free(j);close(fd);return e;}
    listener_joinable=1;return 0;
}
void bridge_stop(void) {
    atomic_store(&generation,0);
    if(listener_joinable) {pthread_join(listener_thread,NULL);listener_joinable=0;}
}
int bridge_running(void) {return atomic_load(&generation)!=0;}
unsigned bridge_clients(void) {return atomic_load(&clients);}
uint64_t bridge_tcp_bytes(void) {return atomic_load(&tcp_bytes);}
uint64_t bridge_udp_sent(void) {return atomic_load(&udp_sent);}
uint64_t bridge_udp_received(void) {return atomic_load(&udp_received);}
