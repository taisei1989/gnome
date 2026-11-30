#include "CPinnedHTTPS.h"
#include <curl/curl.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>

struct buffer {
    unsigned char *bytes;
    size_t capacity, count;
};

static size_t receive(char *data, size_t size, size_t n, void *userdata) {
    struct buffer *out = userdata;
    size_t count = size * n;
    size_t left = out->capacity - out->count;
    size_t take = count < left ? count : left;
    memcpy(out->bytes + out->count, data, take);
    out->count += take;
    return take;
}

GnomeHTTPResult gnome_https_get(const char *url, const char *peers, int port, long timeout_ms,
                                unsigned char *body, size_t capacity) {
    GnomeHTTPResult result = {0};
    char target[64];
    char *mapping = NULL;
    if (port <= 0 || port > 65535 || !peers[0] || timeout_ms <= 0) return result;
    // A fresh permanent DNS-cache entry gives libcurl every approved IPv4/IPv6 candidate for fallback.
    // The connection-only name is fixed, independent of URL parsing, and never changes the original TLS name.
    snprintf(target, sizeof target, "::preview-peer.invalid:%d", port);
    if (asprintf(&mapping, "preview-peer.invalid:%d:%s", port, peers) < 0) return result;
    CURL *curl = curl_easy_init();
    struct curl_slist *route = curl_slist_append(NULL, target);
    struct curl_slist *answers = curl_slist_append(NULL, mapping);
    free(mapping);
    struct buffer buffer = {body, capacity, 0};
    if (!curl || !route || !answers) goto done;
    // The wildcard route binds every connection to the approved peers without changing TLS SNI, certificate
    // verification or the HTTP Host. Each hop gets a fresh handle with no proxy, cookies or connection reuse.
#define SET(option, value) if (curl_easy_setopt(curl, option, value) != CURLE_OK) goto done
    SET(CURLOPT_URL, url);
    SET(CURLOPT_PROTOCOLS_STR, "https");
    SET(CURLOPT_CONNECT_TO, route);
    SET(CURLOPT_RESOLVE, answers);
    SET(CURLOPT_PROXY, "");
    SET(CURLOPT_FOLLOWLOCATION, 0L);
    SET(CURLOPT_SSLVERSION, (long)CURL_SSLVERSION_TLSv1_2);
    SET(CURLOPT_NOSIGNAL, 1L);
    SET(CURLOPT_TIMEOUT_MS, timeout_ms);
    SET(CURLOPT_USERAGENT, "Mozilla/5.0 Gnome");
    SET(CURLOPT_ACCEPT_ENCODING, "");
    SET(CURLOPT_WRITEFUNCTION, receive);
    SET(CURLOPT_WRITEDATA, &buffer);
#undef SET
    CURLcode code = curl_easy_perform(curl);
    if (code == CURLE_OK || (code == CURLE_WRITE_ERROR && buffer.count == capacity) ||
        ((code == CURLE_OPERATION_TIMEDOUT || code == CURLE_PARTIAL_FILE) && buffer.count)) {
        char *type = NULL, *next = NULL;
        curl_easy_getinfo(curl, CURLINFO_RESPONSE_CODE, &result.status);
        curl_easy_getinfo(curl, CURLINFO_CONTENT_TYPE, &type);
        curl_easy_getinfo(curl, CURLINFO_REDIRECT_URL, &next);
        result.count = buffer.count;
        if (type) result.content_type = strdup(type);
        if (next) result.redirect = strdup(next);
    }
done:
    if (curl) curl_easy_cleanup(curl);
    curl_slist_free_all(route);
    curl_slist_free_all(answers);
    return result;
}

void gnome_http_free(GnomeHTTPResult result) {
    free(result.content_type);
    free(result.redirect);
}
