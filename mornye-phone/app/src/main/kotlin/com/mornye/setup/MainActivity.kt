package com.mornye.setup

import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.database.Cursor
import android.graphics.Bitmap
import android.net.Uri
import android.os.Bundle
import android.provider.OpenableColumns
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.result.IntentSenderRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.google.android.gms.auth.api.identity.AuthorizationRequest
import com.google.android.gms.auth.api.identity.AuthorizationResult
import com.google.android.gms.auth.api.identity.Identity
import com.google.android.gms.common.api.ApiException
import com.google.android.gms.common.api.Scope
import com.google.zxing.BarcodeFormat
import com.google.zxing.qrcode.QRCodeWriter
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

private const val DRIVE_READONLY_SCOPE = "https://www.googleapis.com/auth/drive.readonly"
private const val SELECTED_TRACKS_KEY = "selected_tracks"

private data class DriveFolderNavigation(
    val parentId: String?,
    val title: String,
    val sharedWithMeRoot: Boolean,
    val resourceKey: String?
)

class MainActivity : ComponentActivity() {
    private val preferences by lazy { getSharedPreferences("mornye_setup", Context.MODE_PRIVATE) }
    private val individualFilesStatus = mutableStateOf("No individual audio files added.")
    private val selectedTrackNames = mutableStateOf<List<String>>(emptyList())
    private val publicSourcesText = mutableStateOf("")
    private val publicSourcesStatus = mutableStateOf("No public Drive links saved.")
    private val driveFolderStatus = mutableStateOf("No TV music folders selected.")
    private val selectedDriveFolderNames = mutableStateOf<List<String>>(emptyList())
    private val driveFolderBrowserOpen = mutableStateOf(false)
    private val driveFolderBrowserBusy = mutableStateOf(false)
    private val driveFolderBrowserItems = mutableStateOf<List<DriveFolderBrowserItem>>(emptyList())
    private val driveFolderBrowserError = mutableStateOf<String?>(null)
    private val driveFolderBrowserNextPageToken = mutableStateOf<String?>(null)
    private val selectedDriveFolders = mutableStateOf<Map<String, DriveFolderBrowserItem>>(emptyMap())
    private val currentDriveFolderId = mutableStateOf<String?>(null)
    private val currentDriveFolderResourceKey = mutableStateOf<String?>(null)
    private val currentDriveFolderName = mutableStateOf("My Drive")
    private val currentDriveFolderIsSharedRoot = mutableStateOf(false)
    private var driveFolderAccessToken: String? = null
    private var pendingDriveFolderAuthorization = false
    private val driveFolderNavigationStack = mutableListOf<DriveFolderNavigation>()

    private val authorizationLauncher = registerForActivityResult(
        ActivityResultContracts.StartIntentSenderForResult()
    ) { result ->
        if (result.resultCode == Activity.RESULT_OK && result.data != null) {
            try {
                val authorization = Identity.getAuthorizationClient(this)
                    .getAuthorizationResultFromIntent(result.data!!)
                handleAuthorizationResult(authorization)
            } catch (error: Exception) {
                pendingDriveFolderAuthorization = false
                driveFolderStatus.value = authorizationError(error)
            }
        } else {
            pendingDriveFolderAuthorization = false
            driveFolderStatus.value = "Google Drive read-only access was cancelled."
        }
    }

    private val pickAudioLauncher = registerForActivityResult(
        ActivityResultContracts.OpenMultipleDocuments()
    ) { uris ->
        if (uris.isNullOrEmpty()) return@registerForActivityResult
        val previous = readSelectedTracks()
        val existing = mutableSetOf<String>()
        for (index in 0 until previous.length()) {
            val oldUri = previous.optJSONObject(index)?.optString("uri", "") ?: ""
            if (oldUri.isNotBlank()) existing.add(oldUri)
        }
        val updated = previous
        var added = 0
        for (uri in uris) {
            if (uri.toString() in existing) continue
            try {
                contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
            } catch (_: SecurityException) {
                // Some document providers grant a temporary rather than persistable URI.
            }
            val item = describePickedAudio(uri) ?: continue
            updated.put(item)
            existing.add(uri.toString())
            added += 1
        }
        saveSelectedTracks(updated)
        selectedTrackNames.value = selectedNames(updated)
        individualFilesStatus.value = if (added > 0) {
            "Added $added audio file(s). Start the helper, then load phone music on the TV."
        } else {
            "No new audio files were selected."
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        selectedTrackNames.value = selectedNames(readSelectedTracks())
        selectedDriveFolderNames.value = DriveFolderLibrary.folderNames(this)
        driveFolderStatus.value = if (selectedDriveFolderNames.value.isEmpty()) {
            "No TV music folders selected."
        } else {
            "${selectedDriveFolderNames.value.size} approved folder(s) · ${DriveFolderLibrary.trackCount(this)} audio tracks on this phone."
        }
        publicSourcesText.value = preferences.getString("public_sources_text", "") ?: ""
        publicSourcesStatus.value = if (publicSourcesText.value.isBlank()) {
            "No public Drive links saved."
        } else {
            "Public Drive links are saved on this phone."
        }
        setContent {
            val colors = darkColorScheme(
                primary = Color(0xFFFF7558),
                onPrimary = Color(0xFF241619),
                secondary = Color(0xFFA99ACB),
                background = Color(0xFF111116),
                surface = Color(0xFF211F27),
                surfaceVariant = Color(0xFF302A32),
                onBackground = Color(0xFFF3E9DC),
                onSurface = Color(0xFFF3E9DC),
                onSurfaceVariant = Color(0xFFB4A8A1)
            )
            MaterialTheme(colorScheme = colors) {
                MornyeSetupScreen(
                    preferences = preferences,
                    individualFilesStatus = individualFilesStatus.value,
                    selectedTrackNames = selectedTrackNames.value,
                    driveFolderStatus = driveFolderStatus.value,
                    selectedDriveFolderNames = selectedDriveFolderNames.value,
                    publicSourcesText = publicSourcesText.value,
                    publicSourcesStatus = publicSourcesStatus.value,
                    onSavePublicSources = { value ->
                        val clean = value.lineSequence().take(100).joinToString("\n").take(16000)
                        preferences.edit().putString("public_sources_text", clean).apply()
                        publicSourcesText.value = clean
                        publicSourcesStatus.value = "Saved. Start the helper and import these public links on the TV once."
                    },
                    onPickAudio = { pickAudioLauncher.launch(arrayOf("audio/*", "application/octet-stream")) },
                    driveFolderBrowserOpen = driveFolderBrowserOpen.value,
                    driveFolderBrowserBusy = driveFolderBrowserBusy.value,
                    driveFolderBrowserItems = driveFolderBrowserItems.value,
                    driveFolderBrowserError = driveFolderBrowserError.value,
                    driveFolderBrowserHasMore = driveFolderBrowserNextPageToken.value != null,
                    selectedDriveFolders = selectedDriveFolders.value,
                    currentDriveFolderName = currentDriveFolderName.value,
                    canNavigateUp = driveFolderNavigationStack.isNotEmpty(),
                    currentDriveFolderIsSharedRoot = currentDriveFolderIsSharedRoot.value,
                    onPickDriveFolders = { requestDriveFolderAccess() },
                    onOpenDriveFolder = { openDriveFolder(it) },
                    onToggleDriveFolder = { toggleDriveFolder(it) },
                    onNavigateUpDriveFolder = { navigateUpDriveFolder() },
                    onShowMyDrive = { showDriveRoot(sharedWithMe = false) },
                    onShowSharedWithMe = { showDriveRoot(sharedWithMe = true) },
                    onLoadMoreDriveFolders = { loadMoreDriveFolders() },
                    onConfirmDriveFolders = { confirmDriveFolderSelection() },
                    onDismissDriveFolderBrowser = { driveFolderBrowserOpen.value = false },
                    onRescanDriveFolders = { rescanDriveFolders() },
                    onClearDriveFolders = {
                        DriveFolderLibrary.clear(this)
                        driveFolderAccessToken = null
                        selectedDriveFolders.value = emptyMap()
                        selectedDriveFolderNames.value = emptyList()
                        driveFolderStatus.value = "Phone-side LG TV Drive library cleared."
                    },
                    onClearSelection = {
                        saveSelectedTracks(JSONArray())
                        selectedTrackNames.value = emptyList()
                        individualFilesStatus.value = "Selected phone library cleared."
                    }
                )
            }
        }
    }

    private fun requestDriveFolderAccess() {
        pendingDriveFolderAuthorization = true
        driveFolderStatus.value = "Opening Google's read-only Drive access…"
        val request = AuthorizationRequest.builder()
            .setRequestedScopes(listOf(Scope(DRIVE_READONLY_SCOPE)))
            .setOptOutIncludingGrantedScopes(true)
            .build()
        Identity.getAuthorizationClient(this)
            .authorize(request)
            .addOnSuccessListener { result ->
                if (result.hasResolution()) {
                    val pendingIntent = result.pendingIntent
                    if (pendingIntent == null) {
                        pendingDriveFolderAuthorization = false
                        driveFolderStatus.value = "Google did not provide the Drive access screen. Try again."
                    } else {
                        authorizationLauncher.launch(
                            IntentSenderRequest.Builder(pendingIntent.intentSender).build()
                        )
                    }
                } else {
                    handleAuthorizationResult(result)
                }
            }
            .addOnFailureListener { error ->
                pendingDriveFolderAuthorization = false
                driveFolderStatus.value = authorizationError(error)
            }
    }

    private fun handleAuthorizationResult(authorization: AuthorizationResult) {
        if (!pendingDriveFolderAuthorization) {
            driveFolderStatus.value = "Google Drive authorization was not started. Tap Sign in & browse again."
            return
        }
        pendingDriveFolderAuthorization = false
        val accessToken = authorization.accessToken
        if (accessToken.isNullOrBlank()) {
            driveFolderStatus.value = "Google returned no Drive access token. Check the OAuth consent screen and try again."
            return
        }
        try {
            DriveFolderLibrary.cacheAccessToken(accessToken)
            driveFolderAccessToken = accessToken
            selectedDriveFolders.value = DriveFolderLibrary.selectedFolders(this)
                .associateBy { it.id }
            driveFolderNavigationStack.clear()
            loadDriveFolderBrowser(null, "My Drive", sharedWithMeRoot = false)
        } catch (error: Exception) {
            driveFolderStatus.value = (error as? DriveFolderLibraryException)?.message
                ?: authorizationError(error)
        }
    }

    private fun loadDriveFolderBrowser(
        parentId: String?,
        title: String,
        sharedWithMeRoot: Boolean,
        append: Boolean = false,
        resourceKey: String? = null
    ) {
        driveFolderBrowserBusy.value = true
        driveFolderBrowserError.value = null
        Thread {
            try {
                val page = DriveFolderLibrary.listFolders(
                    applicationContext,
                    parentId = parentId,
                    sharedWithMeRoot = sharedWithMeRoot,
                    pageToken = if (append) driveFolderBrowserNextPageToken.value else null,
                    parentResourceKey = resourceKey
                )
                runOnUiThread {
                    currentDriveFolderId.value = parentId
                    currentDriveFolderName.value = title
                    currentDriveFolderIsSharedRoot.value = sharedWithMeRoot
                    currentDriveFolderResourceKey.value = resourceKey
                    driveFolderBrowserItems.value = if (append) {
                        driveFolderBrowserItems.value + page.folders
                    } else {
                        page.folders
                    }
                    driveFolderBrowserNextPageToken.value = page.nextPageToken
                    driveFolderBrowserBusy.value = false
                    driveFolderBrowserOpen.value = true
                }
            } catch (error: Exception) {
                runOnUiThread {
                    driveFolderBrowserBusy.value = false
                    driveFolderBrowserError.value =
                        (error as? DriveFolderLibraryException)?.message
                            ?: "Could not browse Google Drive. Check the read-only permission and retry."
                    driveFolderBrowserOpen.value = true
                }
            }
        }.start()
    }

    private fun showDriveRoot(sharedWithMe: Boolean) {
        driveFolderNavigationStack.clear()
        loadDriveFolderBrowser(
            parentId = null,
            title = if (sharedWithMe) "Shared with me" else "My Drive",
            sharedWithMeRoot = sharedWithMe
        )
    }

    private fun openDriveFolder(folder: DriveFolderBrowserItem) {
        driveFolderNavigationStack.add(
            DriveFolderNavigation(
                parentId = currentDriveFolderId.value,
                title = currentDriveFolderName.value,
                sharedWithMeRoot = currentDriveFolderIsSharedRoot.value,
                resourceKey = currentDriveFolderResourceKey.value
            )
        )
        loadDriveFolderBrowser(folder.id, folder.name, sharedWithMeRoot = false, resourceKey = folder.resourceKey)
    }

    private fun navigateUpDriveFolder() {
        if (driveFolderNavigationStack.isEmpty()) return
        val previous = driveFolderNavigationStack.removeAt(driveFolderNavigationStack.lastIndex)
        loadDriveFolderBrowser(
            parentId = previous.parentId,
            title = previous.title,
            sharedWithMeRoot = previous.sharedWithMeRoot,
            resourceKey = previous.resourceKey
        )
    }

    private fun toggleDriveFolder(folder: DriveFolderBrowserItem) {
        val next = selectedDriveFolders.value.toMutableMap()
        if (next.containsKey(folder.id)) {
            next.remove(folder.id)
        } else {
            next[folder.id] = folder
        }
        selectedDriveFolders.value = next
    }

    private fun loadMoreDriveFolders() {
        if (driveFolderBrowserBusy.value || driveFolderBrowserNextPageToken.value == null) return
        loadDriveFolderBrowser(
            parentId = currentDriveFolderId.value,
            title = currentDriveFolderName.value,
            sharedWithMeRoot = currentDriveFolderIsSharedRoot.value,
            append = true,
            resourceKey = currentDriveFolderResourceKey.value
        )
    }

    private fun confirmDriveFolderSelection() {
        val token = driveFolderAccessToken
        val selected = selectedDriveFolders.value.values.toList()
        if (token.isNullOrBlank() || selected.isEmpty()) {
            driveFolderBrowserError.value = "Select one or more folders to add to your TV library."
            return
        }
        driveFolderBrowserBusy.value = true
        driveFolderBrowserError.value = null
        driveFolderStatus.value = "Scanning the selected folders for music…"
        Thread {
            try {
                val result = DriveFolderLibrary.configure(
                    applicationContext,
                    token,
                    selected
                )
                runOnUiThread {
                    selectedDriveFolderNames.value = result.folderNames
                    driveFolderStatus.value =
                        "${result.trackCount} audio tracks found in ${result.folderNames.size} selected Drive folder(s). Start the helper, then connect the TV."
                    driveFolderBrowserBusy.value = false
                    driveFolderBrowserOpen.value = false
                }
            } catch (error: Exception) {
                runOnUiThread {
                    driveFolderBrowserBusy.value = false
                    driveFolderBrowserError.value =
                        (error as? DriveFolderLibraryException)?.message
                            ?: "Could not scan the selected folders. Check Google Drive access and try again."
                    driveFolderStatus.value = driveFolderBrowserError.value
                        ?: "Drive folder scan failed."
                }
            }
        }.start()
    }

    private fun rescanDriveFolders() {
        driveFolderStatus.value = "Refreshing the selected Drive folders…"
        Thread {
            try {
                val result = DriveFolderLibrary.rescan(applicationContext)
                runOnUiThread {
                    selectedDriveFolderNames.value = result.folderNames
                    driveFolderStatus.value = "Library refreshed · ${result.trackCount} audio tracks in ${result.folderNames.size} folders."
                }
            } catch (error: Exception) {
                runOnUiThread {
                    driveFolderStatus.value = (error as? DriveFolderLibraryException)?.message
                        ?: "Could not refresh the Drive library. Reopen Mornye Setup and check Google access."
                }
            }
        }.start()
    }

    private fun authorizationError(error: Throwable): String {
        val detail = if (error is ApiException) {
            "Google authorization error ${error.statusCode}: ${error.statusMessage ?: error.message}"
        } else {
            error.message ?: error.javaClass.simpleName
        }
        return "$detail. Check that Google Drive API is enabled, the `drive.readonly` scope is added under OAuth Data Access, your Google account is a consent-screen test user, and the Android OAuth client matches com.mornye.setup and this APK's signing SHA-1."
    }

    private fun describePickedAudio(uri: Uri): JSONObject? {
        var name = "Audio file"
        var cursor: Cursor? = null
        try {
            cursor = contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            if (cursor != null && cursor.moveToFirst()) {
                val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (nameIndex >= 0) name = cursor.getString(nameIndex) ?: name
            }
        } catch (_: Exception) {
            // Use the provider's URI and MIME type even when metadata is unavailable.
        } finally {
            cursor?.close()
        }
        val mimeType = contentResolver.getType(uri) ?: "audio/*"
        val extension = name.substringAfterLast('.', "").lowercase()
        if (!mimeType.startsWith("audio/") &&
            extension !in setOf("mp3", "m4a", "m4b", "m4p", "aac", "flac", "wav", "wave", "ogg", "oga", "opus", "weba", "webm", "wma", "aif", "aiff", "alac", "ape", "wv", "amr", "3gp", "mp4", "mid", "midi")
        ) return null
        return JSONObject()
            .put("id", UUID.randomUUID().toString())
            .put("uri", uri.toString())
            .put("name", name)
            .put("mimeType", mimeType)
    }

    private fun readSelectedTracks(): JSONArray {
        val stored = preferences.getString(SELECTED_TRACKS_KEY, "[]") ?: "[]"
        return runCatching { JSONArray(stored) }.getOrDefault(JSONArray())
    }

    private fun saveSelectedTracks(items: JSONArray) {
        preferences.edit().putString(SELECTED_TRACKS_KEY, items.toString()).apply()
    }

    private fun selectedNames(items: JSONArray): List<String> =
        (0 until items.length()).mapNotNull { index ->
            items.optJSONObject(index)?.optString("name", null)?.takeIf { it.isNotBlank() }
        }
}

@Composable
private fun MornyeSetupScreen(
    preferences: android.content.SharedPreferences,
    individualFilesStatus: String,
    selectedTrackNames: List<String>,
    driveFolderStatus: String,
    selectedDriveFolderNames: List<String>,
    publicSourcesText: String,
    publicSourcesStatus: String,
    driveFolderBrowserOpen: Boolean,
    driveFolderBrowserBusy: Boolean,
    driveFolderBrowserItems: List<DriveFolderBrowserItem>,
    driveFolderBrowserError: String?,
    driveFolderBrowserHasMore: Boolean,
    selectedDriveFolders: Map<String, DriveFolderBrowserItem>,
    currentDriveFolderName: String,
    canNavigateUp: Boolean,
    currentDriveFolderIsSharedRoot: Boolean,
    onSavePublicSources: (String) -> Unit,
    onPickAudio: () -> Unit,
    onClearSelection: () -> Unit,
    onPickDriveFolders: () -> Unit,
    onOpenDriveFolder: (DriveFolderBrowserItem) -> Unit,
    onToggleDriveFolder: (DriveFolderBrowserItem) -> Unit,
    onNavigateUpDriveFolder: () -> Unit,
    onShowMyDrive: () -> Unit,
    onShowSharedWithMe: () -> Unit,
    onLoadMoreDriveFolders: () -> Unit,
    onConfirmDriveFolders: () -> Unit,
    onDismissDriveFolderBrowser: () -> Unit,
    onRescanDriveFolders: () -> Unit,
    onClearDriveFolders: () -> Unit
) {
    val context = LocalContext.current
    var clientId by remember { mutableStateOf(preferences.getString("client_id", "") ?: "") }
    var tvClientSecret by remember { mutableStateOf(preferences.getString("tv_client_secret", "") ?: "") }
    var apiKey by remember { mutableStateOf(preferences.getString("api_key", "") ?: "") }
    var projectNumber by remember { mutableStateOf(preferences.getString("project_number", "") ?: "") }
    var publicLinks by remember { mutableStateOf(publicSourcesText) }
    var message by remember { mutableStateOf("Enter your TV Google Cloud values once. They are sent only to your paired TV.") }
    val helper by SetupService.status.collectAsState()
    val saved = clientId.isNotBlank() && tvClientSecret.isNotBlank() &&
        apiKey.isNotBlank() && projectNumber.isNotBlank() && projectNumber.all { it.isDigit() }

    fun persist() {
        preferences.edit()
            .putString("client_id", clientId.trim())
            .putString("tv_client_secret", tvClientSecret.trim())
            .putString("api_key", apiKey.trim())
            .putString("project_number", projectNumber.trim())
            .apply()
    }

    Surface(modifier = Modifier.fillMaxSize(), color = Color(0xFF111116)) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .safeDrawingPadding()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp, vertical = 24.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp)
        ) {
            Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
                Text("MORNYE / SETUP", color = Color(0xFFFF927A), fontSize = 11.sp, fontWeight = FontWeight.Bold, letterSpacing = 2.sp)
                Text("Your TV, configured.", color = Color(0xFFF3E9DC), fontSize = 30.sp, fontWeight = FontWeight.SemiBold)
                Text("Connect Google Drive, choose music on your phone, and send it to Mornye Music on your TV.", color = Color(0xFFB4A8A1), fontSize = 14.sp)
            }

            Card(
                modifier = Modifier.fillMaxWidth(),
                colors = CardDefaults.cardColors(containerColor = Color(0xFF25212A)),
                shape = RoundedCornerShape(14.dp)
            ) {
                Column(modifier = Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(11.dp)) {
                    Text("DRIVE FOLDERS FOR YOUR LG TV", color = Color(0xFFFF927A), fontSize = 10.sp, fontWeight = FontWeight.Bold, letterSpacing = 1.8.sp)
                    Text("Browse your Drive on this phone and add music folders to the TV library.", fontWeight = FontWeight.SemiBold)
                    Text(
                        "Google requires read-only access to Drive so Mornye can list music inside a folder. This permission technically covers all files in Drive; Mornye only indexes folders you select here and never edits or deletes Drive content. Your Google token stays on the phone.",
                        color = Color(0xFFB4A8A1),
                        fontSize = 12.sp
                    )
                    Button(onClick = onPickDriveFolders, modifier = Modifier.fillMaxWidth()) {
                        Text(if (selectedDriveFolderNames.isEmpty()) "Sign in & browse Drive folders" else "Change selected folders")
                    }
                    if (selectedDriveFolderNames.isNotEmpty()) {
                        Text("${selectedDriveFolderNames.size} approved folder(s) · ${DriveFolderLibrary.trackCount(context)} tracks", color = Color(0xFFB4A8A1), fontSize = 12.sp)
                        selectedDriveFolderNames.take(8).forEach { name ->
                            Text("▸ $name", color = Color(0xFFE8DDD3), fontSize = 12.sp, maxLines = 1)
                        }
                        if (selectedDriveFolderNames.size > 8) Text("and ${selectedDriveFolderNames.size - 8} more…", color = Color(0xFFB4A8A1), fontSize = 11.sp)
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                        OutlinedButton(onClick = onRescanDriveFolders, modifier = Modifier.weight(1f), enabled = selectedDriveFolderNames.isNotEmpty()) {
                            Text("Rescan library")
                        }
                        OutlinedButton(onClick = onClearDriveFolders, enabled = selectedDriveFolderNames.isNotEmpty()) {
                            Text("Clear")
                        }
                    }
                    Text(driveFolderStatus, color = Color(0xFFFFD7CA), fontSize = 12.sp)
                }
            }

            Card(
                modifier = Modifier.fillMaxWidth(),
                colors = CardDefaults.cardColors(containerColor = Color(0xFF211F27)),
                shape = RoundedCornerShape(14.dp)
            ) {
                Column(modifier = Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(11.dp)) {
                    Text("INDIVIDUAL FILES · OPTIONAL", color = Color(0xFFFF927A), fontSize = 10.sp, fontWeight = FontWeight.Bold, letterSpacing = 1.8.sp)
                    Text("Add one-off songs outside your selected folders.", fontWeight = FontWeight.SemiBold)
                    Text(
                        "Use Android's standard document picker for individual audio files. This is optional and does not require a second Google sign-in.",
                        color = Color(0xFFB4A8A1),
                        fontSize = 12.sp
                    )
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                        Button(onClick = onPickAudio, modifier = Modifier.weight(1f), enabled = true) {
                            Text("Choose individual audio")
                        }
                        OutlinedButton(onClick = onClearSelection, enabled = selectedTrackNames.isNotEmpty()) {
                            Text("Clear")
                        }
                    }
                    Text("${selectedTrackNames.size} audio file(s) selected for the TV", color = Color(0xFFB4A8A1), fontSize = 12.sp)
                    Text(individualFilesStatus, color = Color(0xFFFFD7CA), fontSize = 12.sp)
                    selectedTrackNames.take(6).forEach { name ->
                        Text("• $name", color = Color(0xFFE8DDD3), fontSize = 12.sp, maxLines = 1)
                    }
                    if (selectedTrackNames.size > 6) {
                        Text("and ${selectedTrackNames.size - 6} more…", color = Color(0xFFB4A8A1), fontSize = 11.sp)
                    }
                }
            }

            Card(
                modifier = Modifier.fillMaxWidth(),
                colors = CardDefaults.cardColors(containerColor = Color(0xFF25212A)),
                shape = RoundedCornerShape(14.dp)
            ) {
                Column(modifier = Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text("PUBLIC DRIVE LIBRARY", color = Color(0xFFFF927A), fontSize = 10.sp, fontWeight = FontWeight.Bold, letterSpacing = 1.8.sp)
                    Text("Add public files and folders here, not with the TV remote.", fontWeight = FontWeight.SemiBold)
                    Text(
                        "Paste one Google Drive share URL per line. Folder links are detected automatically; prefix a line with folder: or file: to override the type. You can also write Label | URL. Share each item as Anyone with the link – Viewer. The TV imports this list once, then accesses public Drive directly without keeping the phone/PC helper running.",
                        color = Color(0xFFB4A8A1),
                        fontSize = 12.sp
                    )
                    OutlinedTextField(
                        value = publicLinks,
                        onValueChange = { publicLinks = it },
                        modifier = Modifier.fillMaxWidth(),
                        minLines = 4,
                        maxLines = 8,
                        label = { Text("Google Drive file/folder URLs") },
                        placeholder = { Text("https://drive.google.com/drive/folders/...\nhttps://drive.google.com/file/d/...") }
                    )
                    Button(
                        onClick = { onSavePublicSources(publicLinks) },
                        modifier = Modifier.fillMaxWidth()
                    ) { Text("Save public library links") }
                    Text(publicSourcesStatus, color = Color(0xFFFFD7CA), fontSize = 12.sp)
                    Text("LG webOS 4.0's documented audio formats are FLAC, MP3, PCM WAV, OGG/Vorbis and WMA. AAC/AMR audio may also be carried in supported MP4/3GP containers. Mornye recognises additional extensions (M4A/M4B, Opus, AIFF, ALAC, APE, WavPack and MIDI), but those codecs are not listed as native webOS 4.0 audio support, so playback is not guaranteed.", color = Color(0xFFB4A8A1), fontSize = 11.sp)
                }
            }

            Card(
                modifier = Modifier.fillMaxWidth(),
                colors = CardDefaults.cardColors(containerColor = Color(0xFF211F27)),
                shape = RoundedCornerShape(14.dp)
            ) {
                Column(modifier = Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(11.dp)) {
                    Text("GOOGLE CLOUD SETUP FOR THE TV", color = Color(0xFFFF927A), fontSize = 10.sp, fontWeight = FontWeight.Bold, letterSpacing = 1.8.sp)
                    Text("These are the TV's values, not the Android OAuth client. Google's device token exchange requires this TV client secret too.", fontWeight = FontWeight.SemiBold)
                    OutlinedTextField(
                        value = clientId,
                        onValueChange = { clientId = it },
                        modifier = Modifier.fillMaxWidth(),
                        singleLine = true,
                        label = { Text("TV OAuth client ID") },
                        placeholder = { Text("...apps.googleusercontent.com") }
                    )
                    OutlinedTextField(
                        value = tvClientSecret,
                        onValueChange = { tvClientSecret = it },
                        modifier = Modifier.fillMaxWidth(),
                        singleLine = true,
                        visualTransformation = PasswordVisualTransformation(),
                        label = { Text("TV OAuth client secret") }
                    )
                    OutlinedTextField(
                        value = apiKey,
                        onValueChange = { apiKey = it },
                        modifier = Modifier.fillMaxWidth(),
                        singleLine = true,
                        visualTransformation = PasswordVisualTransformation(),
                        label = { Text("Google API key") }
                    )
                    OutlinedTextField(
                        value = projectNumber,
                        onValueChange = { projectNumber = it.filter(Char::isDigit).take(24) },
                        modifier = Modifier.fillMaxWidth(),
                        singleLine = true,
                        label = { Text("Google Cloud project number") },
                        placeholder = { Text("Numeric project number") }
                    )
                    Button(
                        onClick = {
                            persist()
                            message = "Google Cloud values saved on this phone."
                        },
                        modifier = Modifier.fillMaxWidth(),
                        colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF3A2A30), contentColor = Color(0xFFFFD7CA))
                    ) { Text("Save TV configuration") }
                    Text(message, color = Color(0xFFB4A8A1), fontSize = 12.sp)
                }
            }

            Card(
                modifier = Modifier.fillMaxWidth(),
                colors = CardDefaults.cardColors(containerColor = Color(0xFF29232B)),
                shape = RoundedCornerShape(14.dp)
            ) {
                Column(modifier = Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                            Text("PHONE-TO-TV BRIDGE", color = Color(0xFFFF927A), fontSize = 10.sp, fontWeight = FontWeight.Bold, letterSpacing = 1.8.sp)
                            Text(if (helper.running) "Helper is running" else "Helper is stopped", fontWeight = FontWeight.SemiBold)
                        }
                        Surface(
                            color = if (helper.running) Color(0xFF294A3B) else Color(0xFF39343C),
                            shape = RoundedCornerShape(20.dp)
                        ) {
                            Text(
                                if (helper.running) "RUNNING" else "STOPPED",
                                color = if (helper.running) Color(0xFFA8F0C5) else Color(0xFFB4A8A1),
                                fontSize = 9.sp,
                                fontWeight = FontWeight.Bold,
                                modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp)
                            )
                        }
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                        Button(
                            onClick = {
                                persist()
                                if (!saved && selectedTrackNames.isEmpty() && selectedDriveFolderNames.isEmpty() && publicLinks.isBlank()) {
                                    message = "Choose Drive folders or audio files, save public links, or enter TV configuration before starting the helper."
                                } else {
                                    SetupService.start(context)
                                    message = "Starting the local setup helper…"
                                }
                            },
                            enabled = !helper.running,
                            modifier = Modifier.weight(1f)
                        ) { Text("Start helper") }
                        OutlinedButton(
                            onClick = { SetupService.stop(context) },
                            enabled = helper.running,
                            modifier = Modifier.weight(1f)
                        ) { Text("Stop helper") }
                    }
                    if (helper.running) {
                        Text("On the TV, open Settings → Configure from Android phone.", fontSize = 13.sp)
                        Text("PHONE HELPER URL", color = Color(0xFFFF927A), fontSize = 10.sp, fontWeight = FontWeight.Bold, letterSpacing = 1.5.sp)
                        if (helper.urls.isEmpty()) {
                            Text("No local IPv4 address found. Connect this phone to your home Wi-Fi and retry.", color = Color(0xFFFFB6A7), fontSize = 12.sp)
                        } else {
                            helper.urls.forEach { url ->
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Text(url, modifier = Modifier.weight(1f), fontSize = 13.sp)
                                    OutlinedButton(onClick = { copyText(context, url, "Helper URL copied") }) { Text("Copy") }
                                }
                            }
                            QrCard(helper.urls.first())
                        }
                        Text("PAIRING CODE", color = Color(0xFFFF927A), fontSize = 10.sp, fontWeight = FontWeight.Bold, letterSpacing = 1.5.sp)
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text(helper.pairingCode, modifier = Modifier.weight(1f), fontSize = 32.sp, fontWeight = FontWeight.Bold, letterSpacing = 8.sp)
                            OutlinedButton(onClick = { copyText(context, helper.pairingCode, "Pairing code copied") }) { Text("Copy code") }
                        }
                        Text("Keep the helper running while the TV imports settings, imports public links, or streams selected phone music. Stop it after public links are imported; phone-selected music still needs the helper during playback.", color = Color(0xFFB4A8A1), fontSize = 12.sp)
                    }
                    Text(helper.message, color = Color(0xFFB4A8A1), fontSize = 12.sp)
                }
            }

            Card(
                modifier = Modifier.fillMaxWidth(),
                colors = CardDefaults.cardColors(containerColor = Color(0xFF1C1A20)),
                shape = RoundedCornerShape(14.dp)
            ) {
                Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(7.dp)) {
                    Text("LOCAL-NETWORK PRIVACY", color = Color(0xFFFF927A), fontSize = 10.sp, fontWeight = FontWeight.Bold, letterSpacing = 1.6.sp)
                    Text(
                        "The helper is available only to private-network devices. TV pairing requires the displayed code. The Android app's Google permission token is not transferred to the TV. The TV has a separate Google device-flow session for direct private Drive playback.",
                        fontSize = 12.sp,
                        color = Color(0xFFB4A8A1)
                    )
                }
            }
            Spacer(Modifier.height(8.dp))
            Text("Mornye Setup 1.4.0 · Android 8.0+ · Target API 36", color = Color(0xFF857B81), fontSize = 11.sp)
        }
        if (driveFolderBrowserOpen) {
            AlertDialog(
                onDismissRequest = onDismissDriveFolderBrowser,
                title = { Text("Choose your music folders") },
                text = {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .heightIn(max = 420.dp)
                            .verticalScroll(rememberScrollState()),
                        verticalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Text(
                            "Select one or more folders. Mornye scans only the folders you add to this library. Google’s consent permission itself is read-only and covers all Drive files.",
                            color = Color(0xFFB4A8A1),
                            fontSize = 12.sp
                        )
                        Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                            TextButton(onClick = onShowMyDrive) {
                                Text("My Drive", fontWeight = if (!currentDriveFolderIsSharedRoot && currentDriveFolderName == "My Drive") FontWeight.Bold else FontWeight.Normal)
                            }
                            TextButton(onClick = onShowSharedWithMe) {
                                Text("Shared with me", fontWeight = if (currentDriveFolderIsSharedRoot) FontWeight.Bold else FontWeight.Normal)
                            }
                        }
                        if (canNavigateUp) {
                            TextButton(onClick = onNavigateUpDriveFolder) { Text("‹ Back") }
                        }
                        Text(currentDriveFolderName, fontWeight = FontWeight.SemiBold, color = Color(0xFFFF927A))
                        if (driveFolderBrowserBusy) {
                            Row(
                                modifier = Modifier.fillMaxWidth().padding(vertical = 18.dp),
                                horizontalArrangement = Arrangement.Center
                            ) {
                                CircularProgressIndicator()
                            }
                        } else if (driveFolderBrowserItems.isEmpty()) {
                            Text(
                                "No folders found here. Try another location or use Shared with me.",
                                color = Color(0xFFB4A8A1),
                                fontSize = 12.sp
                            )
                        } else {
                            driveFolderBrowserItems.forEach { folder ->
                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    verticalAlignment = Alignment.CenterVertically
                                ) {
                                    Checkbox(
                                        checked = selectedDriveFolders.containsKey(folder.id),
                                        onCheckedChange = { onToggleDriveFolder(folder) }
                                    )
                                    TextButton(
                                        onClick = { onOpenDriveFolder(folder) },
                                        modifier = Modifier.weight(1f)
                                    ) {
                                        Text(folder.name, maxLines = 1)
                                    }
                                    Text("›", color = Color(0xFFB4A8A1), fontSize = 20.sp)
                                }
                            }
                        }
                        if (driveFolderBrowserHasMore && !driveFolderBrowserBusy) {
                            TextButton(onClick = onLoadMoreDriveFolders) { Text("Load more folders") }
                        }
                        Text(
                            "${selectedDriveFolders.size} folder(s) selected",
                            color = Color(0xFFFFD7CA),
                            fontWeight = FontWeight.SemiBold,
                            fontSize = 12.sp
                        )
                        driveFolderBrowserError?.let {
                            Text(it, color = Color(0xFFFFB6A7), fontSize = 12.sp)
                        }
                    }
                },
                confirmButton = {
                    TextButton(
                        onClick = onConfirmDriveFolders,
                        enabled = selectedDriveFolders.isNotEmpty() && !driveFolderBrowserBusy
                    ) {
                        Text("Add selected folders")
                    }
                },
                dismissButton = {
                    TextButton(onClick = onDismissDriveFolderBrowser) { Text("Cancel") }
                }
            )
        }
    }
}

@Composable
private fun QrCard(value: String) {
    val bitmap = remember(value) { createQrBitmap(value) }
    if (bitmap != null) {
        Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.Center) {
            Image(
                bitmap = bitmap.asImageBitmap(),
                contentDescription = "Phone helper URL QR code",
                modifier = Modifier
                    .size(172.dp)
                    .clip(RoundedCornerShape(8.dp))
                    .background(Color.White)
                    .padding(8.dp)
            )
        }
    }
}

private fun createQrBitmap(value: String): Bitmap? = runCatching {
    val matrix = QRCodeWriter().encode(value, BarcodeFormat.QR_CODE, 320, 320)
    Bitmap.createBitmap(matrix.width, matrix.height, Bitmap.Config.ARGB_8888).also { bitmap ->
        for (y in 0 until matrix.height) {
            for (x in 0 until matrix.width) {
                bitmap.setPixel(x, y, if (matrix.get(x, y)) android.graphics.Color.BLACK else android.graphics.Color.WHITE)
            }
        }
    }
}.getOrNull()

private fun copyText(context: Context, value: String, label: String) {
    val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
    clipboard.setPrimaryClip(ClipData.newPlainText(label, value))
}
