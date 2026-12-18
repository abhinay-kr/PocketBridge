package com.pocketbridge.android

import android.app.Application
import android.content.Context
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.preferencesDataStore
import com.pocketbridge.network.PairingClient

private val Context.pocketBridgeDataStore: DataStore<Preferences> by preferencesDataStore(
    name = "pocketbridge_prefs",
)

class AppContainer(context: Context) {
    val identityStore = AndroidIdentityStore(context, context.pocketBridgeDataStore)
    val trustedDeviceRepository = TrustedDeviceRepository(context.pocketBridgeDataStore)
    val nsdDiscoveryManager = NsdDiscoveryManager(context)
    val pairingClient = PairingClient()
}

class PocketBridgeApplication : Application() {
    lateinit var container: AppContainer
        private set

    override fun onCreate() {
        super.onCreate()
        container = AppContainer(this)
    }
}
