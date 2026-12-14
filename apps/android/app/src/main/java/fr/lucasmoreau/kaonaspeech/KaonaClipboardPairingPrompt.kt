package fr.lucasmoreau.kaonaspeech

import android.content.Context
import java.security.MessageDigest

/**
 * Un nouvel appairage Kaona Clipboard ne remplace jamais l'ancien sans
 * le dire. Le texte de confirmation nomme les deux clés par leur empreinte courte : les 8 premiers
 * caractères hexadécimaux du SHA-256 de la clé, « ABCD-1234 ». L'ordinateur affiche la même
 * (apps/desktop/electron/clipboard-hub.cjs, syncKeyFingerprint), jamais la clé elle-même.
 *
 * Fichier séparé de KaonaClipboard.kt pour garder petit le diff de ce dernier.
 */
object KaonaClipboardPairingPrompt {

    fun fingerprint(key: String): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(key.toByteArray(Charsets.UTF_8))
        val hex = digest.take(4).joinToString("") { "%02X".format(it.toInt() and 0xff) }
        return hex.substring(0, 4) + "-" + hex.substring(4, 8)
    }

    /** Texte à afficher avant d'enregistrer [newKey] ; l'appairage actuel est lu sur l'appareil. */
    fun message(context: Context, newKey: String): String =
        message(KaonaI18n.resolveLocale(context), KaonaClipboard.loadSyncKey(context), newKey, KaonaClipboard.t(context, "pair_confirm"))

    /** Version pure, testable sans Android. */
    fun message(lang: String, oldKey: String?, newKey: String, pairConfirm: String): String {
        val table = STRINGS[lang] ?: STRINGS.getValue("en")
        val newFp = fingerprint(newKey)
        return if (oldKey != null && oldKey != newKey) {
            table.getValue("replace").replace("{old}", fingerprint(oldKey)).replace("{new}", newFp)
        } else {
            pairConfirm + "\n\n" + table.getValue("key").replace("{new}", newFp)
        }
    }

    private val STRINGS: Map<String, Map<String, String>> = mapOf(
        "en" to mapOf(
            "replace" to "Already paired with key {old}. Replace it with key {new}? The computer that showed the old key will no longer receive what you share.",
            "key" to "Key {new} (check that the computer shows the same fingerprint)."
        ),
        "fr" to mapOf(
            "replace" to "Déjà appairé avec la clé {old}. La remplacer par la clé {new} ? L'ordinateur de l'ancienne clé ne recevra plus ce que tu partages.",
            "key" to "Clé {new} (vérifie que l'ordinateur affiche la même empreinte)."
        ),
        "es" to mapOf(
            "replace" to "Ya vinculado con la clave {old}. ¿Sustituirla por la clave {new}? El ordenador de la clave anterior dejará de recibir lo que compartas.",
            "key" to "Clave {new} (comprueba que el ordenador muestre la misma huella)."
        ),
        "de" to mapOf(
            "replace" to "Bereits mit Schlüssel {old} gekoppelt. Durch Schlüssel {new} ersetzen? Der Computer mit dem alten Schlüssel erhält dann nicht mehr, was du teilst.",
            "key" to "Schlüssel {new} (prüfe, ob der Computer denselben Fingerabdruck zeigt)."
        ),
        "it" to mapOf(
            "replace" to "Già associato alla chiave {old}. Sostituirla con la chiave {new}? Il computer della vecchia chiave non riceverà più ciò che condividi.",
            "key" to "Chiave {new} (verifica che il computer mostri la stessa impronta)."
        ),
        "pt" to mapOf(
            "replace" to "Já emparelhado com a chave {old}. Substituí-la pela chave {new}? O computador da chave antiga deixará de receber o que partilhas.",
            "key" to "Chave {new} (confirma que o computador mostra a mesma impressão digital)."
        ),
        "nl" to mapOf(
            "replace" to "Al gekoppeld met sleutel {old}. Vervangen door sleutel {new}? De computer van de oude sleutel ontvangt dan niet meer wat je deelt.",
            "key" to "Sleutel {new} (controleer of de computer dezelfde vingerafdruk toont)."
        ),
        "pl" to mapOf(
            "replace" to "Już sparowano z kluczem {old}. Zastąpić go kluczem {new}? Komputer ze starym kluczem nie będzie już otrzymywał tego, co udostępniasz.",
            "key" to "Klucz {new} (sprawdź, czy komputer pokazuje ten sam odcisk)."
        ),
        "tr" to mapOf(
            "replace" to "Zaten {old} anahtarıyla eşlendi. {new} anahtarıyla değiştirilsin mi? Eski anahtarın bilgisayarı paylaştıklarını artık almaz.",
            "key" to "Anahtar {new} (bilgisayarın aynı parmak izini gösterdiğini kontrol et)."
        ),
        "ru" to mapOf(
            "replace" to "Уже связано с ключом {old}. Заменить его ключом {new}? Компьютер со старым ключом больше не будет получать то, чем вы делитесь.",
            "key" to "Ключ {new} (проверьте, что компьютер показывает тот же отпечаток)."
        ),
        "ar" to mapOf(
            "replace" to "مقترن بالفعل بالمفتاح {old}. هل تريد استبداله بالمفتاح {new}؟ لن يتلقى الحاسوب صاحب المفتاح القديم ما تشاركه بعد الآن.",
            "key" to "المفتاح {new} (تحقّق من أن الحاسوب يعرض البصمة نفسها)."
        ),
        "sv" to mapOf(
            "replace" to "Redan parkopplad med nyckeln {old}. Ersätta den med nyckeln {new}? Datorn med den gamla nyckeln får inte längre det du delar.",
            "key" to "Nyckel {new} (kontrollera att datorn visar samma fingeravtryck)."
        ),
        "ja" to mapOf(
            "replace" to "すでにキー {old} とペアリングされています。キー {new} に置き換えますか？古いキーのコンピューターは、共有したものを受け取らなくなります。",
            "key" to "キー {new}（コンピューターに同じフィンガープリントが表示されているか確認してください）"
        ),
        "ko" to mapOf(
            "replace" to "이미 키 {old}(으)로 페어링되어 있습니다. 키 {new}(으)로 바꿀까요? 이전 키의 컴퓨터는 더 이상 공유한 항목을 받지 않습니다.",
            "key" to "키 {new} (컴퓨터에 같은 지문이 표시되는지 확인하세요)."
        ),
        "zh" to mapOf(
            "replace" to "已与密钥 {old} 配对。要替换为密钥 {new} 吗？旧密钥对应的电脑将不再收到你分享的内容。",
            "key" to "密钥 {new}（请确认电脑显示的指纹相同）。"
        )
    )
}
