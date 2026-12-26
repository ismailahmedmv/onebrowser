package app.privacybrowser.ui

import android.view.ViewGroup
import android.webkit.WebView
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.ArrowForward
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.automirrored.filled.Article
import androidx.compose.material.icons.filled.Bookmark
import androidx.compose.material.icons.filled.BookmarkBorder
import androidx.compose.material.icons.filled.CollectionsBookmark
import androidx.compose.material.icons.filled.LocalFireDepartment
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.RemoveModerator
import androidx.compose.material.icons.filled.Computer
import androidx.compose.material.icons.filled.Public
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.Share
import androidx.compose.material.icons.filled.Shield
import androidx.compose.material.icons.filled.VisibilityOff
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.SnackbarResult
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import app.privacybrowser.browser.BrowserTab
import app.privacybrowser.browser.TabManager

private enum class Screen { Browser, Tabs, Settings, Network, Library }

@Composable
fun OneBrowserApp(manager: TabManager, onPrivateOnScreen: (Boolean) -> Unit) {
    var screen by rememberSaveable { mutableStateOf(Screen.Browser) }
    var showShields by remember { mutableStateOf(false) }
    val tab = manager.selected ?: return
    // The tab switcher shows the titles and pictures of private tabs too.
    val privateOnScreen = tab.isPrivate || (screen == Screen.Tabs && manager.privateTabs.isNotEmpty())
    // Not LaunchedEffect, which could run after the first picture of the screen.
    DisposableEffect(privateOnScreen) {
        onPrivateOnScreen(privateOnScreen)
        onDispose {}
    }
    // A link from another app shows its page, also when Settings or the tabs were open.
    LaunchedEffect(manager.linksOpened) {
        if (manager.linksOpened == 0) return@LaunchedEffect
        showShields = false
        screen = Screen.Browser
    }
    if (screen == Screen.Browser && tab.isPrivate && manager.privateLocked) {
        PrivateLockScreen(manager)
        return
    }

    when (screen) {
        Screen.Browser -> BrowserScreen(
            manager = manager,
            tab = tab,
            onShowTabs = {
                manager.capturePreview(tab)
                screen = Screen.Tabs
            },
            onShowShields = { showShields = true },
            onShowSettings = { screen = Screen.Settings },
            onShowLibrary = { screen = Screen.Library },
        )
        Screen.Tabs -> TabsScreen(manager = manager, onDone = { screen = Screen.Browser })
        Screen.Settings -> SettingsScreen(
            manager = manager,
            onBack = { screen = Screen.Browser },
            onOpenNetwork = { screen = Screen.Network },
        )
        Screen.Network -> NetworkScreen(manager = manager, onBack = { screen = Screen.Settings })
        Screen.Library -> LibraryScreen(
            manager = manager,
            onBack = { screen = Screen.Browser },
            onOpen = { url ->
                manager.load(tab, url)
                screen = Screen.Browser
            },
        )
    }
    if (showShields && screen == Screen.Browser) {
        ShieldsSheet(
            manager = manager,
            tab = tab,
            onDismiss = { showShields = false },
            onOpenSettings = {
                showShields = false
                screen = Screen.Settings
            },
        )
    }
}

@Composable
private fun BrowserScreen(
    manager: TabManager,
    tab: BrowserTab,
    onShowTabs: () -> Unit,
    onShowShields: () -> Unit,
    onShowSettings: () -> Unit,
    onShowLibrary: () -> Unit,
) {
    val snackbar = remember { SnackbarHostState() }
    BackHandler(enabled = tab.canGoBack) { tab.webView.goBack() }
    BackHandler(enabled = tab.findText != null) { manager.endFind(tab) }

    // After a page loads, say how much was blocked, like the mockup.
    LaunchedEffect(tab.id, tab.finishedLoads) {
        val blocked = tab.blockedCount
        if (tab.finishedLoads > 0 && blocked > 0) {
            val result = snackbar.showSnackbar(
                message = if (blocked == 1) "1 tracker or ad blocked." else "$blocked trackers and ads blocked.",
                actionLabel = "Details",
                duration = SnackbarDuration.Long,
            )
            if (result == SnackbarResult.ActionPerformed) onShowShields()
        }
    }

    // A page tried to open another site without a tap on a link (a pop-under).
    LaunchedEffect(tab.id, tab.blockedPopup) {
        tab.blockedPopup ?: return@LaunchedEffect
        // Not after the "blocked" message: the page may be waiting for this window.
        snackbar.currentSnackbarData?.dismiss()
        val result = snackbar.showSnackbar(message = "Pop-up blocked.", actionLabel = "Open", duration = SnackbarDuration.Long)
        if (result == SnackbarResult.ActionPerformed) manager.openBlockedPopup(tab) else manager.discardBlockedPopup(tab)
    }

    Scaffold(
        topBar = {
            TopBar(
                manager = manager,
                tab = tab,
                onShowTabs = onShowTabs,
                onShowShields = onShowShields,
                onShowSettings = onShowSettings,
                onShowLibrary = onShowLibrary,
            )
        },
        snackbarHost = { SnackbarHost(snackbar) },
    ) { padding ->
        Box(
            Modifier
                .padding(padding)
                .imePadding()
                .fillMaxSize(),
        ) {
            key(tab.id, tab.webView) {
                WebViewHost(tab.webView)
            }
            when {
                tab.dangerWarning != null -> DangerousSitePage(tab.dangerWarning!!,
                    onBack = { manager.leaveDangerousSite(tab) }, onContinue = { manager.continueToDangerousSite(tab) })
                tab.insecureFallback != null -> InsecureSitePage(tab.insecureFallback!!) { manager.continueInsecure(tab) }
                tab.loadError != null -> ErrorPage(tab.loadError!!) { manager.reload(tab) }
                tab.url == null && !tab.isLoading -> StartPage(manager = manager, tab = tab)
            }
            tab.appQuestion?.let { AppQuestionDialog(it) { open -> manager.answerAppQuestion(tab, open) } }
            FindBar(manager, tab, Modifier.align(Alignment.TopCenter))
            if (tab.scriptsOffForLeak) {
                NoticeBar(
                    "JavaScript is off in this tab, because this phone's WebView can't stop WebRTC from showing sites your real address. Update Android System WebView from Google Play to turn it back on.",
                    Modifier.align(Alignment.BottomCenter),
                )
            }
        }
    }
}

@Composable
private fun WebViewHost(webView: WebView) {
    AndroidView(
        modifier = Modifier.fillMaxSize(),
        factory = {
            (webView.parent as? ViewGroup)?.removeView(webView)
            webView
        },
    )
}

@Composable
private fun TopBar(
    manager: TabManager,
    tab: BrowserTab,
    onShowTabs: () -> Unit,
    onShowShields: () -> Unit,
    onShowSettings: () -> Unit,
    onShowLibrary: () -> Unit,
) {
    val accent = if (tab.isPrivate) PrivatePurple else MaterialTheme.colorScheme.primary
    Surface(color = MaterialTheme.colorScheme.surfaceContainer) {
        Column(Modifier.windowInsetsPadding(WindowInsets.statusBars)) {
            Row(
                Modifier.padding(start = 12.dp, end = 4.dp, top = 4.dp, bottom = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                AddressPill(
                    manager = manager,
                    tab = tab,
                    accent = accent,
                    onShowShields = onShowShields,
                    modifier = Modifier.weight(1f),
                )
                TabCountButton(count = manager.tabs.size + manager.privateTabs.size, onClick = onShowTabs)
                OverflowMenu(manager = manager, tab = tab, onShowSettings = onShowSettings, onShowLibrary = onShowLibrary)
            }
            if (tab.isLoading) {
                LinearProgressIndicator(
                    progress = { tab.progress / 100f },
                    modifier = Modifier.fillMaxWidth().height(3.dp),
                    color = accent,
                    trackColor = accent.copy(alpha = 0.15f),
                )
            } else {
                Spacer(Modifier.height(3.dp))
            }
        }
    }
}

@Composable
private fun AddressPill(
    manager: TabManager,
    tab: BrowserTab,
    accent: Color,
    onShowShields: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val focusManager = LocalFocusManager.current
    var focused by remember { mutableStateOf(false) }
    var field by remember(tab.id) { mutableStateOf(TextFieldValue(tab.displayAddress)) }
    LaunchedEffect(tab.url, focused) {
        if (!focused) field = TextFieldValue(tab.displayAddress)
    }
    val shieldsOn = manager.settings.blockTrackers && manager.settings.shieldsUp(tab.host, tab.isPrivate)

    Row(
        modifier
            .height(48.dp)
            .clip(RoundedCornerShape(24.dp))
            .background(MaterialTheme.colorScheme.surfaceContainerHigh)
            .padding(horizontal = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Surface(
            onClick = onShowShields,
            shape = RoundedCornerShape(18.dp),
            color = MaterialTheme.colorScheme.surface,
            modifier = Modifier
                .height(36.dp)
                .semantics {
                    contentDescription = if (shieldsOn) "Shields on, ${tab.blockedCount} blocked" else "Shields off"
                },
        ) {
            Row(
                Modifier.padding(horizontal = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Icon(
                    if (shieldsOn) Icons.Filled.Shield else Icons.Filled.RemoveModerator,
                    contentDescription = null,
                    tint = if (shieldsOn) accent else MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.size(18.dp),
                )
                if (shieldsOn && tab.url != null) {
                    Text("${tab.blockedCount}", color = accent, fontWeight = FontWeight.Bold, fontSize = 13.sp)
                }
            }
        }
        val route = manager.network.effectiveProfile(tab.countryId, tab.groupId)
        if (!focused && route.usesProxy) {
            // The country this tab goes out through.
            Text(route.flag, fontSize = 15.sp, modifier = Modifier.semantics { contentDescription = "Country ${route.name}" })
        }
        if (!focused && tab.url != null) {
            Icon(
                if (tab.isSecure) Icons.Filled.Lock else Icons.Filled.Warning,
                contentDescription = if (tab.isSecure) "Secure connection" else "Not secure",
                tint = if (tab.isSecure) MaterialTheme.colorScheme.onSurfaceVariant else Color(0xFFC2410C),
                modifier = Modifier.size(14.dp),
            )
        }
        Box(Modifier.weight(1f), contentAlignment = Alignment.CenterStart) {
            if (field.text.isEmpty() && !focused) {
                Text(
                    if (tab.isPrivate) "Search privately or type a web address" else "Search or type a web address",
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    fontSize = 16.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            BasicTextField(
                value = field,
                onValueChange = { field = it },
                singleLine = true,
                textStyle = MaterialTheme.typography.bodyLarge.copy(color = MaterialTheme.colorScheme.onSurface),
                cursorBrush = SolidColor(accent),
                keyboardOptions = KeyboardOptions(
                    keyboardType = KeyboardType.Uri,
                    imeAction = ImeAction.Go,
                    autoCorrectEnabled = false,
                ),
                keyboardActions = KeyboardActions(onGo = {
                    manager.open(field.text, tab)
                    focusManager.clearFocus()
                }),
                modifier = Modifier
                    .fillMaxWidth()
                    .onFocusChanged { state ->
                        if (state.isFocused && !focused) {
                            val full = tab.url ?: ""
                            field = TextFieldValue(full, selection = TextRange(0, full.length))
                        }
                        focused = state.isFocused
                    },
            )
        }
        if (focused && field.text.isNotEmpty()) {
            IconButton(onClick = { field = TextFieldValue("") }, modifier = Modifier.size(36.dp)) {
                Icon(Icons.Filled.Close, contentDescription = "Clear")
            }
        } else if (tab.isLoading) {
            IconButton(onClick = { tab.webView.stopLoading() }, modifier = Modifier.size(36.dp)) {
                Icon(Icons.Filled.Close, contentDescription = "Stop loading")
            }
        } else if (tab.url != null) {
            IconButton(onClick = { manager.reload(tab) }, modifier = Modifier.size(36.dp)) {
                Icon(Icons.Filled.Refresh, contentDescription = "Reload")
            }
        }
    }
}

@Composable
private fun TabCountButton(count: Int, onClick: () -> Unit) {
    IconButton(onClick = onClick) {
        Box(
            Modifier
                .size(22.dp)
                .border(2.dp, MaterialTheme.colorScheme.onSurface, RoundedCornerShape(5.dp)),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                if (count > 99) "∞" else "$count",
                fontSize = 12.sp,
                fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.onSurface,
            )
        }
    }
}

@Composable
private fun OverflowMenu(manager: TabManager, tab: BrowserTab, onShowSettings: () -> Unit, onShowLibrary: () -> Unit) {
    var expanded by remember { mutableStateOf(false) }
    var confirmFire by remember { mutableStateOf(false) }
    var noArticle by remember { mutableStateOf(false) }
    if (confirmFire) {
        androidx.compose.material3.AlertDialog(
            onDismissRequest = { confirmFire = false },
            title = { Text("Close all tabs and clear all data?") },
            text = { Text("Cookies, site data and history for every tab, country and group are deleted. Bookmarks and downloads stay.") },
            confirmButton = {
                androidx.compose.material3.TextButton(onClick = { manager.burnEverything(); confirmFire = false }) {
                    Text("Close tabs and clear data")
                }
            },
            dismissButton = { androidx.compose.material3.TextButton(onClick = { confirmFire = false }) { Text("Cancel") } },
        )
    }
    if (noArticle) {
        androidx.compose.material3.AlertDialog(
            onDismissRequest = { noArticle = false },
            title = { Text("Reader view isn't available for this page") },
            confirmButton = { androidx.compose.material3.TextButton(onClick = { noArticle = false }) { Text("OK") } },
        )
    }
    var choosingCountry by remember { mutableStateOf(false) }
    var editingGroup by remember { mutableStateOf<app.privacybrowser.network.TabGroup?>(null) }
    editingGroup?.let { group ->
        GroupEditorDialog(manager, existing = group, onDismiss = { editingGroup = null }, onCreated = {})
    }
    if (choosingCountry) {
        CountryPickerDialog(
            manager = manager,
            selectedId = tab.countryId,
            onPick = { manager.switchCountry(tab, it) },
            onDismiss = { choosingCountry = false },
        )
    }
    val context = LocalContext.current
    Box {
        IconButton(onClick = { expanded = true }) {
            Icon(Icons.Filled.MoreVert, contentDescription = "Menu and settings")
        }
        DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
            Row(Modifier.padding(horizontal = 8.dp)) {
                IconButton(onClick = { tab.webView.goBack(); expanded = false }, enabled = tab.canGoBack) {
                    Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back")
                }
                IconButton(onClick = { tab.webView.goForward(); expanded = false }, enabled = tab.canGoForward) {
                    Icon(Icons.AutoMirrored.Filled.ArrowForward, contentDescription = "Forward")
                }
                IconButton(
                    onClick = {
                        expanded = false
                        tab.url?.let { shareUrl(context, it) }
                    },
                    enabled = tab.url != null,
                ) {
                    Icon(Icons.Filled.Share, contentDescription = "Share")
                }
            }
            HorizontalDivider()
            DropdownMenuItem(
                text = { Text("New tab") },
                leadingIcon = { Icon(Icons.Filled.Add, contentDescription = null) },
                onClick = { manager.newDefaultTab(); expanded = false },
            )
            manager.network.profiles.group(tab.groupId)?.let { group ->
                DropdownMenuItem(
                    text = { Text("New tab in ${group.name}") },
                    leadingIcon = { Icon(Icons.Filled.Add, contentDescription = null) },
                    onClick = { manager.newTab(groupId = group.id); expanded = false },
                )
            }
            DropdownMenuItem(
                text = { Text("New private tab") },
                leadingIcon = { Icon(Icons.Filled.VisibilityOff, contentDescription = null) },
                onClick = { manager.newTab(isPrivate = true); expanded = false },
            )
            if (tab.host != null && manager.settings.blockTrackers) {
                val up = manager.settings.shieldsUp(tab.host, tab.isPrivate)
                DropdownMenuItem(
                    text = { Text(if (up) "Turn off Shields for this site" else "Turn on Shields for this site") },
                    leadingIcon = { Icon(if (up) Icons.Filled.RemoveModerator else Icons.Filled.Shield, contentDescription = null) },
                    onClick = { manager.setShields(!up, tab); expanded = false },
                )
            }
            DropdownMenuItem(
                text = { Text("Desktop site") },
                leadingIcon = { Icon(Icons.Filled.Computer, contentDescription = null) },
                trailingIcon = { androidx.compose.material3.Checkbox(checked = tab.showsDesktop, onCheckedChange = null) },
                onClick = { manager.toggleDesktop(tab); expanded = false },
            )
            if (manager.network.perTabProfiles) {
                val group = manager.network.profiles.group(tab.groupId)
                val profile = manager.network.effectiveProfile(tab.countryId, tab.groupId)
                DropdownMenuItem(
                    // A group's tabs share one country, so this edits the group.
                    text = { Text("${group?.name ?: "Country"}: ${profile.flag} ${profile.name}") },
                    leadingIcon = { Icon(Icons.Filled.Public, contentDescription = null) },
                    onClick = {
                        if (group != null) editingGroup = group else choosingCountry = true
                        expanded = false
                    },
                )
            }
            HorizontalDivider()
            tab.url?.takeIf { !tab.isReader }?.let { url ->
                val saved = manager.library.isBookmarked(url)
                DropdownMenuItem(
                    text = { Text(if (saved) "Remove bookmark" else "Add bookmark") },
                    leadingIcon = { Icon(if (saved) Icons.Filled.Bookmark else Icons.Filled.BookmarkBorder, contentDescription = null) },
                    onClick = { manager.library.toggleBookmark(url, tab.title); expanded = false },
                )
            }
            DropdownMenuItem(
                text = { Text("Bookmarks, history and downloads") },
                leadingIcon = { Icon(Icons.Filled.CollectionsBookmark, contentDescription = null) },
                onClick = { expanded = false; onShowLibrary() },
            )
            if (tab.url != null) {
                DropdownMenuItem(
                    text = { Text("Find on page") },
                    leadingIcon = { Icon(Icons.Filled.Search, contentDescription = null) },
                    onClick = { manager.find(tab, ""); expanded = false },
                )
                DropdownMenuItem(
                    text = { Text(if (tab.isReader) "Leave reader view" else "Reader view") },
                    leadingIcon = { Icon(Icons.AutoMirrored.Filled.Article, contentDescription = null) },
                    onClick = {
                        expanded = false
                        if (tab.isReader) tab.webView.goBack()
                        else manager.showReader(tab) { ok -> if (!ok) noArticle = true }
                    },
                )
            }
            DropdownMenuItem(
                text = { Text("Close tabs and clear data") },
                leadingIcon = { Icon(Icons.Filled.LocalFireDepartment, contentDescription = null) },
                onClick = { expanded = false; confirmFire = true },
            )
            HorizontalDivider()
            DropdownMenuItem(
                text = { Text("Settings") },
                leadingIcon = { Icon(Icons.Filled.Settings, contentDescription = null) },
                onClick = { expanded = false; onShowSettings() },
            )
        }
    }
}

private fun shareUrl(context: android.content.Context, url: String) {
    val send = android.content.Intent(android.content.Intent.ACTION_SEND)
        .setType("text/plain")
        .putExtra(android.content.Intent.EXTRA_TEXT, url)
    context.startActivity(android.content.Intent.createChooser(send, null))
}

@Composable
private fun StartPage(manager: TabManager, tab: BrowserTab) {
    val accent = if (tab.isPrivate) PrivatePurple else MaterialTheme.colorScheme.primary
    Column(
        Modifier
            .fillMaxSize()
            .background(MaterialTheme.colorScheme.surface)
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 32.dp, vertical = 80.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        Icon(
            if (tab.isPrivate) Icons.Filled.VisibilityOff else Icons.Filled.Shield,
            contentDescription = null,
            tint = accent,
            modifier = Modifier.size(56.dp),
        )
        Text(
            if (tab.isPrivate) "Private tab" else "One Browser",
            style = MaterialTheme.typography.headlineSmall,
            fontWeight = FontWeight.Bold,
        )
        val note = when {
            !tab.isPrivate -> "Ads and trackers are blocked on every site."
            manager.privateTabsIsolated -> "This tab keeps no history, cookies or site data. Closing it forgets everything."
            else -> "This tab keeps no history or cache. Your Android System WebView is too old to keep its cookies apart; update it from Google Play."
        }
        Text(note, textAlign = TextAlign.Center, color = MaterialTheme.colorScheme.onSurfaceVariant)
        if (!tab.isPrivate && manager.settings.totalBlocked > 0) {
            Surface(shape = RoundedCornerShape(12.dp), color = MaterialTheme.colorScheme.primaryContainer) {
                Text(
                    "${manager.settings.totalBlocked} blocked so far",
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 10.dp),
                    color = MaterialTheme.colorScheme.onPrimaryContainer,
                )
            }
        }
    }
}

@Composable
private fun InsecureSitePage(url: String, onContinue: () -> Unit) {
    ProblemPage(
        title = "Not a secure site",
        message = "${android.net.Uri.parse(url).host ?: "This site"} doesn't offer a secure connection. HTTPS only is on, so One Browser stopped before opening it.",
        action = "Continue to site",
        onAction = onContinue,
    )
}

@Composable
private fun ErrorPage(message: String, onRetry: () -> Unit) {
    ProblemPage(title = "Can't open this page", message = message, action = "Try again", onAction = onRetry)
}

@Composable
private fun ProblemPage(title: String, message: String, action: String, onAction: () -> Unit) {
    Column(
        Modifier
            .fillMaxSize()
            .background(MaterialTheme.colorScheme.surface)
            .padding(32.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterVertically),
    ) {
        Text(title, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
        Text(message, textAlign = TextAlign.Center, color = MaterialTheme.colorScheme.onSurfaceVariant)
        OutlinedButton(onClick = onAction, modifier = Modifier.width(200.dp)) { Text(action) }
    }
}
