#pragma once

#include <jni.h>

jint cx_jni_attach(void *env, void *vpn);
void cx_jni_release(void *env);
jboolean cx_call_protect(jint fd);
char *cx_call_resolve_package(jint uid);
jint cx_call_resolve_uid(jint protocol, const char *src_ip, jint src_port, const char *dst_ip, jint dst_port);
char *cx_call_system_dns(void);
char *cx_call_network_info(void);
const jchar *cx_get_string(void *env, void *jstr, jsize *length);
void cx_release_string(void *env, void *jstr, const jchar *chars);
void *cx_new_string(void *env, const jchar *str, jsize length);
void cx_free(void *ptr);
void cx_attach_current_thread(void);
