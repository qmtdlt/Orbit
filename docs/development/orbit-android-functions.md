# Orbit 移动端函数对照

共 429 个 Swift 显式函数、54 个初始化方法和 49 个 SwiftUI 页面或组件入口。同名声明按源码顺序编号。

点击左右两列可跳到源码。逐函数链接用于定位实现，无法证明运行行为或视觉效果完全一致。属性、内联闭包、编译器合成方法和测试代码未单列。

平台差异和真机核对步骤见 [Android 开发说明](orbit-android.md)。源码增删后可在仓库根目录运行 `python3 apps/orbit-mobile/android/tools/function_map.py` 更新本表。

## AnswerText

增量处理回复、代码围栏、图片与项目内链接。Compose 用 AnnotatedString 绘制行内样式。

| iOS 声明 | Android 实现 |
| --- | --- |
| [`init · 1`](../../apps/orbit-mobile/ios/Orbit/AnswerText.swift#L12) | [`AnswerText.kt · AnswerText`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/AnswerText.kt#L143) |
| [`AnswerText.body`](../../apps/orbit-mobile/ios/Orbit/AnswerText.swift#L20) | [`AnswerText.kt · AnswerText`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/AnswerText.kt#L143) |
| [`init · 2`](../../apps/orbit-mobile/ios/Orbit/AnswerText.swift#L76) | [`AnswerText.kt · layout`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/AnswerText.kt#L92) |
| [`init · 3`](../../apps/orbit-mobile/ios/Orbit/AnswerText.swift#L84) | [`AnswerText.kt · AnswerLayouts`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/AnswerText.kt#L88) |
| [`prepare`](../../apps/orbit-mobile/ios/Orbit/AnswerText.swift#L89) | [`AnswerText.kt · prepare`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/AnswerText.kt#L93) |
| [`parts`](../../apps/orbit-mobile/ios/Orbit/AnswerText.swift#L99) | [`AnswerText.kt · parts`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/AnswerText.kt#L101) |
| [`init · 4`](../../apps/orbit-mobile/ios/Orbit/AnswerText.swift#L111) | [`AnswerText.kt · RenderedAnswer`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/AnswerText.kt#L108) |
| [`update`](../../apps/orbit-mobile/ios/Orbit/AnswerText.swift#L118) | [`AnswerText.kt · update`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/AnswerText.kt#L113) |
| [`init · 5`](../../apps/orbit-mobile/ios/Orbit/AnswerText.swift#L127) | [`AnswerText.kt · AnswerRenderer`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/AnswerText.kt#L103) |
| [`render · 1`](../../apps/orbit-mobile/ios/Orbit/AnswerText.swift#L129) | [`AnswerText.kt · render`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/AnswerText.kt#L104) |
| [`render · 2`](../../apps/orbit-mobile/ios/Orbit/AnswerText.swift#L144) | [`AnswerText.kt · render`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/AnswerText.kt#L43) |
| [`consume`](../../apps/orbit-mobile/ios/Orbit/AnswerText.swift#L163) | [`AnswerText.kt · consume`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/AnswerText.kt#L60) |
| [`finishPart`](../../apps/orbit-mobile/ios/Orbit/AnswerText.swift#L183) | [`AnswerText.kt · finishPart`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/AnswerText.kt#L68) |
| [`appendProse`](../../apps/orbit-mobile/ios/Orbit/AnswerText.swift#L195) | [`AnswerText.kt · appendProse`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/AnswerText.kt#L73) |

## Chat

会话读写、租约、流式回复、首条消息恢复、权限卡片和输入区。两个 iOS 版本的跟随滚动逻辑在 Compose 共享距离判断及回到底部按钮。

| iOS 声明 | Android 实现 |
| --- | --- |
| [`requiresIdle`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L16) | [`ChatModels.kt · requiresIdle`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatModels.kt#L13) |
| [`allowsSubmission`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L49) | [`ChatModels.kt · allowsSubmission`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatModels.kt#L36) |
| [`settingsForNextPrompt`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L61) | [`ChatModels.kt · settingsForNextPrompt`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatModels.kt#L41) |
| [`display`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L88) | [`ChatModels.kt · display`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatModels.kt#L55) |
| [`init · 1`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L108) | [`ChatModels.kt · SessionRestore`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatModels.kt#L67) |
| [`next`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L115) | [`ChatModels.kt · next`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatModels.kt#L69) |
| [`missing`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L126) | [`ChatModels.kt · missing`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatModels.kt#L77) |
| [`read`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L206) | [`ChatModels.kt · read`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatModels.kt#L122) |
| [`write`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L213) | [`ChatModels.kt · write`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatModels.kt#L126) |
| [`save`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L218) | [`ChatModels.kt · save`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatModels.kt#L127) |
| [`selectSetting`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L311) | [`Chat.kt · selectSetting`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt#L88) |
| [`transcriptProgress`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L362) | [`Chat.kt · transcriptProgress`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt#L113) |
| [`acceptSuggestionOnSpace`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L381) | [`Chat.kt · acceptSuggestionOnSpace`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt#L125) |
| [`init · 2`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L408) | [`Chat.kt · Chat`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt#L13) |
| [`showOutgoing`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L434) | [`Chat.kt · showOutgoing`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt#L139) |
| [`resolveOutgoing`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L441) | [`Chat.kt · resolveOutgoing`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt#L144) |
| [`clearPending`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L457) | [`Chat.kt · clearPending`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt#L153) |
| [`requestHistory`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L477) | [`Chat.kt · requestHistory`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt#L165) |
| [`follow`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L482) | [`Chat.kt · follow`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt#L168) |
| [`restoreNextSetting`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L639) | [`Chat.kt · restoreNextSetting`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt#L285) |
| [`stream`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L680) | [`Chat.kt · stream`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt#L313) |
| [`setWriter`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L774) | [`Chat.kt · setWriter`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt#L374) |
| [`acquireWriter`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L813) | [`Chat.kt · acquireWriter`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt#L398) |
| [`reportWriteError`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L844) | [`Chat.kt · reportWriteError`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt#L422) |
| [`openControls`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L857) | [`Chat.kt · openControls`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt#L430) |
| [`createSession`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L875) | [`Chat.kt · createSession`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt#L442) |
| [`close`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L888) | [`Chat.kt · close`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt#L450) |
| [`respond`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L923) | [`Chat.kt · respond`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt#L472) |
| [`queuedPreview`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L938) | [`Chat.kt · queuedPreview`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt#L486) |
| [`discardEdit`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L942) | [`Chat.kt · discardEdit`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt#L487) |
| [`restore`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L948) | [`Chat.kt · restore`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt#L492) |
| [`copyDraft`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L956) | [`Chat.kt · copyDraft`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt#L499) |
| [`finishDraftTransfer`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L972) | [`Chat.kt · finishDraftTransfer`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt#L503) |
| [`updateQueue`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L982) | [`Chat.kt · updateQueue`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt#L511) |
| [`send`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L1079) | [`Chat.kt · send`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt#L577) |
| [`retry`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L1114) | [`Chat.kt · retry`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt#L600) |
| [`discardRejected`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L1120) | [`Chat.kt · discardRejected`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt#L604) |
| [`beginSending`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L1126) | [`Chat.kt · beginSending`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt#L607) |
| [`deliver`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L1134) | [`Chat.kt · deliver`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt#L614) |
| [`perform`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L1206) | [`Chat.kt · perform`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Chat.kt#L666) |
| [`init · 3`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L1270) | [`ChatView.kt · ChatView`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatView.kt#L46) |
| [`ChatView.body`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L1281) | [`ChatView.kt · ChatView`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatView.kt#L46) |
| [`optionsPopover`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L1450) | [`ChatView.kt · optionsPopover`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatView.kt#L312) |
| [`finishDictation`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L1572) | [`ChatView.kt · finishDictation`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatView.kt#L77) |
| [`queueView`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L1661) | [`ChatQueue.kt · queueView`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatQueue.kt#L65) |
| [`applyQueueAction`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L1682) | [`ChatQueue.kt · applyQueueAction`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatQueue.kt#L70) |
| [`attachments`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L1694) | [`ChatAttachments.kt · attachments`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatAttachments.kt#L125) |
| [`choosePlugin`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L1711) | [`ChatPlugins.kt · choosePlugin`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatPlugins.kt#L33) |
| [`togglePlan`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L1722) | [`ChatPlugins.kt · togglePlan`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatPlugins.kt#L39) |
| [`InlinePermissionCard.body`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L1985) | [`ChatProgressView.kt · InlinePermissionCard`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatProgressView.kt#L128) |
| [`decisionButton`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L2072) | [`ChatProgressView.kt · decisionButton`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatProgressView.kt#L160) |
| [`reduce · 1`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L2113) | [`ChatAttachments.kt · reduce`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatAttachments.kt#L270) |
| [`init · 4`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L2125) | [`Transcript.kt · TranscriptPages`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Transcript.kt#L50) |
| [`history`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L2130) | [`Transcript.kt · history`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Transcript.kt#L53) |
| [`init · 5`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L2143) | [`Transcript.kt · TranscriptScrollMetrics`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Transcript.kt#L56) |
| [`LatestMessageButton.body`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L2161) | [`Transcript.kt · LatestMessageButton`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Transcript.kt#L72) |
| [`jumpToEnd`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L2183) | [`Transcript.kt · jumpToEnd`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Transcript.kt#L67) |
| [`body · 1`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L2191) | [`Transcript.kt · FollowChatEdge`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Transcript.kt#L78) |
| [`reduce · 2`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L2235) | [`Transcript.kt · reduce`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Transcript.kt#L60) |
| [`body · 2`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L2244) | [`Transcript.kt · FollowChatOverlay`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Transcript.kt#L113) |
| [`observe`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L2266) | [`Transcript.kt · observe`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Transcript.kt#L32) |
| [`pop`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L2281) | [`Transcript.kt · pop`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Transcript.kt#L42) |
| [`resetSpeech`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L2301) | [`Transcript.kt · resetSpeech`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Transcript.kt#L126) |
| [`progressRow`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L2307) | [`ChatProgressView.kt · progressRow`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatProgressView.kt#L73) |
| [`messageImages`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L2314) | [`Transcript.kt · messageImages`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Transcript.kt#L158) |
| [`rows`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L2321) | [`Transcript.kt · rows`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Transcript.kt#L164) |
| [`Transcript.body`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L2370) | [`Transcript.kt · Transcript`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Transcript.kt#L117) |
| [`ReplyActions.body`](../../apps/orbit-mobile/ios/Orbit/Chat.swift#L2455) | [`Transcript.kt · ReplyActions`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Transcript.kt#L204) |

## ChatAttachments

文件选择、拍摄、剪贴板和截图通过 Android 内容提供程序与 Activity Result API 接入。

| iOS 声明 | Android 实现 |
| --- | --- |
| [`DraftAttachmentsView.body`](../../apps/orbit-mobile/ios/Orbit/ChatAttachments.swift#L16) | [`ChatAttachments.kt · DraftAttachmentsView`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatAttachments.kt#L87) |
| [`read`](../../apps/orbit-mobile/ios/Orbit/ChatAttachments.swift#L57) | [`ChatAttachments.kt · read`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatAttachments.kt#L62) |
| [`init · 1`](../../apps/orbit-mobile/ios/Orbit/ChatAttachments.swift#L93) | [`ChatAttachments.kt · AttachmentMenuLabel`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatAttachments.kt#L279) |
| [`AttachmentMenuLabel.body`](../../apps/orbit-mobile/ios/Orbit/ChatAttachments.swift#L99) | [`ChatAttachments.kt · AttachmentMenuLabel`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatAttachments.kt#L279) |
| [`ChatAttachmentPicker.body`](../../apps/orbit-mobile/ios/Orbit/ChatAttachments.swift#L141) | [`ChatAttachments.kt · ChatAttachmentPicker`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatAttachments.kt#L226) |
| [`presenting`](../../apps/orbit-mobile/ios/Orbit/ChatAttachments.swift#L254) | [`ChatAttachments.kt · presenting`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatAttachments.kt#L201) |
| [`open`](../../apps/orbit-mobile/ios/Orbit/ChatAttachments.swift#L260) | [`ChatAttachments.kt · open`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatAttachments.kt#L216) |
| [`openCamera`](../../apps/orbit-mobile/ios/Orbit/ChatAttachments.swift#L265) | [`ChatAttachments.kt · openCamera`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatAttachments.kt#L182) |
| [`paste`](../../apps/orbit-mobile/ios/Orbit/ChatAttachments.swift#L283) | [`ChatAttachments.kt · paste`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatAttachments.kt#L194) |
| [`addScreenshot`](../../apps/orbit-mobile/ios/Orbit/ChatAttachments.swift#L299) | [`ChatAttachments.kt · addScreenshot`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatAttachments.kt#L200) |
| [`importItems`](../../apps/orbit-mobile/ios/Orbit/ChatAttachments.swift#L316) | [`ChatAttachments.kt · importItems`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatAttachments.kt#L133) |
| [`append`](../../apps/orbit-mobile/ios/Orbit/ChatAttachments.swift#L341) | [`ChatAttachments.kt · append`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatAttachments.kt#L110) |
| [`makeCoordinator`](../../apps/orbit-mobile/ios/Orbit/ChatAttachments.swift#L359) | [`ChatAttachments.kt · makeCoordinator`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatAttachments.kt#L170) |
| [`makeUIViewController`](../../apps/orbit-mobile/ios/Orbit/ChatAttachments.swift#L361) | [`ChatAttachments.kt · makeUIViewController`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatAttachments.kt#L174) |
| [`updateUIViewController`](../../apps/orbit-mobile/ios/Orbit/ChatAttachments.swift#L370) | [`ChatAttachments.kt · updateUIViewController`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatAttachments.kt#L178) |
| [`init · 2`](../../apps/orbit-mobile/ios/Orbit/ChatAttachments.swift#L374) | [`ChatAttachments.kt · makeCoordinator`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatAttachments.kt#L170) |
| [`imagePickerControllerDidCancel`](../../apps/orbit-mobile/ios/Orbit/ChatAttachments.swift#L375) | [`ChatAttachments.kt · imagePickerControllerDidCancel`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatAttachments.kt#L157) |
| [`imagePickerController`](../../apps/orbit-mobile/ios/Orbit/ChatAttachments.swift#L376) | [`ChatAttachments.kt · imagePickerController`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatAttachments.kt#L161) |

## ChatDictation

录制 M4A，由已配对的 Core 转写。Android 13 及以上可在本机识别服务支持时重试录音。

| iOS 声明 | Android 实现 |
| --- | --- |
| [`audio`](../../apps/orbit-mobile/ios/Orbit/ChatDictation.swift#L13) | [`ChatDictation.kt · audio`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatDictation.kt#L32) |
| [`begin`](../../apps/orbit-mobile/ios/Orbit/ChatDictation.swift#L34) | [`ChatDictation.kt · begin`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatDictation.kt#L87) |
| [`startRecording`](../../apps/orbit-mobile/ios/Orbit/ChatDictation.swift#L56) | [`ChatDictation.kt · startRecording`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatDictation.kt#L95) |
| [`finish`](../../apps/orbit-mobile/ios/Orbit/ChatDictation.swift#L103) | [`ChatDictation.kt · finish`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatDictation.kt#L128) |
| [`transcribe`](../../apps/orbit-mobile/ios/Orbit/ChatDictation.swift#L141) | [`ChatDictation.kt · transcribe`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatDictation.kt#L158) |
| [`recognize`](../../apps/orbit-mobile/ios/Orbit/ChatDictation.swift#L161) | [`ChatDictation.kt · recognize`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatDictation.kt#L165) |
| [`stopCapture`](../../apps/orbit-mobile/ios/Orbit/ChatDictation.swift#L203) | [`ChatDictation.kt · stopCapture`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatDictation.kt#L209) |
| [`interrupt`](../../apps/orbit-mobile/ios/Orbit/ChatDictation.swift#L214) | [`ChatDictation.kt · interrupt`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatDictation.kt#L213) |
| [`cancel`](../../apps/orbit-mobile/ios/Orbit/ChatDictation.swift#L225) | [`ChatDictation.kt · cancel`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatDictation.kt#L229) |
| [`ChatDictationBar.body`](../../apps/orbit-mobile/ios/Orbit/ChatDictation.swift#L243) | [`ChatDictation.kt · ChatDictationBar`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatDictation.kt#L231) |
| [`RecordingWaveform.body`](../../apps/orbit-mobile/ios/Orbit/ChatDictation.swift#L310) | [`ChatDictation.kt · RecordingWaveform`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatDictation.kt#L266) |

## ChatImages

ImageDecoder 处理方向和缩放，Coil 负责显示。Compose 直接创建缩放视图，Swift 中始终返回 nil 的 NSCoder 初始化没有单独的归档入口。

| iOS 声明 | Android 实现 |
| --- | --- |
| [`init · 1`](../../apps/orbit-mobile/ios/Orbit/ChatImages.swift#L15) | [`ChatImages.kt · queued`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatImages.kt#L47) |
| [`init · 2`](../../apps/orbit-mobile/ios/Orbit/ChatImages.swift#L28) | [`ChatImages.kt · fromBytes`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatImages.kt#L54) |
| [`init · 3`](../../apps/orbit-mobile/ios/Orbit/ChatImages.swift#L32) | [`ChatImages.kt · read`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatImages.kt#L55) |
| [`init · 4`](../../apps/orbit-mobile/ios/Orbit/ChatImages.swift#L36) | [`ChatImages.kt · fromSource`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatImages.kt#L78) |
| [`init · 5`](../../apps/orbit-mobile/ios/Orbit/ChatImages.swift#L46) | [`ChatImages.kt · capture`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatImages.kt#L74) |
| [`init · 6`](../../apps/orbit-mobile/ios/Orbit/ChatImages.swift#L59) | [`ChatImages.kt · fromPreview`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatImages.kt#L88) |
| [`DraftImagePreview.body`](../../apps/orbit-mobile/ios/Orbit/ChatImages.swift#L73) | [`ChatImages.kt · DraftImagePreview`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatImages.kt#L228) |
| [`RecentScreenshotButton.body`](../../apps/orbit-mobile/ios/Orbit/ChatImages.swift#L113) | [`ChatAttachments.kt · RecentScreenshotButton`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatAttachments.kt#L291) |
| [`init · 7`](../../apps/orbit-mobile/ios/Orbit/ChatImages.swift#L202) | [`ChatImages.kt · Asset`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatImages.kt#L98) |
| [`init · 8`](../../apps/orbit-mobile/ios/Orbit/ChatImages.swift#L219) | [`ChatImages.kt · ChatImageStore`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatImages.kt#L97) |
| [`invalidate`](../../apps/orbit-mobile/ios/Orbit/ChatImages.swift#L224) | [`ChatImages.kt · invalidate`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatImages.kt#L110) |
| [`cached`](../../apps/orbit-mobile/ios/Orbit/ChatImages.swift#L231) | [`ChatImages.kt · cached`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatImages.kt#L116) |
| [`load`](../../apps/orbit-mobile/ios/Orbit/ChatImages.swift#L239) | [`ChatImages.kt · load`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatImages.kt#L118) |
| [`ConversationImage.body`](../../apps/orbit-mobile/ios/Orbit/ChatImages.swift#L288) | [`ChatImages.kt · ConversationImage`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatImages.kt#L153) |
| [`ChatImageSheet.body`](../../apps/orbit-mobile/ios/Orbit/ChatImages.swift#L356) | [`ChatImages.kt · ChatImageSheet`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatImages.kt#L218) |
| [`makeUIView`](../../apps/orbit-mobile/ios/Orbit/ChatImages.swift#L371) | [`ChatImages.kt · makeUIView`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatImages.kt#L207) |
| [`updateUIView`](../../apps/orbit-mobile/ios/Orbit/ChatImages.swift#L373) | [`ChatImages.kt · updateUIView`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatImages.kt#L179) |
| [`init · 9`](../../apps/orbit-mobile/ios/Orbit/ChatImages.swift#L385) | [`ChatImages.kt · ImageViewport`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatImages.kt#L173) |
| [`init · 10`](../../apps/orbit-mobile/ios/Orbit/ChatImages.swift#L400) | [`ChatImages.kt · makeUIView`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatImages.kt#L207) |
| [`layoutSubviews`](../../apps/orbit-mobile/ios/Orbit/ChatImages.swift#L402) | [`ChatImages.kt · layoutSubviews`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatImages.kt#L185) |
| [`viewForZooming`](../../apps/orbit-mobile/ios/Orbit/ChatImages.swift#L419) | [`ChatImages.kt · viewForZooming`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatImages.kt#L201) |
| [`toggleZoom`](../../apps/orbit-mobile/ios/Orbit/ChatImages.swift#L421) | [`ChatImages.kt · toggleZoom`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatImages.kt#L197) |

## ChatPlugins

| iOS 声明 | Android 实现 |
| --- | --- |
| [`ChatPluginsSheet.body`](../../apps/orbit-mobile/ios/Orbit/ChatPlugins.swift#L28) | [`ChatPlugins.kt · ChatPluginsSheet`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatPlugins.kt#L51) |
| [`matches`](../../apps/orbit-mobile/ios/Orbit/ChatPlugins.swift#L132) | [`ChatPlugins.kt · matches`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatPlugins.kt#L56) |
| [`insert`](../../apps/orbit-mobile/ios/Orbit/ChatPlugins.swift#L136) | [`ChatPlugins.kt · insert`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatPlugins.kt#L57) |
| [`PluginRow.body`](../../apps/orbit-mobile/ios/Orbit/ChatPlugins.swift#L150) | [`ChatPlugins.kt · PluginRow`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatPlugins.kt#L103) |

## ChatProgressView

| iOS 声明 | Android 实现 |
| --- | --- |
| [`ChatProgressView.body`](../../apps/orbit-mobile/ios/Orbit/ChatProgressView.swift#L19) | [`ChatProgressView.kt · ChatProgressView`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatProgressView.kt#L77) |
| [`planIcon`](../../apps/orbit-mobile/ios/Orbit/ChatProgressView.swift#L130) | [`ChatProgressView.kt · planIcon`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatProgressView.kt#L49) |
| [`thoughtDetails`](../../apps/orbit-mobile/ios/Orbit/ChatProgressView.swift#L139) | [`ChatProgressView.kt · thoughtDetails`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatProgressView.kt#L69) |
| [`ProgressText.body`](../../apps/orbit-mobile/ios/Orbit/ChatProgressView.swift#L196) | [`ChatProgressView.kt · ProgressText`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatProgressView.kt#L62) |
| [`TextHighlight.body`](../../apps/orbit-mobile/ios/Orbit/ChatProgressView.swift#L214) | [`ChatProgressView.kt · TextHighlight`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatProgressView.kt#L54) |

## ChatQueue

| iOS 声明 | Android 实现 |
| --- | --- |
| [`init`](../../apps/orbit-mobile/ios/Orbit/ChatQueue.swift#L34) | [`ChatQueue.kt · QueuedAttachments`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatQueue.kt#L39) |
| [`load`](../../apps/orbit-mobile/ios/Orbit/ChatQueue.swift#L43) | [`ChatQueue.kt · load`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatQueue.kt#L42) |
| [`check`](../../apps/orbit-mobile/ios/Orbit/ChatQueue.swift#L54) | [`ChatQueue.kt · check`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatQueue.kt#L46) |
| [`ChatQueueView.body`](../../apps/orbit-mobile/ios/Orbit/ChatQueue.swift#L88) | [`ChatQueue.kt · ChatQueueView`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatQueue.kt#L83) |
| [`row`](../../apps/orbit-mobile/ios/Orbit/ChatQueue.swift#L114) | [`ChatQueue.kt · row`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatQueue.kt#L99) |

## ChatTurn

| iOS 声明 | Android 实现 |
| --- | --- |
| [`startsNewTurn`](../../apps/orbit-mobile/ios/Orbit/ChatTurn.swift#L10) | [`ChatModels.kt · startsNewTurn`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatModels.kt#L106) |
| [`running`](../../apps/orbit-mobile/ios/Orbit/ChatTurn.swift#L119) | [`ChatTurn.kt · running`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatTurn.kt#L50) |
| [`record`](../../apps/orbit-mobile/ios/Orbit/ChatTurn.swift#L142) | [`ChatTurn.kt · record`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatTurn.kt#L66) |
| [`init`](../../apps/orbit-mobile/ios/Orbit/ChatTurn.swift#L153) | [`ChatTurn.kt · TranscriptProgress`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatTurn.kt#L70) |
| [`receive · 1`](../../apps/orbit-mobile/ios/Orbit/ChatTurn.swift#L217) | [`ChatTurn.kt · receive`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatTurn.kt#L100) |
| [`receive · 2`](../../apps/orbit-mobile/ios/Orbit/ChatTurn.swift#L257) | [`ChatTurn.kt · receive`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatTurn.kt#L127) |
| [`finish`](../../apps/orbit-mobile/ios/Orbit/ChatTurn.swift#L281) | [`ChatTurn.kt · finish`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatTurn.kt#L148) |
| [`reconcile`](../../apps/orbit-mobile/ios/Orbit/ChatTurn.swift#L289) | [`ChatTurn.kt · reconcile`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatTurn.kt#L151) |
| [`overlay`](../../apps/orbit-mobile/ios/Orbit/ChatTurn.swift#L300) | [`ChatTurn.kt · overlay`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ChatTurn.kt#L158) |

## CompletionNotifications

Android 使用系统通知权限、通知渠道和 WorkManager 查询已观察的任务。注册成功与失败指本机通知可用性，未接入 APNs 或 FCM。

| iOS 声明 | Android 实现 |
| --- | --- |
| [`application · 1`](../../apps/orbit-mobile/ios/Orbit/CompletionNotifications.swift#L14) | [`CompletionNotifications.kt · application`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/CompletionNotifications.kt#L78) |
| [`refresh`](../../apps/orbit-mobile/ios/Orbit/CompletionNotifications.swift#L19) | [`CompletionNotifications.kt · refresh`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/CompletionNotifications.kt#L81) |
| [`application · 2`](../../apps/orbit-mobile/ios/Orbit/CompletionNotifications.swift#L34) | [`CompletionNotifications.kt · registrationSucceeded`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/CompletionNotifications.kt#L87) |
| [`application · 3`](../../apps/orbit-mobile/ios/Orbit/CompletionNotifications.swift#L37) | [`CompletionNotifications.kt · registrationUnavailable`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/CompletionNotifications.kt#L92) |
| [`sync`](../../apps/orbit-mobile/ios/Orbit/CompletionNotifications.swift#L41) | [`CompletionNotifications.kt · sync`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/CompletionNotifications.kt#L112) |
| [`userNotificationCenter · 1`](../../apps/orbit-mobile/ios/Orbit/CompletionNotifications.swift#L69) | [`CompletionNotifications.kt · completed`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/CompletionNotifications.kt#L136) |
| [`userNotificationCenter · 2`](../../apps/orbit-mobile/ios/Orbit/CompletionNotifications.swift#L72) | [`CompletionNotifications.kt · userNotificationCenter`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/CompletionNotifications.kt#L139) |

## Connection

Keychain 由 Android Keystore 与加密文件代替。读请求和写请求分开管理。通知登记仅作用于本机。

| iOS 声明 | Android 实现 |
| --- | --- |
| [`query`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L16) | [`Vault.kt · query`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Vault.kt#L68) |
| [`load`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L21) | [`Vault.kt · load`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Vault.kt#L69) |
| [`read`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L24) | [`Vault.kt · read`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Vault.kt#L70) |
| [`save`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L35) | [`Vault.kt · save`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Vault.kt#L71) |
| [`remove · 1`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L47) | [`Vault.kt · remove`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Vault.kt#L72) |
| [`delete`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L48) | [`Vault.kt · delete`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Vault.kt#L73) |
| [`init · 1`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L64) | [`OrbitHTTP.kt · Invitation`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OrbitHTTP.kt#L16) |
| [`route`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L86) | [`OrbitHTTP.kt · route`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OrbitHTTP.kt#L34) |
| [`makeSession`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L93) | [`OrbitHTTP.kt · makeSession`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OrbitHTTP.kt#L40) |
| [`readTimeout`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L110) | [`OrbitHTTP.kt · readTimeout`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OrbitHTTP.kt#L48) |
| [`retryBody`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L123) | [`OrbitHTTP.kt · retryBody`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OrbitHTTP.kt#L58) |
| [`connectionMessage`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L130) | [`OrbitHTTP.kt · connectionMessage`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OrbitHTTP.kt#L61) |
| [`pair`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L142) | [`OrbitHTTP.kt · pair`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OrbitHTTP.kt#L70) |
| [`fetch · 1`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L147) | [`OrbitHTTP.kt · fetch`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OrbitHTTP.kt#L82) |
| [`init · 2`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L202) | [`ConnectionRouting.kt · forPath`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ConnectionRouting.kt#L79) |
| [`init · 3`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L213) | [`ConnectionRouting.kt · reader`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ConnectionRouting.kt#L96) |
| [`init · 4`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L221) | [`ConnectionRouting.kt · HostSessions`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ConnectionRouting.kt#L75) |
| [`checkReady`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L226) | [`ConnectionRouting.kt · checkReady`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ConnectionRouting.kt#L88) |
| [`reader`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L236) | [`ConnectionRouting.kt · reader`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ConnectionRouting.kt#L96) |
| [`retire`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L244) | [`ConnectionRouting.kt · retire`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ConnectionRouting.kt#L97) |
| [`cancelReads`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L248) | [`ConnectionRouting.kt · cancelReads`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ConnectionRouting.kt#L98) |
| [`init · 5`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L281) | [`Connection.kt · SessionPreferences`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt#L30) |
| [`remember`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L290) | [`Connection.kt · remember`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt#L34) |
| [`discardApproval`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L298) | [`Connection.kt · discardApproval`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt#L42) |
| [`init · 6`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L327) | [`Connection.kt · DeviceStore`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt#L49) |
| [`setBackgrounded`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L346) | [`Connection.kt · setBackgrounded`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt#L91) |
| [`scheduleRecovery`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L362) | [`Connection.kt · scheduleRecovery`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt#L106) |
| [`restore`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L372) | [`Connection.kt · restore`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt#L115) |
| [`add`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L396) | [`Connection.kt · add`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt#L133) |
| [`remove · 2`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L421) | [`Connection.kt · remove`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt#L151) |
| [`update`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L440) | [`Connection.kt · update`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt#L162) |
| [`reorder`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L463) | [`Connection.kt · reorder`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt#L170) |
| [`applyWorkspaceOrder`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L481) | [`Connection.kt · applyWorkspaceOrder`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt#L175) |
| [`init · 7`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L559) | [`Connection.kt · Connection`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt#L187) |
| [`discardCache`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L567) | [`Connection.kt · discardCache`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt#L229) |
| [`setPolicy`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L596) | [`Connection.kt · setPolicy`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt#L244) |
| [`reconnect`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L608) | [`Connection.kt · reconnect`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt#L251) |
| [`recoverConnection`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L618) | [`Connection.kt · recoverConnection`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt#L260) |
| [`suspendRouting`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L624) | [`Connection.kt · suspendRouting`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt#L261) |
| [`retryLANDiscovery`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L628) | [`Connection.kt · retryLANDiscovery`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt#L262) |
| [`replaceSessions`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L640) | [`Connection.kt · replaceSessions`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt#L266) |
| [`restoreAgents`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L648) | [`Connection.kt · restoreAgents`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt#L272) |
| [`refreshHostAfterSync`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L652) | [`Connection.kt · refreshHostAfterSync`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt#L275) |
| [`refreshHost`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L659) | [`Connection.kt · refreshHost`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt#L278) |
| [`loadHost`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L669) | [`Connection.kt · loadHost`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt#L286) |
| [`newSessionFields`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L690) | [`Connection.kt · newSessionFields`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt#L299) |
| [`registerPush`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L696) | [`Connection.kt · registerPush`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt#L302) |
| [`unregisterPushAfterRemoval`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L703) | [`Connection.kt · unregisterPushAfterRemoval`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt#L303) |
| [`request`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L711) | [`Connection.kt · request`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt#L305) |
| [`speech`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L716) | [`Connection.kt · speech`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt#L309) |
| [`transcribe`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L730) | [`Connection.kt · transcribe`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt#L316) |
| [`monitorRead`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L736) | [`Connection.kt · monitorRead`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt#L319) |
| [`fetch · 2`](../../apps/orbit-mobile/ios/Orbit/Connection.swift#L756) | [`Connection.kt · fetch`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Connection.kt#L330) |

## ConnectionRouting

OkHttp 禁止重定向，局域网连接绑定本地网络并核对配对得到的公钥。

| iOS 声明 | Android 实现 |
| --- | --- |
| [`plan`](../../apps/orbit-mobile/ios/Orbit/ConnectionRouting.swift#L25) | [`ConnectionRouting.kt · plan`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ConnectionRouting.kt#L22) |
| [`init · 1`](../../apps/orbit-mobile/ios/Orbit/ConnectionRouting.swift#L48) | [`ConnectionRouting.kt · from`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ConnectionRouting.kt#L33) |
| [`init · 2`](../../apps/orbit-mobile/ios/Orbit/ConnectionRouting.swift#L84) | [`ConnectionRouting.kt · NoRedirect`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ConnectionRouting.kt#L47) |
| [`urlSession · 1`](../../apps/orbit-mobile/ios/Orbit/ConnectionRouting.swift#L86) | [`ConnectionRouting.kt · urlSession`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ConnectionRouting.kt#L48) |
| [`urlSession · 2`](../../apps/orbit-mobile/ios/Orbit/ConnectionRouting.swift#L92) | [`ConnectionRouting.kt · urlSession`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ConnectionRouting.kt#L49) |
| [`reset`](../../apps/orbit-mobile/ios/Orbit/ConnectionRouting.swift#L139) | [`ConnectionRouting.kt · reset`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ConnectionRouting.kt#L124) |
| [`connected`](../../apps/orbit-mobile/ios/Orbit/ConnectionRouting.swift#L150) | [`ConnectionRouting.kt · connected`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ConnectionRouting.kt#L134) |
| [`failed`](../../apps/orbit-mobile/ios/Orbit/ConnectionRouting.swift#L158) | [`ConnectionRouting.kt · failed`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ConnectionRouting.kt#L140) |
| [`checkAfterStall`](../../apps/orbit-mobile/ios/Orbit/ConnectionRouting.swift#L166) | [`ConnectionRouting.kt · checkAfterStall`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ConnectionRouting.kt#L145) |
| [`sessions`](../../apps/orbit-mobile/ios/Orbit/ConnectionRouting.swift#L179) | [`ConnectionRouting.kt · sessions`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ConnectionRouting.kt#L152) |
| [`considerLAN`](../../apps/orbit-mobile/ios/Orbit/ConnectionRouting.swift#L216) | [`ConnectionRouting.kt · considerLAN`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ConnectionRouting.kt#L165) |
| [`discover`](../../apps/orbit-mobile/ios/Orbit/ConnectionRouting.swift#L227) | [`ConnectionRouting.kt · discover`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ConnectionRouting.kt#L174) |
| [`probe`](../../apps/orbit-mobile/ios/Orbit/ConnectionRouting.swift#L255) | [`ConnectionRouting.kt · probe`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ConnectionRouting.kt#L191) |
| [`finishIfIdle`](../../apps/orbit-mobile/ios/Orbit/ConnectionRouting.swift#L290) | [`ConnectionRouting.kt · finishIfIdle`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ConnectionRouting.kt#L213) |
| [`finish`](../../apps/orbit-mobile/ios/Orbit/ConnectionRouting.swift#L296) | [`ConnectionRouting.kt · finish`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ConnectionRouting.kt#L216) |
| [`resume`](../../apps/orbit-mobile/ios/Orbit/ConnectionRouting.swift#L304) | [`ConnectionRouting.kt · resume`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ConnectionRouting.kt#L224) |

## Conversations

| iOS 声明 | Android 实现 |
| --- | --- |
| [`init`](../../apps/orbit-mobile/ios/Orbit/Conversations.swift#L19) | [`Conversations.kt · ConversationActivity`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Conversations.kt#L19) |
| [`discard`](../../apps/orbit-mobile/ios/Orbit/Conversations.swift#L27) | [`Conversations.kt · discard`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Conversations.kt#L32) |
| [`set`](../../apps/orbit-mobile/ios/Orbit/Conversations.swift#L36) | [`Conversations.kt · set`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Conversations.kt#L40) |
| [`started`](../../apps/orbit-mobile/ios/Orbit/Conversations.swift#L46) | [`Conversations.kt · started`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Conversations.kt#L47) |
| [`ended`](../../apps/orbit-mobile/ios/Orbit/Conversations.swift#L51) | [`Conversations.kt · ended`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Conversations.kt#L52) |
| [`archived`](../../apps/orbit-mobile/ios/Orbit/Conversations.swift#L56) | [`Conversations.kt · archived`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Conversations.kt#L57) |
| [`refresh`](../../apps/orbit-mobile/ios/Orbit/Conversations.swift#L60) | [`Conversations.kt · refresh`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Conversations.kt#L58) |
| [`restoreLibrary`](../../apps/orbit-mobile/ios/Orbit/Conversations.swift#L140) | [`Conversations.kt · restoreLibrary`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Conversations.kt#L100) |
| [`library`](../../apps/orbit-mobile/ios/Orbit/Conversations.swift#L149) | [`Conversations.kt · library`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Conversations.kt#L109) |
| [`fetchLibrary`](../../apps/orbit-mobile/ios/Orbit/Conversations.swift#L162) | [`Conversations.kt · fetchLibrary`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Conversations.kt#L118) |
| [`rememberProject`](../../apps/orbit-mobile/ios/Orbit/Conversations.swift#L189) | [`Conversations.kt · rememberProject`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Conversations.kt#L145) |
| [`removeProject`](../../apps/orbit-mobile/ios/Orbit/Conversations.swift#L205) | [`Conversations.kt · removeProject`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Conversations.kt#L153) |
| [`archiveConversation`](../../apps/orbit-mobile/ios/Orbit/Conversations.swift#L218) | [`Conversations.kt · archiveConversation`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Conversations.kt#L159) |
| [`rememberCreated`](../../apps/orbit-mobile/ios/Orbit/Conversations.swift#L243) | [`Conversations.kt · rememberCreated`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Conversations.kt#L172) |
| [`load · 1`](../../apps/orbit-mobile/ios/Orbit/Conversations.swift#L266) | [`Conversations.kt · load`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Conversations.kt#L181) |
| [`load · 2`](../../apps/orbit-mobile/ios/Orbit/Conversations.swift#L278) | [`Conversations.kt · load`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Conversations.kt#L188) |

## Devices

| iOS 声明 | Android 实现 |
| --- | --- |
| [`init`](../../apps/orbit-mobile/ios/Orbit/Devices.swift#L10) | [`Devices.kt · deviceOS`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Devices.kt#L46) |
| [`icon`](../../apps/orbit-mobile/ios/Orbit/Devices.swift#L20) | [`Devices.kt · icon`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Devices.kt#L52) |
| [`DevicesView.body`](../../apps/orbit-mobile/ios/Orbit/Devices.swift#L61) | [`Devices.kt · DevicesView`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Devices.kt#L63) |
| [`legacyDeviceGrid`](../../apps/orbit-mobile/ios/Orbit/Devices.swift#L178) | [`Devices.kt · legacyDeviceGrid`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Devices.kt#L138) |
| [`moveDevices`](../../apps/orbit-mobile/ios/Orbit/Devices.swift#L196) | [`Devices.kt · moveDevices`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Devices.kt#L133) |
| [`deviceCard`](../../apps/orbit-mobile/ios/Orbit/Devices.swift#L214) | [`Devices.kt · deviceCard`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Devices.kt#L158) |
| [`deviceIdentity`](../../apps/orbit-mobile/ios/Orbit/Devices.swift#L250) | [`Devices.kt · deviceIdentity`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Devices.kt#L170) |
| [`deviceActions`](../../apps/orbit-mobile/ios/Orbit/Devices.swift#L272) | [`Devices.kt · deviceActions`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Devices.kt#L183) |
| [`RecentSection.body`](../../apps/orbit-mobile/ios/Orbit/Devices.swift#L384) | [`Devices.kt · RecentSection`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Devices.kt#L232) |
| [`openButton`](../../apps/orbit-mobile/ios/Orbit/Devices.swift#L424) | [`Devices.kt · openButton`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Devices.kt#L239) |
| [`moving`](../../apps/orbit-mobile/ios/Orbit/Devices.swift#L468) | [`Devices.kt · moving`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Devices.kt#L119) |
| [`body`](../../apps/orbit-mobile/ios/Orbit/Devices.swift#L504) | [`Devices.kt · DeviceCardDropTarget`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Devices.kt#L305) |

## HTMLPreview

| iOS 声明 | Android 实现 |
| --- | --- |
| [`init · 1`](../../apps/orbit-mobile/ios/Orbit/HTMLPreview.swift#L27) | [`HTMLPreview.kt · from`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/HTMLPreview.kt#L41) |
| [`init · 2`](../../apps/orbit-mobile/ios/Orbit/HTMLPreview.swift#L40) | [`HTMLPreview.kt · fromPreviewURL`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/HTMLPreview.kt#L34) |
| [`HTMLPreview.body`](../../apps/orbit-mobile/ios/Orbit/HTMLPreview.swift#L57) | [`HTMLPreview.kt · HTMLPreview`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/HTMLPreview.kt#L72) |
| [`makeCoordinator`](../../apps/orbit-mobile/ios/Orbit/HTMLPreview.swift#L99) | [`HTMLPreview.kt · makeCoordinator`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/HTMLPreview.kt#L47) |
| [`makeUIView`](../../apps/orbit-mobile/ios/Orbit/HTMLPreview.swift#L101) | [`HTMLPreview.kt · makeUIView`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/HTMLPreview.kt#L57) |
| [`updateUIView`](../../apps/orbit-mobile/ios/Orbit/HTMLPreview.swift#L113) | [`HTMLPreview.kt · updateUIView`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/HTMLPreview.kt#L70) |
| [`webView`](../../apps/orbit-mobile/ios/Orbit/HTMLPreview.swift#L116) | [`HTMLPreview.kt · webView`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/HTMLPreview.kt#L55) |

## LANDiscovery

NSD 回调对应 Bonjour 的发现、解析与失败处理。

| iOS 声明 | Android 实现 |
| --- | --- |
| [`start`](../../apps/orbit-mobile/ios/Orbit/LANDiscovery.swift#L13) | [`LANDiscovery.kt · start`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/LANDiscovery.kt#L20) |
| [`stop`](../../apps/orbit-mobile/ios/Orbit/LANDiscovery.swift#L29) | [`LANDiscovery.kt · stop`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/LANDiscovery.kt#L74) |
| [`localURL`](../../apps/orbit-mobile/ios/Orbit/LANDiscovery.swift#L49) | [`LANDiscovery.kt · localURL`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/LANDiscovery.kt#L114) |
| [`isPrivate`](../../apps/orbit-mobile/ios/Orbit/LANDiscovery.swift#L57) | [`LANDiscovery.kt · isPrivate`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/LANDiscovery.kt#L91) |
| [`hasLAN`](../../apps/orbit-mobile/ios/Orbit/LANDiscovery.swift#L66) | [`LANDiscovery.kt · hasLAN`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/LANDiscovery.kt#L113) |
| [`netServiceBrowser · 1`](../../apps/orbit-mobile/ios/Orbit/LANDiscovery.swift#L105) | [`LANDiscovery.kt · onStartDiscoveryFailed`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/LANDiscovery.kt#L29) |
| [`netServiceBrowser · 2`](../../apps/orbit-mobile/ios/Orbit/LANDiscovery.swift#L109) | [`LANDiscovery.kt · onServiceFound`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/LANDiscovery.kt#L33) |
| [`netServiceDidResolveAddress`](../../apps/orbit-mobile/ios/Orbit/LANDiscovery.swift#L117) | [`LANDiscovery.kt · onServiceResolved`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/LANDiscovery.kt#L44) |
| [`netService`](../../apps/orbit-mobile/ios/Orbit/LANDiscovery.swift#L132) | [`LANDiscovery.kt · onResolveFailed`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/LANDiscovery.kt#L41) |

## Library

| iOS 声明 | Android 实现 |
| --- | --- |
| [`init`](../../apps/orbit-mobile/ios/Orbit/Library.swift#L48) | [`Library.kt · ProjectsView`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Library.kt#L27) |
| [`ProjectsView.body`](../../apps/orbit-mobile/ios/Orbit/Library.swift#L69) | [`Library.kt · ProjectsView`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Library.kt#L27) |
| [`projectHeader`](../../apps/orbit-mobile/ios/Orbit/Library.swift#L155) | [`Library.kt · projectHeader`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Library.kt#L163) |
| [`load`](../../apps/orbit-mobile/ios/Orbit/Library.swift#L204) | [`Library.kt · load`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Library.kt#L51) |
| [`remove`](../../apps/orbit-mobile/ios/Orbit/Library.swift#L228) | [`Library.kt · remove`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Library.kt#L71) |
| [`create`](../../apps/orbit-mobile/ios/Orbit/Library.swift#L245) | [`Library.kt · create`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Library.kt#L84) |
| [`conversationRows`](../../apps/orbit-mobile/ios/Orbit/Library.swift#L257) | [`Library.kt · conversationRows`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Library.kt#L184) |
| [`conversationRow`](../../apps/orbit-mobile/ios/Orbit/Library.swift#L275) | [`Library.kt · conversationRow`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Library.kt#L195) |
| [`archive`](../../apps/orbit-mobile/ios/Orbit/Library.swift#L334) | [`Library.kt · archive`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Library.kt#L92) |
| [`loadSessions`](../../apps/orbit-mobile/ios/Orbit/Library.swift#L351) | [`Library.kt · loadSessions`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Library.kt#L65) |
| [`body`](../../apps/orbit-mobile/ios/Orbit/Library.swift#L370) | [`Devices.kt · ConversationRenameAlert`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Devices.kt#L280) |
| [`symbol`](../../apps/orbit-mobile/ios/Orbit/Library.swift#L387) | [`Library.kt · symbol`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Library.kt#L222) |
| [`ConversationPinButton.body`](../../apps/orbit-mobile/ios/Orbit/Library.swift#L404) | [`Devices.kt · ConversationPinButton`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Devices.kt#L271) |
| [`ConversationActivityIndicator.body`](../../apps/orbit-mobile/ios/Orbit/Library.swift#L437) | [`Devices.kt · ConversationActivityIndicator`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Devices.kt#L285) |
| [`watchActivity`](../../apps/orbit-mobile/ios/Orbit/Library.swift#L453) | [`Devices.kt · watchActivity`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Devices.kt#L297) |

## MicrosoftSpeech

| iOS 声明 | Android 实现 |
| --- | --- |
| [`load`](../../apps/orbit-mobile/ios/Orbit/MicrosoftSpeech.swift#L27) | [`MicrosoftSpeech.kt · load`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/MicrosoftSpeech.kt#L34) |
| [`endpoint`](../../apps/orbit-mobile/ios/Orbit/MicrosoftSpeech.swift#L31) | [`MicrosoftSpeech.kt · endpoint`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/MicrosoftSpeech.kt#L41) |
| [`init`](../../apps/orbit-mobile/ios/Orbit/MicrosoftSpeech.swift#L49) | [`MicrosoftSpeech.kt · decode`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/MicrosoftSpeech.kt#L35) |
| [`voices`](../../apps/orbit-mobile/ios/Orbit/MicrosoftSpeech.swift#L67) | [`MicrosoftSpeech.kt · voices`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/MicrosoftSpeech.kt#L55) |
| [`priority`](../../apps/orbit-mobile/ios/Orbit/MicrosoftSpeech.swift#L72) | [`MicrosoftSpeech.kt · priority`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/MicrosoftSpeech.kt#L60) |
| [`audio`](../../apps/orbit-mobile/ios/Orbit/MicrosoftSpeech.swift#L80) | [`MicrosoftSpeech.kt · audio`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/MicrosoftSpeech.kt#L64) |
| [`request`](../../apps/orbit-mobile/ios/Orbit/MicrosoftSpeech.swift#L93) | [`MicrosoftSpeech.kt · request`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/MicrosoftSpeech.kt#L70) |
| [`fetch`](../../apps/orbit-mobile/ios/Orbit/MicrosoftSpeech.swift#L101) | [`MicrosoftSpeech.kt · fetch`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/MicrosoftSpeech.kt#L72) |
| [`xml`](../../apps/orbit-mobile/ios/Orbit/MicrosoftSpeech.swift#L112) | [`MicrosoftSpeech.kt · xml`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/MicrosoftSpeech.kt#L92) |

## OfflineCache

| iOS 声明 | Android 实现 |
| --- | --- |
| [`init · 1`](../../apps/orbit-mobile/ios/Orbit/OfflineCache.swift#L14) | [`OfflineCache.kt · OfflineCache`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OfflineCache.kt#L9) |
| [`digest · 1`](../../apps/orbit-mobile/ios/Orbit/OfflineCache.swift#L20) | [`OfflineCache.kt · digest`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OfflineCache.kt#L25) |
| [`read`](../../apps/orbit-mobile/ios/Orbit/OfflineCache.swift#L24) | [`OfflineCache.kt · read`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OfflineCache.kt#L17) |
| [`write`](../../apps/orbit-mobile/ios/Orbit/OfflineCache.swift#L29) | [`OfflineCache.kt · write`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OfflineCache.kt#L20) |
| [`library`](../../apps/orbit-mobile/ios/Orbit/OfflineCache.swift#L39) | [`OfflineCache.kt · library`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OfflineCache.kt#L23) |
| [`save · 1`](../../apps/orbit-mobile/ios/Orbit/OfflineCache.swift#L40) | [`OfflineCache.kt · save`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OfflineCache.kt#L24) |
| [`transcript`](../../apps/orbit-mobile/ios/Orbit/OfflineCache.swift#L42) | [`OfflineCache.kt · transcript`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OfflineCache.kt#L26) |
| [`save · 2`](../../apps/orbit-mobile/ios/Orbit/OfflineCache.swift#L44) | [`OfflineCache.kt · save`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OfflineCache.kt#L27) |
| [`forgetTranscript`](../../apps/orbit-mobile/ios/Orbit/OfflineCache.swift#L75) | [`OfflineCache.kt · forgetTranscript`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OfflineCache.kt#L45) |
| [`invalidate`](../../apps/orbit-mobile/ios/Orbit/OfflineCache.swift#L77) | [`OfflineCache.kt · invalidate`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OfflineCache.kt#L46) |
| [`init · 2`](../../apps/orbit-mobile/ios/Orbit/OfflineCache.swift#L90) | [`OfflineCache.kt · UnconfirmedFiles`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OfflineCache.kt#L49) |
| [`digest · 2`](../../apps/orbit-mobile/ios/Orbit/OfflineCache.swift#L96) | [`OfflineCache.kt · digest`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OfflineCache.kt#L55) |
| [`legacyFile`](../../apps/orbit-mobile/ios/Orbit/OfflineCache.swift#L100) | [`OfflineCache.kt · legacyFile`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OfflineCache.kt#L56) |
| [`variants`](../../apps/orbit-mobile/ios/Orbit/OfflineCache.swift#L104) | [`OfflineCache.kt · variants`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OfflineCache.kt#L57) |
| [`file`](../../apps/orbit-mobile/ios/Orbit/OfflineCache.swift#L108) | [`OfflineCache.kt · file`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OfflineCache.kt#L58) |
| [`hasPendingMessage`](../../apps/orbit-mobile/ios/Orbit/OfflineCache.swift#L124) | [`OfflineCache.kt · hasPendingMessage`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OfflineCache.kt#L69) |
| [`discard`](../../apps/orbit-mobile/ios/Orbit/OfflineCache.swift#L128) | [`OfflineCache.kt · discard`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OfflineCache.kt#L70) |

## OrbitApp

MainActivity 承接应用生命周期。Compose 负责手机标签栏及平板侧栏。

| iOS 声明 | Android 实现 |
| --- | --- |
| [`OrbitApp.body`](../../apps/orbit-mobile/ios/Orbit/OrbitApp.swift#L9) | [`OrbitApp.kt · onCreate`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OrbitApp.kt#L47) |
| [`icon`](../../apps/orbit-mobile/ios/Orbit/OrbitApp.swift#L25) | [`OrbitApp.kt · icon`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OrbitApp.kt#L303) |
| [`draw`](../../apps/orbit-mobile/ios/Orbit/OrbitApp.swift#L31) | [`OrbitApp.kt · draw`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OrbitApp.kt#L308) |
| [`line`](../../apps/orbit-mobile/ios/Orbit/OrbitApp.swift#L35) | [`OrbitApp.kt · line`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OrbitApp.kt#L312) |
| [`OrbitHome.body`](../../apps/orbit-mobile/ios/Orbit/OrbitApp.swift#L134) | [`OrbitApp.kt · OrbitHome`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OrbitApp.kt#L143) |
| [`workspace`](../../apps/orbit-mobile/ios/Orbit/OrbitApp.swift#L245) | [`OrbitApp.kt · workspace`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OrbitApp.kt#L204) |
| [`devicePane`](../../apps/orbit-mobile/ios/Orbit/OrbitApp.swift#L291) | [`OrbitApp.kt · devicePane`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OrbitApp.kt#L239) |
| [`tabPages`](../../apps/orbit-mobile/ios/Orbit/OrbitApp.swift#L366) | [`OrbitApp.kt · tabPages`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OrbitApp.kt#L258) |
| [`emptyConversationPlaceholder`](../../apps/orbit-mobile/ios/Orbit/OrbitApp.swift#L468) | [`OrbitApp.kt · emptyConversationPlaceholder`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OrbitApp.kt#L274) |
| [`clearConversation`](../../apps/orbit-mobile/ios/Orbit/OrbitApp.swift#L504) | [`OrbitApp.kt · clearConversation`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OrbitApp.kt#L116) |
| [`openConversation`](../../apps/orbit-mobile/ios/Orbit/OrbitApp.swift#L513) | [`OrbitApp.kt · openConversation`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OrbitApp.kt#L123) |
| [`SettingsView.body`](../../apps/orbit-mobile/ios/Orbit/OrbitApp.swift#L538) | [`Settings.kt · SettingsView`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Settings.kt#L33) |
| [`sectionTitle`](../../apps/orbit-mobile/ios/Orbit/OrbitApp.swift#L609) | [`OrbitStyle.kt · sectionTitle`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OrbitStyle.kt#L104) |
| [`ConnectionSettingsView.body`](../../apps/orbit-mobile/ios/Orbit/OrbitApp.swift#L656) | [`Settings.kt · ConnectionSettingsView`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Settings.kt#L97) |
| [`policy`](../../apps/orbit-mobile/ios/Orbit/OrbitApp.swift#L706) | [`Settings.kt · policy`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Settings.kt#L99) |
| [`ConnectionHeader.body`](../../apps/orbit-mobile/ios/Orbit/OrbitApp.swift#L724) | [`OrbitStyle.kt · ConnectionHeader`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OrbitStyle.kt#L153) |
| [`makeBody · 1`](../../apps/orbit-mobile/ios/Orbit/OrbitApp.swift#L756) | [`OrbitStyle.kt · makeBody`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OrbitStyle.kt#L131) |
| [`makeBody · 2`](../../apps/orbit-mobile/ios/Orbit/OrbitApp.swift#L766) | [`OrbitStyle.kt · makeBody`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OrbitStyle.kt#L139) |
| [`ConnectionAction.body`](../../apps/orbit-mobile/ios/Orbit/OrbitApp.swift#L782) | [`OrbitStyle.kt · ConnectionAction`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OrbitStyle.kt#L149) |
| [`PairView.body`](../../apps/orbit-mobile/ios/Orbit/OrbitApp.swift#L810) | [`Settings.kt · PairView`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Settings.kt#L153) |
| [`scan`](../../apps/orbit-mobile/ios/Orbit/OrbitApp.swift#L917) | [`Settings.kt · scan`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Settings.kt#L149) |
| [`claim`](../../apps/orbit-mobile/ios/Orbit/OrbitApp.swift#L925) | [`Settings.kt · claim`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Settings.kt#L166) |
| [`init`](../../apps/orbit-mobile/ios/Orbit/OrbitApp.swift#L952) | [`Settings.kt · Scanner`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Settings.kt#L125) |
| [`dataScanner`](../../apps/orbit-mobile/ios/Orbit/OrbitApp.swift#L953) | [`Settings.kt · dataScanner`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Settings.kt#L129) |
| [`makeCoordinator`](../../apps/orbit-mobile/ios/Orbit/OrbitApp.swift#L959) | [`Settings.kt · makeCoordinator`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Settings.kt#L134) |
| [`makeUIViewController`](../../apps/orbit-mobile/ios/Orbit/OrbitApp.swift#L960) | [`Settings.kt · makeUIViewController`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Settings.kt#L137) |
| [`updateUIViewController`](../../apps/orbit-mobile/ios/Orbit/OrbitApp.swift#L965) | [`Settings.kt · updateUIViewController`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Settings.kt#L138) |

## ProjectFolderPicker

| iOS 声明 | Android 实现 |
| --- | --- |
| [`ProjectFolderPicker.body`](../../apps/orbit-mobile/ios/Orbit/ProjectFolderPicker.swift#L26) | [`ProjectFolderPicker.kt · ProjectFolderPicker`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ProjectFolderPicker.kt#L25) |
| [`browse`](../../apps/orbit-mobile/ios/Orbit/ProjectFolderPicker.swift#L86) | [`ProjectFolderPicker.kt · browse`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ProjectFolderPicker.kt#L31) |
| [`add`](../../apps/orbit-mobile/ios/Orbit/ProjectFolderPicker.swift#L100) | [`ProjectFolderPicker.kt · add`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ProjectFolderPicker.kt#L41) |

## QuickPrompts

| iOS 声明 | Android 实现 |
| --- | --- |
| [`init`](../../apps/orbit-mobile/ios/Orbit/QuickPrompts.swift#L19) | [`QuickPrompts.kt · QuickPromptStore`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/QuickPrompts.kt#L35) |
| [`QuickPromptSettings.body`](../../apps/orbit-mobile/ios/Orbit/QuickPrompts.swift#L41) | [`QuickPrompts.kt · QuickPromptSettings`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/QuickPrompts.kt#L48) |
| [`save`](../../apps/orbit-mobile/ios/Orbit/QuickPrompts.swift#L94) | [`QuickPrompts.kt · save`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/QuickPrompts.kt#L56) |
| [`clearEditor`](../../apps/orbit-mobile/ios/Orbit/QuickPrompts.swift#L106) | [`QuickPrompts.kt · clearEditor`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/QuickPrompts.kt#L53) |
| [`QuickPromptWheel.body`](../../apps/orbit-mobile/ios/Orbit/QuickPrompts.swift#L150) | [`QuickPrompts.kt · QuickPromptWheel`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/QuickPrompts.kt#L107) |
| [`pillLabel`](../../apps/orbit-mobile/ios/Orbit/QuickPrompts.swift#L340) | [`QuickPrompts.kt · pillLabel`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/QuickPrompts.kt#L181) |
| [`rubberBand`](../../apps/orbit-mobile/ios/Orbit/QuickPrompts.swift#L405) | [`QuickPrompts.kt · rubberBand`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/QuickPrompts.kt#L101) |
| [`open`](../../apps/orbit-mobile/ios/Orbit/QuickPrompts.swift#L417) | [`QuickPrompts.kt · open`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/QuickPrompts.kt#L117) |
| [`close`](../../apps/orbit-mobile/ios/Orbit/QuickPrompts.swift#L428) | [`QuickPrompts.kt · close`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/QuickPrompts.kt#L122) |
| [`QuickPromptDialTicks.body`](../../apps/orbit-mobile/ios/Orbit/QuickPrompts.swift#L449) | [`QuickPrompts.kt · QuickPromptDialTicks`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/QuickPrompts.kt#L187) |
| [`blendedTickColor`](../../apps/orbit-mobile/ios/Orbit/QuickPrompts.swift#L571) | [`QuickPrompts.kt · blendedTickColor`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/QuickPrompts.kt#L189) |

## RecentHistory

| iOS 声明 | Android 实现 |
| --- | --- |
| [`isPinned`](../../apps/orbit-mobile/ios/Orbit/RecentHistory.swift#L19) | [`RecentHistory.kt · isPinned`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/RecentHistory.kt#L9) |
| [`setPinned · 1`](../../apps/orbit-mobile/ios/Orbit/RecentHistory.swift#L21) | [`RecentHistory.kt · setPinned`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/RecentHistory.kt#L10) |
| [`open · 1`](../../apps/orbit-mobile/ios/Orbit/RecentHistory.swift#L26) | [`RecentHistory.kt · open`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/RecentHistory.kt#L11) |
| [`forget · 1`](../../apps/orbit-mobile/ios/Orbit/RecentHistory.swift#L32) | [`RecentHistory.kt · forget`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/RecentHistory.kt#L12) |
| [`ordered`](../../apps/orbit-mobile/ios/Orbit/RecentHistory.swift#L38) | [`RecentHistory.kt · ordered`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/RecentHistory.kt#L13) |
| [`shortcuts`](../../apps/orbit-mobile/ios/Orbit/RecentHistory.swift#L51) | [`RecentHistory.kt · shortcuts`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/RecentHistory.kt#L17) |
| [`init`](../../apps/orbit-mobile/ios/Orbit/RecentHistory.swift#L87) | [`RecentHistory.kt · RecentHistory`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/RecentHistory.kt#L36) |
| [`open · 2`](../../apps/orbit-mobile/ios/Orbit/RecentHistory.swift#L92) | [`RecentHistory.kt · open`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/RecentHistory.kt#L45) |
| [`setPinned · 2`](../../apps/orbit-mobile/ios/Orbit/RecentHistory.swift#L101) | [`RecentHistory.kt · setPinned`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/RecentHistory.kt#L49) |
| [`conversationTitle`](../../apps/orbit-mobile/ios/Orbit/RecentHistory.swift#L107) | [`RecentHistory.kt · conversationTitle`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/RecentHistory.kt#L52) |
| [`renameConversation`](../../apps/orbit-mobile/ios/Orbit/RecentHistory.swift#L111) | [`RecentHistory.kt · renameConversation`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/RecentHistory.kt#L53) |
| [`forget · 2`](../../apps/orbit-mobile/ios/Orbit/RecentHistory.swift#L119) | [`RecentHistory.kt · forget`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/RecentHistory.kt#L58) |
| [`save`](../../apps/orbit-mobile/ios/Orbit/RecentHistory.swift#L126) | [`RecentHistory.kt · save`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/RecentHistory.kt#L59) |

## ReplyReader

| iOS 声明 | Android 实现 |
| --- | --- |
| [`init`](../../apps/orbit-mobile/ios/Orbit/ReplyReader.swift#L18) | [`ReplyReader.kt · ReplyReader`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ReplyReader.kt#L11) |
| [`stop`](../../apps/orbit-mobile/ios/Orbit/ReplyReader.swift#L24) | [`ReplyReader.kt · stop`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ReplyReader.kt#L24) |
| [`toggle`](../../apps/orbit-mobile/ios/Orbit/ReplyReader.swift#L43) | [`ReplyReader.kt · toggle`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ReplyReader.kt#L35) |
| [`spokenText`](../../apps/orbit-mobile/ios/Orbit/ReplyReader.swift#L67) | [`ReplyReader.kt · spokenText`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ReplyReader.kt#L132) |
| [`chunks`](../../apps/orbit-mobile/ios/Orbit/ReplyReader.swift#L82) | [`ReplyReader.kt · chunks`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ReplyReader.kt#L158) |
| [`prepare`](../../apps/orbit-mobile/ios/Orbit/ReplyReader.swift#L111) | [`ReplyReader.kt · prepare`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ReplyReader.kt#L88) |
| [`playNext`](../../apps/orbit-mobile/ios/Orbit/ReplyReader.swift#L122) | [`ReplyReader.kt · playNext`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ReplyReader.kt#L92) |
| [`fail`](../../apps/orbit-mobile/ios/Orbit/ReplyReader.swift#L151) | [`ReplyReader.kt · fail`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ReplyReader.kt#L54) |
| [`audioPlayerDidFinishPlaying`](../../apps/orbit-mobile/ios/Orbit/ReplyReader.swift#L156) | [`ReplyReader.kt · audioPlayerDidFinishPlaying`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ReplyReader.kt#L122) |
| [`audioPlayerDecodeErrorDidOccur`](../../apps/orbit-mobile/ios/Orbit/ReplyReader.swift#L163) | [`ReplyReader.kt · audioPlayerDecodeErrorDidOccur`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ReplyReader.kt#L125) |
| [`speechSynthesizer`](../../apps/orbit-mobile/ios/Orbit/ReplyReader.swift#L169) | [`ReplyReader.kt · speechSynthesizer`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/ReplyReader.kt#L55) |

## SSHTerminal

本地 xterm.js 显示终端。Swift 中四个空的委托回调映射到本地脚本，终端标题、目录和滚动事件不会触发外部导航。

| iOS 声明 | Android 实现 |
| --- | --- |
| [`SSHTerminalScreen.body`](../../apps/orbit-mobile/ios/Orbit/SSHTerminal.swift#L20) | [`SSHTerminal.kt · SSHTerminalScreen`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTerminal.kt#L29) |
| [`load`](../../apps/orbit-mobile/ios/Orbit/SSHTerminal.swift#L86) | [`SSHTerminal.kt · load`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTerminal.kt#L52) |
| [`connect`](../../apps/orbit-mobile/ios/Orbit/SSHTerminal.swift#L94) | [`SSHTerminal.kt · connect`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTerminal.kt#L42) |
| [`edit`](../../apps/orbit-mobile/ios/Orbit/SSHTerminal.swift#L105) | [`SSHTerminal.kt · edit`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTerminal.kt#L59) |
| [`forget`](../../apps/orbit-mobile/ios/Orbit/SSHTerminal.swift#L112) | [`SSHTerminal.kt · forget`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTerminal.kt#L65) |
| [`verification`](../../apps/orbit-mobile/ios/Orbit/SSHTerminal.swift#L118) | [`SSHTerminal.kt · verification`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTerminal.kt#L159) |
| [`console`](../../apps/orbit-mobile/ios/Orbit/SSHTerminal.swift#L146) | [`SSHTerminal.kt · console`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTerminal.kt#L228) |
| [`init`](../../apps/orbit-mobile/ios/Orbit/SSHTerminal.swift#L227) | [`SSHTerminal.kt · SSHSettings`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTerminal.kt#L172) |
| [`SSHSettings.body`](../../apps/orbit-mobile/ios/Orbit/SSHTerminal.swift#L253) | [`SSHTerminal.kt · SSHSettings`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTerminal.kt#L172) |
| [`makeCoordinator`](../../apps/orbit-mobile/ios/Orbit/SSHTerminal.swift#L319) | [`SSHTerminal.kt · makeCoordinator`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTerminal.kt#L252) |
| [`makeUIView`](../../apps/orbit-mobile/ios/Orbit/SSHTerminal.swift#L321) | [`SSHTerminal.kt · makeUIView`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTerminal.kt#L254) |
| [`updateUIView`](../../apps/orbit-mobile/ios/Orbit/SSHTerminal.swift#L341) | [`SSHTerminal.kt · updateUIView`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTerminal.kt#L287) |
| [`dismantleUIView`](../../apps/orbit-mobile/ios/Orbit/SSHTerminal.swift#L343) | [`SSHTerminal.kt · dismantleUIView`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTerminal.kt#L297) |
| [`releaseRenderer`](../../apps/orbit-mobile/ios/Orbit/SSHTerminal.swift#L350) | [`SSHTerminal.kt · releaseRenderer`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTerminal.kt#L304) |
| [`send`](../../apps/orbit-mobile/ios/Orbit/SSHTerminal.swift#L358) | [`SSHTerminal.kt · send`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTerminal.kt#L245) |
| [`sizeChanged`](../../apps/orbit-mobile/ios/Orbit/SSHTerminal.swift#L359) | [`SSHTerminal.kt · sizeChanged`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTerminal.kt#L246) |
| [`setTerminalTitle`](../../apps/orbit-mobile/ios/Orbit/SSHTerminal.swift#L362) | [`console.js · setTerminalTitle`](../../apps/orbit-mobile/android/app/src/main/assets/terminal/console.js#L15) |
| [`hostCurrentDirectoryUpdate`](../../apps/orbit-mobile/ios/Orbit/SSHTerminal.swift#L363) | [`console.js · hostCurrentDirectoryUpdate`](../../apps/orbit-mobile/android/app/src/main/assets/terminal/console.js#L18) |
| [`scrolled`](../../apps/orbit-mobile/ios/Orbit/SSHTerminal.swift#L364) | [`console.js · scrolled`](../../apps/orbit-mobile/android/app/src/main/assets/terminal/console.js#L22) |
| [`rangeChanged`](../../apps/orbit-mobile/ios/Orbit/SSHTerminal.swift#L365) | [`console.js · rangeChanged`](../../apps/orbit-mobile/android/app/src/main/assets/terminal/console.js#L27) |

## SSHTransport

JSch 在同一调用中请求 PTY 和交互式 Shell，两个 NIO 错误处理器直接归入 SSHTransport。

| iOS 声明 | Android 实现 |
| --- | --- |
| [`routes`](../../apps/orbit-mobile/ios/Orbit/SSHTransport.swift#L34) | [`SSHTransport.kt · routes`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTransport.kt#L25) |
| [`init · 1`](../../apps/orbit-mobile/ios/Orbit/SSHTransport.swift#L92) | [`SSHTransport.kt · SSHTransport`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTransport.kt#L48) |
| [`notify`](../../apps/orbit-mobile/ios/Orbit/SSHTransport.swift#L100) | [`SSHTransport.kt · notify`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTransport.kt#L71) |
| [`start`](../../apps/orbit-mobile/ios/Orbit/SSHTransport.swift#L104) | [`SSHTransport.kt · start`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTransport.kt#L72) |
| [`open`](../../apps/orbit-mobile/ios/Orbit/SSHTransport.swift#L128) | [`SSHTransport.kt · open`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTransport.kt#L107) |
| [`requestTerminal`](../../apps/orbit-mobile/ios/Orbit/SSHTransport.swift#L159) | [`SSHTransport.kt · requestTerminal`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTransport.kt#L159) |
| [`ready`](../../apps/orbit-mobile/ios/Orbit/SSHTransport.swift#L167) | [`SSHTransport.kt · ready`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTransport.kt#L175) |
| [`send`](../../apps/orbit-mobile/ios/Orbit/SSHTransport.swift#L176) | [`SSHTransport.kt · send`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTransport.kt#L182) |
| [`resize`](../../apps/orbit-mobile/ios/Orbit/SSHTransport.swift#L184) | [`SSHTransport.kt · resize`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTransport.kt#L187) |
| [`sendSize`](../../apps/orbit-mobile/ios/Orbit/SSHTransport.swift#L193) | [`SSHTransport.kt · sendSize`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTransport.kt#L193) |
| [`close`](../../apps/orbit-mobile/ios/Orbit/SSHTransport.swift#L199) | [`SSHTransport.kt · close`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTransport.kt#L207) |
| [`finish`](../../apps/orbit-mobile/ios/Orbit/SSHTransport.swift#L203) | [`SSHTransport.kt · finish`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTransport.kt#L208) |
| [`validateHostKey`](../../apps/orbit-mobile/ios/Orbit/SSHTransport.swift#L219) | [`SSHTransport.kt · validateHostKey`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTransport.kt#L138) |
| [`nextAuthenticationType`](../../apps/orbit-mobile/ios/Orbit/SSHTransport.swift#L243) | [`SSHTransport.kt · nextAuthenticationType`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTransport.kt#L149) |
| [`init · 2`](../../apps/orbit-mobile/ios/Orbit/SSHTransport.swift#L259) | [`SSHTransport.kt · errorCaught`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTransport.kt#L195) |
| [`errorCaught · 1`](../../apps/orbit-mobile/ios/Orbit/SSHTransport.swift#L261) | [`SSHTransport.kt · errorCaught`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTransport.kt#L195) |
| [`init · 3`](../../apps/orbit-mobile/ios/Orbit/SSHTransport.swift#L270) | [`SSHTransport.kt · channelActive`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTransport.kt#L154) |
| [`channelActive`](../../apps/orbit-mobile/ios/Orbit/SSHTransport.swift#L272) | [`SSHTransport.kt · channelActive`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTransport.kt#L154) |
| [`userInboundEventTriggered`](../../apps/orbit-mobile/ios/Orbit/SSHTransport.swift#L276) | [`SSHTransport.kt · userInboundEventTriggered`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTransport.kt#L166) |
| [`channelRead`](../../apps/orbit-mobile/ios/Orbit/SSHTransport.swift#L290) | [`SSHTransport.kt · channelRead`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTransport.kt#L194) |
| [`errorCaught · 2`](../../apps/orbit-mobile/ios/Orbit/SSHTransport.swift#L296) | [`SSHTransport.kt · shellErrorCaught`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SSHTransport.kt#L204) |

## SpeechSettingsView

| iOS 声明 | Android 实现 |
| --- | --- |
| [`SpeechSettingsView.body`](../../apps/orbit-mobile/ios/Orbit/SpeechSettingsView.swift#L19) | [`SpeechSettingsView.kt · SpeechSettingsView`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SpeechSettingsView.kt#L23) |
| [`init · 1`](../../apps/orbit-mobile/ios/Orbit/SpeechSettingsView.swift#L177) | [`SpeechSettingsView.kt · VoiceOption`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SpeechSettingsView.kt#L102) |
| [`matches`](../../apps/orbit-mobile/ios/Orbit/SpeechSettingsView.swift#L220) | [`SpeechSettingsView.kt · matches`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SpeechSettingsView.kt#L123) |
| [`init · 2`](../../apps/orbit-mobile/ios/Orbit/SpeechSettingsView.swift#L240) | [`SpeechSettingsView.kt · SpeechVoiceList`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SpeechSettingsView.kt#L126) |
| [`SpeechVoiceList.body`](../../apps/orbit-mobile/ios/Orbit/SpeechSettingsView.swift#L246) | [`SpeechSettingsView.kt · SpeechVoiceList`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SpeechSettingsView.kt#L126) |
| [`filterMenu`](../../apps/orbit-mobile/ios/Orbit/SpeechSettingsView.swift#L375) | [`SpeechSettingsView.kt · filterMenu`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SpeechSettingsView.kt#L182) |
| [`voiceRow`](../../apps/orbit-mobile/ios/Orbit/SpeechSettingsView.swift#L398) | [`SpeechSettingsView.kt · voiceRow`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/SpeechSettingsView.kt#L198) |

## UsageSettingsView

| iOS 声明 | Android 实现 |
| --- | --- |
| [`OpenAIUsageSections.body`](../../apps/orbit-mobile/ios/Orbit/UsageSettingsView.swift#L143) | [`UsageSettingsView.kt · OpenAIUsageSections`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/UsageSettingsView.kt#L134) |
| [`modelRow`](../../apps/orbit-mobile/ios/Orbit/UsageSettingsView.swift#L217) | [`UsageSettingsView.kt · modelRow`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/UsageSettingsView.kt#L119) |
| [`metricDetail`](../../apps/orbit-mobile/ios/Orbit/UsageSettingsView.swift#L240) | [`UsageSettingsView.kt · metricDetail`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/UsageSettingsView.kt#L107) |
| [`externalLink`](../../apps/orbit-mobile/ios/Orbit/UsageSettingsView.swift#L259) | [`UsageSettingsView.kt · externalLink`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/UsageSettingsView.kt#L128) |
| [`formatUSD`](../../apps/orbit-mobile/ios/Orbit/UsageSettingsView.swift#L274) | [`UsageSettingsView.kt · formatUSD`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/UsageSettingsView.kt#L77) |
| [`compactDate`](../../apps/orbit-mobile/ios/Orbit/UsageSettingsView.swift#L292) | [`UsageSettingsView.kt · compactDate`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/UsageSettingsView.kt#L91) |
| [`compactDateRange`](../../apps/orbit-mobile/ios/Orbit/UsageSettingsView.swift#L305) | [`UsageSettingsView.kt · compactDateRange`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/UsageSettingsView.kt#L95) |
| [`UsageSettingsView.body`](../../apps/orbit-mobile/ios/Orbit/UsageSettingsView.swift#L342) | [`UsageSettingsView.kt · UsageSettingsView`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/UsageSettingsView.kt#L175) |
| [`HostUsageView.body`](../../apps/orbit-mobile/ios/Orbit/UsageSettingsView.swift#L383) | [`UsageSettingsView.kt · HostUsageView`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/UsageSettingsView.kt#L187) |
| [`resetSection`](../../apps/orbit-mobile/ios/Orbit/UsageSettingsView.swift#L469) | [`UsageSettingsView.kt · resetSection`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/UsageSettingsView.kt#L305) |
| [`redeem`](../../apps/orbit-mobile/ios/Orbit/UsageSettingsView.swift#L514) | [`UsageSettingsView.kt · redeem`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/UsageSettingsView.kt#L221) |
| [`date`](../../apps/orbit-mobile/ios/Orbit/UsageSettingsView.swift#L550) | [`UsageSettingsView.kt · date`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/UsageSettingsView.kt#L304) |
| [`load`](../../apps/orbit-mobile/ios/Orbit/UsageSettingsView.swift#L554) | [`UsageSettingsView.kt · load`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/UsageSettingsView.kt#L198) |
| [`QuotaRow.body`](../../apps/orbit-mobile/ios/Orbit/UsageSettingsView.swift#L584) | [`UsageSettingsView.kt · QuotaRow`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/UsageSettingsView.kt#L333) |
| [`meter`](../../apps/orbit-mobile/ios/Orbit/UsageSettingsView.swift#L627) | [`UsageSettingsView.kt · meter`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/UsageSettingsView.kt#L364) |
| [`timeLeft`](../../apps/orbit-mobile/ios/Orbit/UsageSettingsView.swift#L649) | [`UsageSettingsView.kt · timeLeft`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/UsageSettingsView.kt#L375) |

## Workspace

签名名单、主机顺序、离线名称和逐电脑访问权限。使用 Bouncy Castle 处理签名及密钥。

| iOS 声明 | Android 实现 |
| --- | --- |
| [`mode`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L25) | [`Workspace.kt · mode`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L18) |
| [`effective`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L26) | [`Workspace.kt · effective`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L19) |
| [`init · 1`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L56) | [`Workspace.kt · capture`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L384) |
| [`record`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L71) | [`Workspace.kt · record`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L32) |
| [`init · 2`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L91) | [`Workspace.kt · SignedRoster`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L48) |
| [`verified`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L97) | [`Workspace.kt · verified`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L56) |
| [`title · 1`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L129) | [`Workspace.kt · title`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L78) |
| [`receiving`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L134) | [`Workspace.kt · receiving`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L79) |
| [`restore`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L198) | [`Workspace.kt · restore`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L117) |
| [`install`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L204) | [`Workspace.kt · install`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L122) |
| [`create`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L223) | [`Workspace.kt · create`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L135) |
| [`join`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L233) | [`Workspace.kt · join`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L144) |
| [`leave`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L240) | [`Workspace.kt · leave`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L155) |
| [`edit`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L258) | [`Workspace.kt · edit`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L172) |
| [`authorize`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L276) | [`Workspace.kt · authorize`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L186) |
| [`revoke`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L288) | [`Workspace.kt · revoke`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L196) |
| [`setPrompt`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L293) | [`Workspace.kt · setPrompt`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L200) |
| [`setAccess`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L303) | [`Workspace.kt · setAccess`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L207) |
| [`entry`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L319) | [`Workspace.kt · entry`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L222) |
| [`setShared`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L323) | [`Workspace.kt · setShared`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L223) |
| [`pause`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L330) | [`Workspace.kt · pause`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L227) |
| [`paused`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L337) | [`Workspace.kt · paused`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L232) |
| [`computer`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L341) | [`Workspace.kt · computer`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L233) |
| [`title · 2`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L354) | [`Workspace.kt · title`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L244) |
| [`namePending`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L358) | [`Workspace.kt · namePending`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L245) |
| [`saveName`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L360) | [`Workspace.kt · saveName`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L246) |
| [`rename`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L368) | [`Workspace.kt · rename`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L253) |
| [`receiveName`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L385) | [`Workspace.kt · receiveName`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L263) |
| [`effectiveOrderIDs`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L400) | [`Workspace.kt · effectiveOrderIDs`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L275) |
| [`applyOrder`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L416) | [`Workspace.kt · applyOrder`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L279) |
| [`saveOrder`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L421) | [`Workspace.kt · saveOrder`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L282) |
| [`receiveOrder`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L428) | [`Workspace.kt · receiveOrder`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L289) |
| [`reorder`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L443) | [`Workspace.kt · reorder`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L299) |
| [`schedule`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L475) | [`Workspace.kt · schedule`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L314) |
| [`sync`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L487) | [`Workspace.kt · sync`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L324) |
| [`capture`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L564) | [`Workspace.kt · capture`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L384) |
| [`accept`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L580) | [`Workspace.kt · accept`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L400) |
| [`pairingProof`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L606) | [`Workspace.kt · pairingProof`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L426) |
| [`exchange`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L615) | [`Workspace.kt · exchange`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L431) |
| [`claim`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L717) | [`Workspace.kt · claim`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L523) |
| [`post`](../../apps/orbit-mobile/ios/Orbit/Workspace.swift#L721) | [`Workspace.kt · post`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/Workspace.kt#L527) |

## WorkspaceLink

邀请链接、局域网传输和加密回执，保留原始签名字节。

| iOS 声明 | Android 实现 |
| --- | --- |
| [`encode`](../../apps/orbit-mobile/ios/Orbit/WorkspaceLink.swift#L26) | [`WorkspaceLink.kt · encode`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceLink.kt#L50) |
| [`decode`](../../apps/orbit-mobile/ios/Orbit/WorkspaceLink.swift#L31) | [`WorkspaceLink.kt · decode`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceLink.kt#L51) |
| [`parse · 1`](../../apps/orbit-mobile/ios/Orbit/WorkspaceLink.swift#L41) | [`WorkspaceLink.kt · parse`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceLink.kt#L56) |
| [`secret`](../../apps/orbit-mobile/ios/Orbit/WorkspaceLink.swift#L47) | [`WorkspaceLink.kt · secret`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceLink.kt#L60) |
| [`seal · 1`](../../apps/orbit-mobile/ios/Orbit/WorkspaceLink.swift#L54) | [`WorkspaceLink.kt · seal`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceLink.kt#L72) |
| [`start`](../../apps/orbit-mobile/ios/Orbit/WorkspaceLink.swift#L75) | [`WorkspaceLink.kt · start`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceLink.kt#L104) |
| [`read`](../../apps/orbit-mobile/ios/Orbit/WorkspaceLink.swift#L122) | [`WorkspaceLink.kt · read`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceLink.kt#L147) |
| [`open · 1`](../../apps/orbit-mobile/ios/Orbit/WorkspaceLink.swift#L137) | [`WorkspaceLink.kt · open`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceLink.kt#L173) |
| [`accept · 1`](../../apps/orbit-mobile/ios/Orbit/WorkspaceLink.swift#L150) | [`WorkspaceLink.kt · accept`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceLink.kt#L183) |
| [`approve`](../../apps/orbit-mobile/ios/Orbit/WorkspaceLink.swift#L156) | [`WorkspaceLink.kt · approve`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceLink.kt#L190) |
| [`clearReply`](../../apps/orbit-mobile/ios/Orbit/WorkspaceLink.swift#L176) | [`WorkspaceLink.kt · clearReply`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceLink.kt#L237) |
| [`stop`](../../apps/orbit-mobile/ios/Orbit/WorkspaceLink.swift#L182) | [`WorkspaceLink.kt · stop`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceLink.kt#L246) |
| [`init`](../../apps/orbit-mobile/ios/Orbit/WorkspaceLink.swift#L214) | [`WorkspaceLink.kt · SpaceInvite`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceLink.kt#L262) |
| [`url`](../../apps/orbit-mobile/ios/Orbit/WorkspaceLink.swift#L240) | [`WorkspaceLink.kt · url`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceLink.kt#L272) |
| [`parse · 2`](../../apps/orbit-mobile/ios/Orbit/WorkspaceLink.swift#L248) | [`WorkspaceLink.kt · parse`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceLink.kt#L280) |
| [`id`](../../apps/orbit-mobile/ios/Orbit/WorkspaceLink.swift#L256) | [`WorkspaceLink.kt · id`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceLink.kt#L284) |
| [`seal · 2`](../../apps/orbit-mobile/ios/Orbit/WorkspaceLink.swift#L260) | [`WorkspaceLink.kt · seal`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceLink.kt#L286) |
| [`open · 2`](../../apps/orbit-mobile/ios/Orbit/WorkspaceLink.swift#L265) | [`WorkspaceLink.kt · open`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceLink.kt#L287) |
| [`cancel`](../../apps/orbit-mobile/ios/Orbit/WorkspaceLink.swift#L287) | [`WorkspaceLink.kt · cancel`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceLink.kt#L309) |
| [`prepare`](../../apps/orbit-mobile/ios/Orbit/WorkspaceLink.swift#L298) | [`WorkspaceLink.kt · prepare`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceLink.kt#L319) |
| [`run`](../../apps/orbit-mobile/ios/Orbit/WorkspaceLink.swift#L305) | [`WorkspaceLink.kt · run`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceLink.kt#L325) |
| [`invite`](../../apps/orbit-mobile/ios/Orbit/WorkspaceLink.swift#L326) | [`WorkspaceLink.kt · invite`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceLink.kt#L344) |
| [`accept · 2`](../../apps/orbit-mobile/ios/Orbit/WorkspaceLink.swift#L398) | [`WorkspaceLink.kt · accept`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceLink.kt#L400) |

## WorkspaceView

| iOS 声明 | Android 实现 |
| --- | --- |
| [`body`](../../apps/orbit-mobile/ios/Orbit/WorkspaceView.swift#L10) | [`OrbitApp.kt · WorkspaceURLPresentation`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/OrbitApp.kt#L198) |
| [`WorkspaceView.body`](../../apps/orbit-mobile/ios/Orbit/WorkspaceView.swift#L35) | [`WorkspaceView.kt · WorkspaceView`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceView.kt#L157) |
| [`advanced`](../../apps/orbit-mobile/ios/Orbit/WorkspaceView.swift#L169) | [`WorkspaceView.kt · advanced`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceView.kt#L148) |
| [`generateInvite`](../../apps/orbit-mobile/ios/Orbit/WorkspaceView.swift#L208) | [`WorkspaceView.kt · generateInvite`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceView.kt#L211) |
| [`computers`](../../apps/orbit-mobile/ios/Orbit/WorkspaceView.swift#L240) | [`WorkspaceView.kt · computers`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceView.kt#L105) |
| [`computerRow`](../../apps/orbit-mobile/ios/Orbit/WorkspaceView.swift#L265) | [`WorkspaceView.kt · computerRow`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceView.kt#L99) |
| [`hostStatus`](../../apps/orbit-mobile/ios/Orbit/WorkspaceView.swift#L273) | [`WorkspaceView.kt · hostStatus`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceView.kt#L91) |
| [`clients`](../../apps/orbit-mobile/ios/Orbit/WorkspaceView.swift#L283) | [`WorkspaceView.kt · clients`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceView.kt#L130) |
| [`clientRow`](../../apps/orbit-mobile/ios/Orbit/WorkspaceView.swift#L307) | [`WorkspaceView.kt · clientRow`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceView.kt#L120) |
| [`copyButton`](../../apps/orbit-mobile/ios/Orbit/WorkspaceView.swift#L320) | [`WorkspaceView.kt · copyButton`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceView.kt#L69) |
| [`linkField`](../../apps/orbit-mobile/ios/Orbit/WorkspaceView.swift#L331) | [`WorkspaceView.kt · linkField`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceView.kt#L84) |
| [`handleURL`](../../apps/orbit-mobile/ios/Orbit/WorkspaceView.swift#L340) | [`WorkspaceView.kt · handleURL`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceView.kt#L189) |
| [`parse`](../../apps/orbit-mobile/ios/Orbit/WorkspaceView.swift#L351) | [`WorkspaceView.kt · parse`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceView.kt#L175) |
| [`approve`](../../apps/orbit-mobile/ios/Orbit/WorkspaceView.swift#L371) | [`WorkspaceView.kt · approve`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceView.kt#L215) |
| [`perform`](../../apps/orbit-mobile/ios/Orbit/WorkspaceView.swift#L385) | [`WorkspaceView.kt · perform`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceView.kt#L170) |
| [`qr`](../../apps/orbit-mobile/ios/Orbit/WorkspaceView.swift#L391) | [`WorkspaceView.kt · qr`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceView.kt#L54) |
| [`ClientPermissionsView.body`](../../apps/orbit-mobile/ios/Orbit/WorkspaceView.swift#L409) | [`WorkspaceView.kt · ClientPermissionsView`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceView.kt#L334) |
| [`accessRow`](../../apps/orbit-mobile/ios/Orbit/WorkspaceView.swift#L443) | [`WorkspaceView.kt · accessRow`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceView.kt#L358) |
| [`save`](../../apps/orbit-mobile/ios/Orbit/WorkspaceView.swift#L490) | [`WorkspaceView.kt · save`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceView.kt#L338) |
| [`ComputerAccessView.body`](../../apps/orbit-mobile/ios/Orbit/WorkspaceView.swift#L508) | [`WorkspaceView.kt · ComputerAccessView`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceView.kt#L380) |
| [`setShared`](../../apps/orbit-mobile/ios/Orbit/WorkspaceView.swift#L553) | [`WorkspaceView.kt · setShared`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceView.kt#L391) |
| [`update`](../../apps/orbit-mobile/ios/Orbit/WorkspaceView.swift#L587) | [`WorkspaceView.kt · update`](../../apps/orbit-mobile/android/app/src/main/java/com/qmtdlt/orbit/WorkspaceView.kt#L394) |
