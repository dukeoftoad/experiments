package com.mornye.setup

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Bitmap
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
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
import com.google.zxing.BarcodeFormat
import com.google.zxing.qrcode.QRCodeWriter

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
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
                MornyeSetupScreen()
            }
        }
    }
}

@Composable
private fun MornyeSetupScreen() {
    val context = LocalContext.current
    val prefs = remember(context) { context.getSharedPreferences("mornye_setup", Context.MODE_PRIVATE) }
    var clientId by remember { mutableStateOf(prefs.getString("client_id", "") ?: "") }
    var apiKey by remember { mutableStateOf(prefs.getString("api_key", "") ?: "") }
    var projectNumber by remember { mutableStateOf(prefs.getString("project_number", "") ?: "") }
    var message by remember { mutableStateOf("Enter the values from your Google Cloud project. They are sent only to your paired TV.") }
    val helper by SetupService.status.collectAsState()
    val saved = clientId.isNotBlank() && apiKey.isNotBlank() && projectNumber.isNotBlank() && projectNumber.all { it.isDigit() }

    fun persist() {
        prefs.edit()
            .putString("client_id", clientId.trim())
            .putString("api_key", apiKey.trim())
            .putString("project_number", projectNumber.trim())
            .apply()
    }

    Surface(modifier = Modifier.fillMaxSize(), color = Color(0xFF111116)) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp, vertical = 24.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp)
        ) {
            Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
                Text("MORNYE / SETUP", color = Color(0xFFFF927A), fontSize = 11.sp, fontWeight = FontWeight.Bold, letterSpacing = 2.sp)
                Text("Your TV, configured.", color = Color(0xFFF3E9DC), fontSize = 30.sp, fontWeight = FontWeight.SemiBold)
                Text("A small bridge between your phone and Mornye Music on the big screen.", color = Color(0xFFB4A8A1), fontSize = 14.sp)
            }

            Card(
                modifier = Modifier.fillMaxWidth(),
                colors = CardDefaults.cardColors(containerColor = Color(0xFF211F27)),
                shape = RoundedCornerShape(14.dp)
            ) {
                Column(
                    modifier = Modifier.padding(18.dp),
                    verticalArrangement = Arrangement.spacedBy(11.dp)
                ) {
                    Text("GOOGLE CLOUD SETUP", color = Color(0xFFFF927A), fontSize = 10.sp, fontWeight = FontWeight.Bold, letterSpacing = 1.8.sp)
                    Text("Enter the three values once on your phone.", fontWeight = FontWeight.SemiBold)
                    OutlinedTextField(
                        value = clientId,
                        onValueChange = { clientId = it },
                        modifier = Modifier.fillMaxWidth(),
                        singleLine = true,
                        label = { Text("TV OAuth client ID") },
                        placeholder = { Text("...apps.googleusercontent.com") }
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
                    Text(
                        "The companion does not sign in to Google. Your Google account and OAuth tokens stay on the TV.",
                        color = Color(0xFFB4A8A1),
                        fontSize = 12.sp
                    )
                    Button(
                        onClick = {
                            persist()
                            message = "Configuration saved on this phone."
                        },
                        modifier = Modifier.fillMaxWidth(),
                        colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF3A2A30), contentColor = Color(0xFFFFD7CA))
                    ) { Text("Save configuration") }
                }
            }

            Card(
                modifier = Modifier.fillMaxWidth(),
                colors = CardDefaults.cardColors(containerColor = Color(0xFF29232B)),
                shape = RoundedCornerShape(14.dp)
            ) {
                Column(
                    modifier = Modifier.padding(18.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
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
                                if (!saved) {
                                    message = "Save all three Google Cloud values before starting the helper."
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
                        Text("The code is valid while this helper is running. Stop the helper after importing the settings on your TV.", color = Color(0xFFB4A8A1), fontSize = 12.sp)
                    }
                    Text(message, color = Color(0xFFB4A8A1), fontSize = 12.sp)
                    if (helper.message.isNotBlank()) {
                        Text(helper.message, color = Color(0xFFB4A8A1), fontSize = 11.sp)
                    }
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
                        "The helper is available only to private-network devices, requires the displayed pairing code, locks after repeated incorrect attempts, and sends the setup values once using a short-lived transfer token. No internet relay is used.",
                        fontSize = 12.sp,
                        color = Color(0xFFB4A8A1)
                    )
                }
            }
            Spacer(Modifier.height(8.dp))
            Text("Mornye Setup 1.0.0 · Android 8.0+", color = Color(0xFF857B81), fontSize = 11.sp)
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
