package com.pocketbridge.network.cli

import com.pocketbridge.network.IdentityGenerator
import com.pocketbridge.network.PairingClient
import com.pocketbridge.protocol.DevicePlatform
import com.pocketbridge.protocol.PairingStatus
import com.pocketbridge.protocol.PocketBridgeException
import com.pocketbridge.protocol.ProtocolErrorCode
import com.pocketbridge.protocol.QrPairingPayload
import javax.net.ssl.SSLException
import kotlin.system.exitProcess
import kotlinx.coroutines.runBlocking

fun main(args: Array<String>) {
    if (args.size != 2 || args[0] != "pair") {
        System.err.println("Usage: pair <pocketbridge://pair/v1?d=...>")
        exitProcess(2)
    }
    val exitCode = runBlocking { runPairInterop(args[1]) }
    exitProcess(exitCode)
}

private suspend fun runPairInterop(rawUri: String): Int {
    val payload = QrPairingPayload.parseUri(rawUri)
    val identity = IdentityGenerator.generate()
    val client = PairingClient()

    val session = client.pair(
        payload = payload,
        identity = identity,
        name = "Kotlin Interop Client",
        platform = DevicePlatform.ANDROID,
        listenPort = 0,
    )
    println("SAS=${session.response.sas}")
    System.out.flush()

    val terminal = client.pollUntilTerminal(
        host = session.host,
        port = session.port,
        identity = identity,
        expectedFingerprint = payload.fp,
        requestId = session.response.requestId,
        pairingToken = payload.tok,
    )
    if (terminal.status != PairingStatus.APPROVED || terminal.device == null) {
        System.err.println("Pairing ended with status=${terminal.status}")
        return 1
    }
    println("PAIRED=${terminal.device!!.deviceId}")

    val deviceInfo = client.getDevice(
        host = session.host,
        port = session.port,
        identity = identity,
        expectedFingerprint = payload.fp,
    )
    println("DEVICE_OK name=${deviceInfo.name}")

    // Negative check 1: unpaired identity must get 401 PB_UNTRUSTED_DEVICE
    val unpairedIdentity = IdentityGenerator.generate()
    try {
        client.getDevice(
            host = session.host,
            port = session.port,
            identity = unpairedIdentity,
            expectedFingerprint = payload.fp,
        )
        System.err.println("ERROR: unpaired identity was unexpectedly accepted")
        return 1
    } catch (e: PocketBridgeException) {
        if (e.httpStatus != 401 || e.code != ProtocolErrorCode.UNTRUSTED_DEVICE) {
            System.err.println("ERROR: expected 401 PB_UNTRUSTED_DEVICE, got ${e.httpStatus} ${e.code}")
            return 1
        }
        println("UNPAIRED_REJECTED_OK")
    }

    // Negative check 2: wrong pinned fingerprint must fail TLS handshake
    val wrongPin = "sha256:" + "00".repeat(32)
    try {
        client.health(
            host = session.host,
            port = session.port,
            identity = identity,
            expectedFingerprint = wrongPin,
        )
        System.err.println("ERROR: wrong fingerprint pin was unexpectedly accepted")
        return 1
    } catch (_: SSLException) {
        println("PIN_MISMATCH_REJECTED_OK")
    }

    return 0
}
