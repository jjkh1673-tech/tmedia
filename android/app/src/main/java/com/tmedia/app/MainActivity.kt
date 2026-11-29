package com.tmedia.app

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.viewModels
import androidx.compose.animation.Crossfade
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Download
import androidx.compose.material.icons.outlined.FormatListBulleted
import androidx.compose.material.icons.outlined.Palette
import androidx.compose.material.icons.outlined.Send
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Snackbar
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import com.tmedia.app.model.MainTab
import com.tmedia.app.theme.LocalStudioPalette
import com.tmedia.app.theme.StudioThemes
import com.tmedia.app.theme.TmediaStudioTheme
import com.tmedia.app.ui.TmediaViewModel
import com.tmedia.app.ui.screens.DownloadScreen
import com.tmedia.app.ui.screens.TasksScreen
import com.tmedia.app.ui.screens.TelegramScreen
import com.tmedia.app.ui.screens.ThemesSettingsScreen

class MainActivity : ComponentActivity() {

    private val vm: TmediaViewModel by viewModels()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handleIncomingIntent(intent)

        setContent {
            val ui by vm.ui.collectAsState()
            val palette = StudioThemes.byId(ui.settings.themeId)

            LaunchedEffect(palette.isDark) {
                val barStyle = if (palette.isDark) {
                    SystemBarStyle.dark(android.graphics.Color.TRANSPARENT)
                } else {
                    SystemBarStyle.light(android.graphics.Color.TRANSPARENT, android.graphics.Color.TRANSPARENT)
                }
                this@MainActivity.enableEdgeToEdge(statusBarStyle = barStyle, navigationBarStyle = barStyle)
            }

            TmediaStudioTheme(themeId = ui.settings.themeId) {
                RequestRuntimePermissionsOnce()
                TmediaRootShell(vm = vm)
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleIncomingIntent(intent)
    }

    private fun handleIncomingIntent(intent: Intent?) {
        if (intent?.action == Intent.ACTION_SEND && intent.type == "text/plain") {
            val shared = intent.getStringExtra(Intent.EXTRA_TEXT)?.trim()
            if (!shared.isNullOrEmpty()) {
                val urlMatch = Regex("https?://\\S+|tg://\\S+").find(shared)?.value ?: shared
                vm.inspectAndHandleUrl(urlMatch)
            }
        }
    }
}

@Composable
private fun RequestRuntimePermissionsOnce() {
    val ctx = LocalContext.current
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { }
    LaunchedEffect(Unit) {
        val needed = mutableListOf<String>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (ContextCompat.checkSelfPermission(ctx, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                needed.add(Manifest.permission.POST_NOTIFICATIONS)
            }
        }
        if (Build.VERSION.SDK_INT <= Build.VERSION_CODES.Q) {
            if (ContextCompat.checkSelfPermission(ctx, Manifest.permission.WRITE_EXTERNAL_STORAGE) != PackageManager.PERMISSION_GRANTED) {
                needed.add(Manifest.permission.WRITE_EXTERNAL_STORAGE)
            }
        }
        if (needed.isNotEmpty()) {
            launcher.launch(needed.toTypedArray())
        }
    }
}

@Composable
private fun TmediaRootShell(vm: TmediaViewModel) {
    val ui by vm.ui.collectAsState()
    val p = LocalStudioPalette.current
    val snackState = remember { SnackbarHostState() }

    LaunchedEffect(ui.bannerMessage) {
        val msg = ui.bannerMessage
        if (!msg.isNullOrBlank()) {
            snackState.showSnackbar(msg)
            vm.clearBanner()
        }
    }

    Scaffold(
        modifier = Modifier
            .fillMaxSize()
            .background(p.canvas),
        containerColor = p.canvas,
        contentWindowInsets = WindowInsets(0, 0, 0, 0),
        snackbarHost = {
            SnackbarHost(hostState = snackState) { data ->
                Snackbar(
                    snackbarData = data,
                    containerColor = p.surfaceElevated,
                    contentColor = p.ink
                )
            }
        },
        bottomBar = {
            StudioBottomBar(
                activeTab = ui.activeTab,
                onSelect = { vm.selectTab(it) }
            )
        }
    ) { innerPadding ->
        Box(
            modifier = Modifier
                .fillMaxSize()
                .statusBarsPadding()
                .padding(innerPadding)
        ) {
            Crossfade(targetState = ui.activeTab, label = "tabCrossfade") { tab ->
                when (tab) {
                    MainTab.DOWNLOAD -> DownloadScreen(ui = ui, vm = vm)
                    MainTab.TASKS -> TasksScreen(ui = ui, vm = vm)
                    MainTab.TELEGRAM -> TelegramScreen(ui = ui, vm = vm)
                    MainTab.THEMES -> ThemesSettingsScreen(ui = ui, vm = vm)
                }
            }
        }
    }
}

@Composable
private fun StudioBottomBar(
    activeTab: MainTab,
    onSelect: (MainTab) -> Unit
) {
    val p = LocalStudioPalette.current
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .background(p.surface)
            .navigationBarsPadding()
    ) {
        Box(modifier = Modifier.fillMaxWidth().height(1.dp).background(p.border))
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 8.dp),
            horizontalArrangement = Arrangement.SpaceEvenly,
            verticalAlignment = Alignment.CenterVertically
        ) {
            val items = listOf(
                MainTab.DOWNLOAD to Icons.Outlined.Download,
                MainTab.TASKS to Icons.Outlined.FormatListBulleted,
                MainTab.TELEGRAM to Icons.Outlined.Send,
                MainTab.THEMES to Icons.Outlined.Palette
            )
            items.forEach { (tab, icon) ->
                val active = activeTab == tab
                Column(
                    modifier = Modifier
                        .weight(1f)
                        .clip(RoundedCornerShape(14.dp))
                        .background(if (active) p.accentSoft else Color.Transparent)
                        .then(
                            if (active) Modifier.border(1.dp, p.accent.copy(alpha = 0.35f), RoundedCornerShape(14.dp)) else Modifier
                        )
                        .clickable { onSelect(tab) }
                        .padding(vertical = 8.dp),
                    horizontalAlignment = Alignment.CenterHorizontally
                ) {
                    Icon(
                        imageVector = icon,
                        contentDescription = tab.title,
                        tint = if (active) p.accent else p.inkMuted,
                        modifier = Modifier.size(20.dp)
                    )
                    Spacer(Modifier.height(3.dp))
                    Text(
                        text = tab.title,
                        style = MaterialTheme.typography.labelMedium,
                        color = if (active) p.accent else p.inkMuted,
                        fontWeight = if (active) FontWeight.SemiBold else FontWeight.Medium
                    )
                }
            }
        }
    }
}
