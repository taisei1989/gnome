#pragma once
#include <stddef.h>

// One direct TLS connection. The caller supplies a comma-separated list of validated numeric peers, an HTTPS URL and a bounded buffer.
typedef struct {
    size_t count;
    long status;
    char *content_type;
    char *redirect;
} GnomeHTTPResult;

GnomeHTTPResult gnome_https_get(const char *url, const char *peers, int port, long timeout_ms,
                                unsigned char *body, size_t capacity);
void gnome_http_free(GnomeHTTPResult result);
