package app.packingproof.mobile

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.ForegroundServiceStartNotAllowedException
import android.content.Context
import android.content.pm.ServiceInfo
import android.os.Build
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.work.CoroutineWorker
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.ExistingWorkPolicy
import androidx.work.ForegroundInfo
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import org.json.JSONObject
import java.io.File
import java.io.EOFException
import java.io.IOException
import java.io.RandomAccessFile
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.security.MessageDigest
import java.util.concurrent.TimeUnit
import java.util.concurrent.CancellationException
import kotlin.math.min

internal fun canonicalCompletionSessions(sessions: org.json.JSONArray): org.json.JSONArray {
    require(sessions.length() == 1) {
        "每个备份任务必须且只能包含一条录像记录"
    }
    val source = sessions.getJSONObject(0)
    val completed = JSONObject()
        .put("id", source.getString("id"))
        .put("trackingNumber", source.optString("trackingNumber"))
        .put("startedAt", source.getString("startedAt"))
        .put("endedAt", source.getString("endedAt"))
        .put("mediaStartMs", source.getLong("mediaStartMs"))
        .put("mediaEndMs", source.getLong("mediaEndMs"))
        .put("mode", source.optString("mode", "shipping"))
        .put("markers", source.optJSONArray("markers") ?: org.json.JSONArray())
    return org.json.JSONArray().put(completed)
}

/**
 * 是否允许这次上传任务继续：普通调度看自动备份总闸；手动上传（带着 jobId 的请求）
 * 是操作员的明确意图，即使总闸被暂停也要把这一条传到电脑。
 */
internal fun shouldRunBackupWork(autoEnabled: Boolean, explicitJobId: String?): Boolean =
    autoEnabled || explicitJobId != null

internal fun verifiedCompletionRecordId(response: JSONObject, fileSha256: String): Long? {
    if (response.optString("status") != "verified" ||
        response.optString("fileSha256") != fileSha256 ||
        response.has("recordIds")
    ) return null
    return response.optLong("recordId").takeIf { it > 0 }
}

internal fun persistedVerificationReceipt(response: JSONObject): JSONObject = JSONObject()
    .put("authVersion", response.optInt("authVersion"))
    .put("verifiedAtUnixSeconds", response.optLong("verifiedAtUnixSeconds"))
    .put("hostNodeId", response.optString("hostNodeId"))
    .put("sourceDeviceId", response.optString("sourceDeviceId"))
    .put("sourceSessionId", response.optString("sourceSessionId"))
    .put("fileSha256", response.optString("fileSha256"))
    .put("fileSizeBytes", response.optLong("fileSizeBytes"))
    .put("recordId", response.optLong("recordId"))
    .put("receiptSignature", response.optString("receiptSignature"))

internal fun canContinueBackupBatch(promoted: Boolean, jobState: String?): Boolean =
    promoted && jobState == "completed"

internal object LanBackupDispatcher {
    // 进程被系统重建后默认在后台，不能复用上次退出前的前台标记。
    @Volatile
    var hostForeground = false

    suspend fun updateNotificationIfForeground(update: suspend () -> Unit) {
        if (hostForeground) update()
    }

    internal const val UNIQUE_WORK = "lan-backup-dispatcher"
    internal const val WORK_TAG = "lan-backup-upload"

    /**
     * 排队上传任务。[jobId] 非空表示操作员手动上传：只跑这一条，并且不受
     * 「暂停上传」总闸限制。两种情况都挂在同一条唯一任务链上，保持串行，
     * 不会和自动上传同时处理同一条录像。
     */
    fun schedule(context: Context, append: Boolean = false, jobId: String? = null) {
        val builder = OneTimeWorkRequestBuilder<LanBackupWorker>()
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 15, TimeUnit.SECONDS)
            .setConstraints(
                Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build(),
            )
            .addTag("lan-backup")
            .addTag(WORK_TAG)
        if (jobId != null) builder.setInputData(workDataOf("jobId" to jobId))
        val request = builder.build()
        WorkManager.getInstance(context).enqueueUniqueWork(
            UNIQUE_WORK,
            if (append || jobId != null) {
                ExistingWorkPolicy.APPEND_OR_REPLACE
            } else {
                ExistingWorkPolicy.KEEP
            },
            request,
        )
    }
}

internal class LanBackupWorker(
    appContext: Context,
    params: WorkerParameters,
) : CoroutineWorker(appContext, params) {
    companion object {
        private const val CHANNEL_ID = "packing_proof_backup"
        private const val DEFAULT_CHUNK_SIZE = 4 * 1024 * 1024
        private const val TAG = "PackingProofBackup"
    }

    private val store = LanBackupStateStore(appContext)
    private val credentials = LanBackupCredentialStore(appContext)
    private val hostResolver = LanBackupHostResolver(appContext)
    private var requestedRetry = false
    private var promoted = false

    override suspend fun doWork(): Result = try {
        runWork()
    } finally {
        store.close()
    }

    private suspend fun runWork(): Result {
        val explicitId = inputData.getString("jobId")
        // 手动上传只请求这一条任务，即使自动备份被暂停也要传到电脑。
        val runtime = applicationContext.getSharedPreferences("lan_backup_runtime", Context.MODE_PRIVATE)
        val autoEnabled = runtime.getBoolean("auto_enabled", false)
        if (!shouldRunBackupWork(autoEnabled, explicitId)) return Result.success()
        if (explicitId != null) return process(explicitId)

        // 锁屏后新 Worker 可能被系统延迟。复用已经启动的前台服务，
        // 每条完成后重新检查总闸，限制单轮数量以便手动任务也能运行。
        repeat(20) {
            if (isStopped || !runtime.getBoolean("auto_enabled", false)) return Result.success()
            val id = store.claimNextUploadJob()?.optString("id")
            if (id.isNullOrBlank()) return Result.success()
            val result = process(id)
            if (requestedRetry) return result
            if (!canContinueBackupBatch(promoted, store.readJob(id)?.optString("state"))) {
                LanBackupDispatcher.schedule(applicationContext, append = true)
                return Result.success()
            }
        }
        LanBackupDispatcher.schedule(applicationContext, append = true)
        return Result.success()
    }

    private suspend fun process(id: String): Result {
        val initialJob = store.readJob(id) ?: return Result.failure()
        val generation = initialJob.optString("generation")
        val connection = store.connection()
        val accessKey = credentials.load()
        val initialSourceStatus = sourceStatus(initialJob)
        if (initialSourceStatus != LanBackupSourceStatus.AVAILABLE) {
            return preserveUnavailable(initialJob, generation, initialSourceStatus)
        }
        if (connection == null || accessKey.isNullOrBlank()) {
            return fail(
                initialJob,
                generation,
                "设备连接已失效，请重新申请并在电脑上允许连接",
                LanBackupFailureKind.CREDENTIAL_INVALID,
            )
        }
        if (initialJob.optString("destinationComputerId") != connection.optString("computerId")) {
            return Result.failure()
        }
        val job = store.updateJob(id, generation) { current ->
            val currentFile = File(current.optString("filePath"))
            if (LanBackupCleanupScheduler.nullableText(current, "localDeletedAt") != null ||
                !currentFile.exists()
            ) {
                false
            } else {
                current.put("state", "uploading")
                    .put("errorMessage", JSONObject.NULL)
                    .put("failureKind", JSONObject.NULL)
                true
            }
        } ?: run {
            val status = sourceStatus(initialJob)
            return if (status == LanBackupSourceStatus.AVAILABLE) {
                Result.success()
            } else {
                preserveUnavailable(initialJob, generation, status)
            }
        }
        val file = File(job.optString("filePath"))
        var baseUrl = connection.getString("baseUrl").trimEnd('/')
        resolveChangedBaseUrl(baseUrl, connection)?.let { baseUrl = it }
        val storedCredential = BackupRequestAuthentication.parse(accessKey)

        return try {
            Log.i(TAG, "Backup started id=${id.take(8)} file=${file.name} bytes=${file.length()}")

            requireAvailable(job)
            updateForegroundProgress(job, 0)
            val sha256 = try {
                file.sha256()
            } catch (error: IOException) {
                throw BackupSourceUnavailableException("无法读取录像文件", error)
            }
            requireAvailable(job)
            val createBody = JSONObject()
                .put("fileSha256", sha256)
                .put("totalBytes", file.length())
                .put("mimeType", "video/mp4")
            val createResponse = try {
                postJson("$baseUrl/api/mobile-backup/uploads", accessKey, createBody)
            } catch (error: IOException) {
                baseUrl = resolveChangedBaseUrl(baseUrl, connection) ?: throw error
                postJson("$baseUrl/api/mobile-backup/uploads", accessKey, createBody)
            }
            Log.i(TAG, "Upload session ready id=${id.take(8)}")
            val uploadId = createResponse.getString("uploadId")
            val encodedUploadId = URLEncoder.encode(uploadId, Charsets.UTF_8.name())
            var offset = resolveInitialUploadOffset(
                createResponse.optLong("offset", 0L),
                file.length(),
            )
            val chunkSize = boundedUploadChunkSize(
                createResponse.optInt("chunkSize", DEFAULT_CHUNK_SIZE),
            )

            var offsetResyncAttempts = 0
            RandomAccessFile(file, "r").use { input ->
                while (offset < file.length()) {
                    if (isStopped) {
                        Log.i(TAG, "Backup paused by stop id=${id.take(8)}")
                        clearBackupNotification(job)
                        return pause(
                            job,
                            generation,
                            "备份已暂停",
                            LanBackupFailureKind.OFFLINE_OR_TIMEOUT,
                            autoRetry = true,
                        )
                    }
                    val size = min(chunkSize.toLong(), file.length() - offset).toInt()
                    val bytes = ByteArray(size)
                    requireAvailable(job)
                    try {
                        input.seek(offset)
                        input.readFully(bytes)
                    } catch (error: EOFException) {
                        throw BackupSourceUnavailableException("录像文件读取不完整", error)
                    } catch (error: IOException) {
                        throw BackupSourceUnavailableException("无法读取录像文件", error)
                    }
                    requireAvailable(job)
                    val nextOffset = try {
                        try {
                            putChunk(
                                "$baseUrl/api/mobile-backup/uploads/$encodedUploadId/chunks",
                                accessKey,
                                bytes,
                                offset,
                                file.length(),
                            )
                        } catch (error: IOException) {
                            baseUrl = resolveChangedBaseUrl(baseUrl, connection) ?: throw error
                            putChunk(
                                "$baseUrl/api/mobile-backup/uploads/$encodedUploadId/chunks",
                                accessKey,
                                bytes,
                                offset,
                                file.length(),
                            )
                        }
                    } catch (error: BackupHttpException) {
                        if (error.statusCode != 409 || error.errorCode != "offset_mismatch") throw error
                        val expected = error.expectedOffset
                            ?.takeIf { it in 0L..file.length() }
                            ?: throw error
                        offsetResyncAttempts++
                        if (offsetResyncAttempts > 3) {
                            throw IOException("上传进度多次不同步，请重新备份")
                        }
                        Log.i(TAG, "Upload offset resynced id=${id.take(8)} from=$offset to=$expected")
                        offset = expected
                        job.put("uploadedBytes", offset)
                        if (!updateUploadedBytes(job, generation, offset)) {
                            clearBackupNotification(job)
                            return Result.success()
                        }
                        continue
                    }
                    if (nextOffset <= offset || nextOffset > file.length()) {
                        throw IOException("电脑返回的上传进度无效，请重新备份")
                    }
                    offsetResyncAttempts = 0
                    offset = nextOffset
                    Log.d(TAG, "Chunk accepted id=${id.take(8)} offset=$offset total=${file.length()}")
                    job.put("uploadedBytes", offset)
                    if (!updateUploadedBytes(job, generation, offset)) {
                        clearBackupNotification(job)
                        return Result.success()
                    }
                    updateForegroundProgress(job, ((offset * 100) / file.length()).toInt())
                }
            }
            requireAvailable(job)
            val completionSessions = canonicalCompletionSessions(
                job.getJSONArray("sessions"),
            )
            val sourceVideoCodec = normalizeUploadedVideoCodec(
                job.getJSONArray("sessions").getJSONObject(0).optString("videoCodec"),
            )
            val completionBody = JSONObject()
                .put("fileSha256", sha256)
                .put("sourceDeviceId", store.deviceId())
                .put("sourceDeviceName", store.deviceName())
                .put("sessions", completionSessions)
            if (connection.optBoolean("supportsUploadVideoCodec") && sourceVideoCodec != null) {
                completionBody.put("videoCodec", sourceVideoCodec)
            }
            val completion = try {
                postJson(
                    "$baseUrl/api/mobile-backup/uploads/$encodedUploadId/complete",
                    accessKey,
                    completionBody,
                )
            } catch (error: IOException) {
                baseUrl = resolveChangedBaseUrl(baseUrl, connection) ?: throw error
                postJson(
                    "$baseUrl/api/mobile-backup/uploads/$encodedUploadId/complete",
                    accessKey,
                    completionBody,
                )
            }
            val recordId = verifiedCompletionRecordId(completion, sha256)
            if (recordId == null) {
                return fail(
                    job,
                    generation,
                    "电脑未确认录像校验结果",
                    LanBackupFailureKind.VERIFICATION_FAILED,
                )
            }
            val sourceSessionId = completionSessions.getJSONObject(0).getString("id")
            val signedVerification = BackupRequestAuthentication.verifyReceipt(
                response = completion,
                credential = storedCredential,
                hostNodeId = connection.optString("computerId"),
                sourceDeviceId = store.deviceId(),
                sourceSessionId = sourceSessionId,
                fileSha256 = sha256,
                fileSizeBytes = file.length(),
                recordId = recordId,
            )
            complete(
                job,
                generation,
                file.length(),
                recordId,
                sha256,
                if (signedVerification) BackupRequestAuthentication.VERSION else 0,
                if (signedVerification) persistedVerificationReceipt(completion) else null,
            )
        } catch (error: BackupSourceUnavailableException) {
            Log.w(TAG, "Backup source unavailable id=${id.take(8)}", error)
            val status = sourceStatus(job).takeIf {
                it != LanBackupSourceStatus.AVAILABLE
            } ?: LanBackupSourceStatus.UNREADABLE
            preserveUnavailable(job, generation, status)
        } catch (error: BackupHttpException) {
            Log.w(TAG, "Backup HTTP failure id=${id.take(8)} status=${error.statusCode}", error)
            val failureKind = if (
                error.statusCode == 404 && isPackingProofNodeWithoutBackup(baseUrl)
            ) {
                LanBackupFailureKind.NOT_BACKUP_HOST
            } else {
                LanBackupFailurePolicy.classifyHttp(error.statusCode, error.errorCode)
            }
            if (failureKind in setOf(
                    LanBackupFailureKind.CREDENTIAL_INVALID,
                    LanBackupFailureKind.CLOCK_SKEW,
                    LanBackupFailureKind.REQUEST_REJECTED,
                    LanBackupFailureKind.UPLOAD_EXPIRED,
                    LanBackupFailureKind.VERIFICATION_FAILED,
                    LanBackupFailureKind.NOT_BACKUP_HOST,
                    LanBackupFailureKind.INCOMPATIBLE_VERSION,
                )
            ) {
                fail(
                    job,
                    generation,
                    if (failureKind == LanBackupFailureKind.NOT_BACKUP_HOST) {
                        "连接的电脑当前不是录像备份主机，请切换电脑用途或重新搜索"
                    } else {
                        friendlyError(error)
                    },
                    failureKind,
                )
            } else {
                pause(
                    job,
                    generation,
                    friendlyError(error),
                    failureKind,
                    autoRetry = LanBackupFailurePolicy.shouldAutoRetry(failureKind),
                )
            }
        } catch (error: IOException) {
            Log.w(TAG, "Backup network failure id=${id.take(8)}", error)
            pause(
                job,
                generation,
                "电脑离线或连接超时，备份已暂停",
                LanBackupFailureKind.OFFLINE_OR_TIMEOUT,
                autoRetry = true,
            )
        } catch (error: CancellationException) {
            throw error
        } catch (error: Throwable) {
            Log.e(TAG, "Backup failed id=${id.take(8)}", error)
            fail(
                job,
                generation,
                error.message ?: "备份失败",
                LanBackupFailureKind.UNKNOWN,
            )
        }
    }

    private fun complete(
        job: JSONObject,
        generation: String,
        total: Long,
        recordId: Long,
        contentSha256: String,
        verificationVersion: Int,
        verificationReceipt: JSONObject?,
    ): Result {
        val current = store.updateJob(job.getString("id"), generation) { value ->
            value.put("state", "completed")
                .put("uploadedBytes", total)
                .put("backupCompletedAt", java.time.Instant.now().toString())
                .put("contentSha256", contentSha256)
                .put("remoteRecordId", recordId)
                .put("verificationVersion", verificationVersion)
                .put(
                    "verificationReceipt",
                    verificationReceipt?.takeIf { verificationVersion > 0 } ?: JSONObject.NULL,
                )
                .put("lastAttestedAt", if (verificationVersion > 0) java.time.Instant.now().toString() else JSONObject.NULL)
                .put("errorMessage", JSONObject.NULL)
                .put("failureKind", JSONObject.NULL)
            true
        }
        clearBackupNotification(job)
        Log.i(
            TAG,
            "Backup completed id=${job.getString("id").take(8)} " +
                "bytes=$total recordId=$recordId",
        )
        if (current != null) {
            LanBackupCleanupScheduler.reschedule(applicationContext, store, current)
        }
        return Result.success()
    }

    private fun fail(
        job: JSONObject,
        generation: String,
        message: String,
        failureKind: LanBackupFailureKind,
    ): Result {
        store.updateJob(job.getString("id"), generation) { value ->
            value.put("state", "failed")
                .put("errorMessage", message)
                .put("failureKind", failureKind.wireValue)
            true
        }
        clearBackupNotification(job)
        return Result.failure()
    }

    private fun preserveUnavailable(
        job: JSONObject,
        generation: String,
        status: LanBackupSourceStatus,
    ): Result {
        val updated = store.updateJob(job.getString("id"), generation) { current ->
            current.put("state", "paused")
                .put("errorMessage", "${status.reason}，已保留备份任务等待录像恢复")
                .put("failureKind", LanBackupFailureKind.UNKNOWN.wireValue)
            true
        }
        if (updated != null) {
            Log.w(
                TAG,
                "Preserved unavailable backup job " +
                    "id=${job.getString("id").take(8)} " +
                    "path=${job.optString("filePath")} reason=${status.reason}",
            )
        }
        clearBackupNotification(job)
        return Result.success()
    }

    private fun sourceStatus(job: JSONObject): LanBackupSourceStatus =
        LanBackupSourcePolicy.inspect(
            file = File(job.optString("filePath")),
            expectedBytes = job.optLong("totalBytes", -1L),
            expectedLastModified = job.optLong("lastModified", -1L),
        )

    private fun requireAvailable(job: JSONObject) {
        val status = sourceStatus(job)
        if (status != LanBackupSourceStatus.AVAILABLE) {
            throw BackupSourceUnavailableException(status.reason)
        }
    }

    private fun pause(
        job: JSONObject,
        generation: String,
        message: String,
        failureKind: LanBackupFailureKind,
        autoRetry: Boolean = false,
    ): Result {
        store.updateJob(job.getString("id"), generation) { value ->
            value.put("state", "paused")
                .put("errorMessage", message)
                .put("failureKind", failureKind.wireValue)
            true
        }
        clearBackupNotification(job)
        requestedRetry = autoRetry
        return if (autoRetry) Result.retry() else Result.success()
    }

    private fun updateUploadedBytes(
        job: JSONObject,
        generation: String,
        uploadedBytes: Long,
    ): Boolean = store.updateJob(job.getString("id"), generation) { value ->
        value.put("uploadedBytes", uploadedBytes)
        true
    } != null

    private fun clearBackupNotification(job: JSONObject) {
        val manager = applicationContext.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        manager.cancel(notificationId(job))
    }

    private suspend fun resolveChangedBaseUrl(
        failedBaseUrl: String,
        connection: JSONObject,
    ): String? {
        val computerId = connection.optString("computerId").trim()
        if (computerId.isEmpty()) return null
        val resolved = hostResolver.resolve(failedBaseUrl, computerId)?.trimEnd('/') ?: return null
        if (resolved.equals(failedBaseUrl.trimEnd('/'), ignoreCase = true)) return null
        store.saveConnection(
            baseUrl = resolved,
            computerId = computerId,
            computerName = connection.optString("computerName", "已连接电脑"),
            deviceName = store.deviceName(),
        )
        connection.put("baseUrl", resolved)
        Log.i(TAG, "Backup host address updated id=${computerId.take(8)} address=${URL(resolved).authority}")
        return resolved
    }

    private fun postJson(url: String, key: String, body: JSONObject): JSONObject {
        val bytes = body.toString().toByteArray(Charsets.UTF_8)
        val connection = open(url, "POST", key, bytes)
        connection.setRequestProperty("Content-Type", "application/json; charset=utf-8")
        connection.doOutput = true
        connection.outputStream.use { it.write(bytes) }
        return readJson(connection)
    }

    private fun putChunk(
        url: String,
        key: String,
        bytes: ByteArray,
        offset: Long,
        total: Long,
    ): Long {
        val connection = open(url, "PUT", key, bytes)
        connection.setRequestProperty("Content-Type", "application/octet-stream")
        connection.setRequestProperty("Content-Range", "bytes $offset-${offset + bytes.size - 1}/$total")
        connection.setRequestProperty("X-Chunk-SHA256", bytes.sha256())
        connection.setFixedLengthStreamingMode(bytes.size)
        connection.doOutput = true
        connection.outputStream.use { it.write(bytes) }
        return readJson(connection).getLong("offset")
    }

    private fun open(url: String, method: String, key: String, body: ByteArray): HttpURLConnection =
        (URL(url).openConnection() as HttpURLConnection).apply {
            requestMethod = method
            connectTimeout = 10_000
            readTimeout = 30_000
            useCaches = false
            instanceFollowRedirects = false
            BackupRequestAuthentication.apply(
                this,
                url,
                method,
                BackupRequestAuthentication.parse(key),
                store.deviceId(),
                body,
            )
        }

    private fun readJson(connection: HttpURLConnection): JSONObject {
        val status = connection.responseCode
        val stream = if (status in 200..299) connection.inputStream else connection.errorStream
        val body = stream?.bufferedReader(Charsets.UTF_8)?.use { it.readText() }.orEmpty()
        if (status !in 200..299) {
            val payload = runCatching { JSONObject(body) }.getOrNull()
            throw BackupHttpException(
                statusCode = status,
                errorCode = payload?.optString("errorCode").orEmpty(),
                expectedOffset = payload
                    ?.takeIf { it.has("expectedOffset") }
                    ?.optLong("expectedOffset"),
                message = payload?.optString("error")?.takeIf { it.isNotBlank() }
                    ?: body.takeIf { it.isNotBlank() }
                    ?: "HTTP $status",
            )
        }
        return if (body.isBlank()) JSONObject() else JSONObject(body)
    }

    private fun friendlyError(error: BackupHttpException): String = when (error.errorCode) {
        "backup_clock_skew" -> "手机与电脑时间相差超过 5 分钟，请开启两端自动校时后重试"
        "backup_auth_incomplete" -> "请求缺少校验信息，请更新手机端后重试"
        "backup_auth_malformed" -> "请求校验信息格式有误，请更新手机端后重试"
        "backup_body_invalid" -> "请求内容校验失败，请检查网络后重试"
        "backup_replayed" -> "电脑收到重复请求，请稍后重试"
        "backup_device_unpaired" -> "电脑未找到这台手机的配对记录，请重新申请连接"
        "backup_signature_invalid" -> "签名不匹配，请确认连接的是原电脑，再重新申请"
        "enrollment_required" -> "电脑要求先配对，请申请连接"
        "device_token_invalid" -> "电脑未说明校验失败原因，请先核对两端时间和主机，仍失败再重新申请"
        "offset_mismatch" -> "上传进度不同步，请重试"
        "sha256_mismatch" -> "录像校验失败，请重试"
        "upload_not_found" -> "电脑上的续传任务已失效，请重新备份"
        "storage_unavailable" -> "电脑存储暂不可用"
        "invalid_content_range", "invalid_request", "invalid_json" -> "备份数据格式异常，请更新应用后重试"
        "mobile_backup_failed" -> "电脑处理备份失败，请稍后重试"
        else -> when (error.statusCode) {
            401 -> "请先申请连接电脑"
            403 -> "电脑拒绝了请求，请核对主机和两端时间后重试"
            404 -> "电脑端暂不支持此备份任务"
            in 500..599 -> "电脑暂时无法处理备份"
            else -> "备份失败，请稍后重试"
        }
    }

    private fun isPackingProofNodeWithoutBackup(baseUrl: String): Boolean {
        val connection = (URL("$baseUrl/api/node-info").openConnection() as HttpURLConnection)
        return try {
            connection.requestMethod = "GET"
            connection.connectTimeout = 1500
            connection.readTimeout = 1500
            if (connection.responseCode != 200) return false
            val payload = connection.inputStream.bufferedReader(Charsets.UTF_8).use { reader ->
                JSONObject(reader.readText())
            }
            if (payload.optString("protocol") != "packingproof") return false
            val capabilities = payload.optJSONArray("capabilities") ?: return false
            (0 until capabilities.length()).none { index ->
                capabilities.optString(index).equals("mobile-backup", ignoreCase = true)
            }
        } catch (_: Throwable) {
            false
        } finally {
            connection.disconnect()
        }
    }

    private suspend fun updateForegroundProgress(job: JSONObject, progress: Int) {
        try {
            LanBackupDispatcher.updateNotificationIfForeground {
                setForeground(foreground(job, progress))
                promoted = true
            }
        } catch (error: IllegalStateException) {
            // 前台检查与系统启动服务之间可能锁屏，继续使用普通 Worker 的执行时间。
            if (Build.VERSION.SDK_INT < 31 || error !is ForegroundServiceStartNotAllowedException) {
                throw error
            }
            Log.i(TAG, "Background upload continues without foreground promotion")
        }
    }

    private fun foreground(job: JSONObject, progress: Int): ForegroundInfo {
        val manager = applicationContext.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, "录像备份", NotificationManager.IMPORTANCE_LOW),
            )
        }
        val notification = NotificationCompat.Builder(applicationContext, CHANNEL_ID)
            .setSmallIcon(applicationContext.applicationInfo.icon)
            .setContentTitle("正在备份录像")
            .setContentText(job.optString("fileName"))
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setProgress(100, progress.coerceIn(0, 100), false)
            .build()
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            ForegroundInfo(
                notificationId(job),
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
            )
        } else {
            ForegroundInfo(notificationId(job), notification)
        }
    }

    private fun notificationId(job: JSONObject): Int =
        job.getString("id").take(8).hashCode()
}

/** 上传续传起点只以主机 create 响应为准，job.uploadedBytes 仅用于展示。 */
internal fun resolveInitialUploadOffset(hostOffset: Long, fileLength: Long): Long =
    hostOffset.coerceIn(0L, fileLength)

/** 主机可以调整分块，但单个 Worker 永远只分配有界的分块缓冲。 */
internal fun boundedUploadChunkSize(hostChunkSize: Int): Int =
    hostChunkSize.coerceIn(256 * 1024, 8 * 1024 * 1024)

private class BackupHttpException(
    val statusCode: Int,
    val errorCode: String = "",
    val expectedOffset: Long? = null,
    message: String,
) : IOException(message)

private class BackupSourceUnavailableException(
    message: String,
    cause: Throwable? = null,
) : IOException(message, cause)

private fun File.sha256(): String {
    val digest = MessageDigest.getInstance("SHA-256")
    inputStream().use { input ->
        val buffer = ByteArray(1024 * 1024)
        while (true) {
            val count = input.read(buffer)
            if (count <= 0) break
            digest.update(buffer, 0, count)
        }
    }
    return digest.digest().joinToString("") { "%02x".format(it) }
}

private fun ByteArray.sha256(): String = MessageDigest.getInstance("SHA-256")
    .digest(this)
    .joinToString("") { "%02x".format(it) }

internal fun normalizeUploadedVideoCodec(value: String?): String? = when (
    value.orEmpty().trim().lowercase()
) {
    "h264", "avc" -> "h264"
    "h265", "hevc" -> "h265"
    "av1" -> "av1"
    else -> null
}
