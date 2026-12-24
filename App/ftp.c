#define _POSIX_C_SOURCE 200809L
#ifdef __APPLE__
#define _DARWIN_C_SOURCE
#endif
#include "ftp.h"
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <netdb.h>
#include <poll.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

typedef struct {
    const ftp_options *o;
    int ctl;
    struct sockaddr_storage peer;
    socklen_t plen;
    char last[2048];
} session;
static int64_t ms(void) {
    struct timespec t; clock_gettime(CLOCK_MONOTONIC,&t);
    return (int64_t)t.tv_sec*1000+t.tv_nsec/1000000;
}
static void say(char *out,size_t n,const char *fmt,...) {
    if(!out || !n)return;
    va_list a;va_start(a,fmt);vsnprintf(out,n,fmt,a);va_end(a);
}
static int cancelled(session *s) {return s->o->cancel && s->o->cancel(s->o->context);}
static void progress(session *s,uint64_t done,uint64_t all,const char *stage) {
    if(s->o->progress)s->o->progress(s->o->context,done,all,stage);
}
static int valid(const char *x,size_t max) {
    if(!x || strlen(x)>max)return 0;
    for(const unsigned char *p=(const unsigned char *)x;*p;p++)
        if(*p<32 || *p==127)return 0;
    return 1;
}
static int options_valid(const ftp_options *o) {
    return o && o->port>0 && o->port<=65535 && valid(o->host,128) && *o->host &&
        valid(o->username,128) && valid(o->password,128) && valid(o->directory,512) &&
        o->directory[0]=='/';
}
static int configure(int fd) {
    int flags=fcntl(fd,F_GETFL);
    if(flags<0 || fcntl(fd,F_SETFL,flags|O_NONBLOCK)<0)return -1;
    fcntl(fd,F_SETFD,FD_CLOEXEC);
#ifdef SO_NOSIGPIPE
    int yes=1;setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&yes,sizeof(yes));
#endif
    return 0;
}
static int wait_fd(session *s,int fd,short events,int64_t deadline) {
    while(!cancelled(s) && ms()<deadline) {
        struct pollfd p={fd,events,0};
        int n=poll(&p,1,200);
        if(n>0) {if(p.revents&(events|POLLHUP|POLLERR))return 0;return -1;}
        if(n<0 && errno!=EINTR)return -1;
    }
    errno=cancelled(s)?ECANCELED:ETIMEDOUT;return -1;
}
static int connect_addr(session *s,const struct sockaddr *a,socklen_t n) {
    int fd=socket(a->sa_family,SOCK_STREAM,0);
    if(fd<0)return -1;
    if(configure(fd)<0){close(fd);return -1;}
    int b=512*1024;
    setsockopt(fd,SOL_SOCKET,SO_SNDBUF,&b,sizeof(b));
    int r=connect(fd,a,n);
    if(r<0 && errno==EINPROGRESS && wait_fd(s,fd,POLLOUT,ms()+15000)==0) {
        int e=0;socklen_t len=sizeof(e);
        if(getsockopt(fd,SOL_SOCKET,SO_ERROR,&e,&len)==0 && !e)r=0;
        else errno=e?e:ECONNREFUSED;
    }
    if(r<0 || cancelled(s)){close(fd);return -1;}
    return fd;
}
static ssize_t send_safe(int fd,const void *p,size_t n) {
#ifdef MSG_NOSIGNAL
    return send(fd,p,n,MSG_NOSIGNAL);
#else
    return send(fd,p,n,0);
#endif
}
static int send_all(session *s,int fd,const void *buf,size_t n,int idle_ms) {
    const unsigned char *p=buf;
    int64_t deadline=ms()+idle_ms;
    while(n) {
        if(wait_fd(s,fd,POLLOUT,deadline)<0)return -1;
        ssize_t count=send_safe(fd,p,n);
        if(count>0){p+=count;n-=(size_t)count;deadline=ms()+idle_ms;}
        else if(count==0 || (errno!=EAGAIN && errno!=EWOULDBLOCK && errno!=EINTR))return -1;
    }
    return 0;
}
static int line(session *s,char *out,size_t len,int64_t deadline) {
    size_t n=0;
    for(;;) {
        if(wait_fd(s,s->ctl,POLLIN,deadline)<0)return -1;
        char c;
        ssize_t r=recv(s->ctl,&c,1,0);
        if(r>0) {
            if(c=='\n'){out[n]=0;return 0;}
            if(c!='\r') {if(n+1>=len)return -1;out[n++]=c;}
        } else if(r==0 || (errno!=EAGAIN && errno!=EWOULDBLOCK && errno!=EINTR))return -1;
    }
}
static int code_of(const char *l) {
    if(strlen(l)<3 || l[0]<'0'||l[0]>'9'||l[1]<'0'||l[1]>'9'||l[2]<'0'||l[2]>'9')return -1;
    return (l[0]-'0')*100+(l[1]-'0')*10+l[2]-'0';
}
static int response(session *s,int timeout_ms) {
    int64_t deadline=ms()+timeout_ms;
    s->last[0]=0;
    if(line(s,s->last,sizeof(s->last),deadline)<0){s->last[0]=0;return -1;}
    int code=code_of(s->last);
    if(code<0)return -1;
    if(s->last[3]=='-') {
        for(int i=0;i<200;i++) {
            if(line(s,s->last,sizeof(s->last),deadline)<0)return -1;
            if(code_of(s->last)==code && s->last[3]==' ')return code;
        }
        return -1;
    }
    return code;
}
static int command(session *s,const char *verb,const char *param) {
    char buf[1024];int n=param?snprintf(buf,sizeof(buf),"%s %s\r\n",verb,param):snprintf(buf,sizeof(buf),"%s\r\n",verb);
    if(n<0 || (size_t)n>=sizeof(buf) || send_all(s,s->ctl,buf,(size_t)n,15000)<0)return -1;
    return response(s,30000);
}
static void close_session(session *s) {
    if(s->ctl>=0){close(s->ctl);s->ctl=-1;}
}
static int login(session *s,char *msg,size_t len) {
    char p[8];snprintf(p,sizeof(p),"%d",s->o->port);
    struct addrinfo hints={0},*ai=NULL;
    hints.ai_family=AF_UNSPEC;hints.ai_socktype=SOCK_STREAM;hints.ai_flags=AI_NUMERICHOST;
    if(getaddrinfo(s->o->host,p,&hints,&ai)) {
        say(msg,len,"Enter the PS4's numeric IP address, such as 192.168.1.50.");return -1;
    }
    s->ctl=-1;
    for(struct addrinfo *a=ai;a&&!cancelled(s);a=a->ai_next) {
        s->ctl=connect_addr(s,a->ai_addr,a->ai_addrlen);
        if(s->ctl>=0){s->plen=sizeof(s->peer);if(getpeername(s->ctl,(struct sockaddr *)&s->peer,&s->plen)==0)break;close_session(s);}
    }
    freeaddrinfo(ai);
    if(s->ctl<0) {say(msg,len,"Can't connect. Check PS4 IP, GoldHEN FTP, local network permission and Wi-Fi.");return -1;}
    int c=response(s,30000);
    if(c==120)c=response(s,30000);
    if(c!=220){say(msg,len,"FTP greeting failed (%d).",c);return -1;}
    c=command(s,"USER",*s->o->username?s->o->username:"anonymous");
    if(c==331)c=command(s,"PASS",s->o->password);
    if(c!=230){say(msg,len,"FTP login failed (%d). Check username/password.",c);return -1;}
    c=command(s,"TYPE","I");
    if(c!=200){say(msg,len,"FTP server refused binary transfer mode (%d).",c);return -1;}
    return 0;
}
static int cwd(session *s,int create,char *msg,size_t len) {
    int c=command(s,"CWD",s->o->directory);
    if(c==250)return 0;
    if(create && c==550 && !strcmp(s->o->directory,"/data/pkg")) {
        int result=command(s,"MKD","/data/pkg");
        if(result>=200 && result<600 && !cancelled(s)) {
            c=command(s,"CWD","/data/pkg");
            if(c==250)return 0;
        }
    }
    say(msg,len,"Cannot open folder %s (FTP %d): %.240s",s->o->directory,c,s->last);
    return -1;
}
static int passive(session *s,char *msg,size_t len) {
    int port=0,c=command(s,"EPSV",NULL);
    if(c==229) {
        char *p=strchr(s->last,'(');
        if(p && p[1] && p[2]==p[1] && p[3]==p[1]) {
            char *end=NULL;long value=strtol(p+4,&end,10);
            if(end && end!=p+4 && *end==p[1] && value>0 && value<=65535)port=(int)value;
        }
    }
    if(!port && !cancelled(s)) {
        c=command(s,"PASV",NULL);
        if(c==227) {
            char *p=strchr(s->last,'(');unsigned a,b,d,e,h,l;
            if(p && sscanf(p+1,"%u,%u,%u,%u,%u,%u",&a,&b,&d,&e,&h,&l)==6 &&
               a<=255 && b<=255 && d<=255 && e<=255 && h<=255 && l<=255)port=(int)(h*256+l);
        }
    }
    if(!port){say(msg,len,"FTP server did not provide a passive data port (%d).",c);return -1;}
    /* Never trust the host address returned by PASV. Connect to the existing control peer. */
    struct sockaddr_storage addr=s->peer;
    if(addr.ss_family==AF_INET)((struct sockaddr_in *)&addr)->sin_port=htons((uint16_t)port);
    else if(addr.ss_family==AF_INET6)((struct sockaddr_in6 *)&addr)->sin6_port=htons((uint16_t)port);
    else return -1;
    int fd=connect_addr(s,(struct sockaddr *)&addr,s->plen);
    if(fd<0)say(msg,len,"Can't open the FTP data connection.");
    return fd;
}
int ftp_test(const ftp_options *o,char *message,size_t len) {
    if(!options_valid(o)){say(message,len,"Invalid FTP settings.");return -1;}
    session s={.o=o,.ctl=-1};
    int r=login(&s,message,len);
    if(!r) {
        if(!cwd(&s,0,message,len))say(message,len,"Connected. Folder %s is accessible; write access is checked during upload.",o->directory);
        else say(message,len,"FTP login works. Folder %s is not accessible yet; upload can create /data/pkg if missing.",o->directory);
    }
    close_session(&s);
    return r;
}
int ftp_upload(const ftp_options *o,const char *local_file,const char *remote_name,char *message,size_t len) {
    if(!options_valid(o) || !valid(remote_name,200) || !*remote_name ||
       strchr(remote_name,'/') || strchr(remote_name,'\\') || !strcmp(remote_name,".") || !strcmp(remote_name,"..")) {
        say(message,len,"Invalid FTP settings or remote file name.");return -1;
    }
    int local=open(local_file,O_RDONLY);
    if(local<0){say(message,len,"Cannot open the selected file. Make sure it is downloaded in Files.");return -1;}
    struct stat st;
    if(fstat(local,&st)<0 || !S_ISREG(st.st_mode) || st.st_size<=0) {
        close(local);say(message,len,"Choose a non-empty regular file.");return -1;
    }
    uint64_t total=(uint64_t)st.st_size,done=0;
    session s={.o=o,.ctl=-1};
    int data=-1,ok=-1,started=0,renamed=0;
    char absolute[768],temporary[768],relative[240];
    size_t dlen=strlen(o->directory);
    while(dlen>1 && o->directory[dlen-1]=='/')dlen--;
    snprintf(absolute,sizeof(absolute),"%.*s%s%s",(int)dlen,o->directory,dlen==1?"":"/",remote_name);
    snprintf(relative,sizeof(relative),"%s.part",remote_name);
    snprintf(temporary,sizeof(temporary),"%.*s%s%s",(int)dlen,o->directory,dlen==1?"":"/",relative);
    const char *final_path=absolute,*temp=temporary;
    char first_reply[256]={0};
    unsigned char *buffer=malloc(256*1024);
    if(!buffer){close(local);say(message,len,"Not enough memory.");return -1;}
    progress(&s,0,total,"Connecting");
    if(login(&s,message,len)<0 || cwd(&s,1,message,len)<0)goto out;
    if(cancelled(&s))goto out;
    int c=-1;
    /* Some console FTP servers mishandle one of absolute/relative STOR paths.
       Retry only a definitive refusal before sending any bytes, on a fresh login. */
    for(int attempt=0;attempt<2;attempt++) {
        if(attempt) {
            final_path=remote_name;temp=relative;
            if(login(&s,message,len)<0 || cwd(&s,1,message,len)<0)goto out;
        }
        if(cancelled(&s))goto out;
        c=command(&s,"SIZE",final_path);
        if(c==213){say(message,len,"Destination file already exists. Select the file again to generate a new name.");goto out;}
        if(c<0){say(message,len,"FTP connection lost while checking destination.");goto out;}
        c=command(&s,"SIZE",temp);
        if(c==213){say(message,len,"A partial file with this name already exists. Retry with a new name.");goto out;}
        if(c<0){say(message,len,"FTP connection lost while checking temporary path.");goto out;}
        data=passive(&s,message,len);
        if(data<0)goto out;
        c=command(&s,"STOR",temp);
        if(c==125 || c==150)break;
        if(!attempt && (c==550 || c==553 || c==501)) {
            snprintf(first_reply,sizeof(first_reply),"%.250s",s.last);
            close(data);data=-1;close_session(&s);
            progress(&s,0,total,"Retrying compatible upload path");
            continue;
        }
        if(attempt)say(message,len,"PS4 refused STOR %s. FTP %d: %.240s. Absolute-path reply: %.250s. Check %s permissions and free storage.",temp,c,s.last,first_reply,o->directory);
        else say(message,len,"PS4 refused STOR %s. FTP %d: %.240s. Check folder access, free storage or FTP connection.",temp,c,s.last);
        goto out;
    }
    started=1;
    progress(&s,0,total,"Uploading");
    int64_t last=ms();
    while(done<total && !cancelled(&s)) {
        size_t want=(total-done)>256*1024?256*1024:(size_t)(total-done);
        ssize_t n=read(local,buffer,want);
        if(n<0 && errno==EINTR)continue;
        if(n<=0){say(message,len,"Selected file could not be read completely.");goto out;}
        if(send_all(&s,data,buffer,(size_t)n,30000)<0){say(message,len,"Upload stalled or connection closed.");goto out;}
        done+=(uint64_t)n;
        if(ms()-last>=250 || done==total){progress(&s,done,total,"Uploading");last=ms();}
    }
    if(cancelled(&s))goto out;
    shutdown(data,SHUT_WR);close(data);data=-1;
    progress(&s,done,total,"Waiting for PS4");
    c=response(&s,120000);
    if(c!=226 && c!=250){say(message,len,"PS4 did not confirm a complete transfer (FTP %d): %.240s",c,s.last);goto out;}
    c=command(&s,"SIZE",temp);
    int verified=0;
    if(c==213) {
        char *end=NULL;unsigned long long bytes=strtoull(s.last+4,&end,10);
        if(end==s.last+4 || bytes!=total){say(message,len,"PS4 file size does not match. The partial file was not renamed.");goto out;}
        verified=1;
    } else if(c<0){say(message,len,"Could not finish remote size check.");goto out;}
    if(cancelled(&s))goto out;
    c=command(&s,"RNFR",temp);
    if(c!=350){say(message,len,"Upload finished but PS4 refused to rename the .part file (FTP %d): %.240s",c,s.last);goto out;}
    c=command(&s,"RNTO",final_path);
    if(c!=250){say(message,len,"Upload finished but final rename failed (FTP %d): %.240s",c,s.last);goto out;}
    renamed=1;ok=0;
    say(message,len,"Uploaded to %s/%s. %s.",o->directory,remote_name,
        verified?"Remote file size verified":"Server confirmed completion; SIZE unavailable");
    progress(&s,total,total,"Complete");
out:
    if(data>=0)close(data);
    /* A cancelled or interrupted server may still have a partial .part file.
       Don't send cleanup commands on a possibly desynchronized control channel. */
    close_session(&s);close(local);free(buffer);
    if(ok && cancelled(&s))say(message,len,"Cancelled. A partial .part file may remain on the PS4.");
    else if(ok && started && !renamed && message && len) {
        size_t used=strlen(message);
        if(used<len-1)snprintf(message+used,len-used," A .part file may remain.");
    }
    return ok;
}
