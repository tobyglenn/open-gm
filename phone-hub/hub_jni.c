// What com.opengm.voice.PhoneHub calls. Text crosses as UTF-8 bytes, because JNI's own text format is not UTF-8.
#include <jni.h>
#include <stdlib.h>
#include <string.h>
#include "hub_python.h"

static char *copy(JNIEnv *env, jbyteArray from) {
    jsize size = from ? (*env)->GetArrayLength(env, from) : 0;
    char *to = malloc((size_t)size + 1);
    if (!to) abort();
    if (size) (*env)->GetByteArrayRegion(env, from, 0, size, (jbyte *)to);
    to[size] = 0;
    return to;
}

static jbyteArray bytes(JNIEnv *env, const char *from, size_t size) {
    jbyteArray to = (*env)->NewByteArray(env, (jsize)size);
    if (to) (*env)->SetByteArrayRegion(env, to, 0, (jsize)size, (const jbyte *)from);
    return to;
}

JNIEXPORT jbyteArray JNICALL Java_com_opengm_voice_PhoneHub_start0(JNIEnv *env, jclass type, jbyteArray home, jbyteArray code, jbyteArray data, jbyteArray key) {
    char *a = copy(env, home), *b = copy(env, code), *c = copy(env, data), *d = copy(env, key);
    char *problem = opengm_hub_start(a, b, c, d);
    memset(d, 0, strlen(d));
    free(a); free(b); free(c); free(d);
    jbyteArray result = problem ? bytes(env, problem, strlen(problem)) : NULL;
    free(problem);
    return result;
}

JNIEXPORT jbyteArray JNICALL Java_com_opengm_voice_PhoneHub_call0(JNIEnv *env, jclass type, jbyteArray method, jbyteArray path, jbyteArray body, jbyteArray revision, jintArray status) {
    char *a = copy(env, method), *b = copy(env, path), *c = copy(env, body), *d = copy(env, revision);
    size_t sent = body ? (size_t)(*env)->GetArrayLength(env, body) : 0, length = 0;
    int code = 0;
    char *answer = opengm_hub_call(a, b, body ? c : NULL, sent, d, &code, &length);
    memset(c, 0, sent);
    free(a); free(b); free(c); free(d);
    jbyteArray result = bytes(env, answer, length);
    free(answer);
    jint value = code;
    (*env)->SetIntArrayRegion(env, status, 0, 1, &value);
    return result;
}
