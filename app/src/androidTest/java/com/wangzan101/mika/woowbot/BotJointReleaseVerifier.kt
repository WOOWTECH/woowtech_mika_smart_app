package com.wangzan101.mika.woowbot

import java.security.MessageDigest
import java.util.Base64

/** Offline test candidate. It grants no capability, persists no floor and is not a session proof. */
internal object BotJointReleaseVerifier {
    private const val MAX_SAFE = 9007199254740991L
    private const val POLICY = "woow.native-workspace.core.v1.2"
    private const val SCHEMA = "20261201-signed-profile-schema-3"
    private val keyId = Regex("[A-Za-z0-9][A-Za-z0-9._-]{0,63}")
    private val hash = Regex("[a-f0-9]{64}")
    private val path = Regex("[A-Za-z0-9._/-]{1,240}")
    private val sources = listOf("bootstrap.mjs", "file-fetch.mjs", "renderer-client.mjs")

    data class Binding(val active: Boolean, val selected: Boolean, val sessionId: String, val generation: Long,
        val revision: Long, val expiresAtMs: Long, val kind: String, val via: String, val scopes: List<String>,
        val origin: String, val environmentId: String)
    data class Input(val joint: ByteArray, val envelope: ByteArray, val manifest: ByteArray, val profile: ByteArray,
        val sources: Map<String, ByteArray>, val bootstrap: ByteArray?, val readAsset: (String) -> ByteArray,
        val keys: Map<String, ByteArray>, val bundle: String, val mode: String, val binding: () -> Binding,
        val floor: () -> Long, val clock: () -> Long)
    class Result internal constructor(private val joint: ByteArray, private val manifest: ByteArray,
        private val files: Map<String, ByteArray>, private val sources: Map<String, ByteArray>, private val bootstrap: ByteArray?) {
        val fullWorkspace = false
        val operations: List<String> = emptyList()
        val productEnabled = false
        val runtimeAttestation = false
        val reusableSessionAuthorization = false
        fun jointEnvelope(): ByteArray = joint.copyOf()
        fun manifest(): ByteArray = manifest.copyOf()
        fun asset(name: String): ByteArray? = files[name]?.copyOf()
        fun source(name: String): ByteArray? = sources[name]?.copyOf()
        fun bootstrap(): ByteArray? = bootstrap?.copyOf()
    }

    fun verify(input: Input): Result? = runCatching { checked(input) }.getOrNull()
    @Suppress("UNCHECKED_CAST")
    private fun objectMap(v: Any?): Map<String, Any?> = v as? Map<String, Any?> ?: error("object")
    private fun obj(v: Any?, vararg names: String): Map<String, Any?> = objectMap(v).also { require(it.keys == names.toSet()) }
    private fun number(v: Any?, min: Long = 0, max: Long = MAX_SAFE): Long = (v as Long).also { require(it in min..max) }
    private fun text(v: Any?): String = v as String
    private fun digest(v: Any?): String = text(v).also { require(hash.matches(it)) }
    private fun sha(bytes: ByteArray) = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it.toInt() and 255) }
    private fun decode(v: Any?, max: Int): ByteArray {
        val s = text(v); require(s.length <= 4 * ((max + 2) / 3))
        val b = Base64.getDecoder().decode(s); require(b.size <= max && Base64.getEncoder().encodeToString(b) == s); return b
    }
    private fun owned(v: ByteArray, max: Int): ByteArray { require(v.size <= max); return v.copyOf() }
    private fun parse(v: ByteArray, max: Int) = BotProfileJson.parse(v, max)
    private fun identifier(v: String) {
        require(v.isNotEmpty() && BotProfileJson.wellFormed(v) && v.toByteArray(Charsets.UTF_8).size <= 256 && v.none { it.code < 32 || it.code == 127 })
    }
    private fun origin(v: String) { require(v.startsWith("https://") && BotOrigin.parse(v).value == v) }
    private fun capture(b: Binding): Binding {
        require(b.active && b.selected && b.kind == "session" && b.via == "bearer")
        number(b.generation); number(b.revision); number(b.expiresAtMs); identifier(b.sessionId); identifier(b.environmentId); origin(b.origin)
        require("client" in b.scopes && b.scopes.all { it == "client" || it == "admin" } && b.scopes.distinct().size == b.scopes.size)
        return b.copy(scopes = b.scopes.sorted())
    }
    private fun signed(bytes: ByteArray, keys: Map<String, ByteArray>, payloadLimit: Int): Pair<Map<String, Any?>, ByteArray> {
        val e = obj(parse(bytes, 8192), "v", "algorithm", "keyId", "payloadBase64", "signatureBase64")
        require(e["v"] == 1L && e["algorithm"] == "Ed25519" && keyId.matches(text(e["keyId"])))
        val raw = decode(e["payloadBase64"], payloadLimit); val sig = decode(e["signatureBase64"], 64)
        require(sig.size == 64 && BotSignedProfileVerifier.verifyEd25519(requireNotNull(keys[e["keyId"]]), raw, sig))
        return e to raw
    }
    private fun verifyPath(name: String) {
        require(path.matches(name) && name.split('/').none { it.isEmpty() || it == "." || it == ".." })
    }
    private fun validateManifest(bytes: ByteArray, readAsset: (String) -> ByteArray): Map<String, ByteArray> {
        val m = obj(parse(bytes, 262144), "buildEvidenceSha256", "buildRevision", "dependencyInventorySource", "document", "entry",
            "fullWorkspace", "limitations", "messageInvokeRevision", "productEnabled", "purpose", "revision", "routePolicy",
            "signedProfile", "sourceHead", "sourceOverlays", "webArtifactCount", "files", "outputDependencies")
        require(m["revision"] == "20261201-workspace-test-input-2" && m["buildRevision"] == "20261201-native-entry-build-2" &&
            m["messageInvokeRevision"] == "20261201-message-invoke-2" && m["fullWorkspace"] == false && m["productEnabled"] == false && m["signedProfile"] == null)
        require(Regex("[a-f0-9]{40}").matches(text(m["sourceHead"]))); digest(m["buildEvidenceSha256"])
        val route = obj(m["routePolicy"], "id", "sha256"); require(route["id"] == POLICY); digest(route["sha256"])
        val files = objectMap(m["files"]); require(files.size in 1..512 && number(m["webArtifactCount"]) == files.size.toLong() - 1)
        val entry = text(m["entry"]); require(m["document"] == "web/index.html" && files.containsKey("web/index.html") && entry.startsWith("web/assets/") && files.containsKey(entry) && files.containsKey("native/message-invoke.js"))
        val limits = m["limitations"] as List<*>; require(limits.isNotEmpty() && limits.all { it is String })
        var total = 0L
        val snapshots = mutableMapOf<String, ByteArray>()
        for ((name, value) in files) {
            verifyPath(name); require(name.startsWith("web/") || name == "native/message-invoke.js")
            val d = obj(value, "bytes", "sha256"); val size = number(d["bytes"], 0, 16777216); val expected = digest(d["sha256"])
            total += size; require(total <= 67108864)
            val bytesCopy = owned(readAsset(name), size.toInt()); require(bytesCopy.size.toLong() == size && sha(bytesCopy) == expected)
            snapshots[name] = bytesCopy
        }
        val graph = objectMap(m["outputDependencies"]); require(graph.containsKey(entry.removePrefix("web/")))
        for ((name, value) in graph) {
            verifyPath(name); require(files.containsKey("web/$name"))
            val edges = obj(value, "imports", "dynamicImports", "css", "assets")
            for (refsValue in edges.values) {
                val refs = refsValue as List<*>; require(refs.size <= 512 && refs.distinct().size == refs.size)
                for (ref in refs) { val r = text(ref); verifyPath(r); require(files.containsKey("web/$r")) }
            }
        }
        return snapshots
    }
    private fun checked(i: Input): Result {
        require(i.mode in listOf("source-modules", "classic-iife")); digest(i.bundle)
        val keys = i.keys.mapValues { it.value.copyOf() }
        val joint = owned(i.joint, 8192); val envelope = owned(i.envelope, 8192); val manifest = owned(i.manifest, 262144)
        val profile = owned(i.profile, 49152); val sourceBytes = sources.associateWith { owned(requireNotNull(i.sources[it]), 2097152) }
        val bootstrap = i.bootstrap?.let { owned(it, 65536) }
        require(i.mode != "source-modules" || bootstrap == null)
        val (_, raw) = signed(joint, keys, 4096)
        val p = obj(parse(raw, 4096), "domain", "manifestVersion", "releaseCounter", "expiresAtMs", "serverBundleSHA256", "routePolicy", "deployment", "package", "profile", "fullWorkspace", "operations")
        require(p["domain"] == "woow.native-workspace.joint-release.v1" && p["manifestVersion"] == 1L && p["routePolicy"] == POLICY && p["fullWorkspace"] == false && p["operations"] == emptyList<Any>())
        val counter = number(p["releaseCounter"], 1); val expiry = number(p["expiresAtMs"]); require(digest(p["serverBundleSHA256"]) == i.bundle)
        val deployment = obj(p["deployment"], "origin", "environmentId"); origin(text(deployment["origin"])); identifier(text(deployment["environmentId"]))
        val pkg = obj(p["package"], "envelopeBytes", "envelopeSHA256", "manifestBytes", "manifestSHA256")
        val expectedEnvelopeSize = number(pkg["envelopeBytes"], 1, 8192); val expectedEnvelopeHash = digest(pkg["envelopeSHA256"])
        val expectedManifestSize = number(pkg["manifestBytes"], 1, 262144); val expectedManifestHash = digest(pkg["manifestSHA256"])
        val pp = obj(p["profile"], "schemaRevision", "keyId", "payloadBytes", "payloadSHA256", "bootstrapMode")
        require(pp["schemaRevision"] == SCHEMA && keyId.matches(text(pp["keyId"])) && pp["bootstrapMode"] == i.mode)
        val profileSize = number(pp["payloadBytes"], 1, 32768); val profileHash = digest(pp["payloadSHA256"])
        val floor = number(i.floor(), 1); val binding = capture(i.binding()); val now = number(i.clock())
        require(counter >= floor && expiry > now && binding.expiresAtMs > now && deployment["origin"] == binding.origin && deployment["environmentId"] == binding.environmentId)
        require(envelope.size.toLong() == expectedEnvelopeSize && sha(envelope) == expectedEnvelopeHash && manifest.size.toLong() == expectedManifestSize && sha(manifest) == expectedManifestHash)
        val doc = obj(parse(profile, 49152), "environmentId", "signed"); val ps = objectMap(doc["signed"]); require(ps["keyId"] == pp["keyId"])
        val profileRaw = decode(ps["payloadBase64"], 32768); require(profileRaw.size.toLong() == profileSize && sha(profileRaw) == profileHash)
        val legacy = objectMap(parse(profileRaw, 32768)); require(legacy["releaseCounter"] == counter && legacy["expiresAtMs"] == expiry && legacy["serverBundleSHA256"] == i.bundle && legacy["routePolicy"] == POLICY)
        val legacyInput = BotSignedProfileVerifier.Inputs(binding.origin, BotSignedProfileVerifier.NativeSession(binding.origin, binding.environmentId, binding.kind, binding.via, binding.scopes), keys, floor, now, true, i.mode, sourceBytes, bootstrap)
        require(BotSignedProfileVerifier.verify(profile, legacyInput) != null)
        val (_, packageRaw) = signed(envelope, keys, 4096)
        val claim = obj(parse(packageRaw, 4096), "domain", "manifestVersion", "releaseCounter", "expiresAtMs", "serverBundleSHA256", "manifest", "fullWorkspace", "operations")
        require(claim["domain"] == "woow.native-workspace.release-package.v1" && claim["manifestVersion"] == 1L && claim["releaseCounter"] == counter && claim["expiresAtMs"] == expiry && claim["serverBundleSHA256"] == i.bundle && claim["fullWorkspace"] == false && claim["operations"] == emptyList<Any>())
        val mc = obj(claim["manifest"], "name", "bytes", "sha256"); require(mc["name"] == "candidate.json" && number(mc["bytes"], 1, 262144) == manifest.size.toLong() && digest(mc["sha256"]) == sha(manifest))
        val snapshots = validateManifest(manifest, i.readAsset)
        val lastFloor = number(i.floor(), 1); val lastBinding = capture(i.binding()); val lastTime = number(i.clock())
        require(lastFloor >= floor && counter >= lastFloor && binding == lastBinding && lastTime >= now && lastTime < expiry && lastTime < binding.expiresAtMs)
        return Result(joint, manifest, snapshots, sourceBytes, bootstrap)
    }
}
