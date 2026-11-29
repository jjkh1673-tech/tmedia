package com.tmedia.app.ui.screens

import android.content.Intent
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.FileDownload
import androidx.compose.material.icons.outlined.FileUpload
import androidx.compose.material.icons.outlined.OpenInBrowser
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import com.tmedia.app.theme.LocalStudioPalette
import com.tmedia.app.ui.TmediaUiState
import com.tmedia.app.ui.TmediaViewModel
import com.tmedia.app.ui.components.StatusDotPill
import com.tmedia.app.ui.components.StudioCard

@Composable
fun TelegramScreen(
    ui: TmediaUiState,
    vm: TmediaViewModel
) {
    val p = LocalStudioPalette.current
    val ctx = LocalContext.current
    var apiId by remember { mutableStateOf(ui.telegramStatus.apiId) }
    var apiHash by remember { mutableStateOf("") }
    var phone by remember { mutableStateOf(ui.telegramStatus.phone) }
    var otpCode by remember { mutableStateOf("") }
    var twoFa by remember { mutableStateOf("") }

    LaunchedEffect(ui.telegramStatus.apiId, ui.telegramStatus.phone) {
        if (apiId.isBlank() && ui.telegramStatus.apiId.isNotBlank()) apiId = ui.telegramStatus.apiId
        if (phone.isBlank() && ui.telegramStatus.phone.isNotBlank()) phone = ui.telegramStatus.phone
    }

    val profilePicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri: Uri? ->
        if (uri != null) vm.importProfileUri(uri)
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 20.dp, vertical = 14.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text("Telegram Account", style = MaterialTheme.typography.headlineMedium, color = p.ink)
            StatusDotPill(
                label = if (ui.telegramStatus.authorized) "Connected" else "Setup Needed",
                active = ui.telegramStatus.authorized
            )
        }

        if (ui.telegramStatus.authorized) {
            StudioCard(elevated = true) {
                Text("Single-Account MTProto Active", style = MaterialTheme.typography.titleMedium, color = p.ink)
                Spacer(Modifier.height(4.dp))
                Text(
                    "Signed in as ${ui.telegramStatus.accountLabel.ifBlank { ui.telegramStatus.phone }}. Public channels, private /c/ chats, folders, archived dialogs & Saved forwards are ready.",
                    style = MaterialTheme.typography.bodyMedium,
                    color = p.inkMuted
                )
                Spacer(Modifier.height(14.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    OutlinedButton(
                        onClick = { vm.exportProfileToDownloads() },
                        shape = RoundedCornerShape(12.dp),
                        border = BorderStroke(1.dp, p.border),
                        colors = ButtonDefaults.outlinedButtonColors(contentColor = p.accent)
                    ) {
                        Icon(Icons.Outlined.FileDownload, contentDescription = null, modifier = Modifier.size(16.dp))
                        Spacer(Modifier.width(6.dp))
                        Text("Export Profile")
                    }
                    OutlinedButton(
                        onClick = { vm.logoutTelegram() },
                        shape = RoundedCornerShape(12.dp),
                        border = BorderStroke(1.dp, p.danger.copy(alpha = 0.45f)),
                        colors = ButtonDefaults.outlinedButtonColors(contentColor = p.danger)
                    ) { Text("Disconnect") }
                }
            }
        }

        // Zero-Login Portable Profile Transfer Card
        StudioCard {
            Text("Zero-Login Profile Transfer", style = MaterialTheme.typography.titleMedium, color = p.ink)
            Spacer(Modifier.height(4.dp))
            Text(
                "Already logged into tmedia on PC or Linux? Export with `tmedia --export-profile` and import the .tar.gz here with zero SMS/OTP.",
                style = MaterialTheme.typography.bodyMedium,
                color = p.inkMuted
            )
            Spacer(Modifier.height(12.dp))
            OutlinedButton(
                onClick = { profilePicker.launch(arrayOf("*/*")) },
                enabled = !ui.telegramBusy,
                modifier = Modifier.fillMaxWidth().height(46.dp),
                shape = RoundedCornerShape(12.dp),
                border = BorderStroke(1.dp, p.border),
                colors = ButtonDefaults.outlinedButtonColors(contentColor = p.accent)
            ) {
                Icon(Icons.Outlined.FileUpload, contentDescription = null, modifier = Modifier.size(18.dp))
                Spacer(Modifier.width(8.dp))
                Text("Import .tar.gz Profile", fontWeight = FontWeight.SemiBold)
            }
        }

        // One-time API Credentials & Login Card
        if (!ui.telegramStatus.authorized) {
            StudioCard {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text("Direct Account Login", style = MaterialTheme.typography.titleMedium, color = p.ink)
                    TextButton(onClick = {
                        ctx.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://my.telegram.org")))
                    }) {
                        Icon(Icons.Outlined.OpenInBrowser, contentDescription = null, tint = p.accent, modifier = Modifier.size(16.dp))
                        Spacer(Modifier.width(4.dp))
                        Text("my.telegram.org", color = p.accent)
                    }
                }
                Text(
                    "One-time setup (~60s): 1) Sign in at my.telegram.org  2) Open 'API development tools'  3) Paste api_id + api_hash below (saved locally).",
                    style = MaterialTheme.typography.labelMedium,
                    color = p.inkMuted
                )
                Spacer(Modifier.height(10.dp))

                val tfColors = OutlinedTextFieldDefaults.colors(
                    focusedBorderColor = p.accent,
                    unfocusedBorderColor = p.border,
                    focusedTextColor = p.ink,
                    unfocusedTextColor = p.ink
                )

                OutlinedTextField(
                    value = apiId,
                    onValueChange = { apiId = it },
                    label = { Text("App api_id (numbers)") },
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                    colors = tfColors
                )
                Spacer(Modifier.height(10.dp))
                OutlinedTextField(
                    value = apiHash,
                    onValueChange = { apiHash = it },
                    label = { Text("App api_hash (32 hex chars)") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                    colors = tfColors
                )
                Spacer(Modifier.height(10.dp))
                OutlinedTextField(
                    value = phone,
                    onValueChange = { phone = it },
                    label = { Text("Phone (+8801XXXXXXXXX)") },
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Phone),
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                    colors = tfColors
                )
                Spacer(Modifier.height(14.dp))

                Button(
                    onClick = { vm.sendTelegramCode(apiId, apiHash, phone) },
                    enabled = !ui.telegramBusy,
                    modifier = Modifier.fillMaxWidth().height(48.dp),
                    shape = RoundedCornerShape(12.dp),
                    colors = ButtonDefaults.buttonColors(containerColor = p.accent, contentColor = p.accentOn)
                ) {
                    if (ui.telegramBusy) {
                        CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp, color = p.accentOn)
                    } else {
                        Text(if (ui.telegramCodeSent) "Resend Code" else "Send Verification Code", fontWeight = FontWeight.SemiBold)
                    }
                }

                AnimatedVisibility(visible = ui.telegramCodeSent || ui.telegramNeeds2Fa) {
                    Column {
                        Spacer(Modifier.height(14.dp))
                        OutlinedTextField(
                            value = otpCode,
                            onValueChange = { otpCode = it },
                            label = { Text("Telegram OTP Code") },
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                            singleLine = true,
                            modifier = Modifier.fillMaxWidth(),
                            colors = tfColors
                        )
                        if (ui.telegramNeeds2Fa) {
                            Spacer(Modifier.height(10.dp))
                            OutlinedTextField(
                                value = twoFa,
                                onValueChange = { twoFa = it },
                                label = { Text("2FA Cloud Password") },
                                visualTransformation = PasswordVisualTransformation(),
                                singleLine = true,
                                modifier = Modifier.fillMaxWidth(),
                                colors = tfColors
                            )
                        }
                        Spacer(Modifier.height(12.dp))
                        Button(
                            onClick = { vm.submitTelegramVerification(otpCode, twoFa) },
                            enabled = !ui.telegramBusy,
                            modifier = Modifier.fillMaxWidth().height(48.dp),
                            shape = RoundedCornerShape(12.dp),
                            colors = ButtonDefaults.buttonColors(containerColor = p.success, contentColor = p.accentOn)
                        ) {
                            Text("Verify & Connect", fontWeight = FontWeight.SemiBold)
                        }
                    }
                }
            }
        }

        if (!ui.telegramMessage.isNullOrBlank()) {
            StudioCard(elevated = true) {
                Text(ui.telegramMessage, style = MaterialTheme.typography.bodyMedium, color = p.accent)
            }
        }

        Spacer(Modifier.height(16.dp))
    }
}
