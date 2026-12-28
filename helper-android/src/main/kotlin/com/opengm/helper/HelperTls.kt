package com.opengm.helper

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import org.json.JSONObject
import java.math.BigInteger
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.spec.ECGenParameterSpec
import java.util.Date
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLServerSocket
import javax.security.auth.x500.X500Principal

/** Only the signed certificate description is public. Pairing codes stay off the discovery socket. */
class HelperTls private constructor(private val context: SSLContext, private val pin: String) {
    fun listener(): SSLServerSocket = (context.serverSocketFactory.createServerSocket() as SSLServerSocket).apply {
        useClientMode = false
        enabledProtocols = supportedProtocols.filter { it == "TLSv1.3" || it == "TLSv1.2" }.toTypedArray()
    }

    fun descriptor(token: String, port: Int): JSONObject {
        require(token.isNotBlank())
        val mac = Mac.getInstance("HmacSHA256").apply { init(SecretKeySpec(token.toByteArray(), "HmacSHA256")) }
        val proof = mac.doFinal("opengm-helper-v1:$pin:$port".toByteArray()).hex()
        return JSONObject().put("version", 1).put("port", port).put("pin", pin).put("proof", proof)
    }

    companion object {
        private const val ALIAS = "opengm-helper-lan-v1"

        private fun ByteArray.hex(): String = joinToString("") { "%02x".format(it.toInt() and 255) }

        @Synchronized
        fun load(): HelperTls {
            val keys = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            if (!keys.containsAlias(ALIAS)) {
                val spec = KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_SIGN or KeyProperties.PURPOSE_VERIFY)
                    .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
                    .setDigests(KeyProperties.DIGEST_NONE, KeyProperties.DIGEST_SHA256, KeyProperties.DIGEST_SHA384, KeyProperties.DIGEST_SHA512)
                    .setCertificateSubject(X500Principal("CN=Open GM Helper"))
                    .setCertificateSerialNumber(BigInteger(128, SecureRandom()).setBit(0))
                    .setCertificateNotBefore(Date(System.currentTimeMillis() - 86_400_000L))
                    .setCertificateNotAfter(Date(System.currentTimeMillis() + 3650L * 86_400_000))
                    .build()
                KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, "AndroidKeyStore").apply {
                    initialize(spec)
                    generateKeyPair()
                }
            }
            val cert = requireNotNull(keys.getCertificate(ALIAS))
            val managers = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm()).apply { init(keys, null) }
            val context = SSLContext.getInstance("TLS").apply { init(managers.keyManagers, null, null) }
            return HelperTls(context, MessageDigest.getInstance("SHA-256").digest(cert.encoded).hex())
        }
    }
}
