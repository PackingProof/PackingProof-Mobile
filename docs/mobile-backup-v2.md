# mobile-backup-v2

### 设备号兼容

已连接的旧版安装继续使用原设备号。新安装或移除旧连接后使用 `基础号-i-随机 UUID`，作为完整的 `deviceId`、`clientId`、`nodeId`、`sourceDeviceId`，不改变协议版本。Android 基础号仍为匿名派生值，实例码保存在不参与备份的目录；iOS 实例码由本机钥匙串保存。凭据、签名、心跳、订单、上传及回执以完整设备号为准，不能按基础号或昵称自动合并历史记录。

旧设备发生冲突时，仅在掉线设备上升级、移除原电脑连接并重新扫码，保留正常连接设备的原号。清除应用数据或重装后可能被视为新设备。

本文档约定 PackingProof-Mobile 与 ExpressPackingMonitoring 电脑端之间的录像备份和远程录像库协议。协议版本固定为 `2`。

## 协议变更纪律

- 发现、注册、设备令牌鉴权、上传和已验证回执的任何变更都属于手机与电脑两端共同的协议变更
- 手机和电脑必须显式交换协议、注册、鉴权、应用版本和构建能力
- 电脑必须在请求设备令牌前检查手机兼容性；不兼容时应在显示审批提示或签发、轮换令牌前拒绝，并用结构化响应说明哪一端需要更新
- 兼容性失败只能暂停连接与备份。必须保留本地录像、数据库、待处理备份任务、稳定设备 ID 和上次电脑提示，以便离线工作并在升级后恢复
- 具体最低版本和协议号只存放在集中兼容策略代码中，不在本文档硬编码
- 变更线协议时必须同时更新手机与电脑回归测试，并验证旧电脑、旧手机和较新兼容组合
- 电脑提高最低手机版本前，必须先发布兼容的手机安装包

## 连接与鉴权

电脑允许配对后签发设备令牌。已配对手机使用同一完整设备号和令牌，按鉴权版本 3 对心跳和备份请求签名。请求头携带设备号、鉴权版本、时间戳、随机数、正文哈希及签名，不发送明文令牌。主机仍可接受旧版未签名心跳，因此旧版显示在线不能证明上传凭据有效。

Android 和 iOS 只允许配对及其取消回滚替换令牌。更新昵称、电脑地址和能力时必须匹配已保存的电脑 ID 与令牌，过期更新不得改写连接、取消上传或恢复已移除的连接。

查询参数和 Cookie 不能替代签名。签名心跳、录像查询和上传遇到 401 或 403 时按 errorCode 提示。backup_device_unpaired、backup_signature_invalid 和 enrollment_required 引导核对主机后申请连接。backup_clock_skew 提示两端校时，backup_auth_incomplete 和 backup_auth_malformed 提示更新手机端，backup_body_invalid 和 backup_replayed 提示检查网络或稍后重试。旧主机返回 device_token_invalid 时，仅用 HTTP Date 辅助判断是否提示两端校时，不修改系统时间、签名时间或回执校验窗口。旧版标记为 credential_invalid 的任务只在原主机接受签名请求并确认版本兼容后恢复。未知 403 只提示检查后重试。时间偏差任务标记为 clock_skew，在同一主机的签名心跳或连接校验成功且版本兼容后重新排队。暂停上传时不启动传输。其余校验失败任务保留，等待手动处理。

## 连接心跳

`POST /api/connections/heartbeat` 由手机按主机下发的间隔定期发送，用于刷新设备在线状态并领取主机分配的昵称。200 响应可以携带：

```json
{
  "assignedDisplayName": "安卓3",
  "computerName": "仓库电脑"
}
```

- `assignedDisplayName` 是主机分配的设备昵称；与本地显示名不同时手机立即更新并持久化，不需要用户操作
- `computerName` 是主机当前的电脑名，与注册响应里的同名字段同源；与已保存的电脑名不同且非空时，手机更新"已连接电脑"显示名并持久化，用户无需重新配对
- 响应里没有 `computerName`、或值为空白时，手机保留已保存的电脑名，不清空、不重复写盘，也不额外通知界面
- 两个字段都不变的响应不产生写盘；心跳失败或电脑离线时保留本地录像、待备份任务和已保存的连接信息
- `mobileAppUpdate` 可以携带 `latestPlatform`。Android 只接受 Android 的最新构建；iOS 必须看到 `latestPlatform=ios` 才会显示推荐更新。电脑端没有 iOS 清单时不得用 Android Release 兜底，只能保留最低兼容版本的强制提示

## 最小录像元数据

APP 不上传订单留言、卖家备注、商品、退款信息或手机本地文件路径。一个独立视频只对应一个单号和一条录像记录；`sessions` 是现有协议字段，但每次完成上传时必须且只能包含一个元素：

```json
{
  "fileSha256": "64 位小写十六进制 SHA256",
  "sourceDeviceId": "APP 安装实例持久 ID",
  "sourceDeviceName": "用户可识别的设备名称",
  "sessions": [
    {
      "id": "APP 本地录像持久 ID",
      "trackingNumber": "面单号，可为空",
      "startedAt": "2026-07-19T10:00:00Z",
      "endedAt": "2026-07-19T10:00:12Z",
      "mediaStartMs": 0,
      "mediaEndMs": 12345,
      "mode": "shipping",
      "markers": []
    }
  ]
}
```

电脑端按标准化面单号关联已有订单；暂时没有订单信息时直接保存录像。后续订单推送或精确查询会补全留言、备注、商品和退款信息。

照片备份是兼容扩展。电脑声明 `features.uploadPhotos=true` 且 `supportedFormats` 包含 `image/jpeg` 时，客户端可以复用同一创建、分片和完成接口上传 JPEG 照片。照片完成请求使用 `mediaKind=photo`：

```json
{
  "fileSha256": "照片文件 SHA256",
  "sourceDeviceId": "稳定设备 ID",
  "sourceDeviceName": "设备显示名称",
  "sourceDeviceKind": "pc",
  "mediaKind": "photo",
  "photo": {
    "id": "来源照片稳定 ID",
    "trackingNumber": "面单号，可为空",
    "createdAt": "2026-07-19T10:00:03Z",
    "mode": "shipping",
    "width": 1920,
    "height": 1080,
    "recordingSessionId": "所属录像会话 ID，可为空"
  },
  "sessions": []
}
```

`recordingSessionId` 非空时，客户端必须先等该录像取得电脑的 `verified` 回执，再上传照片，确保电脑可以把照片挂到正确的录像记录。没有所属录像的照片可以直接上传。只有收到带 `mediaKind=photo`、匹配 SHA256、照片记录 ID 和签名的 `verified` 回执后，客户端才能把这张照片视为已备份；空间清理按照片拍摄时间从旧到新执行。

通用文件传输是另一项兼容扩展。电脑声明 `features.uploadFiles=true` 后，客户端可以传输普通文件、应用补丁或启动器补丁。创建上传请求必须增加稳定类型：

```json
{
  "fileSha256": "完整文件 SHA256",
  "totalBytes": 123456,
  "mimeType": "application/zip",
  "transferKind": "app-update"
}
```

完成请求使用相同的 `mediaKind`，并通过 `file` 传业务元数据：

```json
{
  "fileSha256": "完整文件 SHA256",
  "sourceDeviceId": "稳定设备 ID",
  "sourceDeviceName": "设备显示名称",
  "sourceDeviceKind": "pc",
  "mediaKind": "app-update",
  "file": {
    "id": "更新任务稳定 ID",
    "fileName": "client-update.zip",
    "createdAt": "2026-11-29T10:00:00Z",
    "contentType": "application/zip",
    "metadataJson": "{\"version\":\"0.0.80\",\"channel\":\"stable\"}"
  },
  "sessions": []
}
```

通用文件只负责安全传输、校验、幂等和签名回执。更新包版本判断、启动器先后顺序、安装和回滚由对应更新适配器处理。任务必须绑定明确的目标节点；同一套机制可由从机向主机投递业务文件，也可由主机向一个或多个从机广播更新任务，但不能用显示名称代替稳定节点 ID

## 能力协商

`GET /api/mobile-backup/capabilities`

```json
{
  "protocol": "mobile-backup-v2",
  "version": 2,
  "computerId": "stable-computer-id",
  "computerName": "仓库电脑",
  "maxChunkBytes": 4194304,
  "supportedFormats": ["video/mp4", "image/jpeg"],
  "features": {
    "videoLibrary": true,
    "rangePlayback": true,
    "uploadVideoCodec": true,
    "uploadPhotos": true,
    "uploadFiles": true,
    "multipleSessionsPerFile": false
  },
  "retryPolicy": {
    "chunkMaxAttempts": 5,
    "chunkBackoffSeconds": [1, 2, 4, 8, 16],
    "fileMaxAttempts": 3
  }
}
```

## 创建或恢复上传

`POST /api/mobile-backup/uploads`

请求：

```json
{
  "fileSha256": "完整 MP4 文件 SHA256",
  "totalBytes": 12345678,
  "mimeType": "video/mp4"
}
```

服务端按完整文件 SHA256 幂等创建或恢复任务：

```json
{
  "uploadId": "与 fileSha256 相同",
  "offset": 0,
  "chunkSize": 4194304,
  "fileReady": false
}
```

`fileReady=true` 表示电脑已保存并校验过相同物理文件，APP 可直接调用完成接口创建当前逻辑录像记录。

## 上传分块

`PUT /api/mobile-backup/uploads/{uploadId}/chunks`

请求体为二进制数据，请求头包含：

```http
Content-Range: bytes <start>-<end>/<total>
X-Chunk-SHA256: <当前分块 SHA256>
```

成功响应：

```json
{
  "uploadId": "...",
  "offset": 4194304
}
```

- `409 offset_mismatch` 不计入失败次数，按 `expectedOffset` 继续
- 分块 SHA256 错误属于请求或文件问题，不重复消耗流量
- 超时、断网或 `5xx` 对当前分块最多尝试 5 次，等待 `1、2、4、8、16` 秒并加入少量随机抖动
- 其他 `4xx` 不自动重试

## 完成、校验与确认

`POST /api/mobile-backup/uploads/{uploadId}/complete`

主机在能力响应中声明 `features.uploadVideoCodec=true` 时，手机会从当前录像记录读取实际编码并在完成请求顶层增加 `videoCodec`。允许值为 `h264`、`h265`、`av1`，`hevc` 会规范化为 `h265`；历史记录为空或主机未声明能力时省略该字段，不扫描视频文件，也不影响上传成功

```json
{
  "fileSha256": "完整 MP4 文件 SHA256",
  "videoCodec": "h265",
  "sourceDeviceId": "稳定设备 ID",
  "sourceDeviceName": "设备显示名称",
  "sessions": []
}
```

主机以 `sourceDeviceId` 为准识别设备，`sourceDeviceName` 只作兼容字段：昵称由主机分配、只保存最新一份映射，不会逐条写进录像记录。手机端不需要因为改名重新上传或重新配对

电脑重新计算完整文件 SHA256，校验通过后原子保存物理文件并写入对应的录像记录，返回：

```json
{
  "status": "verified",
  "fileSha256": "...",
  "recordId": 123,
  "alreadyCompleted": false,
  "message": "电脑校验完成，备份成功"
}
```

APP 只有收到 `status=verified` 且 SHA256 与本地一致时，才显示“电脑校验完成，备份成功”。若响应丢失，使用相同 `sourceDeviceId + sessions[0].id` 再次完成会返回相同录像记录，并将 `alreadyCompleted` 设为 `true`。

电脑端必须拒绝 `sessions` 缺失、为空或包含多个元素的完成请求，不得为同一视频创建多条录像记录。完成响应只返回一个 `recordId`，不提供多记录数组。

## 上传完成标记与本地清理

- `status=verified`、签名回执、`recordId`、目标电脑 ID、会话 ID、文件 SHA256 和文件大小共同构成持久上传完成标记
- 标记写入成功后，本机保留期清理和空间回收直接复用该标记，不再反复联网向电脑确认同一份副本
- 标记绑定目标电脑；切换主机后，下一次备份必须由新电脑按相同文件 SHA256 返回新的 `verified` 回执。若新电脑已有相同物理文件，创建上传会话会返回 `fileReady=true` 或完整偏移，不重复传输文件内容
- 缺少有效标记、文件哈希不一致、会话不一致或记录不属于目标电脑时，不得按“已备份”删除本地录像

## 远程录像库与播放

- `GET /api/videos?page=1&pageSize=50&search=<面单号>` 分页查询电脑端全部录像
- 返回项包含 `sourceDeviceId`、`sourceSessionId`、`contentSha256`、`remote=true` 与 `playUrl`
- `GET {playUrl}` 支持标准 HTTP Range；所有请求仍需携带访问密钥
- 手机优先播放本机文件。本机文件按保留策略删除后，若电脑可用则通过 `playUrl` 播放；电脑离线时保留录像记录并明确显示暂不可播放

完整文件校验失败返回：

```json
{
  "errorCode": "sha256_mismatch",
  "expectedOffset": 0,
  "retryWholeFile": true,
  "maxFileAttempts": 3
}
```

电脑会删除错误临时文件并重置偏移。初次上传失败后最多再完整重传 2 次，即整文件总计最多尝试 3 次；仍失败则停止自动重试，提示检查网络、电脑存储空间或重新配对。

未完成任务可断点续传，超过 3 天由电脑自动清理。成功任务不长期保留上传偏移，只在录像记录中保存完整文件 SHA256。

## 历史录像业务类型筛选

`GET /api/mobile-backup/videos` 新增可选 `mode=shipping|return`，省略或空值表示全部。非法值返回 HTTP 400 与 `invalid_recording_mode`。服务端在分页和统计前筛选，`total` 和 `deviceTotal` 使用同一业务类型及关键字条件；响应回显规范化的 `mode`。

手机在筛选请求中检查回显；旧电脑未回显时不把未筛选列表当成筛选结果，保留本地筛选并提示升级电脑端。该扩展不改变协议版本、鉴权或上传回执，不清理本地录像及设置。
