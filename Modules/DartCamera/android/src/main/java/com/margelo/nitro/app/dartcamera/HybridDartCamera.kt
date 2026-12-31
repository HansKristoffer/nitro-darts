package com.margelo.nitro.app.dartcamera

import com.margelo.nitro.core.Promise

class HybridDartCamera : HybridDartCameraSpec() {
  companion object : HybridDartCameraSpec.Companion {
    override fun requestPermission(): Promise<Boolean> = Promise.resolved(false)

    override fun getPermissionStatus(): String = "unsupported"

    override fun listCameras(): Array<CameraDeviceInfo> = emptyArray()

    override fun setKeepAwake(enabled: Boolean) {}
  }
}
