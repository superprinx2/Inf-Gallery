package deckers.thibault.aves.channel.calls

import android.app.Activity
import android.content.Intent
import com.google.android.gms.auth.api.identity.AuthorizationRequest
import com.google.android.gms.auth.api.identity.AuthorizationResult
import com.google.android.gms.auth.api.identity.Identity
import com.google.android.gms.common.ConnectionResult
import com.google.android.gms.common.GoogleApiAvailability
import com.google.android.gms.common.api.ApiException
import com.google.android.gms.common.api.Scope
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Inf Gallery: pide permiso a la cuenta de Google del celular (selector oficial de
 * cuentas de Android) para usar el Selector de Google Fotos. Devuelve un token de acceso.
 */
class GoogleAuthHandler(private val activity: Activity) : MethodChannel.MethodCallHandler {

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "hasPlayServices" -> {
                val code = GoogleApiAvailability.getInstance().isGooglePlayServicesAvailable(activity)
                result.success(code == ConnectionResult.SUCCESS)
            }
            "authorize" -> authorize(call.argument<List<String>>("scopes") ?: emptyList(), result)
            else -> result.notImplemented()
        }
    }

    private fun authorize(scopes: List<String>, result: MethodChannel.Result) {
        if (pending != null) {
            result.error("busy", "Ya hay un inicio de sesión en curso", null)
            return
        }
        val request = AuthorizationRequest.builder()
            .setRequestedScopes(scopes.map { Scope(it) })
            .build()
        Identity.getAuthorizationClient(activity)
            .authorize(request)
            .addOnSuccessListener { auth ->
                if (auth.hasResolution()) {
                    // Android muestra el selector de cuentas / consentimiento de Google.
                    pending = result
                    try {
                        activity.startIntentSenderForResult(auth.pendingIntent!!.intentSender, REQUEST_CODE, null, 0, 0, 0, null)
                    } catch (e: Exception) {
                        pending = null
                        result.error("launch", e.message, null)
                    }
                } else {
                    result.success(tokenMap(auth))
                }
            }
            .addOnFailureListener { e ->
                val code = (e as? ApiException)?.statusCode
                result.error("auth-failed", e.message ?: "Error", code)
            }
    }

    companion object {
        const val CHANNEL = "galeria_infinite/google_auth"
        const val REQUEST_CODE = 7711
        private var pending: MethodChannel.Result? = null

        private fun tokenMap(auth: AuthorizationResult): Map<String, Any?> = mapOf(
            "token" to auth.accessToken,
            "scopes" to auth.grantedScopes,
        )

        /** Llamado desde MainActivity.onActivityResult. */
        fun onActivityResult(activity: Activity, resultCode: Int, data: Intent?) {
            val r = pending ?: return
            pending = null
            if (resultCode != Activity.RESULT_OK) {
                r.error("cancelled", "Cancelaste el inicio de sesión", null)
                return
            }
            try {
                val auth = Identity.getAuthorizationClient(activity).getAuthorizationResultFromIntent(data)
                r.success(tokenMap(auth))
            } catch (e: ApiException) {
                r.error("auth-failed", e.message, e.statusCode)
            }
        }
    }
}
