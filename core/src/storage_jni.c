// The singleton holds the application context only. Use JNI byte arrays for
// UTF-8 metadata (including supplementary characters), never for file data.
#include <jni.h>
#include <stdint.h>
#include <stdlib.h>
#include <stdatomic.h>

static _Atomic(JavaVM *) vm;
static jobject transfer;
static jmethodID storage;

int ft_bind(JNIEnv *env, jobject instance) {
    // Called under @Synchronized from Transfer.configureStorage.
    if (atomic_load(&vm)) return 1;
    JavaVM *current = NULL;
    if ((*env)->GetJavaVM(env, &current) != JNI_OK) return 0;
    jclass cls = (*env)->GetObjectClass(env, instance);
    if (!cls) return 0;
    storage = (*env)->GetMethodID(env, cls, "storage", "([B)[B");
    (*env)->DeleteLocalRef(env, cls);
    if (!storage) return 0;
    transfer = (*env)->NewGlobalRef(env, instance);
    if (!transfer) return 0;
    atomic_store(&vm, current);
    return 1;
}

void *ft_call(const uint8_t *data, int32_t len, int32_t *out_len) {
    JavaVM *current = atomic_load(&vm);
    if (!current) return NULL;
    JNIEnv *env = NULL;
    jint state = (*current)->GetEnv(current, (void **)&env, JNI_VERSION_1_6);
    if (state == JNI_EDETACHED) {
        if ((*current)->AttachCurrentThread(current, &env, NULL) != JNI_OK) return NULL;
    } else if (state != JNI_OK) return NULL;
    void *bytes = NULL;
    jbyteArray result = NULL, request = (*env)->NewByteArray(env, len);
    if (!request) goto done;
    (*env)->SetByteArrayRegion(env, request, 0, len, (const jbyte *)data);
    if ((*env)->ExceptionCheck(env)) goto done;
    result = (*env)->CallObjectMethod(env, transfer, storage, request);
    if ((*env)->ExceptionCheck(env) || !result) goto done;
    *out_len = (*env)->GetArrayLength(env, result);
    bytes = malloc(*out_len);
    if (bytes) (*env)->GetByteArrayRegion(env, result, 0, *out_len, bytes);
done:
    if ((*env)->ExceptionCheck(env)) {
        (*env)->ExceptionClear(env);
        free(bytes);
        bytes = NULL;
    }
    if (request) (*env)->DeleteLocalRef(env, request);
    if (result) (*env)->DeleteLocalRef(env, result);
    if (state == JNI_EDETACHED) (*current)->DetachCurrentThread(current);
    return bytes;
}

void ft_free(void *p) { free(p); }
