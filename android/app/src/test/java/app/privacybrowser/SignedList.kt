package app.privacybrowser

import app.privacybrowser.blocking.ListKeys
import java.security.KeyPairGenerator
import java.security.Signature
import java.security.spec.ECGenParameterSpec
import java.util.Base64

/** Signs manifests for the tests, the way the lists are published. */
class SignedList {
    private val pair = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair()
    val publicKey: String = Base64.getEncoder().encodeToString(pair.public.encoded)
    val keys = ListKeys(listOf(publicKey))

    fun sign(json: String): String {
        val signature = Signature.getInstance("SHA256withECDSA").run {
            initSign(pair.private)
            update(json.toByteArray())
            sign()
        }
        return Base64.getEncoder().encodeToString(signature) + "\n" + json
    }
}
