package com.parktrack.mobile

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.net.wifi.WifiManager
import android.net.Uri
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import android.view.Surface
import androidx.core.view.WindowCompat
import com.google.android.gms.location.LocationCallback
import com.google.android.gms.location.LocationRequest
import com.google.android.gms.location.LocationResult
import com.google.android.gms.location.LocationServices
import com.google.android.gms.location.Priority
import com.yandex.mapkit.MapKitFactory
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import kotlin.math.abs

class MainActivity : FlutterActivity() {
    private var headingSensorManager: SensorManager? = null
    private var headingSensor: Sensor? = null
    private var headingSink: EventChannel.EventSink? = null
    private var lastHeading: Double? = null
    private var lastHeadingEmittedAt = 0L
    private var networkLocationManager: LocationManager? = null
    private var networkLocationListener: LocationListener? = null
    private var gpsLocationListener: LocationListener? = null
    private val fusedLocationClient by lazy {
        LocationServices.getFusedLocationProviderClient(this)
    }
    private var fusedLocationCallback: LocationCallback? = null
    private var diagnosticExport: Pair<ByteArray, MethodChannel.Result>? = null

    private val headingListener = object : SensorEventListener {
        override fun onSensorChanged(event: SensorEvent) {
            val heading = headingFromRotationVector(event.values) ?: return
            val previous = lastHeading
            val now = SystemClock.elapsedRealtime()
            if (
                previous != null &&
                circularDifference(previous, heading) < MIN_HEADING_CHANGE_DEGREES &&
                now - lastHeadingEmittedAt < HEADING_EMIT_INTERVAL_MS
            ) {
                return
            }
            lastHeading = heading
            lastHeadingEmittedAt = now
            headingSink?.success(heading)
        }

        override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        WindowCompat.enableEdgeToEdge(window)
        super.onCreate(savedInstanceState)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.parktrack.mobile/diagnostics",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "environment" -> {
                    val location = getSystemService(LocationManager::class.java)
                    val wifi = applicationContext.getSystemService(WifiManager::class.java)
                    result.success(mapOf(
                        "deviceModel" to Build.MODEL,
                        "osVersion" to Build.VERSION.RELEASE,
                        "apiLevel" to Build.VERSION.SDK_INT,
                        "gitCommit" to getString(R.string.diagnostic_git_commit),
                        "wifiEnabled" to wifi?.isWifiEnabled,
                        "gpsEnabled" to runCatching {
                            location?.isProviderEnabled(LocationManager.GPS_PROVIDER)
                        }.getOrNull(),
                        "networkEnabled" to runCatching {
                            location?.isProviderEnabled(LocationManager.NETWORK_PROVIDER)
                        }.getOrNull(),
                        "precise" to (
                            checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) ==
                                PackageManager.PERMISSION_GRANTED
                            ),
                    ))
                }
                "save" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    if (bytes == null || diagnosticExport != null) {
                        result.error("EXPORT_BUSY", "A file export is already open", null)
                    } else {
                        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "application/zip"
                            putExtra(Intent.EXTRA_TITLE, call.argument<String>("name"))
                        }
                        try {
                            diagnosticExport = bytes to result
                            @Suppress("DEPRECATION")
                            startActivityForResult(intent, DIAGNOSTIC_EXPORT_REQUEST)
                        } catch (_: android.content.ActivityNotFoundException) {
                            diagnosticExport = null
                            result.error("NO_DOCUMENT_PICKER", "The file picker is unavailable", null)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.parktrack.mobile/external_navigation",
        ).setMethodCallHandler { call, result ->
            if (call.method != "open") {
                result.notImplemented()
            } else {
                result.success(openExternalNavigation(call.arguments as? String))
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.parktrack.mobile/mapkit",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "setLocale" -> {
                    val locale = call.argument<String>("locale")
                    if (locale != null) {
                        // Save locale for the next startup
                        val prefs = getSharedPreferences("app_settings", Context.MODE_PRIVATE)
                        prefs.edit().putString("map_locale", locale).apply()

                        // We don't call setLocale here to avoid crashes if already initialized.
                        // The user will be notified that a restart is required.
                        result.success(null)
                    } else {
                        result.error("INVALID_LOCALE", "Locale is null", null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.parktrack.mobile/location",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getNetworkPosition" -> getNetworkPosition(result)
                "isWifiEnabled" -> {
                    val wifi = applicationContext.getSystemService(WifiManager::class.java)
                    result.success(wifi?.isWifiEnabled)
                }
                "getWifiStatus" -> {
                    val wifi = applicationContext.getSystemService(WifiManager::class.java)
                    val connectivity = getSystemService(ConnectivityManager::class.java)
                    val connected = connectivity?.let { manager ->
                        @Suppress("DEPRECATION")
                        manager.allNetworks.any { network ->
                            manager.getNetworkCapabilities(network)
                                ?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true
                        }
                    }
                    result.success(mapOf(
                        "enabled" to wifi?.isWifiEnabled,
                        "connected" to connected,
                        "precise" to (
                            checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) ==
                                PackageManager.PERMISSION_GRANTED
                            ),
                    ))
                }
                "openWifiSettings" -> {
                    val action = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        Settings.Panel.ACTION_WIFI
                    } else {
                        Settings.ACTION_WIFI_SETTINGS
                    }
                    val intent = Intent(action)
                    if (intent.resolveActivity(packageManager) != null) {
                        startActivity(intent)
                    } else {
                        startActivity(Intent(Settings.ACTION_WIFI_SETTINGS))
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.parktrack.mobile/network_location",
        ).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                startNetworkLocationUpdates(events)
            }

            override fun onCancel(arguments: Any?) {
                stopNetworkLocationUpdates()
            }
        })

        EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.parktrack.mobile/gps_location",
        ).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                startGpsLocationUpdates(events)
            }

            override fun onCancel(arguments: Any?) {
                stopGpsLocationUpdates()
            }
        })

        EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.parktrack.mobile/fused_location",
        ).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                startFusedLocationUpdates(events)
            }

            override fun onCancel(arguments: Any?) {
                stopFusedLocationUpdates()
            }
        })

        headingSensorManager = getSystemService(Context.SENSOR_SERVICE) as SensorManager
        headingSensor = headingSensorManager?.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)
            ?: headingSensorManager?.getDefaultSensor(
                Sensor.TYPE_GEOMAGNETIC_ROTATION_VECTOR,
            )
        EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.parktrack.mobile/heading",
        ).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                stopHeadingUpdates()
                headingSink = events
                val sensor = headingSensor
                if (sensor == null) {
                    events.error("HEADING_UNAVAILABLE", "No rotation-vector sensor", null)
                    return
                }
                headingSensorManager?.registerListener(
                    headingListener,
                    sensor,
                    SensorManager.SENSOR_DELAY_GAME,
                )
            }

            override fun onCancel(arguments: Any?) {
                stopHeadingUpdates()
            }
        })
    }

    override fun onDestroy() {
        diagnosticExport?.second?.success(false)
        diagnosticExport = null
        stopNetworkLocationUpdates()
        stopGpsLocationUpdates()
        stopFusedLocationUpdates()
        stopHeadingUpdates()
        super.onDestroy()
    }

    @Deprecated("The Flutter activity receives system picker results here")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != DIAGNOSTIC_EXPORT_REQUEST) return
        val (bytes, result) = diagnosticExport ?: return
        diagnosticExport = null
        val uri = data?.data
        if (resultCode != RESULT_OK || uri == null) {
            result.success(false)
            return
        }
        Thread {
            val saved = runCatching {
                val output = checkNotNull(contentResolver.openOutputStream(uri))
                output.use { it.write(bytes) }
            }.isSuccess
            runOnUiThread {
                if (saved) result.success(true)
                else result.error("SAVE_FAILED", "Could not write the file", null)
            }
        }.start()
    }

    private fun hasLocationPermission(): Boolean =
        checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) ==
            PackageManager.PERMISSION_GRANTED ||
            checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) ==
            PackageManager.PERMISSION_GRANTED

    @Suppress("DEPRECATION")
    private fun openExternalNavigation(value: String?): String {
        val uri = value?.let(Uri::parse) ?: return "unsupported"
        val packageName = when (uri.scheme) {
            "yandexnavi" -> "ru.yandex.yandexnavi"
            "yandexmaps" -> "ru.yandex.maps"
            else -> return "unsupported"
        }
        try {
            packageManager.getPackageInfo(packageName, 0)
        } catch (_: PackageManager.NameNotFoundException) {
            return "missing"
        }
        val intent = Intent(Intent.ACTION_VIEW, uri).setPackage(packageName)
        return try {
            startActivity(intent)
            "opened"
        } catch (_: android.content.ActivityNotFoundException) {
            "unsupported"
        } catch (_: SecurityException) {
            "failed"
        }
    }

    @Suppress("DEPRECATION")
    private fun startNetworkLocationUpdates(events: EventChannel.EventSink) {
        stopNetworkLocationUpdates()
        if (!hasLocationPermission()) {
            locationLog("stream permission=denied")
            events.error("PERMISSION_DENIED", "Location permission is not granted", null)
            return
        }

        val manager = getSystemService(Context.LOCATION_SERVICE) as LocationManager
        val hasNetworkProvider = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            manager.hasProvider(LocationManager.NETWORK_PROVIDER)
        } else {
            manager.allProviders.contains(LocationManager.NETWORK_PROVIDER)
        }
        if (!hasNetworkProvider) {
            locationLog("stream provider=network available=false reason=missing")
            events.error("NETWORK_PROVIDER_UNAVAILABLE", "Network provider is unavailable", null)
            return
        }

        networkLocationManager = manager
        val providerEnabled =
            manager.isProviderEnabled(LocationManager.NETWORK_PROVIDER)
        locationLog("stream provider=network enabled=$providerEnabled")
        events.success(
            mapOf(
                "provider_available" to providerEnabled,
            ),
        )
        val cached = try {
            manager.getLastKnownLocation(LocationManager.NETWORK_PROVIDER)
        } catch (_: SecurityException) {
            null
        }
        if (
            providerEnabled &&
            cached != null &&
            cached.elapsedAgeMs() in 0..NETWORK_CACHE_MAX_AGE_MS
        ) {
            locationLog("stream source=network-cache result=${cached.describeForLog()}")
            events.success(cached.toChannelMap(cached = true))
        }

        val listener = object : LocationListener {
            override fun onLocationChanged(location: Location) {
                locationLog("stream source=network result=${location.describeForLog()}")
                events.success(location.toChannelMap())
            }

            override fun onProviderDisabled(provider: String) {
                locationLog("stream provider=$provider enabled=false")
                events.success(mapOf("provider_available" to false))
            }

            override fun onProviderEnabled(provider: String) {
                locationLog("stream provider=$provider enabled=true")
                events.success(mapOf("provider_available" to true))
            }
        }
        networkLocationListener = listener

        try {
            manager.requestLocationUpdates(
                LocationManager.NETWORK_PROVIDER,
                NETWORK_UPDATE_INTERVAL_MS,
                NETWORK_UPDATE_MIN_DISTANCE_METERS,
                listener,
                Looper.getMainLooper(),
            )
        } catch (_: SecurityException) {
            locationLog("stream error=permission_denied")
            stopNetworkLocationUpdates()
            events.error("PERMISSION_DENIED", "Location permission is not granted", null)
        } catch (_: IllegalArgumentException) {
            locationLog("stream error=network_provider_unavailable")
            stopNetworkLocationUpdates()
            events.error(
                "NETWORK_PROVIDER_UNAVAILABLE",
                "Network provider is unavailable",
                null,
            )
        }
    }

    private fun stopNetworkLocationUpdates() {
        val manager = networkLocationManager
        val listener = networkLocationListener
        if (manager != null && listener != null) {
            try {
                manager.removeUpdates(listener)
            } catch (_: SecurityException) {
                // The permission can be revoked while the stream is active.
            }
        }
        networkLocationListener = null
        networkLocationManager = null
    }

    @Suppress("DEPRECATION")
    private fun startGpsLocationUpdates(events: EventChannel.EventSink) {
        stopGpsLocationUpdates()
        if (!hasLocationPermission()) {
            events.error("PERMISSION_DENIED", "Location permission is unavailable", null)
            return
        }
        val manager = getSystemService(LocationManager::class.java)
        val listener = object : LocationListener {
            override fun onLocationChanged(location: Location) {
                events.success(location.toChannelMap())
            }
        }
        gpsLocationListener = listener
        val providers = buildList {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                add(LocationManager.FUSED_PROVIDER)
            }
            if (checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) ==
                PackageManager.PERMISSION_GRANTED
            ) {
                add(LocationManager.GPS_PROVIDER)
            }
        }
        for (provider in providers) {
            try {
                manager.requestLocationUpdates(
                    provider,
                    NETWORK_UPDATE_INTERVAL_MS,
                    0f,
                    listener,
                    Looper.getMainLooper(),
                )
            } catch (_: SecurityException) {
                locationLog("stream unavailable provider=$provider permission")
            } catch (_: IllegalArgumentException) {
                locationLog("stream unavailable provider=$provider missing")
            }
        }
    }

    private fun startFusedLocationUpdates(events: EventChannel.EventSink) {
        stopFusedLocationUpdates()
        if (!hasLocationPermission()) {
            events.error("PERMISSION_DENIED", "Location permission is not granted", null)
            return
        }

        val request = LocationRequest.Builder(Priority.PRIORITY_HIGH_ACCURACY, 400L)
            .setMinUpdateIntervalMillis(200L)
            .setMaxUpdateAgeMillis(0L)
            .setWaitForAccurateLocation(false)
            .build()
        val callback = object : LocationCallback() {
            override fun onLocationResult(result: LocationResult) {
                if (fusedLocationCallback !== this) return
                for (location in result.locations) {
                    events.success(location.toChannelMap() + mapOf(
                        "provider" to "fused",
                        "accuracy" to if (location.hasAccuracy()) location.accuracy.toDouble() else -1.0,
                    ))
                }
            }
        }
        fusedLocationCallback = callback
        try {
            fusedLocationClient.requestLocationUpdates(request, callback, Looper.getMainLooper())
                .addOnFailureListener { error ->
                    if (fusedLocationCallback === callback) {
                        fusedLocationCallback = null
                        val code = if (error is SecurityException) "PERMISSION_DENIED" else "FUSED_UNAVAILABLE"
                        events.error(code, "Fused Location updates are unavailable", null)
                    }
                }
        } catch (_: SecurityException) {
            fusedLocationCallback = null
            events.error("PERMISSION_DENIED", "Location permission is not granted", null)
        }
    }

    private fun stopFusedLocationUpdates() {
        val callback = fusedLocationCallback ?: return
        fusedLocationCallback = null
        fusedLocationClient.removeLocationUpdates(callback)
    }

    private fun stopGpsLocationUpdates() {
        val listener = gpsLocationListener ?: return
        gpsLocationListener = null
        try {
            getSystemService(LocationManager::class.java).removeUpdates(listener)
        } catch (_: SecurityException) {
            // Permission may have changed since the request was registered.
        }
    }

    private fun stopHeadingUpdates() {
        headingSensorManager?.unregisterListener(headingListener)
        headingSink = null
        lastHeading = null
        lastHeadingEmittedAt = 0L
    }

    @Suppress("DEPRECATION")
    private fun currentDisplayRotation(): Int {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            display?.rotation ?: Surface.ROTATION_0
        } else {
            windowManager.defaultDisplay.rotation
        }
    }

    private fun headingFromRotationVector(rotationVector: FloatArray): Double? {
        val rotationMatrix = FloatArray(9)
        val adjustedMatrix = FloatArray(9)
        val orientation = FloatArray(3)
        SensorManager.getRotationMatrixFromVector(rotationMatrix, rotationVector)
        val axes = when (currentDisplayRotation()) {
            Surface.ROTATION_90 ->
                SensorManager.AXIS_Y to SensorManager.AXIS_MINUS_X
            Surface.ROTATION_180 ->
                SensorManager.AXIS_MINUS_X to SensorManager.AXIS_MINUS_Y
            Surface.ROTATION_270 ->
                SensorManager.AXIS_MINUS_Y to SensorManager.AXIS_X
            else -> SensorManager.AXIS_X to SensorManager.AXIS_Y
        }
        if (!SensorManager.remapCoordinateSystem(
                rotationMatrix,
                axes.first,
                axes.second,
                adjustedMatrix,
            )
        ) {
            return null
        }
        SensorManager.getOrientation(adjustedMatrix, orientation)
        val degrees = Math.toDegrees(orientation[0].toDouble())
        return ((degrees % 360) + 360) % 360
    }

    private fun circularDifference(first: Double, second: Double): Double {
        val difference = abs(first - second) % 360
        return minOf(difference, 360 - difference)
    }

    @Suppress("DEPRECATION")
    private fun getNetworkPosition(result: MethodChannel.Result) {
        if (!hasLocationPermission()) {
            locationLog("oneShot permission=denied")
            result.error("PERMISSION_DENIED", "Location permission is not granted", null)
            return
        }

        val manager = getSystemService(Context.LOCATION_SERVICE) as LocationManager
        if (!manager.isProviderEnabled(LocationManager.NETWORK_PROVIDER)) {
            locationLog("oneShot provider=network enabled=false result=null")
            result.success(null)
            return
        }

        val cached = try {
            manager.getLastKnownLocation(LocationManager.NETWORK_PROVIDER)
        } catch (_: SecurityException) {
            null
        }
        if (
            cached != null &&
            cached.elapsedAgeMs() in 0..NETWORK_CACHE_MAX_AGE_MS
        ) {
            locationLog("oneShot source=network-cache result=${cached.describeForLog()}")
            result.success(cached.toChannelMap(cached = true))
            return
        }

        val handler = Handler(Looper.getMainLooper())
        var completed = false
        lateinit var listener: LocationListener
        lateinit var timeout: Runnable

        fun complete(location: Location?) {
            if (completed) return
            completed = true
            handler.removeCallbacks(timeout)
            manager.removeUpdates(listener)
            locationLog("oneShot source=network result=${location?.describeForLog() ?: "null"}")
            result.success(location?.toChannelMap())
        }

        listener = object : LocationListener {
            override fun onLocationChanged(location: Location) {
                complete(location)
            }

            override fun onProviderDisabled(provider: String) {
                complete(null)
            }
        }
        timeout = Runnable { complete(null) }

        try {
            handler.postDelayed(timeout, NETWORK_REQUEST_TIMEOUT_MS)
            manager.requestSingleUpdate(
                LocationManager.NETWORK_PROVIDER,
                listener,
                Looper.getMainLooper(),
            )
        } catch (_: SecurityException) {
            locationLog("oneShot error=permission_denied")
            complete(null)
        } catch (_: IllegalArgumentException) {
            locationLog("oneShot error=network_provider_unavailable")
            complete(null)
        }
    }

    private fun locationLog(message: String) {
        if ((applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE) != 0) {
            Log.d("ParkTrackLocation", "[ParkTrackLocation] $message")
        }
    }

    private fun Location.describeForLog(): String {
        val mocked = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            isMock
        } else {
            isFromMockProvider
        }
        val ageMs = System.currentTimeMillis() - time
        return "accuracy=${"%.1f".format(accuracy)} ageMs=$ageMs " +
            "mocked=$mocked provider=$provider"
    }

    private fun Location.elapsedAgeMs(): Long =
        (SystemClock.elapsedRealtimeNanos() - elapsedRealtimeNanos) / 1_000_000L

    private fun Location.toChannelMap(cached: Boolean = false): Map<String, Any?> {
        val verticalAccuracy = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            verticalAccuracyMeters.toDouble()
        } else {
            0.0
        }
        val bearingAccuracy = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            bearingAccuracyDegrees.toDouble()
        } else {
            0.0
        }
        val speedAccuracy = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            speedAccuracyMetersPerSecond.toDouble()
        } else {
            0.0
        }
        val mocked = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            isMock
        } else {
            isFromMockProvider
        }

        return mapOf(
            "provider_available" to true,
            "provider" to provider,
            "latitude" to latitude,
            "longitude" to longitude,
            "timestamp" to time,
            "elapsed_realtime_ns" to elapsedRealtimeNanos,
            "received_elapsed_realtime_ns" to SystemClock.elapsedRealtimeNanos(),
            "received_wall_time_ms" to System.currentTimeMillis(),
            "cached" to cached,
            "accuracy" to accuracy.toDouble(),
            "altitude" to altitude,
            "altitude_accuracy" to verticalAccuracy,
            "heading" to if (hasBearing()) bearing.toDouble() else -1.0,
            "heading_accuracy" to bearingAccuracy,
            "speed" to if (hasSpeed()) speed.toDouble() else -1.0,
            "speed_accuracy" to speedAccuracy,
            "is_mocked" to mocked,
        )
    }

    companion object {
        private const val DIAGNOSTIC_EXPORT_REQUEST = 12484
        private const val NETWORK_CACHE_MAX_AGE_MS = 30_000L
        private const val NETWORK_REQUEST_TIMEOUT_MS = 3_500L
        private const val NETWORK_UPDATE_INTERVAL_MS = 400L
        private const val NETWORK_UPDATE_MIN_DISTANCE_METERS = 0F
        private const val HEADING_EMIT_INTERVAL_MS = 16L
        private const val MIN_HEADING_CHANGE_DEGREES = 0.25
    }
}
