package com.example.test_1

import android.annotation.SuppressLint
import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.location.LocationManager
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiConfiguration
import android.net.wifi.WifiManager
import android.net.wifi.WifiNetworkSpecifier
import android.net.wifi.p2p.WifiP2pConfig
import android.net.wifi.p2p.WifiP2pGroup
import android.net.wifi.p2p.WifiP2pInfo
import android.net.wifi.p2p.WifiP2pManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.ServerSocket
import java.net.Socket
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/**
 * Standalone, hardware-compatible Wi-Fi Direct & Local Hotspot File Transfer Engine.
 *
 * Completely isolated from BLE MeshForegroundService — never touches Bluetooth, GATT,
 * or wake locks. Uses 2.4 GHz Wi-Fi Direct Autonomous Group Owner as primary transport
 * for 100% cross-device compatibility (Wi-Fi 4/5/6/6E/7, Dual-SIM, Exynos, Snapdragon, MediaTek),
 * with automatic multi-tier fallbacks (Auto-Band P2P, Legacy P2P, SoftApConfiguration LOHS,
 * and WPA2/WPA3 WifiNetworkSpecifier socket-bound client).
 */
@SuppressLint("MissingPermission")
class WifiDirectTransferManager(private val context: Context) {

    companion object {
        private const val TAG = "FlareWifiDirect"
        private val CANDIDATE_PORTS = intArrayOf(8988, 8989, 8990)
        private const val MAGIC_HEADER = "FLR1"
        private const val MAGIC_ACK = "DONE"
        private const val CHUNK_SIZE = 64 * 1024 // 64 KB streaming buffer
    }

    private val appContext: Context = context.applicationContext
    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioExecutor = Executors.newCachedThreadPool()

    var activity: Activity? = null
    var eventSink: EventChannel.EventSink? = null

    private val wifiP2pManager: WifiP2pManager? by lazy {
        appContext.getSystemService(Context.WIFI_P2P_SERVICE) as? WifiP2pManager
    }
    private val wifiManager: WifiManager? by lazy {
        appContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
    }
    private val connectivityManager: ConnectivityManager? by lazy {
        appContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
    }
    private val locationManager: LocationManager? by lazy {
        appContext.getSystemService(Context.LOCATION_SERVICE) as? LocationManager
    }

    @Volatile
    private var p2pChannel: WifiP2pManager.Channel? = null

    @Volatile
    private var serverSocket: ServerSocket? = null

    @Volatile
    private var activeClientSocket: Socket? = null

    @Volatile
    private var hotspotReservation: WifiManager.LocalOnlyHotspotReservation? = null

    @Volatile
    private var activeNetworkCallback: ConnectivityManager.NetworkCallback? = null

    private val isHostingActive = AtomicBoolean(false)
    private val isClientActive = AtomicBoolean(false)
    private val isReceiverRegistered = AtomicBoolean(false)

    private fun getOrCreateChannel(): WifiP2pManager.Channel? {
        val mgr = wifiP2pManager ?: return null
        var ch = p2pChannel
        if (ch == null) {
            ch = mgr.initialize(appContext, Looper.getMainLooper()) {
                Log.w(TAG, "WifiP2pManager channel disconnected; will recreate on next call.")
                p2pChannel = null
            }
            p2pChannel = ch
        }
        return ch
    }

    private val p2pReceiver = object : BroadcastReceiver() {
        override fun onReceive(ctx: Context?, intent: Intent?) {
            // Kept lightweight to wake P2P state transitions promptly on Samsung One UI
            if (intent?.action == WifiP2pManager.WIFI_P2P_CONNECTION_CHANGED_ACTION) {
                Log.d(TAG, "WIFI_P2P_CONNECTION_CHANGED_ACTION received")
            }
        }
    }

    private fun registerP2pReceiverIfNeeded() {
        if (isReceiverRegistered.compareAndSet(false, true)) {
            try {
                val filter = IntentFilter().apply {
                    addAction(WifiP2pManager.WIFI_P2P_STATE_CHANGED_ACTION)
                    addAction(WifiP2pManager.WIFI_P2P_CONNECTION_CHANGED_ACTION)
                }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    appContext.registerReceiver(p2pReceiver, filter, Context.RECEIVER_EXPORTED)
                } else {
                    appContext.registerReceiver(p2pReceiver, filter)
                }
            } catch (e: Exception) {
                isReceiverRegistered.set(false)
            }
        }
    }

    private fun unregisterP2pReceiver() {
        if (isReceiverRegistered.compareAndSet(true, false)) {
            try {
                appContext.unregisterReceiver(p2pReceiver)
            } catch (_: Exception) {}
        }
    }

    private fun emitEvent(type: String, extras: Map<String, Any?> = emptyMap()) {
        val payload = HashMap<String, Any?>()
        payload["type"] = type
        payload.putAll(extras)
        mainHandler.post {
            try {
                eventSink?.success(payload)
            } catch (_: Exception) {}
        }
    }

    private fun emitStatus(message: String) {
        emitEvent("STATUS", mapOf("message" to message))
    }

    fun isWifiEnabled(): Boolean {
        return try {
            wifiManager?.isWifiEnabled == true
        } catch (_: Exception) {
            false
        }
    }

    fun isLocationEnabled(): Boolean {
        return try {
            val lm = locationManager ?: return false
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                lm.isLocationEnabled
            } else {
                lm.isProviderEnabled(LocationManager.GPS_PROVIDER) ||
                    lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER)
            }
        } catch (_: Exception) {
            false
        }
    }

    fun promptEnableWifi() {
        val act = activity ?: return
        try {
            val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                Intent(Settings.Panel.ACTION_WIFI)
            } else {
                Intent(Settings.ACTION_WIFI_SETTINGS)
            }
            act.startActivity(intent)
        } catch (_: Exception) {}
    }

    fun promptEnableLocation() {
        val act = activity ?: return
        try {
            act.startActivity(Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS))
        } catch (_: Exception) {}
    }

    // =========================================================================
    // HOST FLOW: Start 2.4 GHz Wi-Fi Direct Group + Stage Streaming TCP Server
    // =========================================================================

    fun startHostingAndStageFile(
        filePath: String,
        deviceTag: String,
        result: MethodChannel.Result
    ) {
        val stagedFile = File(filePath)
        if (!stagedFile.exists() || !stagedFile.isFile) {
            result.success("ERROR|Selected file could not be read on disk")
            return
        }

        if (!isWifiEnabled()) {
            promptEnableWifi()
            result.success("ERROR|Please turn ON Wi-Fi to share files")
            return
        }

        if (!isLocationEnabled()) {
            promptEnableLocation()
            result.success("ERROR|Please turn ON Location (GPS) for Wi-Fi Direct")
            return
        }

        registerP2pReceiverIfNeeded()
        val replied = AtomicBoolean(false)

        ioExecutor.execute {
            try {
                stopInternal(silent = true)
                Thread.sleep(300)

                // 1. Bind Streaming TCP ServerSocket across all interfaces
                val boundServer = bindServerSocket()
                if (boundServer == null) {
                    replyOnce(replied, result, "ERROR|Could not bind local transfer socket")
                    return@execute
                }
                serverSocket = boundServer
                isHostingActive.set(true)

                // Start background accept loop BEFORE advertising credentials so receiver can never race us
                startServerAcceptLoop(boundServer, stagedFile)

                emitStatus("Creating 2.4 GHz direct link...")

                // Sanitize 4-char alphanumeric device tag for deterministic SSID
                val cleanTag = deviceTag.uppercase().replace(Regex("[^A-Z0-9]"), "")
                    .padEnd(4, 'X').substring(0, 4)
                val targetSsid = "DIRECT-FL-$cleanTag"
                val targetPsk = "Flr9${cleanTag}24" // 10-char WPA2 alphanumeric passphrase

                // 2. Multi-Tier Group Creation Cascade
                var credentials: Pair<String, String>? = null

                // Tier 1: API 29+ Wi-Fi Direct Autonomous Group pinned to Universal 2.4 GHz
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    credentials = tryCreateP2pGroupApi29(
                        ssid = targetSsid,
                        psk = targetPsk,
                        band = WifiP2pConfig.GROUP_OWNER_BAND_2GHZ
                    )
                }

                // Tier 2: API 29+ Wi-Fi Direct Autonomous Group with Auto Band fallback
                if (credentials == null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    Log.w(TAG, "Tier 1 (2.4 GHz P2P) unavailable, trying Tier 2 (Auto-Band P2P)...")
                    clearExistingP2pGroupSync()
                    Thread.sleep(250)
                    credentials = tryCreateP2pGroupApi29(
                        ssid = targetSsid,
                        psk = targetPsk,
                        band = WifiP2pConfig.GROUP_OWNER_BAND_AUTO
                    )
                }

                // Tier 3: Universal OS-managed WifiP2pManager.createGroup() (API 26+)
                if (credentials == null) {
                    Log.w(TAG, "Trying Tier 3 (OS-managed WifiP2pManager.createGroup)...")
                    clearExistingP2pGroupSync()
                    Thread.sleep(250)
                    credentials = tryCreateDefaultP2pGroup()
                }

                // Tier 4: SoftApConfiguration-aware LocalOnlyHotspot safety net (API 26–36)
                if (credentials == null) {
                    Log.w(TAG, "Trying Tier 4 (SoftApConfiguration LocalOnlyHotspot fallback)...")
                    clearExistingP2pGroupSync()
                    Thread.sleep(250)
                    credentials = tryCreateLocalOnlyHotspot()
                }

                if (credentials != null) {
                    val (finalSsid, finalPsk) = credentials
                    Log.i(TAG, "Host group active! SSID=$finalSsid")
                    emitStatus("Waiting for receiver to connect...")
                    replyOnce(replied, result, "WFD|$finalSsid|$finalPsk")
                } else {
                    stopInternal(silent = true)
                    replyOnce(
                        replied,
                        result,
                        "ERROR|Could not start Wi-Fi Direct hotspot (turn off Mobile Hotspot if active)"
                    )
                }
            } catch (e: Exception) {
                Log.e(TAG, "startHostingAndStageFile error: ${e.message}", e)
                stopInternal(silent = true)
                replyOnce(replied, result, "ERROR|${e.message ?: "Hotspot error"}")
            }
        }
    }

    private fun replyOnce(replied: AtomicBoolean, result: MethodChannel.Result, value: Any?) {
        if (replied.compareAndSet(false, true)) {
            mainHandler.post {
                try {
                    result.success(value)
                } catch (_: Exception) {}
            }
        }
    }

    private fun bindServerSocket(): ServerSocket? {
        for (port in CANDIDATE_PORTS) {
            try {
                val ss = ServerSocket()
                ss.reuseAddress = true
                ss.bind(InetSocketAddress("0.0.0.0", port))
                Log.d(TAG, "Bound transfer ServerSocket on port $port")
                return ss
            } catch (e: Exception) {
                Log.w(TAG, "Port $port busy: ${e.message}")
            }
        }
        return null
    }

    private fun startServerAcceptLoop(ss: ServerSocket, fileToSend: File) {
        ioExecutor.execute {
            while (isHostingActive.get() && !ss.isClosed) {
                var client: Socket? = null
                try {
                    client = ss.accept()
                    if (!isHostingActive.get()) {
                        client.close()
                        break
                    }
                    client.tcpNoDelay = true
                    client.sendBufferSize = CHUNK_SIZE * 2
                    activeClientSocket = client

                    Log.i(TAG, "Receiver TCP socket connected from ${client.inetAddress?.hostAddress}")
                    emitStatus("Peer connected! Sending file...")
                    emitEvent("CLIENT_CONNECTED")

                    val out = DataOutputStream(BufferedOutputStream(client.getOutputStream(), CHUNK_SIZE))
                    val inp = DataInputStream(BufferedInputStream(client.getInputStream()))

                    val nameBytes = fileToSend.name.toByteArray(Charsets.UTF_8)
                    val totalBytes = fileToSend.length()

                    // Write framing header: "FLR1" + nameLen(4B) + nameBytes + fileLen(8B)
                    out.writeBytes(MAGIC_HEADER)
                    out.writeInt(nameBytes.size)
                    out.write(nameBytes)
                    out.writeLong(totalBytes)

                    val buffer = ByteArray(CHUNK_SIZE)
                    var sentBytes = 0L
                    var lastProgressEmit = 0L

                    FileInputStream(fileToSend).use { fis ->
                        var read: Int
                        while (fis.read(buffer).also { read = it } != -1) {
                            if (!isHostingActive.get()) throw Exception("Transfer cancelled")
                            out.write(buffer, 0, read)
                            sentBytes += read

                            val now = System.currentTimeMillis()
                            if (now - lastProgressEmit >= 100 || sentBytes == totalBytes) {
                                lastProgressEmit = now
                                val pct = if (totalBytes > 0) (sentBytes * 100.0 / totalBytes) else 100.0
                                emitEvent(
                                    "SEND_PROGRESS",
                                    mapOf(
                                        "bytesTransferred" to sentBytes,
                                        "totalBytes" to totalBytes,
                                        "progressPercent" to pct
                                    )
                                )
                            }
                        }
                    }
                    out.flush()

                    // Wait up to 8 seconds for receiver's 4-byte "DONE" disk-write confirmation
                    try {
                        client.soTimeout = 8000
                        val ackBuf = ByteArray(4)
                        inp.readFully(ackBuf)
                        Log.d(TAG, "Received disk ACK from receiver: ${String(ackBuf, Charsets.UTF_8)}")
                    } catch (ackEx: Exception) {
                        Log.w(TAG, "ACK wait finished (${ackEx.message}); all bytes flushed.")
                    }

                    emitEvent(
                        "SEND_PROGRESS",
                        mapOf(
                            "bytesTransferred" to totalBytes,
                            "totalBytes" to totalBytes,
                            "progressPercent" to 100.0
                        )
                    )
                    emitStatus("Transfer complete!")
                    emitEvent("SEND_COMPLETE", mapOf("fileName" to fileToSend.name))

                    try {
                        client.close()
                    } catch (_: Exception) {}
                    activeClientSocket = null

                    // Tear down hotspot cleanly shortly after completion
                    mainHandler.postDelayed({
                        stopInternal(silent = false)
                    }, 350L)
                    break
                } catch (e: Exception) {
                    try {
                        client?.close()
                    } catch (_: Exception) {}
                    if (!isHostingActive.get() || ss.isClosed) {
                        break
                    }
                    Log.w(TAG, "Server accept/send error: ${e.message}")
                }
            }
        }
    }

    private fun clearExistingP2pGroupSync() {
        val mgr = wifiP2pManager ?: return
        val ch = getOrCreateChannel() ?: return
        val latch = CountDownLatch(1)
        mainHandler.post {
            try {
                mgr.cancelConnect(ch, null)
                mgr.requestGroupInfo(ch) { group ->
                    if (group != null) {
                        mgr.removeGroup(ch, object : WifiP2pManager.ActionListener {
                            override fun onSuccess() { latch.countDown() }
                            override fun onFailure(reason: Int) { latch.countDown() }
                        })
                    } else {
                        latch.countDown()
                    }
                }
            } catch (_: Exception) {
                latch.countDown()
            }
        }
        latch.await(1500, TimeUnit.MILLISECONDS)
    }

    private fun tryCreateP2pGroupApi29(ssid: String, psk: String, band: Int): Pair<String, String>? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return null
        val mgr = wifiP2pManager ?: return null
        val ch = getOrCreateChannel() ?: return null

        clearExistingP2pGroupSync()

        val startLatch = CountDownLatch(1)
        val startedOk = AtomicBoolean(false)

        mainHandler.post {
            try {
                val config = WifiP2pConfig.Builder()
                    .setNetworkName(ssid)
                    .setPassphrase(psk)
                    .setGroupOperatingBand(band)
                    .build()

                mgr.createGroup(ch, config, object : WifiP2pManager.ActionListener {
                    override fun onSuccess() {
                        startedOk.set(true)
                        startLatch.countDown()
                    }
                    override fun onFailure(reason: Int) {
                        Log.w(TAG, "createGroup(band=$band) failed with reason=$reason")
                        startedOk.set(false)
                        startLatch.countDown()
                    }
                })
            } catch (e: Exception) {
                Log.w(TAG, "createGroup(band=$band) exception: ${e.message}")
                startedOk.set(false)
                startLatch.countDown()
            }
        }

        startLatch.await(3000, TimeUnit.MILLISECONDS)
        if (!startedOk.get()) return null

        return waitForActiveP2pGroupCredentials(maxWaitMs = 5500L)
    }

    private fun tryCreateDefaultP2pGroup(): Pair<String, String>? {
        val mgr = wifiP2pManager ?: return null
        val ch = getOrCreateChannel() ?: return null

        val startLatch = CountDownLatch(1)
        val startedOk = AtomicBoolean(false)

        mainHandler.post {
            try {
                mgr.createGroup(ch, object : WifiP2pManager.ActionListener {
                    override fun onSuccess() {
                        startedOk.set(true)
                        startLatch.countDown()
                    }
                    override fun onFailure(reason: Int) {
                        Log.w(TAG, "Default createGroup failed: reason=$reason")
                        startedOk.set(false)
                        startLatch.countDown()
                    }
                })
            } catch (e: Exception) {
                startedOk.set(false)
                startLatch.countDown()
            }
        }

        startLatch.await(3000, TimeUnit.MILLISECONDS)
        if (!startedOk.get()) return null

        return waitForActiveP2pGroupCredentials(maxWaitMs = 6000L)
    }

    private fun waitForActiveP2pGroupCredentials(maxWaitMs: Long): Pair<String, String>? {
        val mgr = wifiP2pManager ?: return null
        val ch = getOrCreateChannel() ?: return null
        val deadline = System.currentTimeMillis() + maxWaitMs

        while (System.currentTimeMillis() < deadline && isHostingActive.get()) {
            val foundRef = AtomicReference<Pair<String, String>?>(null)
            val latch = CountDownLatch(1)
            mainHandler.post {
                try {
                    mgr.requestGroupInfo(ch) { group: WifiP2pGroup? ->
                        if (group != null && group.isGroupOwner) {
                            val netName = group.networkName
                            val pass = group.passphrase
                            if (!netName.isNullOrEmpty() && !pass.isNullOrEmpty()) {
                                foundRef.set(Pair(netName, pass))
                            }
                        }
                        latch.countDown()
                    }
                } catch (_: Exception) {
                    latch.countDown()
                }
            }
            latch.await(800, TimeUnit.MILLISECONDS)
            val creds = foundRef.get()
            if (creds != null) {
                return creds
            }
            Thread.sleep(250)
        }
        return null
    }

    @Suppress("DEPRECATION")
    private fun tryCreateLocalOnlyHotspot(): Pair<String, String>? {
        val wm = wifiManager ?: return null
        val credsRef = AtomicReference<Pair<String, String>?>(null)
        val latch = CountDownLatch(1)

        mainHandler.post {
            try {
                wm.startLocalOnlyHotspot(object : WifiManager.LocalOnlyHotspotCallback() {
                    override fun onStarted(reservation: WifiManager.LocalOnlyHotspotReservation?) {
                        if (reservation == null) {
                            latch.countDown()
                            return
                        }
                        hotspotReservation = reservation
                        var ssid: String? = null
                        var psk: String? = null

                        // API 30+ (Android 11–16, including Galaxy S24 WPA3/Wi-Fi 6E):
                        // MUST use softApConfiguration because wifiConfiguration returns null!
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                            try {
                                val softAp = reservation.softApConfiguration
                                ssid = softAp.ssid?.removePrefix("\"")?.removeSuffix("\"")
                                psk = softAp.passphrase?.removePrefix("\"")?.removeSuffix("\"")
                            } catch (e: Exception) {
                                Log.w(TAG, "softApConfiguration read warning: ${e.message}")
                            }
                        }

                        if (ssid.isNullOrEmpty() || psk.isNullOrEmpty()) {
                            val legacy = reservation.wifiConfiguration
                            ssid = legacy?.SSID?.removePrefix("\"")?.removeSuffix("\"")
                            psk = legacy?.preSharedKey?.removePrefix("\"")?.removeSuffix("\"")
                        }

                        if (!ssid.isNullOrEmpty() && !psk.isNullOrEmpty()) {
                            credsRef.set(Pair(ssid, psk))
                        }
                        latch.countDown()
                    }

                    override fun onFailed(reason: Int) {
                        Log.e(TAG, "LocalOnlyHotspot onFailed: reason=$reason")
                        latch.countDown()
                    }
                }, mainHandler)
            } catch (e: Exception) {
                Log.e(TAG, "startLocalOnlyHotspot exception: ${e.message}")
                latch.countDown()
            }
        }

        latch.await(8000, TimeUnit.MILLISECONDS)
        return credsRef.get()
    }

    // =========================================================================
    // CLIENT / RECEIVER FLOW: Connect to Host & Stream File Directly to Disk
    // =========================================================================

    fun connectAndReceiveFile(
        ssid: String,
        psk: String,
        saveDir: String,
        result: MethodChannel.Result
    ) {
        if (!isWifiEnabled()) {
            promptEnableWifi()
            emitStatus("Please turn ON Wi-Fi to receive incoming file")
            result.success(false)
            return
        }

        if (!isLocationEnabled()) {
            promptEnableLocation()
            emitStatus("Please turn ON Location (GPS) to receive incoming file")
            result.success(false)
            return
        }

        registerP2pReceiverIfNeeded()
        val replied = AtomicBoolean(false)

        ioExecutor.execute {
            try {
                stopInternal(silent = true)
                Thread.sleep(250)
                isClientActive.set(true)

                emitStatus("Connecting to high-speed transfer ($ssid)...")

                var downloadedPath: String? = null

                // Tier 1: Silent Direct P2P Connect for DIRECT-* groups on API 29+ (Zero OS prompts!)
                if (ssid.startsWith("DIRECT-") && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    downloadedPath = tryReceiveViaWifiP2pConnectApi29(ssid, psk, saveDir) {
                        // Signal Dart that Wi-Fi link succeeded as soon as TCP socket connects
                        replyOnce(replied, result, true)
                    }
                }

                // Tier 2: Automatic Fallback via Socket-Bound WifiNetworkSpecifier (WPA2 + WPA3 retry) or Legacy API <29
                if (downloadedPath == null && isClientActive.get()) {
                    Log.i(TAG, "Switching to WifiNetworkSpecifier / AP client mode for $ssid...")
                    clearExistingP2pGroupSync()
                    Thread.sleep(250)

                    downloadedPath = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        tryReceiveViaNetworkSpecifierApi29(ssid, psk, saveDir) {
                            replyOnce(replied, result, true)
                        }
                    } else {
                        tryReceiveViaLegacyWifiApi26(ssid, psk, saveDir) {
                            replyOnce(replied, result, true)
                        }
                    }
                }

                if (downloadedPath != null) {
                    emitStatus("File received!")
                    emitEvent("RECEIVE_COMPLETE", mapOf("filePath" to downloadedPath))
                    replyOnce(replied, result, true)
                    mainHandler.postDelayed({
                        stopInternal(silent = false)
                    }, 300L)
                } else {
                    emitStatus("Could not connect to sender hotspot.")
                    stopInternal(silent = true)
                    replyOnce(replied, result, false)
                }
            } catch (e: Exception) {
                Log.e(TAG, "connectAndReceiveFile error: ${e.message}", e)
                emitStatus("Transfer error: ${e.message}")
                stopInternal(silent = true)
                replyOnce(replied, result, false)
            }
        }
    }

    private fun tryReceiveViaWifiP2pConnectApi29(
        ssid: String,
        psk: String,
        saveDir: String,
        onConnected: () -> Unit
    ): String? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return null
        val mgr = wifiP2pManager ?: return null
        val ch = getOrCreateChannel() ?: return null

        clearExistingP2pGroupSync()

        val connectInitiated = AtomicBoolean(false)
        val latch = CountDownLatch(1)

        mainHandler.post {
            try {
                val config = WifiP2pConfig.Builder()
                    .setNetworkName(ssid)
                    .setPassphrase(psk)
                    .build()

                mgr.connect(ch, config, object : WifiP2pManager.ActionListener {
                    override fun onSuccess() {
                        connectInitiated.set(true)
                        latch.countDown()
                    }
                    override fun onFailure(reason: Int) {
                        Log.w(TAG, "WifiP2pManager.connect($ssid) failed: reason=$reason")
                        connectInitiated.set(false)
                        latch.countDown()
                    }
                })
            } catch (e: Exception) {
                Log.w(TAG, "WifiP2pManager.connect exception: ${e.message}")
                connectInitiated.set(false)
                latch.countDown()
            }
        }

        latch.await(3000, TimeUnit.MILLISECONDS)
        if (!connectInitiated.get()) return null

        // Poll up to 13 seconds for group formation + P2P interface IP assignment
        val deadline = System.currentTimeMillis() + 13000L
        var hostIp: String? = null
        var localBindIp: InetAddress? = null

        while (System.currentTimeMillis() < deadline && isClientActive.get()) {
            val infoLatch = CountDownLatch(1)
            val infoRef = AtomicReference<WifiP2pInfo?>(null)
            mainHandler.post {
                try {
                    mgr.requestConnectionInfo(ch) { info ->
                        infoRef.set(info)
                        infoLatch.countDown()
                    }
                } catch (_: Exception) {
                    infoLatch.countDown()
                }
            }
            infoLatch.await(800, TimeUnit.MILLISECONDS)

            val info = infoRef.get()
            if (info != null && info.groupFormed && info.groupOwnerAddress != null) {
                val candidateHostIp = info.groupOwnerAddress.hostAddress ?: "192.168.49.1"
                val matchingLocal = findLocalAddressInSameSubnet(candidateHostIp)
                if (matchingLocal != null) {
                    hostIp = candidateHostIp
                    localBindIp = matchingLocal
                    break
                }
            }
            Thread.sleep(300)
        }

        if (hostIp == null) {
            Log.w(TAG, "WifiP2pManager.connect timed out waiting for P2P subnet IP.")
            return null
        }

        Log.i(TAG, "P2P client link ready: local=${localBindIp?.hostAddress} -> host=$hostIp")
        return downloadFromHostSocket(
            hostIp = hostIp,
            localBindAddr = localBindIp,
            boundNetwork = null,
            saveDir = saveDir,
            onConnected = onConnected
        )
    }

    private fun tryReceiveViaNetworkSpecifierApi29(
        ssid: String,
        psk: String,
        saveDir: String,
        onConnected: () -> Unit
    ): String? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return null
        val cm = connectivityManager ?: return null

        // Try WPA2 first; if unavailable quickly on API 30+, also try WPA3-Personal
        val modes = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            listOf(false, true)
        } else {
            listOf(false)
        }

        for (useWpa3 in modes) {
            if (!isClientActive.get()) return null

            val networkRef = AtomicReference<Network?>(null)
            val unavailableFast = AtomicBoolean(false)
            val netLatch = CountDownLatch(1)
            val startMs = System.currentTimeMillis()

            val callback = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    networkRef.set(network)
                    netLatch.countDown()
                }

                override fun onUnavailable() {
                    if (System.currentTimeMillis() - startMs < 12000L) {
                        unavailableFast.set(true)
                    }
                    netLatch.countDown()
                }
            }

            unregisterActiveNetworkCallback()
            activeNetworkCallback = callback

            try {
                val specBuilder = WifiNetworkSpecifier.Builder().setSsid(ssid)
                if (useWpa3 && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    specBuilder.setWpa3Passphrase(psk)
                } else {
                    specBuilder.setWpa2Passphrase(psk)
                }

                val request = NetworkRequest.Builder()
                    .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                    .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                    .setNetworkSpecifier(specBuilder.build())
                    .build()

                emitStatus("Approve Wi-Fi prompt if shown ($ssid)...")
                cm.requestNetwork(request, callback)
            } catch (e: Exception) {
                Log.w(TAG, "requestNetwork(wpa3=$useWpa3) exception: ${e.message}")
                unregisterActiveNetworkCallback()
                continue
            }

            netLatch.await(32, TimeUnit.SECONDS)
            val network = networkRef.get()
            if (network != null) {
                // Wait briefly for DHCP LinkProperties to populate gateway route
                var gatewayIp: String? = null
                for (i in 0 until 12) {
                    val lp = cm.getLinkProperties(network)
                    gatewayIp = extractGatewayIp(lp)
                    if (gatewayIp != null) break
                    Thread.sleep(250)
                }
                val targetHostIp = gatewayIp ?: "192.168.49.1"
                Log.i(TAG, "WifiNetworkSpecifier connected! Gateway=$targetHostIp")

                val saved = downloadFromHostSocket(
                    hostIp = targetHostIp,
                    localBindAddr = null,
                    boundNetwork = network,
                    saveDir = saveDir,
                    onConnected = onConnected
                )
                unregisterActiveNetworkCallback()
                if (saved != null) return saved
            } else {
                unregisterActiveNetworkCallback()
                if (!unavailableFast.get()) {
                    // User dismissed or full 32s elapsed; don't pop a second dialog
                    break
                }
            }
        }
        return null
    }

    @Suppress("DEPRECATION")
    private fun tryReceiveViaLegacyWifiApi26(
        ssid: String,
        psk: String,
        saveDir: String,
        onConnected: () -> Unit
    ): String? {
        val wm = wifiManager ?: return null
        var netId = -1
        try {
            val conf = WifiConfiguration().apply {
                SSID = "\"$ssid\""
                preSharedKey = "\"$psk\""
                allowedKeyManagement.set(WifiConfiguration.KeyMgmt.WPA_PSK)
            }
            netId = wm.addNetwork(conf)
            if (netId == -1) {
                netId = wm.configuredNetworks?.firstOrNull { it.SSID == "\"$ssid\"" }?.networkId ?: -1
            }
            if (netId == -1) return null

            wm.disconnect()
            wm.enableNetwork(netId, true)
            wm.reconnect()

            val deadline = System.currentTimeMillis() + 15000L
            while (System.currentTimeMillis() < deadline && isClientActive.get()) {
                val info = wm.connectionInfo
                val curSsid = info?.ssid?.removePrefix("\"")?.removeSuffix("\"")
                if (curSsid == ssid && wm.dhcpInfo != null && wm.dhcpInfo.gateway != 0) {
                    val gw = wm.dhcpInfo.gateway
                    val hostIp = String.format(
                        "%d.%d.%d.%d",
                        gw and 0xff,
                        gw shr 8 and 0xff,
                        gw shr 16 and 0xff,
                        gw shr 24 and 0xff
                    )
                    return downloadFromHostSocket(
                        hostIp = hostIp,
                        localBindAddr = null,
                        boundNetwork = null,
                        saveDir = saveDir,
                        onConnected = onConnected
                    )
                }
                Thread.sleep(400)
            }
        } catch (e: Exception) {
            Log.e(TAG, "Legacy Wi-Fi connect error: ${e.message}")
        } finally {
            if (netId != -1) {
                try { wm.disableNetwork(netId) } catch (_: Exception) {}
            }
        }
        return null
    }

    private fun downloadFromHostSocket(
        hostIp: String,
        localBindAddr: InetAddress?,
        boundNetwork: Network?,
        saveDir: String,
        onConnected: () -> Unit
    ): String? {
        // Retry TCP connect for up to ~5s across candidate ports while ARP/server settles
        var connectedSocket: Socket? = null
        outer@ for (attempt in 1..10) {
            if (!isClientActive.get()) return null
            for (port in CANDIDATE_PORTS) {
                try {
                    val sock = if (boundNetwork != null) {
                        boundNetwork.socketFactory.createSocket()
                    } else {
                        Socket()
                    }
                    sock.tcpNoDelay = true
                    sock.receiveBufferSize = CHUNK_SIZE * 2
                    sock.soTimeout = 15000
                    if (boundNetwork == null && localBindAddr != null) {
                        sock.bind(InetSocketAddress(localBindAddr, 0))
                    }
                    sock.connect(InetSocketAddress(hostIp, port), 2500)
                    connectedSocket = sock
                    Log.i(TAG, "Connected TCP download socket to $hostIp:$port on attempt $attempt")
                    break@outer
                } catch (_: Exception) {
                    // Try next port or retry after brief settle
                }
            }
            Thread.sleep(450)
        }

        val socket = connectedSocket ?: return null
        activeClientSocket = socket
        onConnected()
        emitStatus("Connected! Receiving file...")

        try {
            val inp = DataInputStream(BufferedInputStream(socket.getInputStream(), CHUNK_SIZE))
            val out = DataOutputStream(BufferedOutputStream(socket.getOutputStream()))

            val magicBytes = ByteArray(4)
            inp.readFully(magicBytes)
            val magic = String(magicBytes, Charsets.UTF_8)
            if (magic != MAGIC_HEADER) {
                throw Exception("Unexpected transfer header: $magic")
            }

            val nameLen = inp.readInt().coerceIn(1, 1024)
            val nameBytes = ByteArray(nameLen)
            inp.readFully(nameBytes)
            val rawName = String(nameBytes, Charsets.UTF_8)
                .replace(Regex("[\\\\/:*?\"<>|]"), "_")
            val totalBytes = inp.readLong()

            val dir = File(saveDir)
            if (!dir.exists()) dir.mkdirs()

            val destFile = File(dir, "${System.currentTimeMillis()}_$rawName")
            val buffer = ByteArray(CHUNK_SIZE)
            var received = 0L
            var lastEmit = 0L

            FileOutputStream(destFile).use { fos ->
                while (received < totalBytes) {
                    if (!isClientActive.get()) throw Exception("Receive cancelled")
                    val toRead = minOf(buffer.size.toLong(), totalBytes - received).toInt()
                    val n = inp.read(buffer, 0, toRead)
                    if (n == -1) break
                    fos.write(buffer, 0, n)
                    received += n

                    val now = System.currentTimeMillis()
                    if (now - lastEmit >= 100 || received == totalBytes) {
                        lastEmit = now
                        val pct = if (totalBytes > 0) (received * 100.0 / totalBytes) else 100.0
                        emitEvent(
                            "RECEIVE_PROGRESS",
                            mapOf(
                                "bytesTransferred" to received,
                                "totalBytes" to totalBytes,
                                "progressPercent" to pct,
                                "fileName" to rawName
                            )
                        )
                    }
                }
                fos.flush()
            }

            if (received < totalBytes) {
                destFile.delete()
                throw Exception("Incomplete file transfer ($received / $totalBytes bytes)")
            }

            // Send 4-byte disk receipt ACK so sender knows 100% of file is safely saved
            try {
                out.writeBytes(MAGIC_ACK)
                out.flush()
            } catch (_: Exception) {}

            return destFile.absolutePath
        } finally {
            try { socket.close() } catch (_: Exception) {}
            activeClientSocket = null
        }
    }

    private fun findLocalAddressInSameSubnet(hostIp: String): InetAddress? {
        val parts = hostIp.split(".")
        if (parts.size != 4) return null
        val prefix = "${parts[0]}.${parts[1]}.${parts[2]}."
        try {
            val interfaces = Collections.list(NetworkInterface.getNetworkInterfaces())
            for (intf in interfaces) {
                if (!intf.isUp || intf.isLoopback) continue
                for (addr in Collections.list(intf.inetAddresses)) {
                    if (addr is Inet4Address && !addr.isLoopbackAddress) {
                        val ip = addr.hostAddress ?: continue
                        if (ip.startsWith(prefix) && ip != hostIp) {
                            return addr
                        }
                    }
                }
            }
        } catch (_: Exception) {}
        return null
    }

    private fun extractGatewayIp(lp: LinkProperties?): String? {
        if (lp == null) return null
        for (route in lp.routes) {
            val gw = route.gateway
            if (gw is Inet4Address && !gw.isLoopbackAddress) {
                val addr = gw.hostAddress
                if (!addr.isNullOrEmpty() && addr != "0.0.0.0") {
                    return addr
                }
            }
        }
        for (la in lp.linkAddresses) {
            val addr = la.address
            if (addr is Inet4Address && !addr.isLoopbackAddress) {
                val p = addr.hostAddress?.split(".")
                if (p != null && p.size == 4) {
                    return "${p[0]}.${p[1]}.${p[2]}.1"
                }
            }
        }
        return null
    }

    private fun unregisterActiveNetworkCallback() {
        val cb = activeNetworkCallback
        if (cb != null) {
            try {
                connectivityManager?.unregisterNetworkCallback(cb)
            } catch (_: Exception) {}
            activeNetworkCallback = null
        }
    }

    // =========================================================================
    // CLEAN TEARDOWN
    // =========================================================================

    fun stop() {
        ioExecutor.execute {
            stopInternal(silent = false)
        }
    }

    private fun stopInternal(silent: Boolean) {
        isHostingActive.set(false)
        isClientActive.set(false)

        try { activeClientSocket?.close() } catch (_: Exception) {}
        activeClientSocket = null

        try { serverSocket?.close() } catch (_: Exception) {}
        serverSocket = null

        unregisterActiveNetworkCallback()

        val res = hotspotReservation
        hotspotReservation = null
        if (res != null) {
            mainHandler.post {
                try { res.close() } catch (_: Exception) {}
            }
        }

        clearExistingP2pGroupSync()

        if (!silent) {
            emitStatus("Disconnected.")
        }
    }

    fun dispose() {
        stopInternal(silent = true)
        unregisterP2pReceiver()
    }
}
