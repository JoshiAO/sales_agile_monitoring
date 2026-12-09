package com.agile.app.jao

import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var storageHandler: PdfStorageChannelHandler? = null
    private var permissionsHandler: DevicePermissionsChannelHandler? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        storageHandler = PdfStorageChannelHandler(this).also { it.register(flutterEngine) }
        permissionsHandler = DevicePermissionsChannelHandler(this).also { it.register(flutterEngine) }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        storageHandler?.dispose()
        storageHandler = null
        permissionsHandler?.dispose()
        permissionsHandler = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (storageHandler?.handleActivityResult(requestCode, resultCode, data) == true) {
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }
}
