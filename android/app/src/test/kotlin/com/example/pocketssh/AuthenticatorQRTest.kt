package com.example.pocketssh

import com.google.zxing.BarcodeFormat
import com.google.zxing.qrcode.QRCodeWriter
import org.junit.Assert.*
import org.junit.Test

class AuthenticatorQRTest {
    @Test fun cameraPermissionDependenciesAreAvailableAtRuntime() {
        // ZXing's published runtime dependencies omit AndroidX Core.
        for(name in listOf("androidx.core.content.ContextCompat","androidx.core.app.ActivityCompat")) {
            assertNotNull(Class.forName(name,false,javaClass.classLoader))
        }
    }

    @Test fun qrImageRoundTripAndUnreadableImage() {
        val uri="otpauth://totp/Example:alice?secret="+(1..32).map {"ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".random()}.joinToString("")
        val matrix=QRCodeWriter().encode(uri,BarcodeFormat.QR_CODE,512,512)
        val pixels=IntArray(512*512) {i->if(matrix[i%512,i/512]) 0xff000000.toInt() else 0xffffffff.toInt()}
        assertEquals(uri,decodeAuthenticatorQR(512,512,pixels))
        val other=QRCodeWriter().encode(uri+"&issuer=Other",BarcodeFormat.QR_CODE,512,512)
        val multiple=IntArray(1024*512) {i->
            val x=i%1024;val y=i/1024
            if(if(x<512) matrix[x,y] else other[x-512,y]) 0xff000000.toInt() else 0xffffffff.toInt()
        }
        assertThrows(IllegalArgumentException::class.java) {decodeAuthenticatorQR(1024,512,multiple)}
        assertThrows(Exception::class.java) {decodeAuthenticatorQR(100,100,IntArray(10000) {0xffffffff.toInt()})}
    }
}
