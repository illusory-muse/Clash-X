package com.clashx.app

// Run with scripts/test_android_runtime.sh.
import java.io.File

fun main() {
    check(runtimeIpv6Enabled("\u0000CX1 local\nmode: rule\nipv6: true\nrules: []\n"))
    check(!runtimeIpv6Enabled("\u0000CX1 subscription\nipv6: false\n"))
    check(!runtimeIpv6Enabled("mode: rule\ndns:\n  ipv6: true\n"))
    check(!runtimeIpv6Enabled("mode: rule\n"))
    check(runtimeIpv6Enabled("ipv6: true # inherited\r\n"))
    check(runtimeIpv6Enabled("ipv6: \"yes\"\n"))
    check(runtimeIpv6Enabled("ipv6: on\n"))
    check(!runtimeIpv6Enabled("ipv6: \"no\"\n"))
    check(!runtimeIpv6Enabled("ipv6: 1\n"))
    val temp = File.createTempFile("clashx-config-", ".yaml")
    try {
        temp.writeText("mode: rule\nipv6: true\nrules: []\n")
        check(runtimeIpv6Enabled(temp))
        temp.writeText("mode: rule\nipv6: false\nrules: []\n")
        check(!runtimeIpv6Enabled(temp))
    } finally {
        temp.delete()
    }
}
