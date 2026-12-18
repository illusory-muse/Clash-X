#include "jni_helpers.h"

#include <stdlib.h>
#include <string.h>

static JavaVM *cx_vm = NULL;
static jobject cx_vpn = NULL;
static jmethodID cx_protect_method = NULL;

jint cx_jni_attach(void *raw_env, void *vpn) {
    JNIEnv *env = (JNIEnv *)raw_env;
    if (env == NULL || vpn == NULL) {
        return -1;
    }
    if (cx_vpn != NULL) {
        (*env)->DeleteGlobalRef(env, cx_vpn);
        cx_vpn = NULL;
        cx_protect_method = NULL;
    }
    if ((*env)->GetJavaVM(env, &cx_vm) != JNI_OK) {
        return -2;
    }
    cx_vpn = (*env)->NewGlobalRef(env, (jobject)vpn);
    if (cx_vpn == NULL) {
        return -3;
    }
    jclass cls = (*env)->GetObjectClass(env, cx_vpn);
    if (cls == NULL) {
        return -4;
    }
    cx_protect_method = (*env)->GetMethodID(env, cls, "protect", "(I)Z");
    (*env)->DeleteLocalRef(env, cls);
    if (cx_protect_method == NULL) {
        return -5;
    }
    return 0;
}

void cx_jni_release(void *raw_env) {
    JNIEnv *env = (JNIEnv *)raw_env;
    if (env != NULL && cx_vpn != NULL) {
        (*env)->DeleteGlobalRef(env, cx_vpn);
    }
    cx_vpn = NULL;
    cx_protect_method = NULL;
}

jboolean cx_call_protect(jint fd) {
    if (cx_vm == NULL || cx_vpn == NULL || cx_protect_method == NULL) {
        return JNI_FALSE;
    }
    JNIEnv *env = NULL;
    jint rc = (*cx_vm)->GetEnv(cx_vm, (void **)&env, JNI_VERSION_1_6);
    int attached = 0;
    if (rc == JNI_EDETACHED) {
#ifdef __ANDROID__
        if ((*cx_vm)->AttachCurrentThread(cx_vm, &env, NULL) != JNI_OK) {
            return JNI_FALSE;
        }
#else
        if ((*cx_vm)->AttachCurrentThread(cx_vm, (void **)&env, NULL) != JNI_OK) {
            return JNI_FALSE;
        }
#endif
        attached = 1;
    } else if (rc != JNI_OK) {
        return JNI_FALSE;
    }
    jboolean ok = (*env)->CallBooleanMethod(env, cx_vpn, cx_protect_method, fd);
    if ((*env)->ExceptionCheck(env)) {
        (*env)->ExceptionClear(env);
        ok = JNI_FALSE;
    }
    if (attached) {
        (*cx_vm)->DetachCurrentThread(cx_vm);
    }
    return ok;
}

char *cx_get_string(void *raw_env, void *jstr) {
    JNIEnv *env = (JNIEnv *)raw_env;
    if (env == NULL || jstr == NULL) {
        return NULL;
    }
    const char *utf = (*env)->GetStringUTFChars(env, (jstring)jstr, NULL);
    if (utf == NULL) {
        return NULL;
    }
    char *copy = strdup(utf);
    (*env)->ReleaseStringUTFChars(env, (jstring)jstr, utf);
    return copy;
}

void *cx_new_string(void *raw_env, const char *str) {
    JNIEnv *env = (JNIEnv *)raw_env;
    if (env == NULL || str == NULL) {
        return NULL;
    }
    return (void *)(*env)->NewStringUTF(env, str);
}

void cx_free(void *ptr) {
    free(ptr);
}
