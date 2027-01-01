//go:build android && cgo

#include "jni_helpers.h"

#include <stdlib.h>
#include <string.h>

static JavaVM *cx_vm = NULL;
static jobject cx_vpn = NULL;
static jmethodID cx_protect_method = NULL;
static jmethodID cx_resolve_package_method = NULL;
static jmethodID cx_resolve_uid_method = NULL;
static jmethodID cx_system_dns_method = NULL;
static jmethodID cx_network_info_method = NULL;

static JNIEnv *cx_attach_env(int *attached) {
    *attached = 0;
    if (cx_vm == NULL) {
        return NULL;
    }
    JNIEnv *env = NULL;
    jint rc = (*cx_vm)->GetEnv(cx_vm, (void **)&env, JNI_VERSION_1_6);
    if (rc == JNI_EDETACHED) {
#ifdef __ANDROID__
        if ((*cx_vm)->AttachCurrentThread(cx_vm, &env, NULL) != JNI_OK) {
            return NULL;
        }
#else
        if ((*cx_vm)->AttachCurrentThread(cx_vm, (void **)&env, NULL) != JNI_OK) {
            return NULL;
        }
#endif
        *attached = 1;
        return env;
    }
    return rc == JNI_OK ? env : NULL;
}

static void cx_detach_env(JNIEnv *env, int attached) {
    if (attached && cx_vm != NULL) {
        (*cx_vm)->DetachCurrentThread(cx_vm);
    }
    (void)env;
}

// Callback threads have no Java caller to receive an exception.
static int cx_failed(JNIEnv *env) {
    if (!(*env)->ExceptionCheck(env)) {
        return 0;
    }
    (*env)->ExceptionClear(env);
    return 1;
}

static void cx_clear_refs(JNIEnv *env) {
    if (env != NULL && cx_vpn != NULL) {
        (*env)->DeleteGlobalRef(env, cx_vpn);
    }
    cx_vpn = NULL;
    cx_protect_method = NULL;
    cx_resolve_package_method = NULL;
    cx_resolve_uid_method = NULL;
    cx_system_dns_method = NULL;
    cx_network_info_method = NULL;
}

jint cx_jni_attach(void *raw_env, void *vpn) {
    JNIEnv *env = (JNIEnv *)raw_env;
    if (env == NULL || vpn == NULL) {
        return -1;
    }
    if (cx_vpn != NULL) {
        cx_clear_refs(env);
    }
    if ((*env)->GetJavaVM(env, &cx_vm) != JNI_OK) {
        return -2;
    }
    cx_vpn = (*env)->NewGlobalRef(env, (jobject)vpn);
    if (cx_failed(env) || cx_vpn == NULL) {
        return -3;
    }
    jclass cls = (*env)->GetObjectClass(env, cx_vpn);
    if (cx_failed(env) || cls == NULL) {
        cx_clear_refs(env);
        return -4;
    }
    cx_protect_method = (*env)->GetMethodID(env, cls, "protect", "(I)Z");
    if (cx_protect_method != NULL) {
        cx_resolve_package_method = (*env)->GetMethodID(env, cls, "resolvePackage", "(I)Ljava/lang/String;");
    }
    if (cx_resolve_package_method != NULL) {
        cx_resolve_uid_method = (*env)->GetMethodID(env, cls, "resolveUid", "(ILjava/lang/String;ILjava/lang/String;I)I");
    }
    if (cx_resolve_uid_method != NULL) {
        cx_system_dns_method = (*env)->GetMethodID(env, cls, "systemDns", "()Ljava/lang/String;");
    }
    if (cx_system_dns_method != NULL) {
        // Optional: older services without it just report no interface.
        cx_network_info_method = (*env)->GetMethodID(env, cls, "networkInfo", "()Ljava/lang/String;");
        if (cx_failed(env)) {
            cx_network_info_method = NULL;
        }
    }
    (*env)->DeleteLocalRef(env, cls);
    if (cx_failed(env) || cx_protect_method == NULL || cx_resolve_package_method == NULL ||
        cx_resolve_uid_method == NULL || cx_system_dns_method == NULL) {
        cx_clear_refs(env);
        return -5;
    }
    return 0;
}

void cx_jni_release(void *raw_env) {
    JNIEnv *env = (JNIEnv *)raw_env;
    cx_clear_refs(env);
}

jboolean cx_call_protect(jint fd) {
    if (cx_vm == NULL || cx_vpn == NULL || cx_protect_method == NULL) {
        return JNI_FALSE;
    }
    int attached = 0;
    JNIEnv *env = cx_attach_env(&attached);
    if (env == NULL) {
        return JNI_FALSE;
    }
    jboolean ok = (*env)->CallBooleanMethod(env, cx_vpn, cx_protect_method, fd);
    if (cx_failed(env)) {
        ok = JNI_FALSE;
    }
    cx_detach_env(env, attached);
    return ok;
}

static char *cx_copy_jstring(JNIEnv *env, jstring jstr) {
    if (jstr == NULL) {
        return NULL;
    }
    const char *utf = (*env)->GetStringUTFChars(env, jstr, NULL);
    if (cx_failed(env) || utf == NULL) {
        return NULL;
    }
    char *copy = strdup(utf);
    (*env)->ReleaseStringUTFChars(env, jstr, utf);
    return copy;
}

static char *cx_finish_string_call(JNIEnv *env, jstring result, int attached) {
    if (cx_failed(env)) {
        result = NULL;
    }
    char *copy = cx_copy_jstring(env, result);
    if (result != NULL) {
        (*env)->DeleteLocalRef(env, result);
    }
    cx_detach_env(env, attached);
    return copy;
}

char *cx_call_resolve_package(jint uid) {
    if (cx_vm == NULL || cx_vpn == NULL || cx_resolve_package_method == NULL || uid <= 0) {
        return NULL;
    }
    int attached = 0;
    JNIEnv *env = cx_attach_env(&attached);
    if (env == NULL) {
        return NULL;
    }
    jstring result = (jstring)(*env)->CallObjectMethod(env, cx_vpn, cx_resolve_package_method, uid);
    return cx_finish_string_call(env, result, attached);
}

jint cx_call_resolve_uid(jint protocol, const char *src_ip, jint src_port, const char *dst_ip, jint dst_port) {
    if (cx_vm == NULL || cx_vpn == NULL || cx_resolve_uid_method == NULL || src_ip == NULL) {
        return -1;
    }
    int attached = 0;
    JNIEnv *env = cx_attach_env(&attached);
    if (env == NULL) {
        return -1;
    }
    // Both strings are ASCII IP literals. Do not allocate the second string
    // while an exception from the first allocation is pending.
    jstring j_src = (*env)->NewStringUTF(env, src_ip);
    jstring j_dst = NULL;
    if (!cx_failed(env) && j_src != NULL) {
        j_dst = (*env)->NewStringUTF(env, dst_ip != NULL ? dst_ip : "");
    }
    jint uid = -1;
    if (!cx_failed(env) && j_dst != NULL) {
        uid = (*env)->CallIntMethod(env, cx_vpn, cx_resolve_uid_method, protocol, j_src, src_port, j_dst, dst_port);
        if (cx_failed(env)) {
            uid = -1;
        }
    }
    if (j_src != NULL) {
        (*env)->DeleteLocalRef(env, j_src);
    }
    if (j_dst != NULL) {
        (*env)->DeleteLocalRef(env, j_dst);
    }
    cx_detach_env(env, attached);
    return uid;
}

char *cx_call_network_info(void) {
    if (cx_vm == NULL || cx_vpn == NULL || cx_network_info_method == NULL) {
        return NULL;
    }
    int attached = 0;
    JNIEnv *env = cx_attach_env(&attached);
    if (env == NULL) {
        return NULL;
    }
    jstring result = (jstring)(*env)->CallObjectMethod(env, cx_vpn, cx_network_info_method);
    return cx_finish_string_call(env, result, attached);
}

char *cx_call_system_dns(void) {
    if (cx_vm == NULL || cx_vpn == NULL || cx_system_dns_method == NULL) {
        return NULL;
    }
    int attached = 0;
    JNIEnv *env = cx_attach_env(&attached);
    if (env == NULL) {
        return NULL;
    }
    jstring result = (jstring)(*env)->CallObjectMethod(env, cx_vpn, cx_system_dns_method);
    return cx_finish_string_call(env, result, attached);
}

const jchar *cx_get_string(void *raw_env, void *jstr, jsize *length) {
    JNIEnv *env = (JNIEnv *)raw_env;
    if (env == NULL || jstr == NULL) {
        return NULL;
    }
    *length = (*env)->GetStringLength(env, (jstring)jstr);
    const jchar *chars = (*env)->GetStringChars(env, (jstring)jstr, NULL);
    return cx_failed(env) ? NULL : chars;
}

void cx_release_string(void *raw_env, void *jstr, const jchar *chars) {
    JNIEnv *env = (JNIEnv *)raw_env;
    (*env)->ReleaseStringChars(env, (jstring)jstr, chars);
}

void *cx_new_string(void *raw_env, const jchar *str, jsize length) {
    JNIEnv *env = (JNIEnv *)raw_env;
    // Last JNI call on return to Java: propagate allocation failure rather
    // than turning a failed reload into a null (successful) result.
    return (void *)(*env)->NewString(env, str, length);
}

void cx_free(void *ptr) {
    free(ptr);
}

/* Concord worker threads call back into the VpnService; attach them to the
 * JVM once at thread start. They are long-lived, so never detach here. */
void cx_attach_current_thread(void) {
    int attached = 0;
    (void)cx_attach_env(&attached);
}
