package com.pocketbridge.android

import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import com.pocketbridge.protocol.DevicePlatform
import com.pocketbridge.protocol.PairingStatus
import com.pocketbridge.protocol.PocketBridgeException
import com.pocketbridge.protocol.QrPairingPayload
import com.pocketbridge.protocol.SasCalculator
import com.pocketbridge.protocol.TrustedDevice
import java.time.Instant
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch

data class TrustedDeviceUiItem(
    val device: TrustedDevice,
    val onlinePeer: DiscoveredPeer?,
) {
    val isOnline: Boolean get() = onlinePeer != null
}

data class HomeUiState(
    val displayName: String = "",
    val trustedItems: List<TrustedDeviceUiItem> = emptyList(),
    val nearbyUnpaired: List<DiscoveredPeer> = emptyList(),
    val statusMessage: String? = null,
    val checkingDeviceId: String? = null,
)

class HomeViewModel(private val container: AppContainer) : ViewModel() {
    private val _displayName = MutableStateFlow("")
    private val _statusMessage = MutableStateFlow<String?>(null)
    private val _checkingDeviceId = MutableStateFlow<String?>(null)

    val uiState: StateFlow<HomeUiState> = combine(
        _displayName,
        container.trustedDeviceRepository.devices,
        container.nsdDiscoveryManager.peers,
        _statusMessage,
        _checkingDeviceId,
    ) { name, trusted, discovered, message, checkingId ->
        val discoveredById = discovered.associateBy { it.deviceId }
        val trustedIds = trusted.map { it.deviceId }.toSet()
        HomeUiState(
            displayName = name,
            trustedItems = trusted.map { device ->
                TrustedDeviceUiItem(device = device, onlinePeer = discoveredById[device.deviceId])
            },
            nearbyUnpaired = discovered.filterNot { it.deviceId in trustedIds },
            statusMessage = message,
            checkingDeviceId = checkingId,
        )
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), HomeUiState())

    init {
        viewModelScope.launch {
            container.identityStore.getOrCreateIdentity()
            _displayName.value = container.identityStore.displayName()
        }
    }

    fun startDiscovery() {
        container.nsdDiscoveryManager.start()
    }

    fun stopDiscovery() {
        container.nsdDiscoveryManager.stop()
    }

    fun checkConnection(item: TrustedDeviceUiItem) {
        val host = item.onlinePeer?.host ?: item.device.lastKnownHost
        val port = item.onlinePeer?.port ?: item.device.lastKnownPort
        if (host.isNullOrBlank() || port == null || port <= 0) {
            _statusMessage.value = "${item.device.name} is offline. Ensure PocketBridge is open on your Mac."
            return
        }
        viewModelScope.launch {
            _checkingDeviceId.value = item.device.deviceId
            try {
                val identity = container.identityStore.getOrCreateIdentity()
                val info = container.pairingClient.getDevice(
                    host = host,
                    port = port,
                    identity = identity,
                    expectedFingerprint = item.device.certFingerprint,
                )
                container.trustedDeviceRepository.touch(item.device.deviceId, host, port)
                _statusMessage.value = "Connected to ${info.name} (v${info.appVersion})"
            } catch (e: PocketBridgeException) {
                _statusMessage.value = "Connection rejected: ${e.message}"
            } catch (e: Exception) {
                _statusMessage.value = "Could not reach ${item.device.name}: ${e.message ?: "network error"}"
            } finally {
                _checkingDeviceId.value = null
            }
        }
    }

    fun removeDevice(deviceId: String) {
        viewModelScope.launch {
            container.trustedDeviceRepository.remove(deviceId)
            _statusMessage.value = "Removed paired device locally."
        }
    }

    fun clearStatusMessage() {
        _statusMessage.value = null
    }
}

sealed interface PairUiState {
    data object Scanning : PairUiState
    data class Connecting(val hostName: String) : PairUiState
    data class AwaitingApproval(
        val hostName: String,
        val formattedSas: String,
        val requestId: String,
        val host: String,
        val port: Int,
        val hostFingerprint: String,
        val pairingToken: String,
    ) : PairUiState
    data class Approved(val hostName: String) : PairUiState
    data class Error(val message: String) : PairUiState
}

class PairViewModel(private val container: AppContainer) : ViewModel() {
    private val _state = MutableStateFlow<PairUiState>(PairUiState.Scanning)
    val state: StateFlow<PairUiState> = _state.asStateFlow()

    private var activeJob: Job? = null

    fun submitUri(rawUri: String) {
        if (activeJob?.isActive == true) return
        val payload = try {
            QrPairingPayload.parseUri(rawUri)
        } catch (e: Exception) {
            _state.value = PairUiState.Error("Invalid pairing link: ${e.message}")
            return
        }

        val nowEpoch = System.currentTimeMillis() / 1000L
        if (payload.exp <= nowEpoch) {
            _state.value = PairUiState.Error("This pairing QR code has expired. Generate a new one on your Mac.")
            return
        }

        _state.value = PairUiState.Connecting(payload.n)
        activeJob = viewModelScope.launch {
            try {
                val identity = container.identityStore.getOrCreateIdentity()
                val myName = container.identityStore.displayName()
                val session = container.pairingClient.pair(
                    payload = payload,
                    identity = identity,
                    name = myName,
                    platform = DevicePlatform.ANDROID,
                    listenPort = 0,
                )
                val formattedSas = SasCalculator.format(session.response.sas)
                _state.value = PairUiState.AwaitingApproval(
                    hostName = payload.n,
                    formattedSas = formattedSas,
                    requestId = session.response.requestId,
                    host = session.host,
                    port = session.port,
                    hostFingerprint = payload.fp,
                    pairingToken = payload.tok,
                )

                val terminal = container.pairingClient.pollUntilTerminal(
                    host = session.host,
                    port = session.port,
                    identity = identity,
                    expectedFingerprint = payload.fp,
                    requestId = session.response.requestId,
                    pairingToken = payload.tok,
                )

                when (terminal.status) {
                    PairingStatus.APPROVED -> {
                        val remote = terminal.device
                            ?: throw IllegalStateException("Approved response missing device metadata")
                        val nowIso = Instant.now().toString()
                        container.trustedDeviceRepository.upsert(
                            TrustedDevice(
                                deviceId = remote.deviceId.lowercase(),
                                name = remote.name,
                                platform = remote.platform,
                                certFingerprint = remote.certFingerprint,
                                pairedAt = nowIso,
                                lastSeenAt = nowIso,
                                lastKnownHost = session.host,
                                lastKnownPort = session.port,
                            ),
                        )
                        _state.value = PairUiState.Approved(remote.name)
                    }
                    PairingStatus.REJECTED -> {
                        _state.value = PairUiState.Error("Pairing was rejected on ${payload.n}.")
                    }
                    PairingStatus.CANCELLED -> {
                        _state.value = PairUiState.Error("Pairing was cancelled.")
                    }
                    PairingStatus.EXPIRED -> {
                        _state.value = PairUiState.Error("Pairing request expired before approval.")
                    }
                    PairingStatus.PENDING_APPROVAL -> {
                        _state.value = PairUiState.Error("Pairing did not complete.")
                    }
                }
            } catch (_: CancellationException) {
                // User cancelled or navigated away
            } catch (e: PocketBridgeException) {
                _state.value = PairUiState.Error(e.message)
            } catch (e: Exception) {
                _state.value = PairUiState.Error(e.message ?: "Failed to pair with ${payload.n}")
            }
        }
    }

    fun cancelActivePairing() {
        val current = _state.value
        activeJob?.cancel()
        activeJob = null
        if (current is PairUiState.AwaitingApproval) {
            viewModelScope.launch {
                try {
                    val identity = container.identityStore.getOrCreateIdentity()
                    container.pairingClient.cancelPair(
                        host = current.host,
                        port = current.port,
                        identity = identity,
                        expectedFingerprint = current.hostFingerprint,
                        requestId = current.requestId,
                        pairingToken = current.pairingToken,
                    )
                } catch (_: Exception) {
                    // Best-effort cancellation
                }
            }
        }
        _state.value = PairUiState.Scanning
    }

    fun resetToScanning() {
        activeJob?.cancel()
        activeJob = null
        _state.value = PairUiState.Scanning
    }
}

class PocketBridgeViewModelFactory(private val container: AppContainer) : ViewModelProvider.Factory {
    @Suppress("UNCHECKED_CAST")
    override fun <T : ViewModel> create(modelClass: Class<T>): T = when {
        modelClass.isAssignableFrom(HomeViewModel::class.java) -> HomeViewModel(container) as T
        modelClass.isAssignableFrom(PairViewModel::class.java) -> PairViewModel(container) as T
        else -> throw IllegalArgumentException("Unknown ViewModel class: ${modelClass.name}")
    }
}
