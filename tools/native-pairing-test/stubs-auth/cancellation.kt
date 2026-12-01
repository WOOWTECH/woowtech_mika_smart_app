package android.os

class CancellationSignal {
    var isCanceled = false
        private set
    fun cancel() { isCanceled = true }
}
