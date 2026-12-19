#pragma once

#include <jni.h>

jint cx_jni_attach(void *env, void *vpn);
void cx_jni_release(void *env);
jboolean cx_call_protect(jint fd);
char *cx_call_resolve_package(jint uid);
jint cx_call_resolve_uid(jint protocol, const char *src_ip, jint src_port, const char *dst_ip, jint dst_port);
char *cx_call_system_dns(void);
char *cx_get_string(void *env, void *jstr);
void *cx_new_string(void *env, const char *str);
void cx_free(void *ptr);
