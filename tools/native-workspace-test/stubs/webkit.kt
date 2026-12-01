package androidx.webkit
import android.net.Uri
import android.webkit.WebView
open class JavaScriptReplyProxy { open fun postMessage(message: String) {} }
open class WebMessageCompat(open val data: String?)
object WebViewCompat { interface WebMessageListener { fun onPostMessage(view: WebView, message: WebMessageCompat, sourceOrigin: Uri, isMainFrame: Boolean, replyProxy: JavaScriptReplyProxy) } }
