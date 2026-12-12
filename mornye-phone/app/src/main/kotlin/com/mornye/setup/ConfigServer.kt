package com.mornye.setup

import android.content.Context
import android.net.Uri
import fi.iki.elonen.NanoHTTPD
import fi.iki.elonen.NanoHTTPD.Method
import fi.iki.elonen.NanoHTTPD.Response
import fi.iki.elonen.NanoHTTPD.Response.Status
import org.json.JSONArray
import org.json.JSONObject
import java.io.FilterInputStream
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.Inet4Address
import java.net.URL
import java.net.NetworkInterface
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64
import java.util.Locale

/**
 * Pairing-protected LAN endpoint for TV setup import, Google request relay,
 * public Drive folder access and user-selected phone audio streaming.
 */
class ConfigServer(context: Context) : NanoHTTPD(null, SetupService.PORT) {
    private val appContext = context.applicationContext
    private val preferences = context.getSharedPreferences("mornye_setup", Context.MODE_PRIVATE)
    private val random = SecureRandom()
    private val pairingLock = Any()

    val pairingCode: String = String.format(Locale.US, "%08d", random.nextInt(100_000_000))

    @Volatile private var pairedToken = ""
    @Volatile private var tokenExpiresAt = 0L
    @Volatile private var failedAttempts = 0
    @Volatile private var lockedUntil = 0L
    @Volatile private var libraryToken = ""
    @Volatile private var libraryTokenExpiresAt = 0L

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
            session.method == Method.POST && session.uri == "/api/library/pair" -> pairLibrary(session)
            session.method == Method.GET && session.uri == "/api/library" -> getLibrary(session)
            session.method == Method.GET && session.uri == "/api/public-sources" -> getPublicSources(session)
            session.method == Method.GET && session.uri.startsWith("/api/audio/") -> streamAudio(session)
            session.method == Method.GET && session.uri.startsWith("/api/drive/public/audio/") -> streamPublicAudio(session)
            session.method == Method.POST && session.uri == "/api/drive/public/get" -> proxyPublicFileMetadata(session)
            session.method == Method.POST && session.uri == "/api/google/device-code" -> proxyGoogle(session, "device/code")
            session.method == Method.POST && session.uri == "/api/google/token" -> proxyGoogle(session, "token")
            session.method == Method.POST && session.uri == "/api/google/revoke" -> proxyGoogle(session, "revoke")
            session.method == Method.POST && session.uri == "/api/drive/public/list" -> proxyPublicFolderList(session)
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
        val clientSecret = preferences.getString("tv_client_secret", "") ?: ""
        val apiKey = preferences.getString("api_key", "") ?: ""
        val projectNumber = preferences.getString("project_number", "") ?: ""
        if (clientId.isBlank() || clientSecret.isBlank() || apiKey.isBlank() ||
            projectNumber.isBlank() || !projectNumber.all { it.isDigit() }
        ) {
            return json(Status.CONFLICT, error("TV Google setup is incomplete on the phone. Enter the TV client ID, client secret, API key and project number."))
        }

        return json(
            Status.OK,
            JSONObject()
                .put("clientId", clientId)
                .put("clientSecret", clientSecret)
                .put("apiKey", apiKey)
                .put("projectNumber", projectNumber)
        )
    }

    /**
     * A separate longer-lived session is used only for the selected audio library.
     * It is not the one-use configuration-import token.
     */
    private fun pairLibrary(session: IHTTPSession): Response {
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
            libraryToken = randomToken()
            libraryTokenExpiresAt = now + LIBRARY_TOKEN_LIFETIME_MILLIS
            return json(
                Status.OK,
                JSONObject()
                    .put("token", libraryToken)
                    .put("expiresIn", LIBRARY_TOKEN_LIFETIME_MILLIS / 1000)
            )
        }
    }

    private fun isLibraryAuthorized(session: IHTTPSession): Boolean {
        val presented = (session.headers["authorization"] ?: "")
            .replaceFirst(Regex("(?i)^Bearer\\s+"), "").trim()
        synchronized(pairingLock) {
            return libraryToken.isNotEmpty() &&
                System.currentTimeMillis() <= libraryTokenExpiresAt &&
                constantTimeEquals(presented, libraryToken)
        }
    }

    private fun getPublicSources(session: IHTTPSession): Response {
        if (!isLibraryAuthorized(session)) {
            return json(Status.UNAUTHORIZED, error("Pair this TV with the current phone/PC helper code first."))
        }
        val raw = preferences.getString("public_sources_text", "") ?: ""
        val sources = JSONArray()
        raw.lineSequence().take(100).forEach { rawLine ->
            var line = rawLine.trim()
            if (line.isBlank()) return@forEach
            var label = ""
            if (line.contains("|")) {
                val parts = line.split("|", limit = 2)
                label = parts[0].trim()
                line = parts[1].trim()
            }
            var forcedType = ""
            val prefix = Regex("(?i)^(folder|file)\\s*:\\s*(.+)$").matchEntire(line)
            if (prefix != null) {
                forcedType = prefix.groupValues[1].lowercase(Locale.US)
                line = prefix.groupValues[2].trim()
            }
            val uri = runCatching { Uri.parse(line) }.getOrNull()
            val isRawId = line.matches(Regex("^[A-Za-z0-9_-]{10,}$"))
            val allowedHost = uri?.host?.lowercase(Locale.US) in setOf("drive.google.com", "docs.google.com")
            val id = if (isRawId) line else if (allowedHost) {
                Regex("(?:/folders/|/file/d/|/d/|[?&]id=)([A-Za-z0-9_-]{10,})")
                    .find(line)?.groupValues?.getOrNull(1).orEmpty()
            } else ""
            if (id.isBlank()) return@forEach
            val inferred = if ((uri?.path ?: "").contains("/folders/")) "folder" else "file"
            val resourceKey = runCatching { uri?.getQueryParameter("resourcekey") }.getOrNull().orEmpty()
            val item = JSONObject()
                .put("id", id)
                .put("type", if (forcedType.isNotBlank()) forcedType else inferred)
                .put("resourceKey", resourceKey)
                .put("url", line)
            if (label.isNotBlank()) item.put("label", label)
            sources.put(item)
        }
        return json(
            Status.OK,
            JSONObject()
                .put("sources", sources)
                .put("apiKey", preferences.getString("api_key", "") ?: "")
                .put("count", sources.length())
        )
    }

    private fun getLibrary(session: IHTTPSession): Response {
        if (!isLibraryAuthorized(session)) {
            return json(Status.UNAUTHORIZED, error("Pair this TV with the current phone code first."))
        }
        val stored = preferences.getString("selected_tracks", "[]") ?: "[]"
        val selected = runCatching { JSONArray(stored) }.getOrElse { JSONArray() }
        val tracks = JSONArray()
        val includedIds = mutableSetOf<String>()
        for (index in 0 until selected.length()) {
            val item = selected.optJSONObject(index) ?: continue
            val id = item.optString("id", "")
            val name = item.optString("name", "")
            if (id.isBlank() || name.isBlank() || !includedIds.add(id)) continue
            tracks.put(
                JSONObject()
                    .put("id", id)
                    .put("name", name)
                    .put("mimeType", item.optString("mimeType", "audio/*"))
            )
        }
        val driveTracks = DriveFolderLibrary.readTracks(appContext)
        for (index in 0 until driveTracks.length()) {
            val item = driveTracks.optJSONObject(index) ?: continue
            val id = item.optString("id")
            val name = item.optString("name")
            if (id.isBlank() || name.isBlank() || !includedIds.add(id)) continue
            tracks.put(
                JSONObject()
                    .put("id", id)
                    .put("name", name)
                    .put("mimeType", item.optString("mimeType", "audio/*"))
                    .put("folderPath", item.optString("folderPath", ""))
                    .put("rootFolder", item.optString("rootFolder", ""))
                    .put("rootFolderId", item.optString("rootFolderId", ""))
            )
        }
        return json(
            Status.OK,
            JSONObject()
                .put("tracks", tracks)
                .put("count", tracks.length())
                .put("expiresIn", maxOf(0L, (libraryTokenExpiresAt - System.currentTimeMillis()) / 1000))
        )
    }

    private fun streamAudio(session: IHTTPSession): Response {
        val presented = session.parameters["session"]?.firstOrNull() ?: ""
        synchronized(pairingLock) {
            if (libraryToken.isEmpty() ||
                System.currentTimeMillis() > libraryTokenExpiresAt ||
                !constantTimeEquals(presented, libraryToken)
            ) {
                return json(Status.UNAUTHORIZED, error("Phone library session expired. Pair the TV again."))
            }
        }

        val id = session.uri.removePrefix("/api/audio/").substringBefore("/")
        if (id.isBlank() || id.contains("..")) return json(Status.BAD_REQUEST, error("Invalid audio item."))
        val stored = preferences.getString("selected_tracks", "[]") ?: "[]"
        val selected = runCatching { JSONArray(stored) }.getOrElse { JSONArray() }
        var selectedItem: JSONObject? = null
        for (index in 0 until selected.length()) {
            val item = selected.optJSONObject(index) ?: continue
            if (item.optString("id") == id) { selectedItem = item; break }
        }
        var selectedAudio = selectedItem
        if (selectedAudio == null) {
            val driveTracks = DriveFolderLibrary.readTracks(appContext)
            for (index in 0 until driveTracks.length()) {
                val candidate = driveTracks.optJSONObject(index) ?: continue
                if (candidate.optString("id") == id) {
                    selectedAudio = candidate
                    break
                }
            }
        }
        val item = selectedAudio ?: return json(Status.NOT_FOUND, error("This audio item is no longer selected on the phone."))
        if (item.optString("source") == "drive") return streamDriveAudio(session, item)
        val uri = runCatching { Uri.parse(item.optString("uri")) }.getOrNull()
            ?: return json(Status.BAD_REQUEST, error("Invalid audio source on the phone."))

        val asset = try {
            appContext.contentResolver.openAssetFileDescriptor(uri, "r")
        } catch (error: Exception) {
            return json(Status.FORBIDDEN, error("The phone can no longer read this file. Re-select it in Mornye Setup."))
        } ?: return json(Status.NOT_FOUND, error("The selected file is unavailable on the phone."))

        try {
            val totalLength = asset.length
            val rangeHeader = session.headers["range"]
            var start = 0L
            var end = if (totalLength >= 0) totalLength - 1 else -1L
            var partial = false

            if (!rangeHeader.isNullOrBlank() && totalLength >= 0) {
                val match = Regex("^bytes=(\\d*)-(\\d*)$").matchEntire(rangeHeader.trim())
                if (match == null || (match.groupValues[1].isEmpty() && match.groupValues[2].isEmpty())) {
                    asset.close()
                    return rangeNotSatisfiable(totalLength)
                }
                val first = match.groupValues[1]
                val last = match.groupValues[2]
                if (first.isEmpty()) {
                    val suffix = last.toLongOrNull() ?: 0L
                    if (suffix <= 0) {
                        asset.close()
                        return rangeNotSatisfiable(totalLength)
                    }
                    start = maxOf(0L, totalLength - suffix)
                } else {
                    start = first.toLongOrNull() ?: totalLength
                    end = if (last.isEmpty()) totalLength - 1 else (last.toLongOrNull() ?: -1L)
                }
                if (start >= totalLength || end < start) {
                    asset.close()
                    return rangeNotSatisfiable(totalLength)
                }
                end = minOf(end, totalLength - 1)
                partial = true
            }

            val input = asset.createInputStream()
            if (start > 0) {
                var remaining = start
                while (remaining > 0) {
                    val skipped = input.skip(remaining)
                    if (skipped <= 0) {
                        if (input.read() < 0) break
                        remaining -= 1
                    } else remaining -= skipped
                }
            }

            val mimeType = item.optString("mimeType", "audio/mpeg").let {
                if (it.isBlank() || it == "application/octet-stream" || it == "audio/*") "audio/mpeg" else it
            }
            val response = if (totalLength >= 0) {
                val length = if (partial) end - start + 1 else totalLength
                val stream = limitedStream(input, length)
                newFixedLengthResponse(
                    if (partial) Status.PARTIAL_CONTENT else Status.OK,
                    mimeType,
                    stream,
                    length
                )
            } else {
                newChunkedResponse(Status.OK, mimeType, input)
            }
            response.addHeader("Accept-Ranges", if (totalLength >= 0) "bytes" else "none")
            if (partial) response.addHeader("Content-Range", "bytes $start-$end/$totalLength")
            response.addHeader("Cache-Control", "no-store")
            response.addHeader("X-Content-Type-Options", "nosniff")
            return response
        } catch (exception: Exception) {
            runCatching { asset.close() }
            return json(Status.INTERNAL_ERROR, error(exception.message ?: "Could not stream the selected audio file."))
        }
    }

    private fun streamDriveAudio(session: IHTTPSession, item: JSONObject): Response {
        return try {
            val upstream = DriveFolderLibrary.openAudioConnection(
                appContext,
                item.optString("id"),
                session.headers["range"],
                item.optString("resourceKey").takeIf { it.isNotBlank() }
            )
            val statusCode = upstream.responseCode
            val contentLength = upstream.getHeaderFieldLong("Content-Length", -1L)
            val contentType = upstream.contentType?.substringBefore(";")
                ?.takeIf { it.isNotBlank() }
                ?: item.optString("mimeType", "audio/mpeg")
            val input = object : FilterInputStream(upstream.inputStream) {
                override fun close() {
                    try {
                        super.close()
                    } finally {
                        upstream.disconnect()
                    }
                }
            }
            val response = if (contentLength >= 0L) {
                newFixedLengthResponse(
                    if (statusCode == 206) Status.PARTIAL_CONTENT else Status.OK,
                    contentType,
                    input,
                    contentLength
                )
            } else {
                newChunkedResponse(
                    if (statusCode == 206) Status.PARTIAL_CONTENT else Status.OK,
                    contentType,
                    input
                )
            }
            response.addHeader("Accept-Ranges", upstream.getHeaderField("Accept-Ranges") ?: "bytes")
            upstream.getHeaderField("Content-Range")?.let { response.addHeader("Content-Range", it) }
            response.addHeader("Cache-Control", "no-store")
            response.addHeader("X-Content-Type-Options", "nosniff")
            addCorsHeaders(response)
            response
        } catch (failure: DriveFolderLibraryException) {
            val status = Status.lookup(failure.httpStatus ?: 502) ?: Status.INTERNAL_ERROR
            json(status, error(failure.message))
        } catch (_: Exception) {
            json(Status.INTERNAL_ERROR, error("The phone could not stream this Drive track. Reopen Mornye Setup, rescan the selected folders, and retry."))
        }
    }

    private fun limitedStream(input: InputStream, length: Long): InputStream =
        object : FilterInputStream(input) {
            private var remaining = length
            override fun read(): Int {
                if (remaining <= 0) return -1
                val value = super.read()
                if (value >= 0) remaining -= 1
                return value
            }
            override fun read(buffer: ByteArray, offset: Int, count: Int): Int {
                if (remaining <= 0) return -1
                val allowed = minOf(count.toLong(), remaining).toInt()
                val read = super.read(buffer, offset, allowed)
                if (read > 0) remaining -= read
                return read
            }
        }

    private fun rangeNotSatisfiable(length: Long): Response {
        val response = newFixedLengthResponse(
            Status.lookup(416) ?: Status.BAD_REQUEST,
            "application/json; charset=utf-8",
            "{\"error\":\"Requested audio range is not available.\"}"
        )
        response.addHeader("Content-Range", "bytes */$length")
        response.addHeader("Cache-Control", "no-store")
        return response
    }

    private fun proxyPublicFileMetadata(session: IHTTPSession): Response {
        if (!isLibraryAuthorized(session)) {
            return json(Status.UNAUTHORIZED, error("Pair this TV with the phone helper first."))
        }
        val body = readBody(session)
            ?: return json(Status.BAD_REQUEST, error("Send file ID and API key as JSON."))
        val data = runCatching { JSONObject(body) }.getOrElse {
            return json(Status.BAD_REQUEST, error("Invalid public-file request."))
        }
        val fileId = data.optString("fileId", "")
        val apiKey = data.optString("apiKey", "")
        val resourceKey = data.optString("resourceKey", "")
        if (!fileId.matches(Regex("^[A-Za-z0-9_-]{10,}$")) || apiKey.isBlank()) {
            return json(Status.BAD_REQUEST, error("The public file ID or Google API key is missing."))
        }
        val endpoint = Uri.parse("https://www.googleapis.com/drive/v3/files/$fileId").buildUpon()
            .appendQueryParameter("fields", "id,name,mimeType,resourceKey")
            .appendQueryParameter("key", apiKey)
            .build()
        var connection: HttpURLConnection? = null
        return try {
            connection = (URL(endpoint.toString()).openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                connectTimeout = GOOGLE_CONNECT_TIMEOUT_MS
                readTimeout = GOOGLE_READ_TIMEOUT_MS
                setRequestProperty("Accept", "application/json")
                if (resourceKey.isNotBlank()) {
                    setRequestProperty("X-Goog-Drive-Resource-Keys", "$fileId/$resourceKey")
                }
            }
            val statusCode = connection.responseCode
            val stream = if (statusCode in 200..299) connection.inputStream else connection.errorStream
            val responseText = stream?.bufferedReader(StandardCharsets.UTF_8)?.use { it.readText() } ?: "{}"
            val payload = runCatching { JSONObject(responseText) }.getOrElse {
                error("Google Drive returned a non-JSON response ($statusCode).")
            }
            json(Status.lookup(statusCode) ?: Status.INTERNAL_ERROR, payload)
        } catch (exception: Exception) {
            json(Status.INTERNAL_ERROR, error("Phone could not reach Google Drive: ${exception.message ?: exception.javaClass.simpleName}"))
        } finally {
            connection?.disconnect()
        }
    }

    private fun streamPublicAudio(session: IHTTPSession): Response {
        val presented = session.parameters["session"]?.firstOrNull() ?: ""
        synchronized(pairingLock) {
            if (libraryToken.isEmpty() ||
                System.currentTimeMillis() > libraryTokenExpiresAt ||
                !constantTimeEquals(presented, libraryToken)
            ) {
                return json(Status.UNAUTHORIZED, error("Phone library session expired. Pair the TV again."))
            }
        }
        val fileId = session.uri.removePrefix("/api/drive/public/audio/").substringBefore("/")
        val apiKey = session.parameters["key"]?.firstOrNull() ?: ""
        val resourceKey = session.parameters["resourcekey"]?.firstOrNull() ?: ""
        if (!fileId.matches(Regex("^[A-Za-z0-9_-]{10,}$")) || apiKey.isBlank()) {
            return json(Status.BAD_REQUEST, error("Invalid public audio request."))
        }
        val endpoint = Uri.parse("https://www.googleapis.com/drive/v3/files/$fileId").buildUpon()
            .appendQueryParameter("alt", "media")
            .appendQueryParameter("key", apiKey)
            .build()
        var remoteConnection: HttpURLConnection? = null
        return try {
            val upstreamConnection = (URL(endpoint.toString()).openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                connectTimeout = GOOGLE_CONNECT_TIMEOUT_MS
                readTimeout = GOOGLE_READ_TIMEOUT_MS
                setRequestProperty("Accept", "*/*")
                session.headers["range"]?.let { setRequestProperty("Range", it) }
                if (resourceKey.isNotBlank()) {
                    setRequestProperty("X-Goog-Drive-Resource-Keys", "$fileId/$resourceKey")
                }
            }
            remoteConnection = upstreamConnection
            val statusCode = upstreamConnection.responseCode
            if (statusCode !in 200..299) {
                val errorText = upstreamConnection.errorStream
                    ?.bufferedReader(StandardCharsets.UTF_8)?.use { it.readText() }
                    ?: "Google Drive returned HTTP $statusCode."
                upstreamConnection.disconnect()
                val payload = runCatching { JSONObject(errorText) }.getOrElse {
                    error("Google Drive audio request failed ($statusCode).")
                }
                return json(Status.lookup(statusCode) ?: Status.INTERNAL_ERROR, payload)
            }

            val upstream = upstreamConnection.inputStream
            val wrapped = object : FilterInputStream(upstream) {
                override fun close() {
                    try {
                        super.close()
                    } finally {
                        upstreamConnection.disconnect()
                    }
                }
            }
            val contentType = upstreamConnection.contentType
                ?.substringBefore(";")?.takeIf { it.isNotBlank() } ?: "audio/mpeg"
            val contentLength = upstreamConnection.getHeaderFieldLong("Content-Length", -1L)
            val status = if (statusCode == 206) Status.PARTIAL_CONTENT else Status.OK
            val response = if (contentLength >= 0) {
                newFixedLengthResponse(status, contentType, wrapped, contentLength)
            } else {
                newChunkedResponse(status, contentType, wrapped)
            }
            upstreamConnection.getHeaderField("Content-Range")?.let {
                response.addHeader("Content-Range", it)
            }
            response.addHeader("Accept-Ranges", upstreamConnection.getHeaderField("Accept-Ranges") ?: "bytes")
            response.addHeader("Cache-Control", "no-store")
            response.addHeader("X-Content-Type-Options", "nosniff")
            response
        } catch (exception: Exception) {
            remoteConnection?.disconnect()
            json(
                Status.INTERNAL_ERROR,
                error("Phone could not stream this public Drive file: ${exception.message ?: exception.javaClass.simpleName}")
            )
        }
    }

    /**
     * The TV has an older Chromium/TLS stack. These fixed Google endpoints are relayed
     * through the paired phone so the TV only needs to reach the phone on its LAN.
     * The response is returned to the TV; OAuth tokens are not saved on the phone.
     */
    private fun proxyGoogle(session: IHTTPSession, endpoint: String): Response {
        if (!isLibraryAuthorized(session)) {
            return json(Status.UNAUTHORIZED, error("Pair this TV with the phone helper first."))
        }
        val body = readBody(session)
            ?: return json(Status.BAD_REQUEST, error("Invalid Google authorization request."))
        return proxyGooglePost(endpoint, body)
    }

    private fun proxyGooglePost(endpoint: String, body: String): Response {
        var connection: HttpURLConnection? = null
        return try {
            connection = (URL("https://oauth2.googleapis.com/$endpoint").openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = GOOGLE_CONNECT_TIMEOUT_MS
                readTimeout = GOOGLE_READ_TIMEOUT_MS
                doOutput = true
                setRequestProperty("Content-Type", "application/x-www-form-urlencoded")
                setRequestProperty("Accept", "application/json")
            }
            connection.outputStream.use { output ->
                output.write(body.toByteArray(StandardCharsets.UTF_8))
            }
            val statusCode = connection.responseCode
            val stream = if (statusCode in 200..299) connection.inputStream else connection.errorStream
            val responseText = stream?.bufferedReader(StandardCharsets.UTF_8)?.use { it.readText() } ?: "{}"
            val payload = runCatching { JSONObject(responseText) }.getOrElse {
                error("Google returned a non-JSON authorization response ($statusCode).")
            }
            json(Status.lookup(statusCode) ?: Status.INTERNAL_ERROR, payload)
        } catch (exception: Exception) {
            json(Status.INTERNAL_ERROR, error("Phone could not reach Google's authorization service: ${exception.message ?: exception.javaClass.simpleName}"))
        } finally {
            connection?.disconnect()
        }
    }

    private fun proxyPublicFolderList(session: IHTTPSession): Response {
        if (!isLibraryAuthorized(session)) {
            return json(Status.UNAUTHORIZED, error("Pair this TV with the phone helper first."))
        }
        val body = readBody(session)
            ?: return json(Status.BAD_REQUEST, error("Send folder ID, API key and optional resource key as JSON."))
        val data = runCatching { JSONObject(body) }.getOrElse {
            return json(Status.BAD_REQUEST, error("Invalid public-folder request."))
        }
        val folderId = data.optString("folderId", "")
        val apiKey = data.optString("apiKey", "")
        val resourceKey = data.optString("resourceKey", "")
        val pageToken = data.optString("pageToken", "")
        if (!folderId.matches(Regex("^[A-Za-z0-9_-]{10,}$")) || apiKey.isBlank()) {
            return json(Status.BAD_REQUEST, error("The public folder ID or Google API key is missing."))
        }

        val query = "'$folderId' in parents and trashed = false"
        val endpoint = Uri.parse("https://www.googleapis.com/drive/v3/files").buildUpon()
            .appendQueryParameter("q", query)
            .appendQueryParameter("fields", "nextPageToken,files(id,name,mimeType,resourceKey)")
            .appendQueryParameter("pageSize", "100")
            .appendQueryParameter("spaces", "drive")
            .appendQueryParameter("supportsAllDrives", "true")
            .appendQueryParameter("includeItemsFromAllDrives", "true")
            .appendQueryParameter("key", apiKey)
            .apply { if (pageToken.isNotBlank()) appendQueryParameter("pageToken", pageToken) }
            .build()

        var connection: HttpURLConnection? = null
        return try {
            connection = (URL(endpoint.toString()).openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                connectTimeout = GOOGLE_CONNECT_TIMEOUT_MS
                readTimeout = GOOGLE_READ_TIMEOUT_MS
                setRequestProperty("Accept", "application/json")
                if (resourceKey.isNotBlank()) {
                    setRequestProperty("X-Goog-Drive-Resource-Keys", "$folderId/$resourceKey")
                }
            }
            val statusCode = connection.responseCode
            val stream = if (statusCode in 200..299) connection.inputStream else connection.errorStream
            val responseText = stream?.bufferedReader(StandardCharsets.UTF_8)?.use { it.readText() } ?: "{}"
            val payload = runCatching { JSONObject(responseText) }.getOrElse {
                error("Google Drive returned a non-JSON response ($statusCode).")
            }
            json(Status.lookup(statusCode) ?: Status.INTERNAL_ERROR, payload)
        } catch (exception: Exception) {
            json(Status.INTERNAL_ERROR, error("Phone could not reach Google Drive: ${exception.message ?: exception.javaClass.simpleName}"))
        } finally {
            connection?.disconnect()
        }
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
        private const val LIBRARY_TOKEN_LIFETIME_MILLIS = 12 * 60 * 60 * 1000L
        private const val GOOGLE_CONNECT_TIMEOUT_MS = 15_000
        private const val GOOGLE_READ_TIMEOUT_MS = 25_000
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
