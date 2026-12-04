package com.bella.tinytiny

import android.content.ComponentName
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import androidx.annotation.StringRes
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

private enum class LauncherAppearance(
    val alias: String,
    @StringRes val label: Int,
    val icon: Int
) {
    FapFeed("LauncherFapFeed", R.string.app_name, R.drawable.ic_launcher_fapfeed),
    Calc("LauncherCalc", R.string.launcher_calc, R.drawable.ic_launcher_calc),
    Notes("LauncherNotes", R.string.launcher_notes, R.drawable.ic_launcher_notes);

    private fun component(context: Context) =
        ComponentName(context.packageName, "${MainActivity::class.java.name.substringBeforeLast('.')}.$alias")

    fun isEnabled(context: Context): Boolean {
        val setting = context.packageManager.getComponentEnabledSetting(component(context))
        return setting == PackageManager.COMPONENT_ENABLED_STATE_ENABLED ||
            (setting == PackageManager.COMPONENT_ENABLED_STATE_DEFAULT && this == FapFeed)
    }

    fun apply(context: Context) {
        val manager = context.packageManager
        val enabled = PackageManager.COMPONENT_ENABLED_STATE_ENABLED
        val disabled = PackageManager.COMPONENT_ENABLED_STATE_DISABLED
        val flags = PackageManager.DONT_KILL_APP

        if (Build.VERSION.SDK_INT >= 33) {
            manager.setComponentEnabledSettings(entries.map { appearance ->
                PackageManager.ComponentEnabledSetting(
                    appearance.component(context),
                    if (appearance == this) enabled else disabled,
                    flags
                )
            })
        } else {
            // Enable the replacement first so an interrupted switch leaves a way to launch.
            manager.setComponentEnabledSetting(component(context), enabled, flags)
            entries.filter { it != this }.forEach { appearance ->
                manager.setComponentEnabledSetting(appearance.component(context), disabled, flags)
            }
        }
    }
}

@Composable
fun LauncherAppearanceSettings() {
    val context = LocalContext.current
    var selected by remember {
        mutableStateOf(
            LauncherAppearance.entries.firstOrNull { it.isEnabled(context) } ?: LauncherAppearance.FapFeed
        )
    }
    var failed by remember { mutableStateOf(false) }

    for (appearance in LauncherAppearance.entries) {
        val isSelected = selected == appearance
        TextButton(
            modifier = Modifier.fillMaxWidth(),
            onClick = {
                val res = runCatching { appearance.apply(context) }
                failed = res.isFailure
                if (res.isSuccess) {
                    selected = LauncherAppearance.entries.firstOrNull { it.isEnabled(context) } ?: appearance
                }
            },
            enabled = !isSelected
        ) {
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                Image(
                    painter = painterResource(appearance.icon),
                    contentDescription = stringResource(appearance.label),
                    contentScale = ContentScale.Crop,
                    modifier = Modifier
                        .size(32.dp)
                        .clip(RoundedCornerShape(8.dp))
                )
                Spacer(Modifier.width(10.dp))
                Text(
                    stringResource(appearance.label),
                    color = Color.White,
                    fontWeight = if (isSelected) FontWeight.Bold else FontWeight.Normal,
                    modifier = Modifier.weight(1f)
                )
                if (isSelected) {
                    Icon(
                        imageVector = Icons.Default.CheckCircle,
                        contentDescription = "Selected",
                        tint = Theme.accentBright,
                        modifier = Modifier.size(16.dp)
                    )
                    Spacer(Modifier.width(4.dp))
                    Text("Selected", color = Theme.accentBright, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                }
            }
        }
    }

    Text("Changes the launcher name and icon. Your launcher may take a moment to refresh.", color = Theme.textSecondary, fontSize = 12.sp)
    if (failed) Text("Could not apply the launcher appearance. Try again.", color = Color(0xFFFF6B6B), fontSize = 12.sp)
}
