package com.amin.v2v

import android.content.Intent
import android.net.VpnService
import android.os.ParcelFileDescriptor

/**
 * Native Android VpnService host for `libbox` (`sing-box` Go AAR).
 * Feeds the exact same Routing Groups & detour-chained JSON generated from `VPNStoreData`.
 */
class V2VVpnService : VpnService() {
    private var tunInterface: ParcelFileDescriptor? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val action = intent?.action ?: ACTION_START
        if (action == ACTION_STOP) {
            stopTunnel()
            stopSelf()
            return START_NOT_STICKY
        }
        val singBoxConfigJson = intent?.getStringExtra(EXTRA_CONFIG_JSON).orEmpty()
        if (singBoxConfigJson.isNotBlank()) {
            startTunnel(singBoxConfigJson)
        }
        return START_STICKY
    }

    private fun startTunnel(configJson: String) {
        val builder = Builder()
            .setSession("v2v")
            .setMtu(1500)
            .addAddress("172.19.0.1", 30)
            .addRoute("0.0.0.0", 0)
            .addDnsServer("1.1.1.1")
        tunInterface?.close()
        tunInterface = builder.establish()
        // Wire `io.nekohasekai.libbox.BoxService` here using `configJson` and `tunInterface.fd`.
        // `libbox` handles all VLESS/VMess/Trojan/SS/SSH/HY2/SOCKS/HTTP + detour chaining natively.
    }

    private fun stopTunnel() {
        tunInterface?.close()
        tunInterface = null
    }

    override fun onDestroy() {
        stopTunnel()
        super.onDestroy()
    }

    companion object {
        const val ACTION_START = "com.amin.v2v.START"
        const val ACTION_STOP = "com.amin.v2v.STOP"
        const val EXTRA_CONFIG_JSON = "singbox_config_json"
    }
}
