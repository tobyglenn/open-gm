package com.opengm.voice

import org.json.JSONObject
import java.net.URI
import java.net.URLDecoder

/** Manager traffic always uses HTTPS. A local Gym Monster uses Encrypted Wi-Fi unless the person turns it off. */
object AddressPolicy {
    private val label = Regex("[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?")

    fun local(host: String): Boolean {
        val name = host.lowercase()
        if (name.startsWith("[") && name.endsWith("]")) {
            val literal = name.substring(1, name.length - 1)
            if (!literal.matches(Regex("[0-9a-f:]+")) || literal.count { it == ':' } < 2) return false
            // Only a literal can reach this call. Do not perform DNS lookups on the UI thread.
            val addr = runCatching { java.net.InetAddress.getByName(literal) }.getOrNull() ?: return false
            return addr is java.net.Inet6Address && (addr.isLoopbackAddress || addr.isLinkLocalAddress ||
                (addr.address[0].toInt() and 0xfe) == 0xfc)
        }
        if (name.all { it.isDigit() || it == '.' }) {
            val octets = name.split('.')
            if (octets.size != 4 || octets.any { it.isEmpty() || it.length > 3 || it.length > 1 && it.startsWith('0') }) return false
            val parts = octets.map { it.toIntOrNull() ?: return false }
            if (parts.any { it !in 0..255 }) return false
            val (a, b) = parts
            return a == 10 || a == 127 || a == 172 && b in 16..31 || a == 192 && b == 168 || a == 169 && b == 254
        }
        if (name.length > 253 || !name.split('.').all { it.matches(label) }) return false
        return name.endsWith(".local") || name.endsWith(".home.arpa") ||
            ('.' !in name && name.any { it in 'a'..'z' } && !name.startsWith("0x"))
    }

    fun valid(url: String): Boolean {
        val u = runCatching { URI(url) }.getOrNull() ?: return false
        if (u.host.isNullOrBlank() || u.rawUserInfo != null || u.rawQuery != null || u.rawFragment != null ||
            u.rawAuthority.endsWith(':') || u.port != -1 && u.port !in 1..65535 ||
            u.rawPath.contains('%') || u.path.contains('\\') || u.path.split('/').any { it == "." || it == ".." }) return false
        return u.scheme.equals("https", true)
    }

    private val filters = Regex("[a-z_]{1,30}=[A-Za-z0-9._~%+-]{0,300}(&[a-z_]{1,30}=[A-Za-z0-9._~%+-]{0,300}){0,7}")

    /** Input addresses never have a query. Requests may append the filters the app's own pages use, never a token. */
    fun request(url: String): Boolean {
        val at = url.substringBefore('?')
        if ('?' !in url) return valid(url)
        val query = url.substringAfter('?')
        if (!valid(at) || "/api/v1/" !in at) return false
        if (at.endsWith("/api/v1/calendar")) return query.matches(Regex("month=[0-9]{4}-(0[1-9]|1[0-2])"))
        return query.matches(filters) && query.split('&').none { it.startsWith("token=") }
    }

    fun secret(value: String) = value.length in 1..2048 && value.all { it.code in 33..126 }
}

/** Nearby approval requires a versioned, pinned manager on a private LAN address. */
fun trustedAdvertisement(version: String, address: String, port: Int?, pin: String) =
    version == "2" && port != null && port in 1..65535 && SecureTransport.validPin(pin) &&
        address.matches(Regex("[0-9.]+")) && AddressPolicy.local(address) && !address.startsWith("127.")

/** All fields are replaced together. A failed edit must leave the current address and codes intact. */
class Pairing(
    val helperHost: String = "",
    val helperPort: Int = 8765,
    val helperToken: String = "",
    val managerUrl: String = "",
    val managerToken: String = "",
    val hostName: String = "Gym Monster",
    val managerPin: String = "",
    val helperEncrypted: Boolean = true
) {
    val hasManager get() = managerUrl.isNotBlank() && managerToken.isNotBlank()
    val hasHelper get() = helperToken.isNotBlank()

    fun problem(): String? = when {
        helperHost.isNotEmpty() && !AddressPolicy.local(helperHost) -> "Use a local Gym Monster address, such as 192.168.1.20, without a port or http://."
        helperPort !in 1..65534 -> "Enter a Gym Monster port from 1 to 65534. The next port is for HTTPS."
        (helperHost.isNotEmpty() || helperToken.isNotEmpty()) && !AddressPolicy.secret(helperToken) -> "Enter the pairing code shown by Open GM Helper."
        managerUrl.isNotEmpty() && !AddressPolicy.valid(managerUrl) -> "Open Manager needs HTTPS. Update the manager and pair again without a password, query or fragment in the address."
        managerPin.isNotEmpty() && (!SecureTransport.validPin(managerPin) || managerUrl.isEmpty()) -> "Check the Open Manager pairing token and pair again."
        managerToken.startsWith("opengm1.", true) -> "Copy the complete pairing token from Open Manager under Access."
        managerUrl.isNotEmpty() && !AddressPolicy.secret(managerToken) -> "Enter the API token from Open Manager under Access."
        managerToken.isNotEmpty() && managerUrl.isEmpty() -> "Add the Open Manager address for this API token."
        !hasManager && !hasHelper -> "Enter a Gym Monster pairing code or connect Open Manager."
        else -> null
    }

    fun withEncryption(on: Boolean) =
        Pairing(helperHost, helperPort, helperToken, managerUrl, managerToken, hostName, managerPin, on)

    fun json() = JSONObject().put("helper_host", helperHost).put("helper_port", helperPort)
        .put("helper_encrypted", helperEncrypted).put("original_wifi", !helperEncrypted)
        .put("helper_token", helperToken).put("manager_url", managerUrl).put("manager_token", managerToken)
        .put("host_name", hostName).put("manager_pin", managerPin)

    companion object {
        /** Encrypted unless this person turned it off on this phone, which "original_wifi" records. A "helper_encrypted" of false is not
         * that choice: it was the default before, and it is what a computer sends about its own connection. */
        private fun encrypted(o: JSONObject): Boolean {
            for (key in listOf("helper_encrypted", "original_wifi"))
                require(!o.has(key) || o.opt(key) is Boolean) { "Invalid Wi-Fi mode." }
            return !o.optBoolean("original_wifi")
        }

        /** Decode a single pinned token from Access. Conflicting pins are errors,
         * never a request to trust a different certificate or use plaintext. */
        private fun credentials(input: String, suppliedPin: String): Pair<String, String> {
            if (!input.startsWith("opengm1.", true)) return input to suppliedPin
            val parts = input.split('.', limit = 3)
            if (parts.size != 3 || parts[0] != "opengm1" || !SecureTransport.validPin(parts[1]) ||
                suppliedPin.isNotEmpty() && suppliedPin != parts[1] || !AddressPolicy.secret(parts[2]) ||
                parts[2].startsWith("opengm1.", true)) return "" to "invalid"
            return parts[2] to parts[1]
        }

        fun manual(old: Pairing, host: String, port: Int, code: String, url: String, token: String): Pairing {
            val helper = code.ifEmpty { if (host == old.helperHost && port == old.helperPort) old.helperToken else "" }
            val base = url.trim().trimEnd('/')
            val same = base == old.managerUrl
            val key = token.ifEmpty { if (same) old.managerToken else "" }
            val pin = if (same && !key.startsWith("opengm1.", true)) old.managerPin else ""
            val (raw, acceptedPin) = credentials(key, pin)
            // A saved manager token is scoped to its original destination.
            val validKey = if (!same && old.hasManager && raw == old.managerToken) "" else raw
            return Pairing(host, port, helper, base, validKey, host.ifEmpty { "Gym Monster" }, acceptedPin, old.helperEncrypted)
        }

        /** Use only the HTTPS address and pin from discovery, no redirects or
         * replacement destination from the claim payload. */
        fun nearby(o: JSONObject, address: String, port: Int, pin: String, name: String): Pairing {
            require(AddressPolicy.local(address) && port in 1..65535 && SecureTransport.validPin(pin))
            val key = o.opt("manager_token") as? String ?: throw IllegalArgumentException("Missing manager token.")
            val (token, acceptedPin) = credentials(key.trim(), pin)
            require(AddressPolicy.secret(token) && acceptedPin == pin)
            val helper = (o.opt("helper_token") as? String).orEmpty().trim()
            val host = if (helper.isBlank()) "" else (o.opt("helper_host") as? String).orEmpty().trim().ifEmpty { address }
            return Pairing(host, if (helper.isBlank()) 8765 else o.optInt("helper_port", 8765), helper,
                "https://$address:$port", token, name.take(80), acceptedPin, encrypted(o))
        }

        /** Understand the Mac's USB hand-off. Never upgrade a legacy address
         * by guessing its TLS port or silently discarding a saved pin. */
        fun from(o: JSONObject): Pairing {
            fun value(name: String) = (o.opt(name) as? String).orEmpty().trim()
            val host = value("host")
            val code = value("helper_token")
            val helper = if (code.isEmpty()) value("helper_host") else value("helper_host").ifEmpty { host }
            val pin = if (o.has("manager_pin") && o.opt("manager_pin") !is String) "invalid" else value("manager_pin")
            val (token, acceptedPin) = credentials(value("manager_token"), pin)
            val url = value("manager_url").trimEnd('/').ifEmpty {
                if (host.isNotEmpty() && token.isNotEmpty() && SecureTransport.validPin(acceptedPin))
                    "https://$host:${o.optInt("manager_port", 5001)}" else ""
            }
            return Pairing(helper, o.optInt("helper_port", 8765), code, url, token,
                value("host_name").take(80).ifBlank { "Gym Monster" }, acceptedPin, encrypted(o))
        }
    }
}

/** The exported activity also accepts explicit intents. Nothing in an intent counts as user consent. */
sealed class Shortcut {
    data class Actions(val list: List<ParsedAction>) : Shortcut()
    data class Speech(val text: String) : Shortcut()
    object Listen : Shortcut()

    companion object {
        fun parse(url: String?, command: String?, feature: String?): Shortcut? {
            if ((url?.length ?: 0) > 1024) return null
            if (url == null) return when {
                feature != null -> action(feature)
                command != null -> speech(command)
                else -> null
            }
            val u = runCatching { URI(url) }.getOrNull() ?: return null
            if (!u.scheme.equals("opengm", true) || u.isOpaque || u.rawFragment != null || u.rawUserInfo != null || u.port != -1) return null
            return when (u.rawAuthority) {
                "action" -> if (u.rawQuery == null && u.rawPath.startsWith('/')) action(u.rawPath.drop(1)) else null
                "say" -> {
                    if (u.rawPath !in listOf("", "/")) return null
                    val value = u.rawQuery?.let {
                        if (!it.startsWith("command=") || it.contains('&')) return null
                        runCatching { URLDecoder.decode(it.substringAfter('='), "UTF-8") }.getOrNull() ?: return null
                    } ?: command ?: return null
                    speech(value)
                }
                else -> null
            }
        }

        private fun speech(s: String) = if (s.isNotBlank() && s.length <= 240 && s.all { it.code in 32..126 }) Speech(s) else null

        private fun action(key: String): Shortcut? = when (key) {
            "turn_on", "barbell_on" -> Actions(listOf(ParsedAction("turn_on")))
            "turn_off" -> Actions(listOf(ParsedAction("turn_off")))
            "add_5" -> Actions(listOf(ParsedAction("add_weight", mapOf("delta" to 5, "unit" to "lbs"))))
            "remove_5" -> Actions(listOf(ParsedAction("remove_weight", mapOf("delta" to 5, "unit" to "lbs"))))
            "listen" -> Listen
            else -> null
        }
    }
}

fun ParsedAction.summary(): String {
    val name = action.replace('_', ' ').replaceFirstChar { it.uppercase() }
    val fields = params.filterKeys { it !in setOf("api_value", "max_kg") }.map { (key, value) ->
        val text = if (value is List<*>) value.joinToString(", ") else value.toString()
        if (key in setOf("delta", "unit", "weight", "mode", "bands", "level")) text else "${key.replace('_', ' ')} $text"
    }
    return (listOf(name) + fields).joinToString(" ")
}

fun canActivate(state: JSONObject?): Boolean {
    if (state?.opt("weight_on") != false || !state.optBoolean("controller_ready", true) ||
        state.has("error") || state.optInt("http_status") >= 400) return false
    // Compare the helper's own timestamps so clock differences between devices do not matter.
    if (state.has("observed_at_ms")) {
        val whenRead = state.optLong("observed_at_ms", -1)
        val now = state.optLong("timestamp_ms", -1)
        if (whenRead <= 0 || now - whenRead !in 0..5000) return false
    }
    return true
}

fun canContinueChain(reply: JSONObject): Boolean = reply.optBoolean("ok") &&
    reply.optBoolean("confirmed") && reply.optString("reason") != "nearest"

/** Never let a stale or unverified adjustment activate resistance as the next part of a chain. */
fun activationProblem(state: JSONObject?, preceding: JSONObject?, elapsedMs: Long): String? = when {
    elapsedMs > 5000 -> "The command expired. Check the machine before turning on."
    preceding != null && (!preceding.optBoolean("confirmed") || preceding.optString("reason") == "nearest") ->
        "Check the setting on the Gym Monster before turning on."
    !canActivate(state) -> "Check that the weight is off on the Gym Monster before turning on."
    else -> null
}

/**
 * What was said, once a recognizer has finished. Some phones' speech service ends with an empty result and has already given
 * the whole sentence as its last partial one. A partial counts only then: never while someone may still be speaking, or after an error.
 */
class SpokenText {
    private var last = emptyList<String>()
    private fun clean(texts: List<String?>?) = texts.orEmpty().mapNotNull { it?.trim()?.ifEmpty { null } }

    fun partial(texts: List<String?>?) { clean(texts).let { if (it.isNotEmpty()) last = it } }
    fun finished(texts: List<String?>?): List<String> = clean(texts).ifEmpty { last }.also { last = emptyList() }
    fun reset() { last = emptyList() }
}
