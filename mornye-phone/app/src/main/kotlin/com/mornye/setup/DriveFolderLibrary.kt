package com.mornye.setup

import android.content.Context
import android.net.Uri
import com.google.android.gms.auth.api.identity.AuthorizationRequest
import com.google.android.gms.auth.api.identity.Identity
import com.google.android.gms.common.api.Scope
import com.google.android.gms.tasks.Tasks
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.nio.charset.StandardCharsets
import java.util.ArrayDeque
import java.util.Locale
import java.util.concurrent.TimeUnit

internal data class DriveFolderScanResult(val folderNames: List<String>, val trackCount: Int)

internal data class DriveFolderBrowserItem(
    val id: String,
    val name: String,
    val resourceKey: String? = null
)

internal data class DriveFolderBrowserPage(
    val folders: List<DriveFolderBrowserItem>,
    val nextPageToken: String?
)

internal class DriveFolderLibraryException(
    val httpStatus: Int?,
    override val message: String
) : Exception(message)

/** Phone-only Drive folder catalogue. OAuth tokens stay in process memory. */
internal object DriveFolderLibrary {
    private const val PREFERENCES = "mornye_setup"
    private const val ROOTS_KEY = "drive_folder_roots_v1"
    private const val TRACKS_KEY = "drive_folder_tracks_v1"
    private const val DRIVE_READONLY_SCOPE = "https://www.googleapis.com/auth/drive.readonly"
    private const val FOLDER_MIME = "application/vnd.google-apps.folder"
    private const val MAX_DEPTH = 48
    private const val MAX_ENTRIES = 200_000
    private const val MAX_TRACKS = 100_000
    private const val TOKEN_CACHE_MILLIS = 45L * 60L * 1000L
    private const val CONNECT_TIMEOUT_MS = 15_000
    private const val READ_TIMEOUT_MS = 45_000

    private val audioExtensions = setOf(
        "mp3", "m4a", "m4b", "m4p", "aac", "flac", "wav", "wave",
        "ogg", "oga", "opus", "weba", "webm", "wma", "aif", "aiff",
        "alac", "ape", "wv", "amr", "3gp", "mp4", "mid", "midi"
    )

    @Volatile private var cachedAccessToken: String? = null
    @Volatile private var cachedTokenExpiresAt = 0L

    fun folderNames(context: Context): List<String> = runCatching {
        val roots = readRoots(context)
        (0 until roots.length()).mapNotNull { index ->
            roots.optJSONObject(index)?.optString("name")?.takeIf { it.isNotBlank() }
        }
    }.getOrDefault(emptyList())

    fun trackCount(context: Context): Int = readTracks(context).length()

    /** Keeps the Google token in RAM only; it is never sent to the TV or saved to preferences. */
    fun cacheAccessToken(accessToken: String) {
        if (accessToken.isBlank()) {
            throw DriveFolderLibraryException(null, "Google returned an empty Drive access token.")
        }
        rememberAccessToken(accessToken)
    }

    /**
     * Lists folders for the on-phone browser. The My Drive root uses the
     * root alias; Shared with me is a separate root query.
     */
    fun listFolders(
        context: Context,
        parentId: String? = null,
        sharedWithMeRoot: Boolean = false,
        pageToken: String? = null,
        parentResourceKey: String? = null
    ): DriveFolderBrowserPage {
        val token = accessToken(context)
        val query = when {
            sharedWithMeRoot && parentId == null ->
                "sharedWithMe = true and mimeType = '$FOLDER_MIME' and trashed = false"
            parentId == null ->
                "'root' in parents and mimeType = '$FOLDER_MIME' and trashed = false"
            else ->
                "'${parentId.replace("'", "\\'")}' in parents and mimeType = '$FOLDER_MIME' and trashed = false"
        }
        val params = Uri.Builder()
            .appendQueryParameter("q", query)
            .appendQueryParameter("fields", "nextPageToken,files(id,name,mimeType,resourceKey)")
            .appendQueryParameter("pageSize", "500")
            .appendQueryParameter("orderBy", "name")
            .appendQueryParameter("supportsAllDrives", "true")
            .appendQueryParameter("includeItemsFromAllDrives", "true")
        if (!pageToken.isNullOrBlank()) params.appendQueryParameter("pageToken", pageToken)
        val result = driveJson(
            token,
            "https://www.googleapis.com/drive/v3/files?${params.build().encodedQuery}",
            resourceId = parentId,
            resourceKey = parentResourceKey
        )
        val folders = result.optJSONArray("files") ?: JSONArray()
        val items = buildList {
            for (index in 0 until folders.length()) {
                val item = folders.optJSONObject(index) ?: continue
                val id = item.optString("id")
                val name = item.optString("name")
                if (id.isNotBlank() && name.isNotBlank()) {
                    add(DriveFolderBrowserItem(
                        id = id,
                        name = name,
                        resourceKey = item.optString("resourceKey").takeIf { it.isNotBlank() }
                    ))
                }
            }
        }
        return DriveFolderBrowserPage(
            folders = items,
            nextPageToken = result.optString("nextPageToken").takeIf { it.isNotBlank() }
        )
    }

    fun readTracks(context: Context): JSONArray {
        val raw = prefs(context).getString(TRACKS_KEY, "[]") ?: "[]"
        return runCatching { JSONArray(raw) }.getOrDefault(JSONArray())
    }

    fun selectedFolders(context: Context): List<DriveFolderBrowserItem> {
        val roots = readRoots(context)
        return buildList {
            for (index in 0 until roots.length()) {
                val root = roots.optJSONObject(index) ?: continue
                val id = root.optString("id")
                val name = root.optString("name")
                if (id.isNotBlank() && name.isNotBlank()) {
                    add(DriveFolderBrowserItem(id = id, name = name, resourceKey = root.optString("resourceKey").takeIf { it.isNotBlank() }))
                }
            }
        }
    }

    fun configure(context: Context, accessToken: String, selectedFolders: List<DriveFolderBrowserItem>): DriveFolderScanResult {
        val rootsById = selectedFolders
            .filter { it.id.isNotBlank() }
            .distinctBy { it.id }
        if (accessToken.isBlank() || rootsById.isEmpty()) {
            throw DriveFolderLibraryException(null, "Choose at least one Drive folder before building the TV library.")
        }
        rememberAccessToken(accessToken)
        val roots = JSONArray()
        for (selectedFolder in rootsById) {
            val folderId = selectedFolder.id
            if (!folderId.matches(Regex("^[A-Za-z0-9_-]{10,}$"))) {
                throw DriveFolderLibraryException(null, "Google returned an invalid folder identifier.")
            }
            val meta = driveJson(
                accessToken,
                "https://www.googleapis.com/drive/v3/files/${Uri.encode(folderId)}?fields=id,name,mimeType,resourceKey&supportsAllDrives=true",
                resourceId = folderId,
                resourceKey = selectedFolder.resourceKey
            )
            if (meta.optString("mimeType") != FOLDER_MIME) {
                throw DriveFolderLibraryException(null, "${meta.optString("name", "Selected item")} is not a folder. Choose a music folder from the on-phone Drive browser.")
            }
            roots.put(
                JSONObject()
                    .put("id", folderId)
                    .put("name", meta.optString("name", "Music folder"))
                    .put("resourceKey", meta.optString("resourceKey").ifBlank { selectedFolder.resourceKey.orEmpty() })
            )
        }
        val tracks = scan(accessToken, roots)
        prefs(context).edit()
            .putString(ROOTS_KEY, roots.toString())
            .putString(TRACKS_KEY, tracks.toString())
            .apply()
        return DriveFolderScanResult(folderNames(context), tracks.length())
    }

    fun rescan(context: Context): DriveFolderScanResult {
        val roots = readRoots(context)
        if (roots.length() == 0) throw DriveFolderLibraryException(null, "Choose one or more Google Drive folders first.")
        val token = accessToken(context)
        val tracks = scan(token, roots)
        prefs(context).edit().putString(TRACKS_KEY, tracks.toString()).apply()
        return DriveFolderScanResult(folderNames(context), tracks.length())
    }

    fun clear(context: Context) {
        cachedAccessToken = null
        cachedTokenExpiresAt = 0L
        prefs(context).edit().remove(ROOTS_KEY).remove(TRACKS_KEY).apply()
    }

    fun openAudioConnection(context: Context, fileId: String, rangeHeader: String?, resourceKey: String? = null): HttpURLConnection {
        if (!isSelectedTrack(context, fileId)) {
            throw DriveFolderLibraryException(404, "This track is not part of the folders selected on the phone.")
        }
        val token = accessToken(context)
        val connection = (URL("https://www.googleapis.com/drive/v3/files/${Uri.encode(fileId)}?alt=media&supportsAllDrives=true").openConnection() as HttpURLConnection).apply {
            requestMethod = "GET"
            connectTimeout = CONNECT_TIMEOUT_MS
            readTimeout = READ_TIMEOUT_MS
            instanceFollowRedirects = true
            setRequestProperty("Authorization", "Bearer $token")
            setRequestProperty("Accept", "*/*")
            if (!rangeHeader.isNullOrBlank()) setRequestProperty("Range", rangeHeader)
            if (!resourceKey.isNullOrBlank()) setRequestProperty("X-Goog-Drive-Resource-Keys", "$fileId/$resourceKey")
        }
        val status = try {
            connection.responseCode
        } catch (_: Exception) {
            connection.disconnect()
            throw DriveFolderLibraryException(null, "Phone could not connect to Google Drive. Check the phone's internet connection.")
        }
        if (status !in 200..299) {
            val body = runCatching {
                connection.errorStream?.bufferedReader(StandardCharsets.UTF_8)?.use { it.readText() }.orEmpty()
            }.getOrDefault("")
            connection.disconnect()
            val detail = runCatching { JSONObject(body).optJSONObject("error")?.optString("message") }.getOrNull().orEmpty()
            throw DriveFolderLibraryException(status, when (status) {
                401, 403 -> "Google no longer allows Mornye to read this track. Reopen Mornye Setup and choose the Drive folders again."
                404 -> "This Drive track was deleted or moved. Rescan the selected folders on the phone."
                429 -> "Google Drive is temporarily rate-limiting playback. Try again shortly."
                else -> detail.ifBlank { "Google Drive could not stream this track (HTTP $status)." }
            })
        }
        return connection
    }

    private data class FolderNode(
        val id: String,
        val path: String,
        val depth: Int,
        val resourceKey: String,
        val rootName: String,
        val rootId: String
    )

    private fun scan(token: String, roots: JSONArray): JSONArray {
        val pending = ArrayDeque<FolderNode>()
        for (index in 0 until roots.length()) {
            val root = roots.optJSONObject(index) ?: continue
            val name = root.optString("name", "Music")
            pending.add(FolderNode(root.optString("id"), name, 0, root.optString("resourceKey"), name, root.optString("id")))
        }
        val visitedFolders = mutableSetOf<String>()
        val visitedFiles = mutableSetOf<String>()
        val tracks = JSONArray()
        var visitedEntries = 0
        while (pending.isNotEmpty() && tracks.length() < MAX_TRACKS) {
            val folder = pending.removeFirst()
            if (!visitedFolders.add(folder.id)) continue
            if (folder.depth > MAX_DEPTH) {
                throw DriveFolderLibraryException(null, "A selected music folder is nested more than $MAX_DEPTH levels. Select the music subfolder directly.")
            }
            var pageToken: String? = null
            val seenPageTokens = mutableSetOf<String>()
            do {
                val params = Uri.Builder()
                    .appendQueryParameter("q", "'${folder.id}' in parents and trashed = false")
                    .appendQueryParameter("fields", "nextPageToken,files(id,name,mimeType,size,modifiedTime,resourceKey)")
                    .appendQueryParameter("pageSize", "1000")
                    .appendQueryParameter("orderBy", "folder,name")
                    .appendQueryParameter("supportsAllDrives", "true")
                    .appendQueryParameter("includeItemsFromAllDrives", "true")
                if (!pageToken.isNullOrBlank()) params.appendQueryParameter("pageToken", pageToken)
                val url = "https://www.googleapis.com/drive/v3/files?${params.build().encodedQuery}"
                val page = driveJson(token, url, folder.id, folder.resourceKey)
                val files = page.optJSONArray("files") ?: JSONArray()
                for (index in 0 until files.length()) {
                    val item = files.optJSONObject(index) ?: continue
                    val id = item.optString("id")
                    val name = item.optString("name")
                    val mime = item.optString("mimeType", "application/octet-stream")
                    if (id.isBlank() || name.isBlank()) continue
                    visitedEntries++
                    if (visitedEntries > MAX_ENTRIES) {
                        throw DriveFolderLibraryException(null, "This Drive selection exceeds the current scan safety limit. Choose fewer or smaller folders.")
                    }
                    if (mime == FOLDER_MIME) {
                        pending.add(FolderNode(id, "${folder.path}/$name", folder.depth + 1, item.optString("resourceKey"), folder.rootName, folder.rootId))
                    } else if (isAudio(name, mime) && visitedFiles.add(id)) {
                        tracks.put(
                            JSONObject()
                                .put("id", id)
                                .put("name", name)
                                .put("mimeType", mime)
                                .put("source", "drive")
                                .put("folderPath", folder.path)
                                .put("rootFolder", folder.rootName)
                                .put("rootFolderId", folder.rootId)
                                .put("size", item.optString("size"))
                                .put("modifiedTime", item.optString("modifiedTime"))
                                .put("resourceKey", item.optString("resourceKey"))
                        )
                    }
                    if (tracks.length() >= MAX_TRACKS) break
                }
                pageToken = page.optString("nextPageToken").takeIf { it.isNotBlank() }
                if (pageToken != null && !seenPageTokens.add(pageToken)) {
                    throw DriveFolderLibraryException(null, "Google Drive returned a repeated page token. Retry the scan.")
                }
            } while (pageToken != null && tracks.length() < MAX_TRACKS)
        }
        return tracks
    }

    private fun isAudio(name: String, mimeType: String): Boolean {
        if (mimeType.startsWith("audio/")) return true
        return name.substringAfterLast('.', "").lowercase(Locale.US) in audioExtensions
    }

    private fun prefs(context: Context) = context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)

    private fun readRoots(context: Context): JSONArray {
        val raw = prefs(context).getString(ROOTS_KEY, "[]") ?: "[]"
        return runCatching { JSONArray(raw) }.getOrDefault(JSONArray())
    }

    private fun isSelectedTrack(context: Context, fileId: String): Boolean {
        if (!fileId.matches(Regex("^[A-Za-z0-9_-]{10,}$"))) return false
        val tracks = readTracks(context)
        for (index in 0 until tracks.length()) {
            if (tracks.optJSONObject(index)?.optString("id") == fileId) return true
        }
        return false
    }

    @Synchronized
    private fun accessToken(context: Context): String {
        val now = System.currentTimeMillis()
        val current = cachedAccessToken
        if (!current.isNullOrBlank() && now < cachedTokenExpiresAt - 5 * 60 * 1000L) return current
        val request = AuthorizationRequest.builder()
            .setRequestedScopes(listOf(Scope(DRIVE_READONLY_SCOPE)))
            .setOptOutIncludingGrantedScopes(true)
            .build()
        val result = try {
            Tasks.await(
                Identity.getAuthorizationClient(context.applicationContext).authorize(request),
                45,
                TimeUnit.SECONDS
            )
        } catch (_: Exception) {
            throw DriveFolderLibraryException(null, "Google Drive authorization expired. Open Mornye Setup and sign in again.")
        }
        if (result.hasResolution()) {
            throw DriveFolderLibraryException(null, "Google needs you to approve read-only Drive access again. Open Mornye Setup and sign in again.")
        }
        val token = result.accessToken
        if (token.isNullOrBlank()) {
            throw DriveFolderLibraryException(null, "Google returned no Drive access token. Reopen Mornye Setup and sign in again.")
        }
        rememberAccessToken(token)
        return token
    }

    @Synchronized
    private fun rememberAccessToken(token: String) {
        cachedAccessToken = token
        cachedTokenExpiresAt = System.currentTimeMillis() + TOKEN_CACHE_MILLIS
    }

    private fun driveJson(token: String, url: String, resourceId: String? = null, resourceKey: String? = null): JSONObject {
        val connection = (URL(url).openConnection() as HttpURLConnection).apply {
            requestMethod = "GET"
            connectTimeout = CONNECT_TIMEOUT_MS
            readTimeout = READ_TIMEOUT_MS
            instanceFollowRedirects = true
            setRequestProperty("Authorization", "Bearer $token")
            setRequestProperty("Accept", "application/json")
            if (!resourceId.isNullOrBlank() && !resourceKey.isNullOrBlank()) {
                setRequestProperty("X-Goog-Drive-Resource-Keys", "$resourceId/$resourceKey")
            }
        }
        try {
            val status = connection.responseCode
            val stream = if (status in 200..299) connection.inputStream else connection.errorStream
            val body = stream?.bufferedReader(StandardCharsets.UTF_8)?.use { it.readText() }.orEmpty()
            if (status !in 200..299) {
                val detail = runCatching { JSONObject(body).optJSONObject("error")?.optString("message") }.getOrNull()
                val message = when (status) {
                    401, 403 -> "Google cannot read this folder. Check the Google Drive read-only consent and folder permissions. ${detail.orEmpty()}"
                    404 -> "A selected Drive folder no longer exists. Remove it and choose the folder again."
                    429 -> "Google Drive is rate-limiting the library scan. Retry in a moment."
                    else -> detail?.takeIf { it.isNotBlank() } ?: "Drive request failed (HTTP $status)."
                }
                throw DriveFolderLibraryException(status, message)
            }
            return JSONObject(body)
        } catch (failure: DriveFolderLibraryException) {
            throw failure
        } catch (_: Exception) {
            throw DriveFolderLibraryException(null, "Phone could not reach Google Drive. Check the internet connection and retry.")
        } finally {
            connection.disconnect()
        }
    }
}
