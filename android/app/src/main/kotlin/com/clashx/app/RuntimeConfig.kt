package com.clashx.app

import java.io.File

private val TOP_LEVEL_IPV6 = Regex("^ipv6:[ \\t]*[\"']?([A-Za-z]+)[\"']?[ \\t]*(?:#.*)?$")
private val IPV6_TRUE = setOf("true", "yes", "on", "y")
private val IPV6_FALSE = setOf("false", "no", "off", "n")

private fun runtimeIpv6Enabled(lines: Sequence<String>): Boolean {
    for (line in lines) {
        val value = TOP_LEVEL_IPV6.matchEntire(line)?.groupValues?.get(1)?.lowercase() ?: continue
        if (value in IPV6_TRUE) return true
        if (value in IPV6_FALSE) return false
    }
    return false
}

/** Reads the unindented top-level ipv6 switch emitted by the runtime builder.
 * Legacy v0.8.9 snapshots may carry quoted YAML 1.1 booleans from the encoder. */
internal fun runtimeIpv6Enabled(yaml: String): Boolean = runtimeIpv6Enabled(yaml.lineSequence())

internal fun runtimeIpv6Enabled(file: File): Boolean =
    file.useLines(Charsets.UTF_8) { runtimeIpv6Enabled(it) }
