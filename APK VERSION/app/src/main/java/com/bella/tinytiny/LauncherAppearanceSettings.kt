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
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp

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
        mutableStateOf(LauncherAppearance.entries.filter { it.isEnabled(context) }.singleOrNull())
    }
    var failed by remember { mutableStateOf(false) }

    for (appearance in LauncherAppearance.entries) {
        TextButton(
            modifier = Modifier.fillMaxWidth(),
            onClick = {
                failed = runCatching { appearance.apply(context) }.isFailure
                selected = LauncherAppearance.entries.filter { it.isEnabled(context) }.singleOrNull()
            },
            enabled = selected != appearance
        ) {
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                Image(painterResource(appearance.icon), contentDescription = null, modifier = Modifier.size(30.dp))
                Spacer(Modifier.width(10.dp))
                Text(stringResource(appearance.label), color = Color.White, modifier = Modifier.weight(1f))
                if (selected == appearance) Text("Selected", color = Theme.textSecondary)
            }
        }
    }

    Text("Changes the launcher name and icon. Your launcher may take a moment to refresh.", color = Theme.textSecondary)
    if (failed) Text("Could not apply the launcher appearance. Try again.", color = Color(0xFFFF6B6B))
}
