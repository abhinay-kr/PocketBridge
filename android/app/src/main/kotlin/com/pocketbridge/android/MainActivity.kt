package com.pocketbridge.android

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.compose.collectAsStateWithLifecycle

class MainActivity : ComponentActivity() {
    private val factory by lazy {
        PocketBridgeViewModelFactory((application as PocketBridgeApplication).container)
    }
    private val homeViewModel by viewModels<HomeViewModel> { factory }
    private val pairViewModel by viewModels<PairViewModel> { factory }

    private var showPairScreen by mutableStateOf(false)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        handleDeepLink(intent)

        setContent {
            MaterialTheme {
                DisposableEffect(Unit) {
                    homeViewModel.startDiscovery()
                    onDispose { homeViewModel.stopDiscovery() }
                }

                if (showPairScreen) {
                    val pairState by pairViewModel.state.collectAsStateWithLifecycle()
                    PairScreen(
                        state = pairState,
                        onUriScanned = { pairViewModel.submitUri(it) },
                        onCancelPairing = { pairViewModel.cancelActivePairing() },
                        onRetry = { pairViewModel.resetToScanning() },
                        onBack = {
                            pairViewModel.resetToScanning()
                            showPairScreen = false
                        },
                    )
                } else {
                    val homeState by homeViewModel.uiState.collectAsStateWithLifecycle()
                    HomeScreen(
                        state = homeState,
                        onPairClick = {
                            pairViewModel.resetToScanning()
                            showPairScreen = true
                        },
                        onCheckConnection = { homeViewModel.checkConnection(it) },
                        onRemoveDevice = { homeViewModel.removeDevice(it) },
                        onStatusMessageShown = { homeViewModel.clearStatusMessage() },
                    )
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleDeepLink(intent)
    }

    private fun handleDeepLink(intent: Intent?) {
        val data = intent?.data ?: return
        if (data.scheme?.lowercase() == "pocketbridge" && data.host?.lowercase() == "pair") {
            showPairScreen = true
            pairViewModel.submitUri(data.toString())
        }
    }
}
