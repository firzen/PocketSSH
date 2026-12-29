package com.example.pocketssh

import com.google.zxing.BinaryBitmap
import com.google.zxing.RGBLuminanceSource
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.multi.qrcode.QRCodeMultiReader

internal fun decodeAuthenticatorQR(width:Int,height:Int,pixels:IntArray):String {
    val values=QRCodeMultiReader().decodeMultiple(BinaryBitmap(HybridBinarizer(RGBLuminanceSource(width,height,pixels))))
        .map {it.text}.toSet()
    require(values.size==1) {"Select exactly one authenticator QR code"}
    return values.single()
}
