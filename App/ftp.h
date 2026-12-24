#ifndef PKG_DROP_FTP_H
#define PKG_DROP_FTP_H
#include <stdint.h>
#include <stddef.h>

/* Return true from cancel to abort. Progress is called from worker thread. */
typedef int (*ftp_cancel_fn)(void *);
typedef void (*ftp_progress_fn)(void *,uint64_t,uint64_t,const char *);
typedef struct {
    const char *host;
    int port;
    const char *username;
    const char *password;
    const char *directory;
    ftp_cancel_fn cancel;
    ftp_progress_fn progress;
    void *context;
} ftp_options;

/* Return 0 on success, -1 on failure. A human-readable result is written to message. */
int ftp_test(const ftp_options *, char *message, size_t message_len);
int ftp_upload(const ftp_options *,const char *local_file,const char *remote_name,
               char *message,size_t message_len);
#endif
