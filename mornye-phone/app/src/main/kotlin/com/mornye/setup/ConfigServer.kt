package com.mornye.setup

import android.content.Context
import fi.iki.elonen.NanoHTTPD
import fi.iki.elonen.NanoHTTPD.Method
import fi.iki.elonen.NanoHTTPD.Response
import fi.iki.elonen.NanoHTTPD.Response.Status
import org.json.JSONObject
import java.net.Inet4Address
import java.net.NetworkInterface
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64
import java.util.Locale

/**
 * Temporary, pairing-protected LAN endpoint used only to transfer the TV's
 * Google Cloud setup values. No Google OAuth session or music is proxied.
 */
class ConfigServer(context: Context) : NanoHTTPD(null, SetupService.PORT) {
    private val preferences = context.getSharedPreferences("mornye_setup", Context.MODE_PRIVATE)
    private val random = SecureRandom()
    private val pairingLock = Any()

    val pairingCode: String = String.format(Locale.US, "%08d", random.nextInt(100_000_000))

    @Volatile private var pairedToken = ""
    @Volatile private var tokenExpiresAt = 0L
    @Volatile private var failedAttempts = 0
    @Volatile private var lockedUntil = 0L

    fun helperUrls(): List<String> =
        NetworkAddresses.ipv4().map { "http://" + it + ":" + SetupService.PORT }

    override fun serve(session: IHTTPSession): Response {
        val remote = session.remoteIpAddress ?: ""
        if (!isPrivateLan(remote)) return json(Status.FORBIDDEN, error("LAN clients only."))
        if (session.method == Method.OPTIONS) return preflight()

        return when {
            session.method == Method.GET && session.uri == "/" -> htmlPage()
            session.method == Method.GET && session.uri == "/api/state" -> json(
                Status.OK,
                JSONObject()
                    .put("service", "mornye-setup")
                    .put("status", "running")
                    .put("port", SetupService.PORT)
            )
            session.method == Method.POST && session.uri == "/api/config/pair" -> pair(session)
            session.method == Method.GET && session.uri == "/api/config" -> getConfig(session)
            else -> json(Status.NOT_FOUND, error("Not found."))
        }
    }

    private fun pair(session: IHTTPSession): Response {
        val body = readBody(session)
            ?: return json(Status.BAD_REQUEST, error("Send a JSON pairing request."))
        val submitted = runCatching { JSONObject(body).optString("code", "") }.getOrDefault("")

        synchronized(pairingLock) {
            val now = System.currentTimeMillis()
            if (now < lockedUntil) {
                return json(Status.lookup(429) ?: Status.SERVICE_UNAVAILABLE,
                    error("Pairing is temporarily locked. Try again in one minute."))
            }
            if (!constantTimeEquals(submitted, pairingCode)) {
                failedAttempts += 1
                if (failedAttempts >= MAX_FAILED_ATTEMPTS) {
                    failedAttempts = 0
                    lockedUntil = now + LOCKOUT_MILLIS
                }
                return json(Status.UNAUTHORIZED, error("Incorrect pairing code."))
            }

            failedAttempts = 0
            pairedToken = randomToken()
            tokenExpiresAt = now + TOKEN_LIFETIME_MILLIS
            return json(
                Status.OK,
                JSONObject()
                    .put("token", pairedToken)
                    .put("expiresIn", TOKEN_LIFETIME_MILLIS / 1000)
            )
        }
    }

    private fun getConfig(session: IHTTPSession): Response {
        val header = session.headers["authorization"] ?: ""
        val presented = header.replaceFirst(Regex("(?i)^Bearer\\s+"), "").trim()

        synchronized(pairingLock) {
            val now = System.currentTimeMillis()
            if (pairedToken.isEmpty() || now > tokenExpiresAt ||
                !constantTimeEquals(presented, pairedToken)
            ) {
                return json(Status.UNAUTHORIZED, error("Pair the TV with the current code first."))
            }
            // A transfer token is single-use; it is consumed before reading values.
            pairedToken = ""
            tokenExpiresAt = 0L
        }

        val clientId = preferences.getString("client_id", "") ?: ""
        val apiKey = preferences.getString("api_key", "") ?: ""
        val projectNumber = preferences.getString("project_number", "") ?: ""
        if (clientId.isBlank() || apiKey.isBlank() || projectNumber.isBlank() ||
            !projectNumber.all { it.isDigit() }
        ) {
            return json(Status.CONFLICT, error("Google setup is incomplete on the phone."))
        }

        return json(
            Status.OK,
            JSONObject()
                .put("clientId", clientId)
                .put("apiKey", apiKey)
                .put("projectNumber", projectNumber)
        )
    }

    private fun readBody(session: IHTTPSession): String? = runCatching {
        val length = session.headers["content-length"]?.toLongOrNull() ?: 0L
        if (length > MAX_BODY_CHARS) return null
        val files = HashMap<String, String>()
        session.parseBody(files)
        val body = files["postData"] ?: ""
        if (body.length > MAX_BODY_CHARS) null else body
    }.getOrNull()

    private fun htmlPage(): Response {
        val html = """
            <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
            <meta charset="utf-8"><title>Mornye Setup</title>
            <style>body{font:18px Arial;background:#111116;color:#f3e9dc;padding:32px;max-width:720px;margin:auto}
            h1{color:#ff927a}p{line-height:1.5;color:#b4a8a1}.tag{color:#a8f0c5;font-weight:bold}</style>
            </head><body><h1>Mornye Setup helper</h1><p class="tag">RUNNING ON YOUR HOME NETWORK</p>
            <p>Return to Mornye Setup on your Android phone to view the pairing code.</p>
            <p>On the LG TV open Settings → Configure from Android phone and enter the local URL and pairing code.</p>
            </body></html>
        """.trimIndent()
        val response = newFixedLengthResponse(Status.OK, "text/html; charset=utf-8", html)
        response.addHeader("Cache-Control", "no-store")
        response.addHeader("X-Content-Type-Options", "nosniff")
        return response
    }

    private fun preflight(): Response {
        val response = newFixedLengthResponse(Status.NO_CONTENT, null, "")
        addCorsHeaders(response)
        return response
    }

    private fun json(status: Status, payload: JSONObject): Response {
        val response = newFixedLengthResponse(status, "application/json; charset=utf-8", payload.toString())
        addCorsHeaders(response)
        response.addHeader("Cache-Control", "no-store")
        response.addHeader("X-Content-Type-Options", "nosniff")
        return response
    }

    private fun addCorsHeaders(response: Response) {
        response.addHeader("Access-Control-Allow-Origin", "*")
        response.addHeader("Access-Control-Allow-Headers", "Authorization, Content-Type")
        response.addHeader("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        response.addHeader("Access-Control-Max-Age", "300")
        response.addHeader("Vary", "Origin")
    }

    private fun error(message: String): JSONObject = JSONObject().put("error", message)

    private fun randomToken(): String {
        val bytes = ByteArray(32)
        random.nextBytes(bytes)
        return Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
    }

    private fun constantTimeEquals(first: String, second: String): Boolean =
        MessageDigest.isEqual(
            first.toByteArray(StandardCharsets.UTF_8),
            second.toByteArray(StandardCharsets.UTF_8)
        )

    private fun isPrivateLan(address: String): Boolean {
        val value = address.removePrefix("::ffff:")
        if (value == "127.0.0.1" || value == "::1") return true
        val octets = value.split(".").map { it.toIntOrNull() ?: return false }
        if (octets.size != 4 || octets.any { it !in 0..255 }) return false
        val first = octets[0]
        val second = octets[1]
        return first == 10 || (first == 192 && second == 168) ||
            (first == 172 && second in 16..31)
    }

    companion object {
        private const val MAX_FAILED_ATTEMPTS = 5
        private const val LOCKOUT_MILLIS = 60_000L
        private const val TOKEN_LIFETIME_MILLIS = 120_000L
        private const val MAX_BODY_CHARS = 4096
    }
}

private object NetworkAddresses {
    fun ipv4(): List<String> = runCatching {
        val result = mutableListOf<String>()
        val interfaces = NetworkInterface.getNetworkInterfaces() ?: return@runCatching emptyList()
        while (interfaces.hasMoreElements()) {
            val network = interfaces.nextElement()
            if (!network.isUp || network.isLoopback) continue
            val addresses = network.inetAddresses
            while (addresses.hasMoreElements()) {
                val address = addresses.nextElement()
                if (address is Inet4Address && !address.isLoopbackAddress && address.isSiteLocalAddress) {
                    val value = address.hostAddress ?: continue
                    if (!value.startsWith("169.254.")) result.add(value)
                }
            }
        }
        result.distinct().sorted()
    }.getOrDefault(emptyList())
}
