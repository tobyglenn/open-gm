#include "hub_python.h"
#if __has_include(<Python/Python.h>)
#include <Python/Python.h>
#else
#include <Python.h>
#endif
#ifdef __APPLE__
#include <TargetConditionals.h>
#endif
#include <stdlib.h>
#include <string.h>

static PyObject *hub_call = NULL;

/// The error's type and message, without the traceback. Requests carry sign-ins, so nothing here is written to a log.
static char *what_went_wrong(void) {
    PyObject *error = PyErr_GetRaisedException();
    if (!error) return strdup("unknown error");
    PyObject *text = PyUnicode_FromFormat("%s: %S", Py_TYPE(error)->tp_name, error);
    const char *utf8 = text ? PyUnicode_AsUTF8(text) : NULL;
    char *copy = strdup(utf8 ? utf8 : "unknown error");
    Py_XDECREF(text);
    Py_DECREF(error);
    PyErr_Clear();
    return copy;
}

char *opengm_hub_start(const char *home, const char *code, const char *data, const char *key) {
    if (hub_call) return NULL;
    if (!Py_IsInitialized()) {
        PyPreConfig before;
        PyPreConfig_InitIsolatedConfig(&before);
        before.utf8_mode = 1;
        PyStatus status = Py_PreInitialize(&before);
        PyConfig config;
        PyConfig_InitIsolatedConfig(&config);
        config.write_bytecode = 0;
        config.install_signal_handlers = 0;
#if defined(TARGET_OS_IPHONE) && TARGET_OS_IPHONE
        config.use_system_logger = 0;  // nothing it prints goes to the phone's log
#endif
        if (!PyStatus_Exception(status)) status = PyConfig_SetBytesString(&config, &config.home, home);
        if (!PyStatus_Exception(status)) status = Py_InitializeFromConfig(&config);
        PyConfig_Clear(&config);
        if (PyStatus_Exception(status)) return strdup(status.err_msg ? status.err_msg : "Python did not start");
        PyEval_SaveThread();
    }
    PyGILState_STATE gil = PyGILState_Ensure();
    char *problem = NULL;
    PyObject *path = PySys_GetObject("path");  // borrowed
    PyObject *folder = PyUnicode_DecodeFSDefault(code);
    PyObject *hub = NULL, *done = NULL;
    int listed = path && folder ? PySequence_Contains(path, folder) : -1;
    if (listed == 0) listed = PyList_Insert(path, 0, folder) == 0 ? 1 : -1;
    if (listed == 1) hub = PyImport_ImportModule("phone_hub");
    if (hub) done = PyObject_CallMethod(hub, "start", "ss", data, key);
    if (done) hub_call = PyObject_GetAttrString(hub, "call");
    if (!hub_call) problem = what_went_wrong();
    Py_XDECREF(done);
    Py_XDECREF(hub);
    Py_XDECREF(folder);
    PyGILState_Release(gil);
    return problem;
}

char *opengm_hub_call(const char *method, const char *path, const char *body, size_t body_length, const char *revision, int *status, size_t *length) {
    *status = 0;
    *length = 0;
    if (!hub_call) return strdup("");
    PyGILState_STATE gil = PyGILState_Ensure();
    char *answer = NULL;
    PyObject *result = PyObject_CallFunction(hub_call, "ssy#s", method, path, body, (Py_ssize_t)body_length, revision);
    if (result) {
        const char *bytes;
        Py_ssize_t count;
        if (PyArg_ParseTuple(result, "iy#", status, &bytes, &count) && (answer = malloc((size_t)count + 1))) {
            memcpy(answer, bytes, (size_t)count);
            answer[count] = 0;
            *length = (size_t)count;
        }
        Py_DECREF(result);
    }
    if (!answer) {
        *status = 0;
        answer = what_went_wrong();
        *length = strlen(answer);
    }
    PyGILState_Release(gil);
    return answer;
}
