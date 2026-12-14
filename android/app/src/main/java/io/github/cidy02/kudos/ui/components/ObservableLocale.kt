package io.github.cidy02.kudos.ui.components

import androidx.compose.runtime.Composable
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.ui.platform.LocalConfiguration
import androidx.core.os.ConfigurationCompat
import java.util.Locale

/**
 * The locale a composable formats with, read from [LocalConfiguration] so the composable
 * recomposes when the user changes language. `Locale.getDefault()` in a composable is not
 * observed, and lint's NonObservableLocale check fails the build on it.
 */
@Composable
@ReadOnlyComposable
fun observableLocale(): Locale = ConfigurationCompat.getLocales(LocalConfiguration.current)[0] ?: Locale.ROOT
