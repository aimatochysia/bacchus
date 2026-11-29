// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

package app.bacchus.browser

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.mozilla.geckoview.GeckoResult
import org.mozilla.geckoview.GeckoSession
import org.mozilla.geckoview.TranslationsController.RuntimeTranslation
import org.mozilla.geckoview.TranslationsController.SessionTranslation
import org.mozilla.geckoview.TranslationsController.TranslationsException

/**
 * On-device translation: Firefox's translator (Bergamot) inside GeckoView.
 * Pages are translated on the phone; only the language models are
 * downloaded, once per language, from Mozilla's servers.
 *
 * Runtime-wide calls (languages, models, per-language settings) live here;
 * per-tab ones (translate, show original, never this site) in
 * BrowserChannel.
 */
object Translation {
    /** Gecko's language setting names, as Flutter uses them. */
    fun settingName(v: String?): String = when (v) {
        RuntimeTranslation.ALWAYS -> "always"
        RuntimeTranslation.NEVER -> "never"
        else -> "offer"
    }

    private fun settingValue(name: String?): String = when (name) {
        "always" -> RuntimeTranslation.ALWAYS
        "never" -> RuntimeTranslation.NEVER
        else -> RuntimeTranslation.OFFER
    }

    fun errorText(e: Throwable?): String {
        val t = e as? TranslationsException ?: (e?.cause as? TranslationsException)
        if (t != null) {
            return when (t.code) {
                TranslationsException.ERROR_ENGINE_NOT_SUPPORTED -> "engine_not_supported"
                TranslationsException.ERROR_COULD_NOT_TRANSLATE -> "could_not_translate"
                TranslationsException.ERROR_COULD_NOT_RESTORE -> "could_not_restore"
                TranslationsException.ERROR_COULD_NOT_LOAD_LANGUAGES -> "could_not_load_languages"
                TranslationsException.ERROR_LANGUAGE_NOT_SUPPORTED -> "language_not_supported"
                TranslationsException.ERROR_MODEL_COULD_NOT_RETRIEVE -> "model_could_not_retrieve"
                TranslationsException.ERROR_MODEL_COULD_NOT_DELETE -> "model_could_not_delete"
                TranslationsException.ERROR_MODEL_COULD_NOT_DOWNLOAD -> "model_could_not_download"
                TranslationsException.ERROR_MODEL_LANGUAGE_REQUIRED -> "model_language_required"
                TranslationsException.ERROR_MODEL_DOWNLOAD_REQUIRED -> "model_download_required"
                TranslationsException.ERROR_ENGINE_DEACTIVATED -> "engine_deactivated"
                else -> "unknown (${t.code})"
            }
        }
        return e?.message ?: "unknown"
    }

    /** What a tab's translation state looks like to Flutter. */
    fun state(s: SessionTranslation.TranslationState?): Map<String, Any?> {
        val pair = s?.requestedTranslationPair
        val langs = s?.detectedLanguages
        return mapOf(
            "from" to pair?.fromLanguage,
            "to" to pair?.toLanguage,
            "error" to s?.error,
            "engineReady" to (s?.isEngineReady == true),
            "visible" to (s?.hasVisibleChange == true),
            "docLang" to langs?.docLangTag,
            "userLang" to langs?.userLangTag,
            "supported" to (langs?.isDocLangTagSupported == true),
        )
    }

    private fun <T> GeckoResult<T>.reply(result: MethodChannel.Result, map: (T?) -> Any?) {
        accept({ v ->
            try {
                result.success(map(v))
            } catch (e: Exception) {
                result.error("translate", e.message, null)
            }
        }, { e -> result.error("translate", errorText(e), null) })
    }

    /** Per-tab calls; false when the tab has no translation support. */
    fun session(session: GeckoSession, call: MethodCall, result: MethodChannel.Result) {
        val t = session.sessionTranslation ?: return result.error("translate", "engine_not_supported", null)
        when (call.method) {
            "translatePage" -> {
                val from = call.argument<String>("from") ?: return result.error("translate", "no from", null)
                val to = call.argument<String>("to") ?: return result.error("translate", "no to", null)
                val options = SessionTranslation.TranslationOptions.Builder().downloadModel(true).build()
                t.translate(from, to, options).reply(result) { true }
            }
            "translateRestore" -> t.restoreOriginalPage().reply(result) { true }
            "translateNeverSite" -> t.neverTranslateSiteSetting.reply(result) { it == true }
            "translateSetNeverSite" ->
                t.setNeverTranslateSiteSetting(call.argument<Boolean>("never") == true).reply(result) { true }
            else -> result.notImplemented()
        }
    }

    /** Runtime-wide calls. */
    fun runtime(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            // Engine support, the user's languages and the languages there are.
            "translateInfo" -> RuntimeTranslation.isTranslationsEngineSupported().accept({ ok ->
                if (ok != true) {
                    result.success(mapOf("supported" to false))
                    return@accept
                }
                RuntimeTranslation.preferredLanguages().accept({ preferred ->
                    RuntimeTranslation.listSupportedLanguages().accept({ langs ->
                        fun list(l: List<org.mozilla.geckoview.TranslationsController.Language>?) =
                            (l ?: emptyList()).map { mapOf("code" to it.code, "name" to (it.localizedDisplayName ?: it.code)) }
                        result.success(
                            mapOf(
                                "supported" to true,
                                "preferred" to (preferred ?: emptyList()),
                                "from" to list(langs?.fromLanguages),
                                "to" to list(langs?.toLanguages),
                            ),
                        )
                    }, { e -> result.success(mapOf("supported" to true, "preferred" to (preferred ?: emptyList<String>()), "error" to errorText(e))) })
                }, { e -> result.success(mapOf("supported" to true, "error" to errorText(e))) })
            }, { e -> result.success(mapOf("supported" to false, "error" to errorText(e))) })
            "translateModels" -> RuntimeTranslation.listModelDownloadStates().reply(result) { models ->
                (models ?: emptyList()).map {
                    mapOf(
                        "code" to it.language?.code,
                        "name" to (it.language?.localizedDisplayName ?: it.language?.code),
                        "downloaded" to it.isDownloaded,
                        "size" to it.size,
                    )
                }
            }
            // op: "download" or "delete"; language null with level "all".
            "translateModel" -> {
                val lang = call.argument<String>("language")
                val all = call.argument<String>("level") == "all"
                val b = RuntimeTranslation.ModelManagementOptions.Builder()
                    .operation(if (call.argument<String>("op") == "download") RuntimeTranslation.DOWNLOAD else RuntimeTranslation.DELETE)
                    .operationLevel(if (all) RuntimeTranslation.ALL else RuntimeTranslation.LANGUAGE)
                if (!all) b.languageToManage(lang ?: return result.error("translate", "no language", null))
                RuntimeTranslation.manageLanguageModel(b.build()).reply(result) { true }
            }
            "translateDownloadSize" -> {
                val from = call.argument<String>("from") ?: return result.error("translate", "no from", null)
                val to = call.argument<String>("to") ?: return result.error("translate", "no to", null)
                RuntimeTranslation.checkPairDownloadSize(from, to).reply(result) { it ?: 0L }
            }
            "translateLanguageSettings" -> RuntimeTranslation.getLanguageSettings().reply(result) { m ->
                (m ?: emptyMap()).mapValues { settingName(it.value) }
            }
            "translateSetLanguage" -> {
                val code = call.argument<String>("language") ?: return result.error("translate", "no language", null)
                RuntimeTranslation.setLanguageSettings(code, settingValue(call.argument<String>("setting"))).reply(result) { true }
            }
            "translateNeverSites" -> RuntimeTranslation.getNeverTranslateSiteList().reply(result) { it ?: emptyList<String>() }
            "translateSetNeverSiteFor" -> {
                val origin = call.argument<String>("origin") ?: return result.error("translate", "no origin", null)
                RuntimeTranslation.setNeverTranslateSpecifiedSite(call.argument<Boolean>("never") == true, origin).reply(result) { true }
            }
            else -> result.notImplemented()
        }
    }

    val RUNTIME_METHODS = setOf(
        "translateInfo", "translateModels", "translateModel", "translateDownloadSize",
        "translateLanguageSettings", "translateSetLanguage", "translateNeverSites", "translateSetNeverSiteFor",
    )
    val SESSION_METHODS = setOf("translatePage", "translateRestore", "translateNeverSite", "translateSetNeverSite")
}
