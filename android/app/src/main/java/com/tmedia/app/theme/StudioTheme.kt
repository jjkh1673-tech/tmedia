package com.tmedia.app.theme

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.tween
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp
import com.tmedia.app.model.AppThemeId

@Immutable
data class StudioPalette(
    val id: AppThemeId,
    val displayName: String,
    val subtitle: String,
    val isDark: Boolean,
    val canvas: Color,
    val surface: Color,
    val surfaceElevated: Color,
    val border: Color,
    val ink: Color,
    val inkMuted: Color,
    val accent: Color,
    val accentSoft: Color,
    val accentOn: Color,
    val success: Color,
    val warning: Color,
    val danger: Color
)

object StudioThemes {
    val Obsidian = StudioPalette(
        id = AppThemeId.OBSIDIAN,
        displayName = "Obsidian Studio",
        subtitle = "Pure OLED carbon with sky cyan",
        isDark = true,
        canvas = Color(0xFF06080D),
        surface = Color(0xFF0E121B),
        surfaceElevated = Color(0xFF151B28),
        border = Color(0xFF21293B),
        ink = Color(0xFFF1F5F9),
        inkMuted = Color(0xFF94A3B8),
        accent = Color(0xFF38BDF8),
        accentSoft = Color(0xFF0E293B),
        accentOn = Color(0xFF04131E),
        success = Color(0xFF34D399),
        warning = Color(0xFFFBBF24),
        danger = Color(0xFFF87171)
    )

    val NordicPaper = StudioPalette(
        id = AppThemeId.NORDIC_LIGHT,
        displayName = "Nordic Paper",
        subtitle = "Crisp daylight editorial contrast",
        isDark = false,
        canvas = Color(0xFFF4F6F9),
        surface = Color(0xFFFFFFFF),
        surfaceElevated = Color(0xFFEEF2F6),
        border = Color(0xFFDCE2EC),
        ink = Color(0xFF0F172A),
        inkMuted = Color(0xFF64748B),
        accent = Color(0xFF0284C7),
        accentSoft = Color(0xFFE0F2FE),
        accentOn = Color(0xFFFFFFFF),
        success = Color(0xFF059669),
        warning = Color(0xFFD97706),
        danger = Color(0xFFDC2626)
    )

    val EmeraldTerminal = StudioPalette(
        id = AppThemeId.EMERALD_MONO,
        displayName = "Emerald Console",
        subtitle = "Deep forest slate & phosphor mint",
        isDark = true,
        canvas = Color(0xFF050B08),
        surface = Color(0xFF0B1611),
        surfaceElevated = Color(0xFF12231B),
        border = Color(0xFF1B3529),
        ink = Color(0xFFECFDF5),
        inkMuted = Color(0xFF86EFAC).copy(alpha = 0.70f),
        accent = Color(0xFF10B981),
        accentSoft = Color(0xFF0A2E20),
        accentOn = Color(0xFF022014),
        success = Color(0xFF34D399),
        warning = Color(0xFFFCD34D),
        danger = Color(0xFFFB7185)
    )

    val CrimsonNoir = StudioPalette(
        id = AppThemeId.CRIMSON_NOIR,
        displayName = "Cinema Noir",
        subtitle = "Velvet dark with warm ruby coral",
        isDark = true,
        canvas = Color(0xFF0B0709),
        surface = Color(0xFF150E12),
        surfaceElevated = Color(0xFF20151B),
        border = Color(0xFF33212A),
        ink = Color(0xFFFAF5F7),
        inkMuted = Color(0xFFBBA3AE),
        accent = Color(0xFFF43F5E),
        accentSoft = Color(0xFF38121E),
        accentOn = Color(0xFFFFFFFF),
        success = Color(0xFF4ADE80),
        warning = Color(0xFFFB923C),
        danger = Color(0xFFEF4444)
    )

    val AmberStudio = StudioPalette(
        id = AppThemeId.AMBER_STUDIO,
        displayName = "Amber Atelier",
        subtitle = "Espresso dark & studio warm gold",
        isDark = true,
        canvas = Color(0xFF0D0A06),
        surface = Color(0xFF17120B),
        surfaceElevated = Color(0xFF231B11),
        border = Color(0xFF362A1B),
        ink = Color(0xFFFEFCE8),
        inkMuted = Color(0xFFC2B299),
        accent = Color(0xFFF59E0B),
        accentSoft = Color(0xFF352408),
        accentOn = Color(0xFF1F1202),
        success = Color(0xFF34D399),
        warning = Color(0xFFFBBF24),
        danger = Color(0xFFF87171)
    )

    val All = listOf(Obsidian, NordicPaper, EmeraldTerminal, CrimsonNoir, AmberStudio)

    fun byId(id: AppThemeId): StudioPalette = All.firstOrNull { it.id == id } ?: Obsidian
}

val LocalStudioPalette = staticCompositionLocalOf { StudioThemes.Obsidian }

private val StudioTypography = Typography(
    headlineMedium = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Bold,
        fontSize = 24.sp,
        lineHeight = 30.sp,
        letterSpacing = (-0.4).sp
    ),
    titleLarge = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.SemiBold,
        fontSize = 18.sp,
        lineHeight = 24.sp,
        letterSpacing = (-0.2).sp
    ),
    titleMedium = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.SemiBold,
        fontSize = 15.sp,
        lineHeight = 20.sp
    ),
    bodyMedium = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Normal,
        fontSize = 14.sp,
        lineHeight = 20.sp
    ),
    labelMedium = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Medium,
        fontSize = 12.sp,
        lineHeight = 16.sp,
        letterSpacing = 0.2.sp
    ),
    labelSmall = TextStyle(
        fontFamily = FontFamily.Monospace,
        fontWeight = FontWeight.Medium,
        fontSize = 11.sp,
        lineHeight = 14.sp,
        fontFeatureSettings = "tnum"
    )
)

@Composable
fun TmediaStudioTheme(
    themeId: AppThemeId,
    content: @Composable () -> Unit
) {
    val target = StudioThemes.byId(themeId)
    val anim = tween<Color>(durationMillis = 260)

    val canvas by animateColorAsState(target.canvas, anim, label = "canvas")
    val surface by animateColorAsState(target.surface, anim, label = "surface")
    val elevated by animateColorAsState(target.surfaceElevated, anim, label = "elevated")
    val border by animateColorAsState(target.border, anim, label = "border")
    val ink by animateColorAsState(target.ink, anim, label = "ink")
    val inkMuted by animateColorAsState(target.inkMuted, anim, label = "inkMuted")
    val accent by animateColorAsState(target.accent, anim, label = "accent")
    val accentSoft by animateColorAsState(target.accentSoft, anim, label = "accentSoft")
    val accentOn by animateColorAsState(target.accentOn, anim, label = "accentOn")

    val livePalette = target.copy(
        canvas = canvas,
        surface = surface,
        surfaceElevated = elevated,
        border = border,
        ink = ink,
        inkMuted = inkMuted,
        accent = accent,
        accentSoft = accentSoft,
        accentOn = accentOn
    )

    val m3Scheme = if (target.isDark) {
        darkColorScheme(
            primary = accent,
            onPrimary = accentOn,
            secondary = target.success,
            background = canvas,
            onBackground = ink,
            surface = surface,
            onSurface = ink,
            surfaceVariant = elevated,
            onSurfaceVariant = inkMuted,
            outline = border,
            error = target.danger
        )
    } else {
        lightColorScheme(
            primary = accent,
            onPrimary = accentOn,
            secondary = target.success,
            background = canvas,
            onBackground = ink,
            surface = surface,
            onSurface = ink,
            surfaceVariant = elevated,
            onSurfaceVariant = inkMuted,
            outline = border,
            error = target.danger
        )
    }

    CompositionLocalProvider(LocalStudioPalette provides livePalette) {
        MaterialTheme(
            colorScheme = m3Scheme,
            typography = StudioTypography,
            content = content
        )
    }
}
