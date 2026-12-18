package com.pocketbridge.android

import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import com.pocketbridge.protocol.PocketBridgeJson
import com.pocketbridge.protocol.TrustedDevice
import com.pocketbridge.protocol.TrustedDevicesFile
import java.time.Instant
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.serialization.encodeToString

class TrustedDeviceRepository(
    private val dataStore: DataStore<Preferences>,
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    val devices: StateFlow<List<TrustedDevice>> = dataStore.data
        .map { prefs -> decode(prefs[TRUSTED_DEVICES_KEY]).devices.sortedBy { it.pairedAt } }
        .stateIn(scope, SharingStarted.Eagerly, emptyList())

    suspend fun upsert(device: TrustedDevice) {
        dataStore.edit { prefs ->
            val current = decode(prefs[TRUSTED_DEVICES_KEY]).devices
                .filterNot { it.deviceId == device.deviceId }
            val updated = TrustedDevicesFile(schemaVersion = 1, devices = current + device)
            prefs[TRUSTED_DEVICES_KEY] = PocketBridgeJson.encodeToString(updated)
        }
    }

    suspend fun remove(deviceId: String) {
        dataStore.edit { prefs ->
            val current = decode(prefs[TRUSTED_DEVICES_KEY]).devices
                .filterNot { it.deviceId == deviceId }
            val updated = TrustedDevicesFile(schemaVersion = 1, devices = current)
            prefs[TRUSTED_DEVICES_KEY] = PocketBridgeJson.encodeToString(updated)
        }
    }

    suspend fun touch(deviceId: String, host: String?, port: Int?) {
        dataStore.edit { prefs ->
            val now = Instant.now().toString()
            val updatedList = decode(prefs[TRUSTED_DEVICES_KEY]).devices.map { d ->
                if (d.deviceId == deviceId) {
                    d.copy(
                        lastSeenAt = now,
                        lastKnownHost = host ?: d.lastKnownHost,
                        lastKnownPort = port?.takeIf { it > 0 } ?: d.lastKnownPort,
                    )
                } else {
                    d
                }
            }
            prefs[TRUSTED_DEVICES_KEY] = PocketBridgeJson.encodeToString(
                TrustedDevicesFile(schemaVersion = 1, devices = updatedList),
            )
        }
    }

    private fun decode(raw: String?): TrustedDevicesFile {
        if (raw.isNullOrBlank()) return TrustedDevicesFile()
        return try {
            PocketBridgeJson.decodeFromString(raw)
        } catch (_: Exception) {
            TrustedDevicesFile()
        }
    }

    companion object {
        private val TRUSTED_DEVICES_KEY = stringPreferencesKey("trusted_devices_json")
    }
}
