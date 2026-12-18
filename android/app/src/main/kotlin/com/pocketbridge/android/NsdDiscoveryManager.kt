package com.pocketbridge.android

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import androidx.annotation.RequiresApi
import com.pocketbridge.protocol.DevicePlatform
import com.pocketbridge.protocol.PocketBridgeConstants
import java.net.Inet4Address
import java.net.InetAddress
import java.util.concurrent.Executors
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlin.coroutines.resume

data class DiscoveredPeer(
    val deviceId: String,
    val name: String,
    val platform: DevicePlatform,
    val host: String,
    val port: Int,
    val fingerprintHint: String?,
)

class NsdDiscoveryManager(context: Context) {
    private val appContext = context.applicationContext
    private val nsdManager = appContext.getSystemService(Context.NSD_SERVICE) as NsdManager
    private val wifiManager = appContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
    private var multicastLock: WifiManager.MulticastLock? = null

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val resolveMutex = Mutex()
    private val callbackExecutor = Executors.newSingleThreadExecutor()

    private var discoveryListener: NsdManager.DiscoveryListener? = null
    private val serviceInfoCallbacks = mutableMapOf<String, NsdManager.ServiceInfoCallback>()
    private val serviceNameToDeviceId = mutableMapOf<String, String>()
    private val peersById = mutableMapOf<String, DiscoveredPeer>()

    private val _peers = MutableStateFlow<List<DiscoveredPeer>>(emptyList())
    val peers: StateFlow<List<DiscoveredPeer>> = _peers.asStateFlow()

    @Synchronized
    fun start() {
        if (discoveryListener != null) return

        if (multicastLock == null) {
            multicastLock = wifiManager?.createMulticastLock("PocketBridgeNsd")?.apply {
                setReferenceCounted(false)
            }
        }
        try {
            multicastLock?.takeIf { !it.isHeld }?.acquire()
        } catch (_: Exception) {
            // Best-effort multicast lock acquisition
        }

        val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(serviceType: String) = Unit

            override fun onServiceFound(serviceInfo: NsdServiceInfo) {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                    registerInfoCallbackApi34(serviceInfo)
                } else {
                    scope.launch {
                        resolveLegacy(serviceInfo)
                    }
                }
            }

            override fun onServiceLost(serviceInfo: NsdServiceInfo) {
                removeByServiceName(serviceInfo.serviceName)
            }

            override fun onDiscoveryStopped(serviceType: String) = Unit
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
                stop()
            }
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) = Unit
        }

        discoveryListener = listener
        try {
            nsdManager.discoverServices(
                PocketBridgeConstants.SERVICE_TYPE,
                NsdManager.PROTOCOL_DNS_SD,
                listener,
            )
        } catch (_: Exception) {
            discoveryListener = null
            releaseLock()
        }
    }

    @Synchronized
    fun stop() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            serviceInfoCallbacks.values.forEach { cb ->
                try {
                    nsdManager.unregisterServiceInfoCallback(cb)
                } catch (_: Exception) {
                }
            }
            serviceInfoCallbacks.clear()
        }

        discoveryListener?.let { listener ->
            try {
                nsdManager.stopServiceDiscovery(listener)
            } catch (_: Exception) {
            }
        }
        discoveryListener = null
        serviceNameToDeviceId.clear()
        peersById.clear()
        _peers.value = emptyList()
        releaseLock()
    }

    @RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
    private fun registerInfoCallbackApi34(serviceInfo: NsdServiceInfo) {
        val name = serviceInfo.serviceName
        synchronized(this) {
            if (serviceInfoCallbacks.containsKey(name)) return
            val callback = object : NsdManager.ServiceInfoCallback {
                override fun onServiceInfoCallbackRegistrationFailed(errorCode: Int) = Unit

                override fun onServiceUpdated(updated: NsdServiceInfo) {
                    val host = preferredAddress(updated.hostAddresses) ?: return
                    recordPeer(updated, host)
                }

                override fun onServiceLost() {
                    removeByServiceName(name)
                }

                override fun onServiceInfoCallbackUnregistered() = Unit
            }
            serviceInfoCallbacks[name] = callback
            try {
                nsdManager.registerServiceInfoCallback(serviceInfo, callbackExecutor, callback)
            } catch (_: Exception) {
                serviceInfoCallbacks.remove(name)
            }
        }
    }

    @Suppress("DEPRECATION")
    private suspend fun resolveLegacy(serviceInfo: NsdServiceInfo) {
        resolveMutex.withLock {
            val resolved = suspendCancellableCoroutine<NsdServiceInfo?> { cont ->
                val listener = object : NsdManager.ResolveListener {
                    override fun onResolveFailed(info: NsdServiceInfo, errorCode: Int) {
                        if (cont.isActive) cont.resume(null)
                    }

                    override fun onServiceResolved(info: NsdServiceInfo) {
                        if (cont.isActive) cont.resume(info)
                    }
                }
                try {
                    nsdManager.resolveService(serviceInfo, listener)
                } catch (_: Exception) {
                    if (cont.isActive) cont.resume(null)
                }
            } ?: return@withLock

            val host = resolved.host?.hostAddress ?: return@withLock
            recordPeer(resolved, host)
        }
    }

    private fun preferredAddress(addresses: List<InetAddress>): String? {
        val ipv4 = addresses.firstOrNull { it is Inet4Address && !it.isLoopbackAddress && !it.isLinkLocalAddress }
        if (ipv4 != null) return ipv4.hostAddress
        val any = addresses.firstOrNull { !it.isLoopbackAddress }
        return any?.hostAddress
    }

    @Synchronized
    private fun recordPeer(info: NsdServiceInfo, host: String) {
        val attrs = info.attributes ?: return
        fun txt(key: String): String? = attrs[key]?.toString(Charsets.UTF_8)

        if (txt("v") != PocketBridgeConstants.PROTOCOL_VERSION.toString()) return
        val deviceId = txt("id")?.lowercase()?.takeIf { it.isNotBlank() } ?: return
        val platform = when (txt("p")?.lowercase()) {
            "macos" -> DevicePlatform.MACOS
            "android" -> DevicePlatform.ANDROID
            else -> return
        }
        val name = txt("n")?.takeIf { it.isNotBlank() } ?: info.serviceName
        val port = info.port.takeIf { it in 1..65535 } ?: return
        val fpHint = txt("fp")

        serviceNameToDeviceId[info.serviceName] = deviceId
        peersById[deviceId] = DiscoveredPeer(
            deviceId = deviceId,
            name = name,
            platform = platform,
            host = host,
            port = port,
            fingerprintHint = fpHint,
        )
        _peers.value = peersById.values.sortedBy { it.name.lowercase() }
    }

    @Synchronized
    private fun removeByServiceName(serviceName: String) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            serviceInfoCallbacks.remove(serviceName)?.let { cb ->
                try {
                    nsdManager.unregisterServiceInfoCallback(cb)
                } catch (_: Exception) {
                }
            }
        }
        val deviceId = serviceNameToDeviceId.remove(serviceName) ?: return
        peersById.remove(deviceId)
        _peers.value = peersById.values.sortedBy { it.name.lowercase() }
    }

    private fun releaseLock() {
        try {
            multicastLock?.takeIf { it.isHeld }?.release()
        } catch (_: Exception) {
        }
    }
}
