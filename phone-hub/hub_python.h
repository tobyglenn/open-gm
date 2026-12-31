// Starts the Python inside the phone app and passes requests to phone_hub.py. Used by the iPhone app and, through JNI, by Android.
#ifndef OPENGM_HUB_PYTHON_H
#define OPENGM_HUB_PYTHON_H
#include <stddef.h>
#ifndef OPENGM_EXPORT
#define OPENGM_EXPORT
#endif

/// `home` holds lib/python3.14, `code` the Hub and its packages. Returns NULL when it runs, or why it doesn't. Free the text.
/// Call it once, before any request, and wait for it to return.
OPENGM_EXPORT char *opengm_hub_start(const char *home, const char *code, const char *data, const char *key);

/// One request, from any thread but the main one. Returns the answer's bytes, which the caller frees. Status 0 means the Hub failed.
OPENGM_EXPORT char *opengm_hub_call(const char *method, const char *path, const char *body, size_t body_length, const char *revision, int *status, size_t *length);
#endif
