package moe.kirakara.app

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.pm.PackageManager
import android.location.LocationManager
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import androidx.annotation.RequiresApi
import java.net.Inet4Address

/** Match the address used by the ordering QR, even when cellular or a VPN is the default. */
internal class LanNetwork(
    private val app: Context,
    private val handler: Handler,
    private val controller: () -> Activity?,
    changed: () -> Unit,
) {
    private val connectivity = app.getSystemService(ConnectivityManager::class.java)
    private val preferences = app.getSharedPreferences("lan", Context.MODE_PRIVATE)
    private val request = NetworkRequest.Builder()
        .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
        .addTransportType(NetworkCapabilities.TRANSPORT_ETHERNET).build()
    private val refresh = Runnable { changed() }
    private var listener: Listener? = null
    private var foreground = false
    private var includeName = false
    private var lastWifi: Pair<Network, String>? = null
    private var pendingRequest = false

    companion object {
        const val WIFI_NAME_REQUEST = 0x4b52
    }

    private fun hasPermission() = app.checkSelfPermission(
        Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED

    fun shouldRequest() = !hasPermission() && !preferences.getBoolean("askedForSsid", false) &&
        app.packageManager.hasSystemFeature(PackageManager.FEATURE_WIFI)

    fun requestPermission() {
        if (!shouldRequest()) return
        val activity = controller()
        if (activity == null || !activity.hasWindowFocus()) {
            pendingRequest = true
            return
        }
        // On Android 12+ the precise and approximate options must be requested together.
        activity.requestPermissions(
            arrayOf(Manifest.permission.ACCESS_COARSE_LOCATION, Manifest.permission.ACCESS_FINE_LOCATION),
            WIFI_NAME_REQUEST,
        )
        preferences.edit().putBoolean("askedForSsid", true).apply()
    }

    fun setForeground(active: Boolean) {
        foreground = active
        refreshAccess()
    }

    fun onFocus() {
        // A permission dialog or the system location switch can change access without a new IP.
        refreshAccess()
        if (pendingRequest) {
            pendingRequest = false
            requestPermission()
        }
    }

    private fun canReadName() = hasPermission() &&
        app.getSystemService(LocationManager::class.java).isLocationEnabled

    fun refreshAccess() {
        val allowed = canReadName()
        if (!allowed && lastWifi != null) {
            lastWifi = null
            notifyChange()
        }
        // In the background request ordinary connectivity events only. Android
        // redacts WifiInfo there even when precise foreground access is granted.
        val withName = foreground && allowed
        if (listener != null && withName == includeName) return
        close()
        includeName = withName
        val next = if (Build.VERSION.SDK_INT >= 31 && withName)
            Listener(ConnectivityManager.NetworkCallback.FLAG_INCLUDE_LOCATION_INFO)
        else Listener()
        try {
            connectivity.registerNetworkCallback(request, next, handler)
            listener = next
        } catch (_: SecurityException) {
            // Keep address detection and ordering available even on restricted devices.
        }
        notifyChange()
    }

    private fun notifyChange() {
        handler.removeCallbacks(refresh)
        handler.postDelayed(refresh, 300)
    }

    private class Link {
        var addresses: List<String> = emptyList()
        var wifi = false
        var ssid: String? = null
    }

    private inner class Listener : ConnectivityManager.NetworkCallback {
        constructor() : super()
        @RequiresApi(31) constructor(flags: Int) : super(flags)

        val links = mutableMapOf<Network, Link>()

        override fun onLost(network: Network) {
            if (listener !== this) return
            if (lastWifi?.first == network) lastWifi = null
            if (links.remove(network) != null) notifyChange()
        }

        override fun onLinkPropertiesChanged(network: Network, props: LinkProperties) {
            if (listener !== this) return
            val link = links.getOrPut(network) { Link() }
            link.addresses = props.linkAddresses.mapNotNull { (it.address as? Inet4Address)?.hostAddress }
            notifyChange()
        }

        override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
            if (listener !== this) return
            val link = links.getOrPut(network) { Link() }
            val wifi = caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)
            val ssid = if (wifi && includeName && Build.VERSION.SDK_INT >= 31)
                (caps.transportInfo as? WifiInfo)?.ssid else null
            if (link.wifi == wifi && link.ssid == ssid) return
            link.wifi = wifi
            link.ssid = ssid
            notifyChange()
        }
    }

    @Suppress("DEPRECATION")
    fun read(address: String?): Map<String, Any?>? {
        val (network, link) = listener?.links?.entries?.firstOrNull { address in it.value.addresses }
            ?: return null
        // Reuse a foreground SSID only for the same live Android Network, never
        // for an IP address which a different access point could also assign.
        val ssid = when {
            !link.wifi || !canReadName() -> null
            !includeName -> lastWifi?.takeIf { it.first == network }?.second
            Build.VERSION.SDK_INT >= 31 -> link.ssid
            else -> try {
                app.getSystemService(WifiManager::class.java)
                    .connectionInfo?.ssid
            } catch (_: SecurityException) { null }
        }
        val name = ssid?.removeSurrounding("\"")
            ?.takeUnless { it.isBlank() || it == WifiManager.UNKNOWN_SSID }
        lastWifi = name?.let { network to it }
        return mapOf("wifi" to link.wifi, "name" to name)
    }

    fun close() {
        handler.removeCallbacks(refresh)
        listener?.let { connectivity.unregisterNetworkCallback(it) }
        listener = null
    }
}
