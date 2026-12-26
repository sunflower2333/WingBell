package life.kancy.wingbell

/** Shared by Compose and native notifications. Arguments are always inserted as plain values. */
object UiText {
    private fun local(en: String, hans: String, hant: String) = when (AppLanguage.current) {
        AppLanguage.English -> en
        AppLanguage.Simplified -> hans
        AppLanguage.Traditional -> hant
    }

    val language get() = local("Language", "语言", "語言")
    val systemLanguage get() = local("Follow system", "跟随系统", "跟隨系統")
    val chooseLanguage get() = local("Choose a language", "选择语言", "選擇語言")
    val exit get() = local("Exit", "退出", "結束")
    val undo get() = local("Undo", "撤销", "復原")
    fun quoted(name: String) = local("“$name”", "「$name」", "「$name」")
    val separator get() = local(", ", "、", "、")

    // Notification channels and delivery
    val connected get() = local("Connected", "已连接", "已連線")
    val reconnecting get() = local("Reconnecting", "正在重连", "正在重新連線")
    val disconnected get() = local("Disconnected", "未连接", "未連線")
    fun appTitle(label: String) = local("WingBell · ${label}", "羽铃 · ${label}", "羽鈴 · ${label}")
    fun messageCounts(read: Int, unread: Int, pending: Int) = local(
        "Read ${read} · Unread ${unread} · Pending ${pending}",
        "已读 ${read} · 未读 ${unread} · 待回复 ${pending}",
        "已讀 ${read} · 未讀 ${unread} · 待回覆 ${pending}"
    )
    val background get() = local("Background delivery", "后台收信", "背景收信")
    val replyTooLong get() = local("Reply too long", "回复太长", "回覆過長")
    val shortenReply get() = local(
        "Open WingBell and shorten your reply in the message details.",
        "请打开羽铃，在消息详情中缩短回复后重试",
        "請開啟羽鈴，在訊息詳細資料中縮短回覆後重試"
    )
    val replyQueued get() = local("Reply queued", "回复待发送", "回覆待傳送")
    val resumeSync get() = local("Open WingBell to resume syncing.", "打开羽铃可继续同步", "開啟羽鈴即可繼續同步")
    val urgentMessages get() = local("Urgent messages", "紧急消息", "緊急訊息")
    val importantMessages get() = local("Important messages", "重要消息", "重要訊息")
    val normalMessages get() = local("Regular messages", "普通消息", "一般訊息")
    val taskProgress get() = local("Task progress", "任务进度", "工作進度")
    val alerts get() = local("Alerts and quick replies", "提醒与快捷回复", "提醒與快速回覆")
    val replySent get() = local("Reply sent", "已发送回复", "已傳送回覆")
    val agentCanRead get() = local(
        "The agent can see your reply on the original message.",
        "Agent 可在原消息中查看",
        "Agent 可在原訊息中查看"
    )
    val replyFailed get() = local("Reply not sent", "回复未发送", "回覆未傳送")
    val checkInbox get() = local(
        "This question has expired or was already answered. Check your inbox.",
        "问题已失效或已回复，请查看收件箱",
        "問題已失效或已回覆，請查看收件匣"
    )
    val taskEndedTitle get() = local("WingBell · Task complete", "羽铃 · 任务已结束", "羽鈴 · 工作已結束")
    val taskEnded get() = local("Done", "任务已结束", "已結束")
    val running get() = local("Running", "进行中", "進行中")
    val expandQuestion get() = local(
        "Expand the notification and reply to confirm.",
        "任务等待确认，请在通知栏展开问题并回复",
        "工作等待確認，請在通知列展開問題並回覆"
    )
    val awaiting get() = local("Review", "待确认", "待確認")
    val me get() = local("Me", "我", "我")
    val typeReply get() = local("Enter a reply", "输入回复", "輸入回覆")
    val reply get() = local("Reply", "回复", "回覆")
    fun progress(percent: Int) = local("Running · ${percent}%", "正在执行 · ${percent}%", "執行中 · ${percent}%")
    val replyRequired get() = local("Reply requested", "需要回复", "需要回覆")
    val newAlert get() = local("New alert", "收到一条提醒", "收到一則提醒")
    val newMessage get() = local("New message", "收到一条新消息", "收到一則新訊息")
    val openDetails get() = local("Open WingBell for details.", "打开羽铃查看详情", "開啟羽鈴查看詳情")

    // Pairing scanner
    val noQr get() = local("No QR code found. Choose another image.", "图片中未找到二维码，请重新选择", "圖片中找不到 QR Code，請重新選擇")
    val imageError get() = local("Couldn’t read this image. Choose another.", "无法读取图片，请重新选择", "無法讀取圖片，請重新選擇")
    val badInvite get() = local("No valid WingBell pairing code found.", "未识别到有效的羽铃配对码", "未辨識到有效的羽鈴配對碼")
    val multipleInvites get() = local(
        "Multiple codes found. Use an image with just one pairing code.",
        "发现多个配对码，请只保留一个",
        "找到多個配對碼，請只保留一個"
    )

    // Navigation
    val chats get() = local("Chats", "会话", "對話")
    val pending get() = local("Pending", "待回复", "待回覆")
    val settings get() = local("Settings", "设置", "設定")
    val searchAll get() = local("Search chats or messages", "搜索会话或消息", "搜尋對話或訊息")
    val selectAll get() = local("Select all", "全选", "全選")
    val deselectAll get() = local("Deselect all", "取消全选", "取消全選")
    val markRead get() = local("Mark as read", "标为已读", "標為已讀")
    val markAllRead get() = local("Mark all as read", "全部已读", "全部已讀")
    val createGroup get() = local("Create group", "创建群聊", "建立群組")
    val manageGroup get() = local("Manage group", "管理群聊", "管理群組")
    val delete get() = local("Delete", "删除", "刪除")
    val quote get() = local("Quote", "引用", "引用")
    val exitSelection get() = local("Exit selection", "退出选择", "退出選取模式")
    val back get() = local("Back", "返回", "返回")
    val searchMessages get() = local("Search messages", "搜索消息", "搜尋訊息")
    val more get() = local("More", "更多", "更多")
    val closeSearch get() = local("Close search", "关闭搜索", "關閉搜尋")
    val keyword get() = local("Keyword", "关键词", "關鍵字")
    val findByDate get() = local("Find by date", "按日期查找", "依日期尋找")
    val clearDate get() = local("Clear date", "清除日期", "清除日期")

    // Composer
    val useMention get() = local("Use @ to choose a chat to mention.", "请用 @ 选择要提醒的会话。", "請用 @ 選擇要提醒的對話。")
    val expiredQuestion get() = local(
        "This question has expired or was already answered.",
        "此问题已失效或已回复",
        "此問題已失效或已回覆"
    )
    val sendFailed get() = local(
        "Couldn’t send. Check your connection and try again.",
        "发送失败，请检查网络后重试",
        "傳送失敗，請檢查網路後重試"
    )
    val chatUnavailable get() = local(
        "This chat is no longer available or the server doesn’t support sending yet.",
        "会话已失效或服务器尚未支持发送。",
        "對話已失效或伺服器尚未支援傳送。"
    )
    val membersChanged get() = local(
        "Group members changed. Select the chats to mention again.",
        "群成员已变化，请重新选择要提醒的会话。",
        "群組成員已變更，請重新選擇要提醒的對話。"
    )
    val quoteUnavailable get() = local(
        "The original message is unavailable or can’t be shared with these members. Remove the quote.",
        "原消息已失效或无法分享给当前成员，请取消引用。",
        "原訊息已失效或無法分享給目前的成員，請取消引用。"
    )
    val sendUnconfirmed get() = local("Couldn’t confirm delivery. Try again.", "发送未确认，请重试。", "無法確認是否傳送成功，請重試。")
    val closeReply get() = local("Close reply", "关闭回复", "關閉回覆")
    val cancelQuote get() = local("Remove quote", "取消引用", "取消引用")
    val removeMention get() = local("Remove mention", "移除提及", "移除提及")
    val mention get() = local("Mention a chat", "提及会话", "提及對話")
    val messageHint get() = local("Write a message…", "发送消息…", "傳送訊息…")
    val replyHint get() = local("Write a reply…", "回复这条消息…", "回覆這則訊息…")
    val sendMessage get() = local("Send message", "发送消息", "傳送訊息")
    val sendReply get() = local("Send reply", "发送回复", "傳送回覆")
    val chooseMention get() = local("Choose chats to mention", "选择要提醒的会话", "選擇要提醒的對話")
    val mentionVisibility get() = local(
        "Everyone in the group can see your message and quote.",
        "群成员都能看到消息和引用。",
        "群組成員都能看到訊息和引用。"
    )
    fun chatLabel(name: String) = local("Chat · ${name}", "会话 · ${name}", "對話 · ${name}")
    val chosen get() = local("Selected", "已选择", "已選擇")

    // Group editor
    val groupsUnsupported get() = local(
        "Update the server to use group chats.",
        "服务器暂不支持群聊，请更新后端。",
        "伺服器尚未支援群組，請更新後端。"
    )
    val groupGone get() = local(
        "This group no longer exists. Refresh your chats.",
        "群聊已不存在，请刷新会话。",
        "群組已不存在，請重新整理對話。"
    )
    val distinctKeys get() = local(
        "Choose one active chat per MCP key.",
        "请从不同的 MCP 密钥各选一个有效会话。",
        "請從不同的 MCP 金鑰各選一個有效對話。"
    )
    val avatarError get() = local(
        "Couldn’t save the picture. Choose another image or use a preset.",
        "无法保存头像，请换一张图片或使用预设头像。",
        "無法儲存頭像，請換一張圖片或使用預設頭像。"
    )
    val saveUnconfirmed get() = local(
        "Couldn’t confirm your changes. Refresh chats and try again.",
        "无法确认保存结果，请刷新会话后再试。",
        "無法確認儲存結果，請重新整理對話後再試。"
    )
    val groupAvatar get() = local("Group picture", "群聊头像", "群組頭像")
    val groupName get() = local("Group name", "群聊名称", "群組名稱")
    val exampleGroup get() = local("e.g. Build and review", "例如，构建与审查", "例如，建置與審查")
    fun selectedMembers(count: Int) = local("Members · ${count} selected", "群成员 · 已选 ${count}", "群組成員 · 已選 ${count}")
    val memberHint get() = local(
        "Choose one chat per MCP key. Members can message each other and you can follow the conversation here.",
        "每把 MCP 密钥选一个会话。成员可互发消息，你可以在群里查看。",
        "每把 MCP 金鑰選一個對話。成員可互傳訊息，你可以在群組裡查看。"
    )
    val disband get() = local("Disband group", "解散群聊", "解散群組")
    val saving get() = local("Saving…", "保存中…", "儲存中…")
    val create get() = local("Create", "创建", "建立")
    val save get() = local("Save", "保存", "儲存")
    val cancel get() = local("Cancel", "取消", "取消")
    val disbandTitle get() = local("Disband group?", "解散群聊？", "解散群組？")
    val disbandDetails get() = local(
        "Members will no longer be able to message each other in this group. Chat history stays on this device.",
        "成员将无法再通过此群互发消息。本机上的聊天记录会保留。",
        "成員將無法再透過此群組互傳訊息。本機上的聊天記錄會保留。"
    )
    val confirmDisband get() = local("Disband", "确认解散", "確認解散")
    val pickPhoto get() = local("Choose from photos", "从相册选择", "從相簿選擇")
    val unreadablePhoto get() = local("Can’t read this image. Choose another.", "无法读取图片，请重新选择。", "無法讀取圖片，請重新選擇。")
    val resetAvatar get() = local("Reset picture", "恢复默认头像", "還原預設頭像")

    // App and account
    val appName get() = local("WingBell", "羽铃", "羽鈴")
    val pairingExpired get() = local("Pairing expired. Pair this device again.", "配对已失效，请重新配对", "配對已失效，請重新配對")
    val noPermission get() = local("This device doesn’t have permission.", "当前设备没有权限", "此裝置沒有權限")
    val notFound get() = local("Record not found. Check the server version.", "未找到记录，请检查服务端版本", "找不到記錄，請檢查伺服器版本")
    val stateChanged get() = local("Something changed. Refresh and try again.", "状态已变化，请刷新后重试", "狀態已變更，請重新整理後再試")
    val rateLimited get() = local("Too many requests. Try again later.", "请求过于频繁，请稍后重试", "請求過於頻繁，請稍後重試")
    fun requestFailed(status: Int) = local("Request failed (${status})", "服务请求失败（${status}）", "服務請求失敗（${status}）")
    val checkInput get() = local("Check the server address and your input.", "请检查服务器地址和输入内容", "請檢查伺服器位址和輸入內容")
    val operationFailed get() = local(
        "Check your connection and available storage, then try again.",
        "操作失败，请检查网络和本地存储后重试",
        "操作失敗，請檢查網路和本機儲存空間後重試"
    )
    val restoreFailed get() = local(
        "Couldn’t read the pairing or history. Your local data is intact.",
        "无法读取本机配对或历史，原数据已保留",
        "無法讀取本機配對或歷史記錄，原始資料已保留"
    )
    val pairedAgain get() = local(
        "New device pairing complete. Check the old account’s device list to see if the previous pairing is still active.",
        "已完成新配对。旧配对可能仍然有效，请在原账号的设备列表中核对。",
        "已完成新配對。舊配對可能仍有效，請在原帳號的裝置清單中核對。"
    )

    // MCP keys
    val keysError get() = local("Couldn’t load keys. Check your connection.", "无法读取密钥，请检查连接。", "無法讀取金鑰，請檢查連線。")
    val keys get() = local("MCP keys", "MCP 密钥管理", "MCP 金鑰管理")
    val deviceExpired get() = local("Device pairing has expired.", "设备配对已失效。", "裝置配對已失效。")
    val keysHint get() = local(
        "These keys belong to your account and work with MCP and HTTP. Create a separate key for each client.",
        "密钥仅属于当前用户，可用于 MCP 和 HTTP 接口。请为每个客户端单独创建。",
        "金鑰僅屬於目前的使用者，可用於 MCP 和 HTTP 介面。請為每個用戶端個別建立。"
    )
    val newKey get() = local("Create key", "创建密钥", "建立金鑰")
    val noKeys get() = local("No active keys", "暂无可用密钥", "尚無可用金鑰")
    val environment get() = local("Environment variable", "环境变量", "環境變數")
    val keyDeviceRemoved get() = local(
        "The device that created this key was removed.",
        "创建此密钥的设备已移除",
        "建立此金鑰的裝置已移除"
    )
    val keyLimitReached get() = local(
        "You’ve reached the key limit. Revoke unused keys before creating another.",
        "密钥数量已达上限，请先撤销不再使用的密钥。",
        "金鑰數量已達上限，請先撤銷不再使用的金鑰。"
    )
    val revoke get() = local("Revoke", "撤销", "撤銷")
    val createKey get() = local("Create MCP key", "创建 MCP 密钥", "建立 MCP 金鑰")
    val keyName get() = local("Key name", "密钥名称", "金鑰名稱")
    val exampleKey get() = local("e.g. Work computer", "例如，工作电脑", "例如，工作電腦")
    val checkKeys get() = local(
        "Couldn’t retrieve the key. Check the list before trying again.",
        "未能获取密钥，请先检查列表再重试。",
        "無法取得金鑰，請先檢查清單再重試。"
    )
    val keyCreated get() = local("Key created", "密钥已创建", "金鑰已建立")
    val keyOnce get() = local(
        "You’ll only see this key once. Copy it to your client and store it securely.",
        "仅显示这一次。请复制到对应客户端并妥善保存。",
        "僅顯示這一次。請複製到對應的用戶端並妥善保存。"
    )
    val keyCopied get() = local("Key copied", "已复制密钥", "已複製金鑰")
    val copyKey get() = local("Copy key", "复制密钥", "複製金鑰")
    val close get() = local("Close", "关闭", "關閉")
    val revokeTitle get() = local("Revoke key?", "撤销密钥？", "撤銷金鑰？")
    fun revokeDetails(name: String) = local(
        "Clients using “${name}” will lose access immediately. This can’t be undone.",
        "使用「${name}」的客户端将立即失去访问权限。此操作无法撤销。",
        "使用「${name}」的用戶端將立即失去存取權限。此操作無法復原。"
    )
    val confirmRevoke get() = local("Revoke key", "确认撤销", "確認撤銷")
    val revokeUnconfirmed get() = local(
        "Couldn’t confirm revocation. Refresh the list.",
        "未能确认撤销结果，请刷新列表。",
        "無法確認撤銷結果，請重新整理清單。"
    )

    // Devices
    val myDevices get() = local("My devices", "我的设备", "我的裝置")
    val localExpired get() = local("This device’s pairing has expired.", "本机配对已失效。", "本機配對已失效。")
    val devicesUnavailable get() = local(
        "Device list unavailable. Check that the server is up to date.",
        "设备列表不可用，请确认后端已更新。",
        "裝置清單無法使用，請確認後端已更新。"
    )
    val devicesError get() = local(
        "Couldn’t load devices. Refresh to try again.",
        "无法加载设备，请刷新重试。",
        "無法載入裝置，請重新整理後再試。"
    )
    val refreshDevicesError get() = local(
        "Refresh your device list and try again.",
        "操作未完成，请刷新设备列表后重试。",
        "操作未完成，請重新整理裝置清單後再試。"
    )
    val pairedDevices get() = local("Paired devices", "已配对设备", "已配對裝置")
    fun deviceCount(count: Int) = local(" (${count})", "（${count} 台）", "（${count} 台）")
    val refreshDevices get() = local("Refresh devices", "刷新设备", "重新整理裝置")
    val thisDevice get() = local("This device", "本机", "本機")
    val unknownPairTime get() = local("Pairing date unknown", "配对时间未知", "配對時間未知")
    fun pairedOn(time: String) = local("Paired on ${time}", "配对于 ${time}", "配對於 ${time}")
    fun manageDevice(id: String) = local("Manage device ${id}", "管理设备 ${id}", "管理裝置 ${id}")
    val editNote get() = local("Edit label", "编辑备注", "編輯備註")
    val replaceDevice get() = local("Replace device", "替换设备", "替換裝置")
    val removeDevice get() = local("Remove device", "移除设备", "移除裝置")
    val unpairHint get() = local(
        "To remove this device, choose Unpair in Settings.",
        "如需移除本机，请在设置中选择「解除配对」。",
        "如需移除本機，請在設定中選擇「解除配對」。"
    )
    val deviceNote get() = local("Device label", "设备备注", "裝置備註")
    val note get() = local("Label", "备注名", "備註名稱")
    val localNote get() = local(
        "Only saved on this device. Leave blank to clear.",
        "仅保存在本机，留空可清除。",
        "僅儲存在本機，留空即可清除。"
    )
    val replaceTitle get() = local("Replace device?", "替换设备？", "替換裝置？")
    fun replaceDetails(name: String) = local(
        "Generate a single-use replacement code for ${name}. The original device stays active until its replacement pairs. Generating a new code invalidates the previous one.",
        "为 ${name} 生成一次性替换码。新设备配对成功后，原设备才会失效。再次生成将作废之前的替换码。",
        "為 ${name} 產生一次性替換碼。新裝置配對成功後，原裝置才會失效。再次產生將使之前的替換碼失效。"
    )
    val generateReplacement get() = local("Generate code", "生成替换码", "產生替換碼")
    val removeTitle get() = local("Remove device?", "移除设备？", "移除裝置？")
    fun revokeDeviceKeys(count: Long) = local(
        if (count == 1L) "Also revoke the key created on this device. If the device was lost or stolen, select this option to prevent further use of the key."
        else "Also revoke the $count keys created on this device. If the device was lost or stolen, select this option to prevent further use of these keys.",
        "同时撤销该设备创建的 $count 个密钥。设备丢失或被盗时请勾选，否则这些密钥仍可使用。",
        "同時撤銷此裝置建立的 $count 個金鑰。如果裝置遺失或遭竊，請勾選此項目，否則這些金鑰仍可使用。"
    )
    fun removeDetails(name: String) = local(
        "${name} will stop receiving messages and its replacement code will expire. Messages already saved on the device will remain.",
        "移除 ${name} 后，该设备将无法继续收信，对应的替换码也会失效。已保存的本机消息不会被远程删除。",
        "移除 ${name} 後，該裝置將無法繼續收信，對應的替換碼也會失效。已儲存的本機訊息不會被遠端刪除。"
    )
    val confirmRemove get() = local("Remove", "确认移除", "確認移除")

    // Users and pairing codes
    val usersUnsupported get() = local(
        "Update the server to manage users.",
        "请先将后端更新到支持用户管理的版本。",
        "請先將後端更新至支援使用者管理的版本。"
    )
    val usersError get() = local("Couldn’t load users. Try again later.", "无法加载用户，请稍后重试。", "無法載入使用者，請稍後重試。")
    val users get() = local("Manage users", "用户管理", "使用者管理")
    val adminExpired get() = local("Administrator access has expired.", "管理员权限已失效。", "管理員權限已失效。")
    val createUser get() = local("Create user", "创建用户", "建立使用者")
    val noUsers get() = local(
        "Create a user to issue a pairing code.",
        "还没有用户。创建用户后，可为其添加配对码。",
        "還沒有使用者。建立使用者後，可為其新增配對碼。"
    )
    fun userCounts(devices: Long, codes: Long) = local(
        "Devices · ${devices}   Active codes · ${codes}",
        "${devices} 台设备 · ${codes} 个有效配对码",
        "${devices} 台裝置 · ${codes} 個有效配對碼"
    )
    val username get() = local("Username", "用户名", "使用者名稱")
    val exampleName get() = local("e.g. Alex", "例如，小林", "例如，小林")
    val nameTaken get() = local("That username is already taken.", "用户名已存在。", "使用者名稱已存在。")
    val createUserError get() = local(
        "Couldn’t create the user. Refresh and try again.",
        "未能创建用户，请刷新后重试。",
        "無法建立使用者，請重新整理後再試。"
    )
    val codeUnknown get() = local(
        "Couldn’t verify the code. Refresh to check.",
        "无法确认配对码是否有效，请刷新。",
        "無法確認配對碼是否有效，請重新整理。"
    )
    val codeUnconfirmed get() = local(
        "Couldn’t confirm the code. Refresh and try again.",
        "未能确认配对码，请刷新后重试。",
        "無法確認配對碼，請重新整理後再試。"
    )
    val pairingCode get() = local("Pairing code", "配对码", "配對碼")
    val replacementCode get() = local("Replacement code", "替换码", "替換碼")
    val shareCode get() = local(
        "You can send this user a screenshot. Keep it private.",
        "可截图发给该用户。请勿公开分享。",
        "可截圖傳給這位使用者。請勿公開分享。"
    )
    val replaceHint get() = local(
        "Pairing replaces the original device and keeps the device count unchanged. Keep this code private.",
        "扫码配对后将移除原设备，设备总数不变。请勿公开分享。",
        "掃碼配對後將移除原裝置，裝置總數不變。請勿公開分享。"
    )
    val noCodes get() = local(
        "No active codes. Each new device needs its own code.",
        "暂无有效配对码。每台新设备需要一个配对码。",
        "尚無有效配對碼。每台新裝置需要一個配對碼。"
    )
    val addCode get() = local("Add pairing code", "添加配对码", "新增配對碼")
    val revokeCode get() = local("Revoke this code", "撤销此配对码", "撤銷此配對碼")
    val deleteUser get() = local("Delete user", "删除用户", "刪除使用者")
    val retryRefresh get() = local(
        "Couldn’t complete the action. Refresh and try again.",
        "操作未完成，请刷新后重试。",
        "操作未完成，請重新整理後再試。"
    )
    val revokeCodeTitle get() = local("Revoke pairing code?", "撤销配对码？", "撤銷配對碼？")
    val revokeCodeDetails get() = local(
        "The QR code and pairing code will expire immediately. Paired devices won’t be affected.",
        "此二维码和配对码将立即失效，不影响已经配对的设备。",
        "此 QR Code 和配對碼將立即失效，不影響已配對的裝置。"
    )
    val deleteUserTitle get() = local("Delete user?", "删除用户？", "刪除使用者？")
    fun deleteUserDetails(name: String) = local(
        "Deleting “${name}” revokes all their devices, pairing codes and MCP keys. This can’t be undone.",
        "删除「${name}」后，该用户的设备、配对码和 MCP 密钥将全部失效，无法撤销。",
        "刪除「${name}」後，該使用者的裝置、配對碼和 MCP 金鑰將全部失效，且無法復原。"
    )
    val confirmDelete get() = local("Delete", "确认删除", "確認刪除")
    val pairingQr get() = local("Pairing QR code", "配对二维码", "配對 QR Code")
    fun replaceLabel(device: String) = local("Replace device · ${device}", "替换设备 · ${device}", "替換裝置 · ${device}")
    fun expires(time: String) = local("Single use · Expires ${time}", "仅限一次 · ${time} 到期", "僅限一次 · ${time} 到期")
    val codeCopied get() = local("Pairing code copied", "已复制配对码", "已複製配對碼")
    val copyCode get() = local("Copy pairing code", "复制配对码", "複製配對碼")

    // Server updates
    val unknownVersion get() = local(
        "Couldn’t verify the new version. Check again later.",
        "暂时无法确认新版本，请稍后重新检查。",
        "暫時無法確認新版本，請稍後重新檢查。"
    )
    val offline get() = local(
        "Couldn’t reach the server. Check your connection and try again.",
        "无法连接服务器，请检查网络后重试。",
        "無法連線至伺服器，請檢查網路後重試。"
    )
    val adminRequired get() = local("An administrator device is required.", "需要管理员设备权限。", "需要管理員裝置權限。")
    val updateUnsupported get() = local(
        "This server doesn’t support online updates. Install a supported version manually first.",
        "此后端还不支持在线更新，请先手动安装支持更新的版本。",
        "此後端尚未支援線上更新，請先手動安裝支援更新的版本。"
    )
    val checkAgain get() = local(
        "Version or installation status changed. Check again.",
        "版本或安装状态已变化，请重新检查。",
        "版本或安裝狀態已變更，請重新檢查。"
    )
    val releasesError get() = local(
        "Couldn’t fetch release information. Try again later.",
        "无法获取发布信息，请稍后重试。",
        "無法取得發行資訊，請稍後重試。"
    )
    val updated get() = local("Update complete. Reconnected to the server.", "更新完成，服务已重新连接。", "更新完成，已重新連線至服務。")
    val updatesDisabled get() = local("Online updates are disabled on this server.", "此服务器未启用在线更新。", "此伺服器未啟用線上更新。")
    val rollback get() = local(
        "The new version couldn’t start. The previous version was restored.",
        "新版启动失败，已恢复上一个版本。",
        "新版啟動失敗，已還原上一個版本。"
    )
    val downloadError get() = local(
        "Download or verification failed. The current version is unchanged.",
        "下载或校验失败，已保留当前版本。",
        "下載或驗證失敗，已保留目前版本。"
    )
    val restartHint get() = local(
        "The server will restart briefly. WingBell reconnects automatically.",
        "安装时服务会短暂重启，完成后自动重连。",
        "安裝時服務會短暫重新啟動，完成後自動重新連線。"
    )
    val latestRelease get() = local("You have the latest stable release.", "已是最新正式版。", "已是最新正式版。")
    val noRelease get() = local("No stable release available yet.", "还没有可用的正式版。", "尚無可用的正式版。")
    val downloading get() = local("Downloading and verifying the update…", "正在下载并校验安装包…", "正在下載並驗證安裝套件…")
    val waitingForServer get() = local("Waiting to reconnect…", "正在等待服务重新连接…", "正在等待服務重新連線…")
    val checkingGitHub get() = local("Checking GitHub releases…", "正在检查 GitHub 正式版…", "正在檢查 GitHub 正式版…")
    val serverUpdate get() = local("Server update", "后端更新", "後端更新")
    val serverName get() = local("WingBell server", "羽铃服务端", "羽鈴伺服器")
    fun currentVersion(version: String, arch: String) = local(
        "Current  ${version}    ${arch}",
        "当前版本  ${version}    ${arch}",
        "目前版本  ${version}    ${arch}"
    )
    fun latestVersion(version: String) = local("Latest  ${version}", "最新版本  ${version}", "最新版本  ${version}")
    fun updateTo(version: String) = local("Update to ${version}", "更新到 ${version}", "更新至 ${version}")
    val recheck get() = local("Check again", "重新检查", "重新檢查")

    // Message content
    val imageLabel get() = "[$image]"
    val today get() = local("Today", "今天", "今天")
    val yesterday get() = local("Yesterday", "昨天", "昨天")
    val image get() = local("Image", "图片", "圖片")
    val httpsOnly get() = local(" (HTTPS images only)", "（仅支持 HTTPS 图片）", "（僅支援 HTTPS 圖片）")
    val loadImage get() = local("Tap to load image", "点按加载图片", "點按載入圖片")
    val retryImage get() = local("Couldn’t load image. Tap to retry.", "加载失败，点按重试", "載入失敗，點按重試")
    val inlineImage get() = local("Embedded image", "内嵌图片", "內嵌圖片")
    val missingImage get() = local("Embedded image unavailable", "内嵌图片不可用", "內嵌圖片無法使用")

    // Timeline and search
    val search get() = local("Search", "搜索", "搜尋")
    val refreshing get() = local("Refreshing…", "正在刷新", "正在重新整理")
    val upToDate get() = local("Up to date", "已到最新", "已是最新")
    val refreshFailed get() = local("Refresh failed. Try again.", "刷新失败，请重试", "重新整理失敗，請重試")
    fun selectedMessages(count: Int) = local("Selected · ${count}", "已选 ${count} 条", "已選 ${count} 則")
    val searchPending get() = local("Search pending messages", "搜索待回复消息", "搜尋待回覆訊息")
    val searchSettings get() = local("Search settings", "搜索设置", "搜尋設定")
    val noMatchingSettings get() = local("No matching settings", "没有找到匹配的设置", "找不到相符的設定")
    val searchChat get() = local("Search this chat", "搜索当前会话", "搜尋目前的對話")
    val noMatch get() = local("No matching messages", "没有找到匹配的消息", "找不到相符的訊息")
    val noPending get() = local("No pending replies", "暂无待回复的消息", "沒有待回覆的訊息")
    val groupCreated get() = local("Group created", "群聊已创建", "群組已建立")
    val noChats get() = local("No chats yet", "暂无会话", "尚無對話")
    val tryDate get() = local("Change or clear the date filter", "更换日期或清除日期筛选", "更換日期或清除日期篩選")
    val tryKeyword get() = local("Try another keyword", "换个关键词试试", "換個關鍵字試試")
    val pairHint get() = local("Pair a device to receive messages", "配对设备以获取消息", "配對裝置以接收訊息")
    val pullDown get() = local("Pull down to refresh", "下拉刷新", "下拉重新整理")
    val lastResult get() = local("Last result", "回到末条", "回到最後一筆")
    val latest get() = local("Jump to latest", "回到最新", "回到最新")
    val releaseRefresh get() = local("Release to refresh", "松开刷新", "放開即可重新整理")
    val pullUp get() = local("Pull up to refresh", "上拉刷新", "上拉重新整理")
    val ok get() = local("OK", "确定", "確定")
    val clear get() = local("Clear", "清除", "清除")
    fun results(count: Int) = local("Results · ${count}", "共 ${count} 条结果", "共 ${count} 筆結果")
    val received get() = local("Received", "已收到", "已收到")
    val notReceived get() = local("Pending", "待接收", "待接收")
    val noPickups get() = local("No one has received this yet", "暂时无人接收", "暫時無人接收")
    val pickupsUnavailable get() = local(
        "The server has no details for this message.",
        "服务器未提供这条消息的接收记录",
        "伺服器未提供這則訊息的接收記錄"
    )
    val pickupsExpired get() = local(
        "The server copy has expired.", "服务器上的消息已过期", "伺服器上的訊息已過期"
    )
    val unknownMember get() = local("Former member", "原群成员", "原群組成員")
    val sentTo get() = local("to", "发给", "傳送給")
    val checked get() = local("Selected", "已选中", "已選取")
    val unchecked get() = local("Not selected", "未选中", "未選取")
    val answered get() = local("Answered", "已回复", "已回覆")
    val oldQuestion get() = local("Past question", "历史问题", "歷史問題")
    val replying get() = local("Replying", "正在回复", "正在回覆")
    val tapReply get() = local("Tap to reply", "点击回复", "點按回覆")
    val urgent get() = local("Urgent", "紧急", "緊急")
    val important get() = local("Important", "重要", "重要")

    // Camera
    val cameraHint get() = local(
        "Allow camera access to scan, or choose a photo.",
        "允许使用相机即可扫码，也可以从相册选取",
        "允許使用相機即可掃描，也可以從相簿選取"
    )
    val cameraUnavailable get() = local(
        "Camera unavailable. Choose a photo instead.",
        "相机不可用，请从相册选取",
        "相機無法使用，請從相簿選取"
    )
    val openSettings get() = local("Open settings", "打开设置", "開啟設定")
    val choosePhoto get() = local("Choose a photo", "从相册选取", "從相簿選取")

    // Settings
    val pairing get() = local("Device pairing", "设备配对", "裝置配對")
    val pairAgain get() = local("Pair again", "重新配对", "重新配對")
    val pair get() = local("Pair device", "配对设备", "配對裝置")
    val keepHistory get() = local("Switch connections and keep your history", "保留本机记录并更换连接", "保留本機記錄並更換連線")
    val scanHint get() = local(
        "Scan a QR code or enter a server address and pairing code",
        "扫描二维码或输入服务器地址和配对码",
        "掃碼或輸入伺服器位址和配對碼"
    )
    val unpair get() = local("Unpair", "解除配对", "解除配對")
    val access get() = local("Account and access", "账号与访问", "帳號與存取權限")
    val deviceHint get() = local("View paired devices and remove old ones", "查看已配对设备，移除旧设备", "查看已配對裝置，移除舊裝置")
    val usersHint get() = local("Manage users, devices and pairing codes", "管理用户、设备和配对码", "管理使用者、裝置和配對碼")
    val myKeysHint get() = local("Create and revoke your keys", "创建和撤销我的密钥", "建立和撤銷我的金鑰")
    val notifications get() = local("Messages and notifications", "消息与通知", "訊息與通知")
    val allowed get() = local("Notifications allowed", "系统通知已允许", "已允許系統通知")
    val denied get() = local("Notifications not allowed", "系统通知未授权", "尚未允許系統通知")
    val receiving get() = local("Receive messages via WingBell’s background service", "通过羽铃后台服务接收消息", "透過羽鈴背景服務接收訊息")
    val noPush get() = local(
        "Push unavailable. Open the app to sync.",
        "暂无可用系统推送通道，打开应用时可同步",
        "暫無可用的系統推播管道，開啟應用程式時可同步"
    )
    val liveUpdates get() = local("Live updates", "实时更新设置", "即時更新設定")
    val banners get() = local("Banners and quick replies", "横幅与快捷回复设置", "橫幅與快速回覆設定")
    val privateMode get() = local("Hide notification content", "隐藏通知正文", "隱藏通知內容")
    val privateHint get() = local("Show message content only in the inbox", "只在收件箱显示消息内容", "只在收件匣顯示訊息內容")
    val checkPush get() = local("Check push services again", "重新检测推送通道", "重新檢查推播管道")
    val battery get() = local("Ignore battery optimization", "忽略电池优化", "忽略電池最佳化")
    val batteryHint get() = local(
        "Allow background delivery in system settings",
        "在系统设置中允许羽铃在后台接收消息",
        "在系統設定中允許羽鈴在背景接收訊息"
    )
    val server get() = local("Server", "服务器", "伺服器")
    val serverHint get() = local("Check for and install the latest stable release", "检查并安装最新正式版", "檢查並安裝最新正式版")
    val online get() = local("Connected", "实时连接正常", "即時連線正常")
    val notOnline get() = local("Disconnected", "实时连接已断开", "即時連線已中斷")
    val revoked get() = local("Device access revoked", "设备权限已撤销", "裝置權限已撤銷")
    val history get() = local("Local history", "本机历史", "本機歷史記錄")
    val storage get() = local("Storage", "存储管理", "儲存空間管理")
    val storageHint get() = local(
        "Synced messages stay on this device after they expire on the server. Storage includes images and database overhead.",
        "已同步的消息在服务器过期后仍保留在本机。占用空间包含内嵌图片和数据库文件开销。",
        "已同步的訊息在伺服器到期後仍保留在本機。儲存空間包含內嵌圖片和資料庫檔案開銷。"
    )
    val currentHistory get() = local("Current pairing", "当前配对", "目前配對")
    val clearHistory get() = local("Clear messages", "清空消息", "清空訊息")
    fun storageSize(count: Int, size: String) = local(
        "$count messages · $size", "$count 条消息 · $size", "$count 則訊息 · $size"
    )
    fun confirmClear(id: String) = local(
        "Permanently clear messages and embedded images for $id on this device? Pairing, groups and copies on the server and other devices will remain. Sync will not restore cleared messages.",
        "永久清空本机配对 $id 的消息及内嵌图片？配对、群组、服务器和其他设备上的记录会保留。清空后无法通过刷新恢复。",
        "永久清空本機配對 $id 的訊息與內嵌圖片？配對、群組、伺服器和其他裝置上的記錄會保留。清空後無法透過重新整理復原。"
    )
    val app get() = local("App", "应用", "應用程式")
    val about get() = local("About", "关于", "關於")
    val newVersion get() = local("Update available", "有新版本", "有新版本")
    val unpairTitle get() = local("Unpair this device?", "解除配对？", "解除配對？")
    val unpairDetails get() = local(
        "You’ll stop receiving new messages. You can still view, search and delete messages saved here.",
        "将停止接收新消息。已保存在本机的消息仍可查看、搜索和删除。",
        "將停止接收新訊息。已儲存在本機的訊息仍可查看、搜尋及刪除。"
    )
    val unreachable get() = local("Can’t reach the server", "无法联系服务器", "無法連線至伺服器")
    val localUnpairDetails get() = local(
        "Unpairing locally keeps your history. Your device credentials may still be valid on the server.",
        "仅在本机解除会保留历史消息。服务器上的设备凭据可能仍然有效。",
        "僅在本機解除配對會保留歷史訊息。伺服器上的裝置憑證可能仍然有效。"
    )
    val localUnpair get() = local("Unpair locally", "仅在本机解除", "僅在本機解除")
    val saveFailed get() = local("Couldn’t save. Try again later.", "保存失败，请稍后重试", "儲存失敗，請稍後重試")
    val refresh get() = local("Refresh", "刷新", "重新整理")
    val historyError get() = local("Couldn’t load local history.", "无法读取本机历史", "無法讀取本機歷史記錄")

    // About
    val checking get() = local("Checking for updates…", "正在检查更新…", "正在檢查更新…")
    val download get() = local("Download update", "下载更新", "下載更新")
    val checkUpdates get() = local("Check for updates", "检查更新", "檢查更新")
    fun versions(current: String, latest: String) = local(
        "Current ${current} · Latest ${latest}",
        "当前 ${current} · 最新 ${latest}",
        "目前 ${current} · 最新 ${latest}"
    )
    val checkError get() = local("Check failed. Tap to retry.", "检查失败，点按重试", "檢查失敗，點按重試")
    val latestApp get() = local("You’re up to date", "已是最新版本", "已是最新版本")
    val browserError get() = local(
        "Couldn’t open the browser. Check releases on the project page.",
        "无法打开浏览器，请从项目地址查看发布版本",
        "無法開啟瀏覽器，請從專案網址查看發行版本"
    )
    val project get() = local("Project page", "项目地址", "專案網址")
    val linkCopied get() = local("Link copied", "链接已复制", "已複製連結")
    val copyHint get() = local(
        "Couldn’t open the browser. Press and hold to copy the link.",
        "无法打开浏览器，请长按复制链接",
        "無法開啟瀏覽器，請長按複製連結"
    )
    val licenses get() = local("Open source licenses", "开源许可", "開放原始碼授權")

    // Pairing
    val invalidCode get() = local("Invalid or expired pairing code", "配对码无效或已过期", "配對碼無效或已過期")
    fun tunnelError(status: Int) = local(
        "Server or tunnel unavailable (${status})",
        "服务器或临时通道不可用（${status}）",
        "伺服器或臨時通道無法使用（${status}）"
    )
    val pairError get() = local(
        "Couldn’t pair. Check your connection and server address.",
        "无法配对，请检查网络和服务器地址",
        "無法配對，請檢查網路和伺服器位址"
    )
    val pairAgainTitle get() = local("Pair again?", "重新配对？", "重新配對？")
    val pairAgainDetails get() = local(
        "Pairing with a new server replaces the current connection. Your history will stay on this device.",
        "新配对成功后将解除本机原有配对，历史消息会保留。",
        "新配對成功後將解除本機原有配對，歷史訊息會保留。"
    )
    val continuePairing get() = local("Continue", "继续配对", "繼續配對")
    val connect get() = local("Connect to server", "连接服务器", "連線至伺服器")
    val skip get() = local("Skip", "跳过", "略過")
    val scanQr get() = local("Scan pairing QR code", "扫描配对二维码", "掃描配對 QR Code")
    val manual get() = local("Or enter manually", "或手动填写", "或手動輸入")
    val serverAddress get() = local("Server address", "服务器地址", "伺服器位址")
    val checkPairing get() = local(
        "Check the HTTPS address and pairing code.",
        "请检查 HTTPS 地址和配对码",
        "請檢查 HTTPS 位址和配對碼"
    )
    val connecting get() = local("Pairing…", "正在配对…", "正在配對…")
    val confirmPair get() = local("Pair", "确认配对", "確認配對")
    val verifyAddress get() = local(
        "Verify the server address first. Your permissions are detected after pairing.",
        "请先核对服务器地址。配对成功后自动识别权限。",
        "請先核對伺服器位址。配對成功後會自動辨識權限。"
    )

    // Inbox
    val defaultChat get() = local("Default chat", "默认会话", "預設對話")
    fun memberCount(count: Int) = local("Members · ${count} · ", "${count} 位成员 · ", "${count} 位成員 · ")
    val group get() = local("Group", "群聊", "群組")
    val retry get() = local("Retry", "重试", "重試")
    val messageGone get() = local("Message deleted or expired", "消息已删除或已过期", "訊息已刪除或已過期")
    val webOnly get() = local(
        "Only HTTP and HTTPS links are supported.",
        "仅支持 HTTP 和 HTTPS 网页链接",
        "僅支援 HTTP 和 HTTPS 網頁連結"
    )
    val linkError get() = local("Couldn’t open the link", "无法打开链接", "無法開啟連結")
    val copyLink get() = local("Copy link", "复制链接", "複製連結")
    val messageChanged get() = local("Message updated or removed", "消息已更新或已移除", "訊息已更新或已移除")
    fun deletedMessages(count: Int) = local("Messages deleted · ${count}", "已删除 ${count} 条消息", "已刪除 ${count} 則訊息")
    fun deletedChats(count: Int) = local("Chats deleted · ${count}", "已删除 ${count} 个会话", "已刪除 ${count} 個對話")
    val partialRestore get() = local(
        "Some messages were cleared or replaced by newer updates.",
        "部分消息已被清空或有了新进度",
        "部分訊息已被清空或有了新進度"
    )
    val undoFailed get() = local("Couldn’t restore. Check available storage.", "恢复失败，请检查存储空间", "還原失敗，請檢查儲存空間")
    val deleteFailed get() = local("Couldn’t delete. Check available storage.", "删除失败，请检查存储空间", "刪除失敗，請檢查儲存空間")
    fun theseChats(count: Int) = local("the selected chats (${count})", "这 ${count} 个会话", "這 ${count} 個對話")
    fun selectedChats(count: Int) = local("Selected chats · ${count}", "已选 ${count} 个会话", "已選 ${count} 個對話")
    val deleteChatsTitle get() = local("Delete chats?", "删除会话？", "刪除對話？")
    fun deleteChatsDetails(names: String, count: Int) = local(
        "Remove messages from ${names} on this device (${count} total)? Copies on the server will remain.",
        "将从本机删除${names}中的 ${count} 条消息。服务器上的记录会保留。",
        "將從本機刪除${names}中的 ${count} 則訊息。伺服器上的記錄會保留。"
    )
    val deleteChat get() = local("Delete chat", "删除会话", "刪除對話")

    // Background delivery
    val powerTitle get() = local("Don’t miss messages", "避免错过消息", "避免錯過訊息")
    val powerDetails get() = local(
        "In WingBell’s battery settings, allow unrestricted background activity for timely messages and task updates. This may use more battery.",
        "请在羽铃的「耗电管理」或「电池」中选择「完全允许后台行为」或「不受限制」。这有助于及时收到消息和任务进度，但可能会增加耗电。",
        "請在羽鈴的「耗電管理」或「電池」中選擇「完全允許背景活動」或「不受限制」。這有助於即時收到訊息和工作進度，但可能會增加耗電。"
    )
    val powerHint get() = local(
        "Press and hold the WingBell icon, then open App info to allow background activity.",
        "请长按羽铃图标，进入「应用详情」设置后台运行权限",
        "請長按羽鈴圖示，進入「應用程式資訊」設定背景執行權限"
    )
    val goSettings get() = local("Open settings", "去设置", "前往設定")
    val notNow get() = local("Not now", "暂不设置", "暫不設定")
}
