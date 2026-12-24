package com.gindausd.max.data

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** The profile and record type are authenticated. A missing key never resets an existing record. */
internal object PrivateStore {
    @Synchronized private fun key(owner: String, create: Boolean): SecretKey {
        val alias = "com.gindausd.max.v1." + owner
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(alias, null) as? SecretKey)?.let { return it }
        check(create) { "Unlock this profile to access saved data." }
        val spec = KeyGenParameterSpec.Builder(alias,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256).build()
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
            init(spec)
            generateKey()
        }
    }

    fun seal(owner: String, kind: String, value: String): String {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key(owner, true))
        cipher.updateAAD("max.v1/$owner/$kind".toByteArray())
        check(cipher.iv.size == 12)
        return Base64.encodeToString(cipher.iv + cipher.doFinal(value.toByteArray()), Base64.NO_WRAP)
    }

    fun open(owner: String, kind: String, value: String): String {
        val bytes = Base64.decode(value, Base64.NO_WRAP)
        check(bytes.size >= 28)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(owner, false), GCMParameterSpec(128, bytes, 0, 12))
        cipher.updateAAD("max.v1/$owner/$kind".toByteArray())
        return cipher.doFinal(bytes, 12, bytes.size - 12).decodeToString()
    }
}
